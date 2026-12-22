import 'dart:typed_data';

import 'package:calibration_couleur/core/tiff.dart';

/// Lossless JPEG of 14-bit samples, [components] by pixel (test files only).
Uint8List encodeLosslessJpeg(Uint16List s, int width, int height,
    {int components = 2, int predictor = 1}) {
  // One table for all: 4-bit codes for 0..14.
  final out = BytesBuilder()
    ..add([0xFF, 0xD8, 0xFF, 0xC4, 0, 19 + 15, 0])
    ..add([0, 0, 0, 15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    ..add([for (var i = 0; i < 15; i++) i])
    ..add([0xFF, 0xC3, 0, 8 + 3 * components, 14])
    ..add([height >> 8, height & 255, width >> 8, width & 255, components])
    ..add([for (var c = 0; c < components; c++) ...[c + 1, 0x11, 0]])
    ..add([0xFF, 0xDA, 0, 6 + 2 * components, components])
    ..add([for (var c = 0; c < components; c++) ...[c + 1, 0]])
    ..add([predictor, 0, 0]);
  var bits = 0, have = 0;
  void put(int v, int n) {
    bits = bits << n | v;
    have += n;
    while (have >= 8) {
      final b = (bits >> (have - 8)) & 255;
      out.addByte(b);
      if (b == 255) out.addByte(0);
      have -= 8;
    }
    bits &= (1 << have) - 1;
  }

  final row = width * components;
  for (var o = 0; o < row * height; o++) {
    final x = o % row, y = o ~/ row;
    final a = x >= components ? s[o - components] : 0;
    final b = y > 0 ? s[o - row] : 0;
    final q = x >= components && y > 0 ? s[o - row - components] : 0;
    final pred = x < components
        ? (y == 0 ? 8192 : b)
        : y == 0
            ? a
            : switch (predictor) { 1 => a, 4 => a + b - q, 6 => b + ((a - q) >> 1), _ => (a + b) >> 1 };
    final d = s[o] - pred;
    final n = d.abs().bitLength;
    put(n, 4);
    if (n > 0) put(d < 0 ? d + (1 << n) - 1 : d, n);
  }
  put(0x7F, 7);
  out.add([0xFF, 0xD9]);
  return out.toBytes();
}

/// A Canon CR2 like the EOS 50D writes, from raw values in 2 x 2 pattern.
Uint8List buildCr2(Uint16List cfa, int w, int h,
    {required List<int> borders, // left, top, right, bottom (included)
    required List<int> whiteBalance,
    List<int>? slices}) {
  final cut = slices ?? [1, (w * 0.4).round() & ~1, w - ((w * 0.4).round() & ~1)];
  final banded = Uint16List(w * h);
  var p = 0;
  for (var k = 0; k <= cut[0]; k++) {
    final bw = k < cut[0] ? cut[1] : cut[2], x = k * cut[1];
    for (var y = 0; y < h; y++) {
      for (var i = 0; i < bw; i++) {
        banded[p++] = cfa[y * w + x + i];
      }
    }
  }
  final data = encodeLosslessJpeg(banded, w ~/ 2, h);
  final colour = List<int>.filled(1250, 0)..setAll(63, whiteBalance);
  final size = List<int>.filled(17, 0)
    ..setAll(0, [34, w, h])
    ..setAll(5, borders);
  // writeTiff makes one directory: the notes and the raw picture are added
  // by hand, with their places in the file.
  final b = BytesBuilder();
  int at() => b.length;
  void u16(int v) => b.add([v & 255, v >> 8 & 255]);
  void u32(int v) => b.add([v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24]);
  void dir(List<(int, int, int, int)> e, int next) {
    u16(e.length);
    for (final (tag, type, count, value) in e) {
      u16(tag);
      u16(type);
      u32(count);
      u32(value);
    }
    u32(next);
  }

  const makeAt = 32, modelAt = 40, colourAt = 64;
  final sizeAt = colourAt + 2500, rawAt = sizeAt + 36;
  final sliceAt = rawAt + data.length + (data.length & 1);
  final notesAt = sliceAt + 6, notesLen = 2 + 24 + 4;
  final exifAt = notesAt + notesLen, ifd0 = exifAt + 18;
  final ifd1 = ifd0 + 2 + 12 * 6 + 4, ifd2 = ifd1 + 18, ifd3 = ifd2 + 18;
  b.add([0x49, 0x49, 42, 0]);
  u32(ifd0);
  b.add([0x43, 0x52, 2, 0]);
  u32(ifd3);
  b.add(Uint8List(makeAt - at()));
  b.add([...'Canon'.codeUnits, 0, 0, 0]);
  b.add([...'Canon EOS 50D'.codeUnits, 0]);
  b.add(Uint8List(colourAt - at()));
  colour.forEach(u16);
  size.forEach(u16);
  u16(0);
  b.add(data);
  if (data.length.isOdd) b.addByte(0);
  cut.forEach(u16);
  dir([(0xE0, 3, 17, sizeAt), (0x4001, 3, 1250, colourAt)], 0);
  dir([(0x927C, 7, notesLen, notesAt)], 0);
  assert(at() == ifd0 && modelAt == 40);
  dir([
    (0x100, 3, 1, 160), // of the preview
    (0x101, 3, 1, 120),
    (0x10F, 2, 6, makeAt),
    (0x110, 2, 14, modelAt),
    (0x112, 3, 1, 1),
    (0x8769, 4, 1, exifAt),
  ], ifd1);
  dir([(0x103, 3, 1, 6)], ifd2);
  dir([(0x103, 3, 1, 6)], ifd3);
  dir([
    (0x103, 3, 1, 6),
    (0x111, 4, 1, rawAt),
    (0x117, 4, 1, data.length),
    (0xC640, 3, 3, sliceAt),
  ], 0);
  return b.toBytes();
}

/// The same DNG with its raw picture as tiles of lossless JPEG.
Uint8List compressDng(Uint8List dng, {int tile = 256}) {
  final t = TiffFile.parse(dng);
  final i = t.ifds.first;
  final w = i[0x100]!.first, h = i[0x101]!.first;
  final off = i[0x111]!.first;
  final src = ByteData.sublistView(dng, off);
  final tiles = <Uint8List>[];
  for (var y0 = 0; y0 < h; y0 += tile) {
    for (var x0 = 0; x0 < w; x0 += tile) {
      final px = Uint16List(tile * tile);
      for (var y = 0; y < tile && y0 + y < h; y++) {
        for (var x = 0; x < tile && x0 + x < w; x++) {
          px[y * tile + x] =
              src.getUint16(2 * ((y0 + y) * w + x0 + x), t.endian);
        }
      }
      tiles.add(encodeLosslessJpeg(px, tile ~/ 2, tile,
          predictor: const [1, 4, 6, 7][tiles.length % 4]));
    }
  }
  const drop = {0x103, 0x111, 0x116, 0x117, 0x8769, 0x8825, 0x14A};
  return writeTiff(OutIfd([
    for (final e in i.entries.values)
      if (!drop.contains(e.tag)) OutEntry.copy(e)!,
    OutEntry.short(0x103, [7]),
    OutEntry.long(0x142, [tile]),
    OutEntry.long(0x143, [tile]),
    OutEntry.offsetsOf(0x144, tiles),
    OutEntry.long(0x145, [for (final t in tiles) t.length]),
  ]));
}
