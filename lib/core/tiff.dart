import 'dart:typed_data';

/// Minimal TIFF reading and writing, enough for DNG input and TIFF / EXIF
/// output.

/// Byte size of each TIFF field type.
const tiffTypeSize = <int, int>{
  1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8,
  13: 4, 16: 8, 17: 8, 18: 8,
};

/// One IFD entry with its raw value bytes, in the file's byte order.
class TiffEntry {
  final int tag, type, count;
  final Uint8List bytes;
  final Endian endian;
  TiffEntry(this.tag, this.type, this.count, this.bytes, this.endian);

  ByteData get _bd => ByteData.sublistView(bytes);

  /// Numeric values (integers, rationals and floats all as double).
  List<double> get values {
    final bd = _bd;
    final out = <double>[];
    for (var i = 0; i < count; i++) {
      switch (type) {
        case 1 || 7:
          out.add(bytes[i].toDouble());
        case 6:
          out.add(bd.getInt8(i).toDouble());
        case 3:
          out.add(bd.getUint16(2 * i, endian).toDouble());
        case 8:
          out.add(bd.getInt16(2 * i, endian).toDouble());
        case 4 || 13:
          out.add(bd.getUint32(4 * i, endian).toDouble());
        case 9:
          out.add(bd.getInt32(4 * i, endian).toDouble());
        case 5:
          final d = bd.getUint32(8 * i + 4, endian);
          out.add(d == 0 ? 0 : bd.getUint32(8 * i, endian) / d);
        case 10:
          final d = bd.getInt32(8 * i + 4, endian);
          out.add(d == 0 ? 0 : bd.getInt32(8 * i, endian) / d);
        case 11:
          out.add(bd.getFloat32(4 * i, endian));
        case 12:
          out.add(bd.getFloat64(8 * i, endian));
        default:
          return out;
      }
    }
    return out;
  }

  List<int> get ints => [for (final v in values) v.round()];
  int get first => values.first.round();

  String get string =>
      String.fromCharCodes(bytes.takeWhile((c) => c != 0)).trim();
}

class TiffIfd {
  final Map<int, TiffEntry> entries;
  final List<TiffIfd> subIfds;
  TiffIfd? exif, gps;
  TiffIfd(this.entries, this.subIfds);

  TiffEntry? operator [](int tag) => entries[tag];
}

class TiffFile {
  final Uint8List data;
  final Endian endian;
  final List<TiffIfd> ifds; // main chain

  final TiffIfd Function(int offset) _ifdAt;

  TiffFile._(this.data, this.endian, this.ifds, this._ifdAt);

  /// Directory stored elsewhere in the file (a camera's own notes).
  TiffIfd ifdAt(int offset) => _ifdAt(offset);

