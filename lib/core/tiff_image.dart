import 'dart:io' show ZLibDecoder;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'tiff.dart';

/// A TIFF photo: RGB pixels in the stored orientation, 8 or 16 bits.
class TiffPhoto {
  final img.Image image;
  final int orientation;
  final Uint8List? icc;
  final TiffIfd ifd0;
  TiffPhoto(this.image, this.orientation, this.icc, this.ifd0);

  bool get is16 => image.format == img.Format.uint16;
}

bool isTiff(Uint8List b) =>
    b.length > 8 &&
    ((b[0] == 0x49 && b[1] == 0x49 && b[2] == 42 && b[3] == 0) ||
        (b[0] == 0x4D && b[1] == 0x4D && b[2] == 0 && b[3] == 42));

/// Reads an RGB TIFF: uncompressed, LZW, Deflate or PackBits, in strips or
/// tiles. Extra channels (transparency) are left out.
TiffPhoto readTiff(Uint8List bytes) {
  final tiff = TiffFile.parse(bytes);
  final ifd = tiff.ifds.first;
  Never no(String why) => throw FormatException('TIFF non pris en charge : $why');
  final w = ifd[0x100]?.first ?? 0, h = ifd[0x101]?.first ?? 0;
  if (w <= 0 || h <= 0 || w * h > 400000000) no('dimensions');
  final spp = ifd[0x115]?.first ?? 1;
  if ((ifd[0x106]?.first ?? 2) != 2 || spp < 3) no('image non RVB');
  final bits = ifd[0x102]?.first ?? 8;
  if (bits != 8 && bits != 16) no('$bits bits');
  if ((ifd[0x153]?.first ?? 1) != 1) no('valeurs à virgule');
  final compression = ifd[0x103]?.first ?? 1;
  final predictor = ifd[0x13D]?.first ?? 1;
  if (predictor > 2) no('prédicteur $predictor');
  final planar = (ifd[0x11C]?.first ?? 1) == 2;
  final perBlock = planar ? 1 : spp;
  final tiled = ifd[0x144] != null;
  final bw = tiled ? ifd[0x142]!.first : w;
  final bh = tiled ? ifd[0x143]!.first : math.min(h, ifd[0x116]?.first ?? h);
  final offs = ifd[tiled ? 0x144 : 0x111]?.ints;
  final lens = ifd[tiled ? 0x145 : 0x117]?.ints;
  if (offs == null || lens == null || lens.length != offs.length ||
      bw <= 0 || bh <= 0) {
    no('fichier incomplet');
  }
  final across = (w + bw - 1) ~/ bw, down = (h + bh - 1) ~/ bh;
  if (offs.length < across * down * (planar ? 3 : 1)) no('fichier incomplet');

  final deep = bits == 16, size = bits ~/ 8;
  final out = img.Image(
      width: w, height: h, format: deep ? img.Format.uint16 : img.Format.uint8);
  final o8 = out.buffer.asUint8List(), o16 = deep ? out.buffer.asUint16List() : null;
  final little = tiff.endian == Endian.little;
  final rowBytes = bw * perBlock * size;
  for (var k = 0; k < across * down * (planar ? 3 : 1); k++) {
    final plane = k ~/ (across * down), at = k % (across * down);
    final x0 = at % across * bw, y0 = at ~/ across * bh;
    final rows = math.min(bh, h - y0), cols = math.min(bw, w - x0);
    if (offs[k] + lens[k] > bytes.length) no('fichier incomplet');
    final src = Uint8List.sublistView(bytes, offs[k], offs[k] + lens[k]);
    final need = rowBytes * rows;
    final d = switch (compression) {
      1 => src,
      5 => _lzw(src, rowBytes * bh),
      8 || 32946 => _inflate(src),
      32773 => _packBits(src, rowBytes * bh),
      _ => no('compression $compression'),
    };
    if (d.length < need) no('fichier incomplet');
    final line = Uint16List(bw * perBlock);
    for (var y = 0; y < rows; y++) {
      var p = y * rowBytes;
      for (var i = 0; i < line.length; i++) {
        var v = d[p++];
        if (deep) {
          final n = d[p++];
          v = little ? v | n << 8 : v << 8 | n;
        }
        if (predictor == 2 && i >= perBlock) {
          v = (v + line[i - perBlock]) & (deep ? 0xFFFF : 0xFF);
        }
        line[i] = v;
      }
      var q = ((y0 + y) * w + x0) * 3;
      for (var x = 0; x < cols; x++, q += 3) {
        for (var c = 0; c < (planar ? 1 : 3); c++) {
          final v = line[x * perBlock + c];
          if (o16 != null) {
            o16[q + c + plane] = v;
          } else {
            o8[q + c + plane] = v;
          }
        }
      }
    }
  }
  final o = ifd[0x112]?.first ?? 1;
  return TiffPhoto(
      out, o >= 1 && o <= 8 ? o : 1, ifd[0x8773]?.bytes, ifd);
}

Uint8List _inflate(Uint8List src) {
  final d = ZLibDecoder().convert(src);
  return d is Uint8List ? d : Uint8List.fromList(d);
}

Uint8List _packBits(Uint8List s, int size) {
  final out = Uint8List(size);
  var i = 0, o = 0;
  while (i < s.length && o < size) {
    final n = s[i++];
    if (n < 128) {
      for (var k = 0; k <= n && i < s.length && o < size; k++) {
        out[o++] = s[i++];
      }
    } else if (n > 128 && i < s.length) {
      final v = s[i++];
      for (var k = 0; k < 257 - n && o < size; k++) {
        out[o++] = v;
      }
    }
  }
  return Uint8List.sublistView(out, 0, o);
}

Uint8List _lzw(Uint8List s, int size) {
  final out = Uint8List(size);
  // Each code is a piece of the output already written.
  final start = Int32List(4097), length = Int32List(4097);
  var next = 258, width = 9, bits = 0, have = 0, o = 0, i = 0;
  var last = -1, lastAt = 0;
  while (o < size) {
    while (have < width && i < s.length) {
      bits = (bits << 8 | s[i++]) & 0xFFFFFFF;
      have += 8;
    }
    if (have < width) break;
    final code = (bits >> (have - width)) & ((1 << width) - 1);
    have -= width;
    if (code == 257) break;
    if (code == 256) {
      next = 258;
      width = 9;
      last = -1;
      continue;
    }
    final at = o;
    if (code < 256) {
      out[o++] = code;
    } else {
      if (last < 0 || code > next) {
        throw const FormatException('TIFF : compression LZW endommagée');
      }
      final from = code < next ? start[code] : lastAt;
      final n = code < next ? length[code] : at - lastAt + 1;
      for (var k = 0; k < n && o < size; k++) {
        out[o++] = out[from + k];
      }
    }
    if (last >= 0 && next < 4096) {
      start[next] = lastAt;
      length[next] = at - lastAt + 1;
      next++;
    }
    last = code;
    lastAt = at;
    // The width changes one code early.
    width = next >= 2047 ? 12 : next >= 1023 ? 11 : next >= 511 ? 10 : 9;
  }
  return Uint8List.sublistView(out, 0, o);
}
