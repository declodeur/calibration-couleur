import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// A raw JPEG marker segment (marker byte + payload without length bytes).
class JpegSegment {
  final int marker;
  final Uint8List data;
  JpegSegment(this.marker, this.data);

  bool get isApp => marker >= 0xE0 && marker <= 0xEF;
  bool get isComment => marker == 0xFE;

  bool startsWith(String sig) {
    if (data.length < sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (data[i] != sig.codeUnitAt(i)) return false;
    }
    return true;
  }
}

/// Splits a JPEG file into its header segments (everything before SOS) and
/// the rest of the file (from SOS onwards).
(List<JpegSegment>, Uint8List) splitJpeg(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
    throw const FormatException("Ce fichier n'est pas un JPEG");
  }
  final segs = <JpegSegment>[];
  var i = 2;
  while (i + 4 <= bytes.length) {
    if (bytes[i] != 0xFF) throw const FormatException('JPEG invalide');
    final marker = bytes[i + 1];
    if (marker == 0xFF) {
      i++; // fill byte
      continue;
    }
    if (marker == 0xDA) break; // start of scan
    final len = (bytes[i + 2] << 8) | bytes[i + 3];
    segs.add(JpegSegment(marker, Uint8List.sublistView(bytes, i + 4, i + 2 + len)));
    i += 2 + len;
  }
  return (segs, Uint8List.sublistView(bytes, i));
}

/// Metadata kept from the original file: every APPn and COM segment, in order.
class JpegMetadata {
  final List<JpegSegment> segments;
  JpegMetadata(this.segments);

  factory JpegMetadata.read(Uint8List jpeg) {
    final (segs, _) = splitJpeg(jpeg);
    return JpegMetadata(segs
        .where((s) => s.isApp || s.isComment)
        // The MPF index (APP2 "MPF\0") points at secondary images appended
        // after the main image (e.g. an Ultra HDR gain map). Those are not
        // re-written, so the index would point to nothing.
        .where((s) => !(s.marker == 0xE2 && s.startsWith('MPF\u0000')))
        .toList());
  }

  /// ICC profile reassembled from its APP2 chunks, or null.
  Uint8List? get iccProfile {
    final chunks = <int, Uint8List>{};
    for (final s in segments) {
      if (s.marker == 0xE2 && s.startsWith('ICC_PROFILE\u0000')) {
        chunks[s.data[12]] = Uint8List.sublistView(s.data, 14);
      }
    }
    if (chunks.isEmpty) return null;
    final keys = chunks.keys.toList()..sort();
    final b = BytesBuilder(copy: false);
    for (final k in keys) {
      b.add(chunks[k]!);
    }
    return b.toBytes();
  }

  /// EXIF orientation (1..8), 1 if absent.
  int get orientation {
    for (final s in segments) {
      if (s.marker != 0xE1 || !s.startsWith('Exif\u0000\u0000')) continue;
      final t = Uint8List.sublistView(s.data, 6);
      if (t.length < 8) return 1;
      final little = t[0] == 0x49;
      final bd = ByteData.sublistView(t);
      final e = little ? Endian.little : Endian.big;
      final ifd = bd.getUint32(4, e);
      if (ifd + 2 > t.length) return 1;
      final n = bd.getUint16(ifd, e);
      for (var k = 0; k < n; k++) {
        final o = ifd + 2 + 12 * k;
        if (o + 12 > t.length) break;
        if (bd.getUint16(o, e) == 0x0112) {
          final v = bd.getUint16(o + 8, e);
          return v >= 1 && v <= 8 ? v : 1;
        }
      }
      return 1;
    }
    return 1;
  }

  /// Rebuilds a JPEG: original metadata segments + the new image's tables and
  /// scan data.
  Uint8List spliceInto(Uint8List newJpeg) {
    final (segs, rest) = splitJpeg(newJpeg);
    final out = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
    void write(JpegSegment s) {
      final len = s.data.length + 2;
      out
        ..add([0xFF, s.marker, len >> 8, len & 0xFF])
        ..add(s.data);
    }

    segments.forEach(write);
    for (final s in segs) {
      if (!s.isApp && !s.isComment) write(s);
    }
    out.add(rest);
    return out.toBytes();
  }
}

/// Decodes a JPEG. The `image` package applies the EXIF orientation, so the
/// returned pixels are upright.
img.Image decodeJpeg(Uint8List bytes) {
  final im = img.decodeJpg(bytes);
  if (im == null) throw const FormatException('Impossible de lire ce JPEG');
  return im.numChannels == 3 && im.format == img.Format.uint8
      ? im
      : im.convert(format: img.Format.uint8, numChannels: 3);
}

/// Undoes the EXIF orientation applied at decode time, so that pixels are
/// stored the way the original file stored them and the original EXIF
/// orientation tag stays valid.
img.Image toStoredOrientation(img.Image upright, int orientation) {
  switch (orientation) {
    case 2:
      return img.flipHorizontal(upright);
    case 3:
      return img.copyRotate(upright, angle: 180);
    case 4:
      return img.flipVertical(upright);
    case 5: // transpose is its own inverse
      return img.flipHorizontal(img.copyRotate(upright, angle: 90));
    case 6:
      return img.copyRotate(upright, angle: -90);
    case 7: // transverse is its own inverse
      return img.flipHorizontal(img.copyRotate(upright, angle: -90));
    case 8:
      return img.copyRotate(upright, angle: 90);
    default:
      return upright;
  }
}

/// The reverse: turns pixels as stored in a file upright.
img.Image fromStoredOrientation(img.Image stored, int orientation) =>
    toStoredOrientation(
        stored, switch (orientation) { 6 => 8, 8 => 6, final o => o });

/// Encodes [upright] pixels and puts back all metadata of [original].
Uint8List encodeJpegLike(img.Image upright, Uint8List original,
    {int quality = 95}) {
  final meta = JpegMetadata.read(original);
  final stored = toStoredOrientation(upright, meta.orientation);
  stored.exif.clear();
  stored.iccProfile = null;
  final encoded = img.encodeJpg(stored, quality: quality);
  return meta.spliceInto(encoded);
}