  factory TiffFile.parse(Uint8List data) {
    if (data.length < 8) throw const FormatException('Fichier TIFF invalide');
    final Endian e;
    if (data[0] == 0x49 && data[1] == 0x49) {
      e = Endian.little;
    } else if (data[0] == 0x4D && data[1] == 0x4D) {
      e = Endian.big;
    } else {
      throw const FormatException('Fichier TIFF invalide');
    }
    final bd = ByteData.sublistView(data);
    if (bd.getUint16(2, e) != 42) {
      throw const FormatException('Fichier TIFF invalide');
    }
    final seen = <int>{};

    TiffIfd readIfd(int off, int depth) {
      if (off <= 0 || off + 2 > data.length || !seen.add(off) || depth > 4) {
        throw const FormatException('IFD TIFF invalide');
      }
      final n = bd.getUint16(off, e);
      final entries = <int, TiffEntry>{};
      for (var i = 0; i < n; i++) {
        final o = off + 2 + 12 * i;
        if (o + 12 > data.length) break;
        final tag = bd.getUint16(o, e);
        final type = bd.getUint16(o + 2, e);
        final count = bd.getUint32(o + 4, e);
        final size = (tiffTypeSize[type] ?? 1) * count;
        final vo = size <= 4 ? o + 8 : bd.getUint32(o + 8, e);
        if (vo + size > data.length) continue;
        entries[tag] = TiffEntry(
            tag, type, count, Uint8List.sublistView(data, vo, vo + size), e);
      }
      final subs = <TiffIfd>[];
      final sub = entries[0x14A];
      if (sub != null) {
        for (final s in sub.ints) {
          try {
            subs.add(readIfd(s, depth + 1));
          } catch (_) {}
        }
      }
      final ifd = TiffIfd(entries, subs);
      try {
        if (entries[0x8769] != null) ifd.exif = readIfd(entries[0x8769]!.first, depth + 1);
      } catch (_) {}
      try {
        if (entries[0x8825] != null) ifd.gps = readIfd(entries[0x8825]!.first, depth + 1);
      } catch (_) {}
      return ifd;
    }

    final ifds = <TiffIfd>[];
    var off = bd.getUint32(4, e);
    while (off != 0 && ifds.length < 8) {
      final ifd = readIfd(off, 0);
      ifds.add(ifd);
      final n = bd.getUint16(off, e);
      final next = off + 2 + 12 * n;
      off = next + 4 <= data.length ? bd.getUint32(next, e) : 0;
    }
    return TiffFile._(data, e, ifds, (o) => readIfd(o, 3));
  }
}

/// An entry to write: little-endian value bytes.
class OutEntry {
  final int tag, type, count;
  final Uint8List bytes;

  /// Sub-IFD written after this IFD; the entry's value becomes its offset.
  final OutIfd? child;

  /// Large data blocks (pixel strips) whose offsets are the entry's values.
  final List<Uint8List>? blobs;

  OutEntry(this.tag, this.type, this.count, this.bytes)
      : child = null,
        blobs = null;
  OutEntry.ifd(this.tag, OutIfd this.child)
      : type = 4,
        count = 1,
        bytes = Uint8List(4),
        blobs = null;
  OutEntry.offsetsOf(this.tag, List<Uint8List> this.blobs)
      : type = 4,
        count = blobs.length,
        bytes = Uint8List(4 * blobs.length),
        child = null;

  factory OutEntry.short(int tag, List<int> v) {
    final b = ByteData(2 * v.length);
    for (var i = 0; i < v.length; i++) {
      b.setUint16(2 * i, v[i], Endian.little);
    }
    return OutEntry(tag, 3, v.length, b.buffer.asUint8List());
  }

  factory OutEntry.long(int tag, List<int> v) {
    final b = ByteData(4 * v.length);
    for (var i = 0; i < v.length; i++) {
      b.setUint32(4 * i, v[i], Endian.little);
    }
    return OutEntry(tag, 4, v.length, b.buffer.asUint8List());
  }

  factory OutEntry.rational(int tag, List<(int, int)> v) {
    final b = ByteData(8 * v.length);
    for (var i = 0; i < v.length; i++) {
      b.setUint32(8 * i, v[i].$1, Endian.little);
      b.setUint32(8 * i + 4, v[i].$2, Endian.little);
    }
    return OutEntry(tag, 5, v.length, b.buffer.asUint8List());
  }

  factory OutEntry.ascii(int tag, String s) {
    final b = Uint8List.fromList([...s.codeUnits.map((c) => c & 0xFF), 0]);
    return OutEntry(tag, 2, b.length, b);
  }

  factory OutEntry.undefined(int tag, Uint8List b) =>
      OutEntry(tag, 7, b.length, b);

  /// Copies an entry read from a file, converting its bytes to little endian.
  static OutEntry? copy(TiffEntry e) {
    final size = tiffTypeSize[e.type];
    if (size == null) return null;
    if (e.endian == Endian.little || size == 1) {
      return OutEntry(e.tag, e.type, e.count, Uint8List.fromList(e.bytes));
    }
    // Swap each component (rationals are two 4-byte components).
    final comp = (e.type == 5 || e.type == 10) ? 4 : size;
    final out = Uint8List(e.bytes.length);
    for (var i = 0; i < e.bytes.length; i += comp) {
      for (var k = 0; k < comp; k++) {
        out[i + k] = e.bytes[i + comp - 1 - k];
      }
    }
    return OutEntry(e.tag, e.type, e.count, out);
  }
}

class OutIfd {
  final List<OutEntry> entries;
  OutIfd(this.entries);
}

/// Writes a little-endian TIFF with one main IFD (and its sub-IFDs). The
/// same layout serves as the body of a JPEG EXIF block.
Uint8List writeTiff(OutIfd root) {
  final chunks = <Uint8List>[];
  var pos = 8;
  final header = ByteData(8)
    ..setUint8(0, 0x49)
    ..setUint8(1, 0x49)
    ..setUint16(2, 42, Endian.little)
    ..setUint32(4, 8, Endian.little);
  chunks.add(header.buffer.asUint8List());

  // Positions to patch once every offset is known.
  final ifdPatches = <(int, OutIfd)>[];
  final blobPatches = <(int, Uint8List)>[];
  final ifdOffsets = <OutIfd, int>{};
  final blobs = <Uint8List>[];

  void layout(OutIfd ifd) {
    final entries = [...ifd.entries]..sort((a, b) => a.tag.compareTo(b.tag));
    ifdOffsets[ifd] = pos;
    final dir = ByteData(2 + 12 * entries.length + 4);
    dir.setUint16(0, entries.length, Endian.little);
    final dirPos = pos;
    pos += dir.lengthInBytes;
    final values = BytesBuilder(copy: false);
    final children = <OutIfd>[];
    for (var i = 0; i < entries.length; i++) {
      final en = entries[i];
      final o = 2 + 12 * i;
      dir.setUint16(o, en.tag, Endian.little);
      dir.setUint16(o + 2, en.type, Endian.little);
      dir.setUint32(o + 4, en.count, Endian.little);
      if (en.child != null) {
        children.add(en.child!);
        ifdPatches.add((dirPos + o + 8, en.child!));
      } else if (en.blobs != null) {
        blobs.addAll(en.blobs!);
        if (en.blobs!.length == 1) {
          blobPatches.add((dirPos + o + 8, en.blobs!.first));
        } else {
          final at = pos + values.length;
          dir.setUint32(o + 8, at, Endian.little);
          for (var k = 0; k < en.blobs!.length; k++) {
            blobPatches.add((at + 4 * k, en.blobs![k]));
          }
          values.add(Uint8List(4 * en.blobs!.length));
        }
      } else if (en.bytes.length <= 4) {
        for (var k = 0; k < en.bytes.length; k++) {
          dir.setUint8(o + 8 + k, en.bytes[k]);
        }
      } else {
        dir.setUint32(o + 8, pos + values.length, Endian.little);
        values.add(en.bytes);
        if (values.length.isOdd) values.addByte(0);
      }
    }
    dir.setUint32(2 + 12 * entries.length, 0, Endian.little);
    chunks.add(dir.buffer.asUint8List());
    final v = values.toBytes();
    chunks.add(v);
    pos += v.length;
    children.forEach(layout);
  }

  layout(root);
  final blobOffsets = Map<Uint8List, int>.identity();
  for (final b in blobs) {
    blobOffsets[b] = pos;
    chunks.add(b);
    pos += b.length;
    if (pos.isOdd) {
      chunks.add(Uint8List(1));
      pos++;
    }
  }
  final bytes = Uint8List(pos);
  var w = 0;
  for (final c in chunks) {
    bytes.setRange(w, w + c.length, c);
    w += c.length;
  }
  final bd = ByteData.sublistView(bytes);
  for (final (at, ifd) in ifdPatches) {
    bd.setUint32(at, ifdOffsets[ifd]!, Endian.little);
  }
  for (final (at, b) in blobPatches) {
    bd.setUint32(at, blobOffsets[b]!, Endian.little);
  }
  return bytes;
}
