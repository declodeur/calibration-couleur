import 'dart:math' as math;
import 'dart:typed_data';

import 'color_space.dart';
import 'cr2.dart';
import 'denoise.dart';
import 'linalg.dart';
import 'lossless_jpeg.dart';
import 'tiff.dart';

/// A developed DNG: scene-linear ProPhoto RGB (D50), 16 bits per channel,
/// in the file's stored orientation, cropped to the DNG default crop.
class RawImage {
  final int width, height;
  final Uint16List rgb; // linear ProPhoto, 0..65535
  final int orientation; // EXIF orientation of the stored pixels
  final TiffIfd ifd0; // metadata source
  final List<String> notes; // what was applied, for the user / debugging
  final NoiseSettings noise; // noise reduction applied
  RawImage(this.width, this.height, this.rgb, this.orientation, this.ifd0,
      this.notes, this.noise);
}

/// Linear ProPhoto RGB (ROMM primaries, D50), the space RAW files are
/// developed into: wide enough for every chart patch and any real colour.
final ColorSpace proPhotoLinear = ColorSpace(
    'ProPhoto RGB linéaire',
    [
      [0.7976749, 0.1351917, 0.0313534],
      [0.2880402, 0.7118741, 0.0000857],
      [0.0000000, 0.0000000, 0.8252100],
    ],
    const [GammaTrc(1), GammaTrc(1), GammaTrc(1)]);

/// ProPhoto RGB with its standard 1.8 gamma (ROMM RGB), used for 8-bit
/// working copies of RAW images (detection and sampling).
final ColorSpace proPhoto = ColorSpace('ProPhoto RGB', proPhotoLinear.toXyz, const [
  ParametricTrc(1.8, c: 1 / 16, d: 1 / 32),
  ParametricTrc(1.8, c: 1 / 16, d: 1 / 32),
  ParametricTrc(1.8, c: 1 / 16, d: 1 / 32),
]);

bool isDng(Uint8List bytes) {
  if (bytes.length < 8) return false;
  final tiff = (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 42) ||
      (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[3] == 42);
  if (!tiff) return false;
  try {
    return TiffFile.parse(bytes).ifds.first[0xC612] != null; // DNGVersion
  } catch (_) {
    return false;
  }
}

/// Sensor data of a RAW file, ready to develop: black level subtracted and
/// white at 1, one value per pixel.
class RawSensor {
  final Float32List cfa;
  final int width, height;

  /// Position of this area in the sensor's active area (0 unless cropped),
  /// always even, and the size of that area.
  final int left, top, fullWidth, fullHeight;

  /// Colour (0 red, 1 green, 2 blue) of the 2 x 2 pattern, reading order.
  final List<int> pattern;

  /// Noise of each position of the pattern.
  final List<NoiseModel> noise;

  /// Area to keep, in this area's pixels: left, top, width, height.
  final List<int> crop;
  final Vec3 neutral; // camera RGB of white
  final Mat3 camToXyz; // white-balanced camera RGB to XYZ D50
  final double exposure;
  final Uint8List? gainMaps; // OpcodeList2
  final int orientation;
  final TiffIfd ifd0;
  final List<String> notes;

  RawSensor({
    required this.cfa,
    required this.width,
    required this.height,
    this.left = 0,
    this.top = 0,
    required this.fullWidth,
    required this.fullHeight,
    required this.pattern,
    required this.noise,
    required this.crop,
    required this.neutral,
    required this.camToXyz,
    required this.exposure,
    required this.gainMaps,
    required this.orientation,
    required this.ifd0,
    required this.notes,
  });

  /// Part of the developed area (pixels of the developed image, stored
  /// orientation), with some margin around for the filters.
  RawSensor part(int x, int y, int w, int h) {
    // Starts on the grid of the noise filter's blocks, so that a part comes
    // out like the same area of the whole picture.
    const margin = 32, grid = 48;
    final x0 = math.max(0, crop[0] + x - margin) ~/ grid * grid;
    final y0 = math.max(0, crop[1] + y - margin) ~/ grid * grid;
    final x1 = math.min(width, crop[0] + x + w + margin);
    final y1 = math.min(height, crop[1] + y + h + margin);
    final cw = x1 - x0, ch = y1 - y0;
    final c = Float32List(cw * ch);
    for (var j = 0; j < ch; j++) {
      c.setRange(j * cw, (j + 1) * cw, cfa, (y0 + j) * width + x0);
    }
    return RawSensor(
      cfa: c,
      width: cw,
      height: ch,
      left: left + x0,
      top: top + y0,
      fullWidth: fullWidth,
      fullHeight: fullHeight,
      pattern: pattern,
      noise: noise,
      crop: [
        crop[0] + x - x0,
        crop[1] + y - y0,
        math.min(w, crop[2] - x),
        math.min(h, crop[3] - y),
      ],
      neutral: neutral,
      camToXyz: camToXyz,
      exposure: exposure,
      gainMaps: gainMaps,
      orientation: orientation,
      ifd0: ifd0,
      notes: notes,
    );
  }
}

/// A RAW file this app reads: DNG or Canon CR2.
bool isRawFile(Uint8List bytes) => isCr2(bytes) || isDng(bytes);

/// Reads the sensor data of a RAW file.
RawSensor readRaw(Uint8List bytes) =>
    isCr2(bytes) ? readCr2(bytes) : readDng(bytes);

/// The directory of a DNG that holds the sensor (Bayer) picture.
TiffIfd? findRawIfd(TiffFile tiff) {
  for (final ifd in [...tiff.ifds, ...tiff.ifds.expand((i) => i.subIfds)]) {
    if ((ifd[0xFE]?.first ?? 0) == 0 && ifd[0x106]?.first == 32803) return ifd;
  }
  return null;
}

/// Reads the sensor data of a Bayer DNG.
RawSensor readDng(Uint8List bytes) {
  final tiff = TiffFile.parse(bytes);
  final ifd0 = tiff.ifds.first;
  if (ifd0[0xC612] == null) {
    throw const FormatException("Ce fichier n'est pas un DNG");
  }
  final notes = <String>[];

  final raw = findRawIfd(tiff);
  if (raw == null) {
    throw const FormatException(
        'DNG non pris en charge : pas d\'image RAW à matrice de Bayer');
  }
  final w = raw[0x100]!.first, h = raw[0x101]!.first;
  final bps = raw[0x102]?.first ?? 16;
  final compression = raw[0x103]?.first ?? 1;
  if (compression != 1 && compression != 7) {
    throw FormatException(
        'DNG compressé avec perte (compression $compression) non pris en '
        'charge');
  }
  if ((raw[0x115]?.first ?? 1) != 1) {
    throw const FormatException('DNG à plusieurs plans non pris en charge');
  }
  final cfa = _readPixels(tiff, raw, w, h, bps, compression == 7);

  // CFA pattern (2 x 2 Bayer only).
  final dims = raw[0x828D]?.ints ?? const [2, 2];
  final pat = raw[0x828E]?.ints ?? const [0, 1, 1, 2];
  if (dims[0] != 2 || dims[1] != 2 || pat.length != 4) {
    throw const FormatException('Motif de capteur non pris en charge');
  }

  // ---- linearisation: table, black and white levels
  final lin = raw[0xC618]?.ints;
  final blackDim = raw[0xC619]?.ints ?? const [1, 1];
  final black = raw[0xC61A]?.values ?? const [0.0];
  final dH = raw[0xC61B]?.values; // per column
  final dV = raw[0xC61C]?.values; // per row
  final white = (raw[0xC61D]?.values.first ?? ((1 << bps) - 1)).toDouble();
  final area = raw[0xC68D]?.ints ?? [0, 0, h, w]; // top, left, bottom, right
  final aw = area[3] - area[1], ah = area[2] - area[0];
  final plane = Float32List(aw * ah);
  final br = blackDim[0], bc = blackDim[1];
  for (var y = 0; y < ah; y++) {
    final ry = y + area[0];
    final dv = dV != null && y < dV.length ? dV[y] : 0.0;
    for (var x = 0; x < aw; x++) {
      final rx = x + area[1];
      var v = cfa[ry * w + rx].toDouble();
      if (lin != null && lin.isNotEmpty) {
        v = lin[v.toInt().clamp(0, lin.length - 1)].toDouble();
      }
      final b = (black.length >= br * bc ? black[(y % br) * bc + (x % bc)] : black[0]) +
          dv +
          (dH != null && x < dH.length ? dH[x] : 0.0);
      plane[y * aw + x] = ((v - b) / (white - b)).toDouble();
    }
  }

  // CFA pattern relative to the active area origin.
  final pattern = [
    for (var k = 0; k < 4; k++)
      pat[(((k >> 1) + area[0]) & 1) * 2 + (((k & 1) + area[1]) & 1)],
  ];

  // ---- default crop
  final cropO = ifd0[0xC61F]?.values ?? raw[0xC61F]?.values ?? const [0.0, 0.0];
  final cropS = ifd0[0xC620]?.values ?? raw[0xC620]?.values;
  final cx = cropO[0].round().clamp(0, aw - 1), cy = cropO[1].round().clamp(0, ah - 1);
  final cw = (cropS?[0].round() ?? aw).clamp(1, aw - cx);
  final ch = (cropS?[1].round() ?? ah).clamp(1, ah - cy);

  // ---- colour: camera -> XYZ D50 -> ProPhoto
  final camToXyz = _cameraToXyz(ifd0, notes);
  final op3 = raw[0xC74E] ?? ifd0[0xC74E];
  if (op3 != null) notes.addAll(_describeOpcodes3(op3.bytes));

  // ---- noise: measured on the picture. The file's own figure
  // (NoiseProfile) is only an upper bound: phones overstate it (six times
  // too much variance on the HONOR this app was made with), which would
  // smooth details away.
  final np = (raw[0xC761] ?? ifd0[0xC761])?.values;
  final measured = estimateNoise(plane, aw, ah);
  final models = [
    for (var k = 0; k < 4; k++)
      () {
        if (np == null || np.length < 2) return measured[k];
        final i = np.length >= 6 ? 2 * pattern[k] : 0;
        return NoiseModel(
          math.max(math.min(measured[k].shot, np[i]), 1e-7),
          math.max(math.min(measured[k].read, np[i + 1]), 1e-9),
        );
      }(),
  ];

  return RawSensor(
    cfa: plane,
    width: aw,
    height: ah,
    fullWidth: aw,
    fullHeight: ah,
    pattern: pattern,
    noise: models,
    crop: [cx, cy, cw, ch],
    neutral: camToXyz.neutral,
    camToXyz: camToXyz.matrix,
    exposure: math.pow(2, ifd0[0xC62A]?.values.first ?? 0).toDouble(),
    gainMaps: (raw[0xC741] ?? ifd0[0xC741])?.bytes,
    orientation: ifd0[0x112]?.first ?? 1,
    ifd0: ifd0,
    notes: notes,
  );
}

/// Noise reduction, lens shading, demosaicing, white balance and colours.
Future<RawImage> developSensor(RawSensor s,
    {NoiseSettings noise = NoiseSettings.auto, int workers = 1}) async {
  final notes = [...s.notes];
  final w = s.width, h = s.height;
  final green = [for (var k = 0; k < 4; k++) if (s.pattern[k] == 1) k];
  final order = [s.pattern.indexOf(0), ...green, s.pattern.indexOf(2)];
  var plane = s.cfa;
  if (green.length == 2) {
    plane = await denoiseCfa(s.cfa, w, h, s.noise, order, noise,
        workers: workers);
  }
  // The sensor data stays as read, to be developed again otherwise.
  if (identical(plane, s.cfa)) plane = Float32List.fromList(plane);
  final g = s.gainMaps;
  if (g != null) notes.addAll(_applyOpcodes2(g, plane, s));

  final toPp = mulMat(proPhotoLinear.fromXyz, s.camToXyz);
  final m = [for (final r in toPp) ...r];
  final n = s.neutral;
  final g0 = s.exposure / n[0], g1 = s.exposure / n[1], g2 = s.exposure / n[2];
  final [cx, cy, cw, ch] = s.crop;
  final out = Uint16List(cw * ch * 3);
  final line = Float32List(w * 3);
  var o = 0;
  for (var y = cy; y < cy + ch; y++) {
    _demosaicRow(plane, w, h, s.pattern, y, line);
    var p = cx * 3;
    for (var x = 0; x < cw; x++) {
      // White balance, then clip: a channel at sensor saturation must not
      // turn highlights magenta.
      final r = math.min(1.0, math.max(0.0, line[p] * g0));
      final g = math.min(1.0, math.max(0.0, line[p + 1] * g1));
      final b = math.min(1.0, math.max(0.0, line[p + 2] * g2));
      p += 3;
      out[o++] = _u16(m[0] * r + m[1] * g + m[2] * b);
      out[o++] = _u16(m[3] * r + m[4] * g + m[5] * b);
      out[o++] = _u16(m[6] * r + m[7] * g + m[8] * b);
    }
  }
  return RawImage(cw, ch, out, s.orientation, s.ifd0, notes, noise);
}

int _u16(double v) => v <= 0 ? 0 : (v >= 1 ? 65535 : (v * 65535 + 0.5).toInt());

Uint16List _readPixels(
    TiffFile tiff, TiffIfd ifd, int w, int h, int bps, bool compressed) {
  final data = tiff.data;
  final out = Uint16List(w * h);
  final e = tiff.endian;
  // Strips or tiles: collect (offset, byteCount, x0, y0, tw, th).
  final blocks = <(int, int, int, int, int, int)>[];
  if (ifd[0x144] != null) {
    final tw = ifd[0x142]!.first, th = ifd[0x143]!.first;
    final offs = ifd[0x144]!.ints, counts = ifd[0x145]!.ints;
    final across = (w + tw - 1) ~/ tw;
    for (var i = 0; i < offs.length; i++) {
      blocks.add((offs[i], counts[i], (i % across) * tw, (i ~/ across) * th, tw, th));
    }
  } else {
    final rps = ifd[0x116]?.first ?? h;
    final offs = ifd[0x111]!.ints, counts = ifd[0x117]!.ints;
    for (var i = 0; i < offs.length; i++) {
      blocks.add((offs[i], counts[i], 0, i * rps, w, rps));
    }
  }
  final bd = ByteData.sublistView(data);
  for (final (off, count, x0, y0, bw, bh) in blocks) {
    if (compressed) {
      // Two neighbours of a line often make one "pixel" of the JPEG, and a
      // block can hold two lines in one: samples just follow each other.
      final j = LosslessJpeg.decode(Uint8List.sublistView(
          data, off, math.min(data.length, off + count)));
      if (j.samples.length < bw * math.min(bh, h - y0)) {
        throw const FormatException('DNG compressé incomplet');
      }
      for (var y = 0; y < bh && y0 + y < h; y++) {
        final n = math.min(bw, w - x0);
        final at = (y0 + y) * w + x0;
        out.setRange(at, at + n, j.samples, y * bw);
      }
    } else if (bps == 16) {
      for (var y = 0; y < bh && y0 + y < h; y++) {
        final row = off + y * bw * 2;
        for (var x = 0; x < bw && x0 + x < w; x++) {
          final at = row + 2 * x;
          if (at + 2 > data.length) break;
          out[(y0 + y) * w + x0 + x] = bd.getUint16(at, e);
        }
      }
    } else if (bps == 8) {
      for (var y = 0; y < bh && y0 + y < h; y++) {
        for (var x = 0; x < bw && x0 + x < w; x++) {
          out[(y0 + y) * w + x0 + x] = data[off + y * bw + x];
        }
      }
    } else {
      // Packed, MSB first, rows padded to a byte.
      final rowBytes = (bw * bps + 7) >> 3;
      for (var y = 0; y < bh && y0 + y < h; y++) {
        var bit = (off + y * rowBytes) * 8;
        for (var x = 0; x < bw && x0 + x < w; x++) {
          var v = 0;
          for (var k = 0; k < bps; k++) {
            final byte = data[bit >> 3];
            v = (v << 1) | ((byte >> (7 - (bit & 7))) & 1);
            bit++;
          }
          out[(y0 + y) * w + x0 + x] = v;
        }
      }
    }
  }
  return out;
}

/// Applies the GainMap opcodes (lens shading) of OpcodeList2.
List<String> _applyOpcodes2(Uint8List list, Float32List plane, RawSensor s) {
  final w = s.fullWidth, h = s.fullHeight;
  final notes = <String>[];
  final bd = ByteData.sublistView(list);
  final n = bd.getUint32(0);
  var p = 4;
  for (var k = 0; k < n && p + 16 <= list.length; k++) {
    final id = bd.getUint32(p);
    final flags = bd.getUint32(p + 8);
    final size = bd.getUint32(p + 12);
    final body = ByteData.sublistView(list, p + 16, p + 16 + size);
    p += 16 + size;
    if (id != 9) {
      notes.add('Opcode $id ignoré${flags & 1 == 1 ? ' (optionnel)' : ''}');
      continue;
    }
    final top = body.getUint32(0), left = body.getUint32(4);
    final bottom = body.getUint32(8), right = body.getUint32(12);
    final rowPitch = body.getUint32(24), colPitch = body.getUint32(28);
    final mpv = body.getUint32(32), mph = body.getUint32(36);
    final spv = body.getFloat64(40), sph = body.getFloat64(48);
    final ov = body.getFloat64(56), oh = body.getFloat64(64);
    final planes = body.getUint32(72);
    final gains = Float32List(mpv * mph);
    for (var i = 0; i < mpv * mph; i++) {
      gains[i] = body.getFloat32(76 + 4 * i * planes);
    }
    // Position of each column between two columns of the map.
    final cols = Int32List(s.width), share = Float32List(s.width);
    for (var x = 0; x < s.width; x++) {
      final u = (((x + s.left) / w - oh) / sph).clamp(0.0, mph - 1.0);
      cols[x] = math.max(0, math.min(u.floor(), mph - 2));
      share[x] = u - cols[x];
    }
    final row = Float32List(mph + 1);
    for (var y = top; y < math.min(bottom, s.top + s.height); y += rowPitch) {
      if (y < s.top) continue;
      final v = ((y / h - ov) / spv).clamp(0.0, mpv - 1.0);
      final i0 = math.max(0, math.min(v.floor(), mpv - 2));
      final i1 = math.min(i0 + 1, mpv - 1), f = v - i0;
      for (var j = 0; j < mph; j++) {
        row[j] = gains[i0 * mph + j] * (1 - f) + gains[i1 * mph + j] * f;
      }
      row[mph] = row[mph - 1];
      final base = (y - s.top) * s.width - s.left;
      var x = left;
      while (x < s.left) {
        x += colPitch;
      }
      for (; x < math.min(right, s.left + s.width); x += colPitch) {
        final k = x - s.left, j = cols[k];
        plane[base + x] *= row[j] + (row[j + 1] - row[j]) * share[k];
      }
    }
    if (!notes.contains('Correction du vignetage (GainMap) appliquée')) {
      notes.add('Correction du vignetage (GainMap) appliquée');
    }
  }
  return notes;
}

List<String> _describeOpcodes3(Uint8List list) {
  final bd = ByteData.sublistView(list);
  final n = bd.getUint32(0);
  var p = 4;
  final notes = <String>[];
  for (var k = 0; k < n && p + 16 <= list.length; k++) {
    final id = bd.getUint32(p);
    final size = bd.getUint32(p + 12);
    if (id == 1) {
      // WarpRectilinear: identity when kr0 = 1 and all other terms are 0.
      final body = ByteData.sublistView(list, p + 16, p + 16 + size);
      final planes = body.getUint32(0);
      var identity = true;
      for (var i = 0; i < planes; i++) {
        for (var c = 0; c < 6; c++) {
          final v = body.getFloat64(4 + 8 * (6 * i + c));
          if ((v - (c == 0 ? 1 : 0)).abs() > 1e-9) identity = false;
        }
      }
      if (!identity) notes.add('Correction de distorsion du fichier non appliquée');
    } else {
      notes.add('Opcode $id ignoré');
    }
    p += 16 + size;
  }
  return notes;
}

/// Malvar-He-Cutler demosaicing of one row, as interleaved RGB.
void _demosaicRow(
    Float32List c, int w, int h, List<int> pattern, int y, Float32List out) {
  // Reflect by 2 so the CFA colour is preserved past the edges.
  int rx(int x) => x < 0 ? -x : (x >= w ? 2 * w - 2 - x : x);
  int ry(int y) => y < 0 ? -y : (y >= h ? 2 * h - 2 - y : y);
  double at(int y, int x) => c[ry(y) * w + rx(x)];
  final pc = [pattern.sublist(0, 2), pattern.sublist(2, 4)];
  final inner = y >= 2 && y < h - 2;
  final from = inner ? 2 : w, to = inner ? w - 2 : w;

  // Inside the picture: direct reads, two pixels of the pattern at a time.
  for (var k = 0; k < 2 && inner; k++) {
    final col = pc[y & 1][k];
    final side = pc[y & 1][1 - k]; // colour on the same row
    for (var x = 2 + k; x < to; x += 2) {
      final i = y * w + x, o = x * 3;
      final cc = c[i];
      final n = c[i - w], s = c[i + w], e = c[i + 1], q = c[i - 1];
      final diag = c[i - w - 1] + c[i - w + 1] + c[i + w - 1] + c[i + w + 1];
      final v2 = c[i - 2 * w] + c[i + 2 * w], h2 = c[i - 2] + c[i + 2];
      if (col == 1) {
        final hz = (5 * cc + 4 * (q + e) - h2 - diag + 0.5 * v2) * 0.125;
        final vt = (5 * cc + 4 * (n + s) - v2 - diag + 0.5 * h2) * 0.125;
        out[o + 1] = cc;
        out[o + side] = hz;
        out[o + 2 - side] = vt;
      } else {
        out[o + 1] = (4 * cc + 2 * (n + s + q + e) - v2 - h2) * 0.125;
        out[o + col] = cc;
        out[o + 2 - col] = (6 * cc + 2 * diag - 1.5 * (v2 + h2)) * 0.125;
      }
    }
  }

  // Edges: neighbours outside are mirrored.
  for (var x = 0; x < w; x++) {
    if (x == from && to > from) x = to;
    final col = pc[y & 1][x & 1];
    final o = x * 3;
    double v(int dy, int dx) => at(y + dy, x + dx);
    final cc = v(0, 0);
    final diag = v(-1, -1) + v(-1, 1) + v(1, -1) + v(1, 1);
    final v2 = v(-2, 0) + v(2, 0), h2 = v(0, -2) + v(0, 2);
    if (col == 1) {
      final side = pc[y & 1][(x + 1) & 1];
      out[o + 1] = cc;
      out[o + side] =
          (5 * cc + 4 * (v(0, -1) + v(0, 1)) - h2 - diag + 0.5 * v2) / 8;
      out[o + 2 - side] =
          (5 * cc + 4 * (v(-1, 0) + v(1, 0)) - v2 - diag + 0.5 * h2) / 8;
    } else {
      out[o + 1] = (4 * cc +
              2 * (v(-1, 0) + v(1, 0) + v(0, -1) + v(0, 1)) -
              v2 -
              h2) /
          8;
      out[o + col] = cc;
      out[o + 2 - col] = (6 * cc + 2 * diag - 1.5 * (v2 + h2)) / 8;
    }
  }
}

class _CamToXyz {
  final Mat3 matrix; // white-balanced camera RGB -> XYZ D50
  final Vec3 neutral;
  _CamToXyz(this.matrix, this.neutral);
}

const _illuminantTemp = <int, double>{
  1: 5500, 2: 4200, 3: 2850, 4: 5500, 9: 5500, 10: 6500, 11: 7500, 12: 6430,
  13: 5000, 14: 4150, 15: 3450, 17: 2856, 18: 4874, 19: 6774, 20: 5503,
  21: 6504, 22: 7504, 23: 5003, 24: 3200,
};

Mat3? _mat3(TiffEntry? e) {
  if (e == null || e.count != 9) return null;
  final v = e.values;
  return [
    [v[0], v[1], v[2]],
    [v[3], v[4], v[5]],
    [v[6], v[7], v[8]]
  ];
}

Mat3 _lerp(Mat3 a, Mat3 b, double t) => [
      for (var i = 0; i < 3; i++)
        [for (var j = 0; j < 3; j++) a[i][j] * t + b[i][j] * (1 - t)]
    ];

Mat3 _diag(Vec3 d) => [
      [d[0], 0, 0],
      [0, d[1], 0],
      [0, 0, d[2]]
    ];

/// DNG colour model: picks the matrices for the as-shot white and returns
/// the white-balanced camera -> XYZ D50 matrix.
_CamToXyz _cameraToXyz(TiffIfd ifd, List<String> notes) {
  final cm1 = _mat3(ifd[0xC621]);
  if (cm1 == null) {
    throw const FormatException('DNG sans matrice de couleur');
  }
  final cm2 = _mat3(ifd[0xC622]);
  final cc1 = _mat3(ifd[0xC623]), cc2 = _mat3(ifd[0xC624]);
  final fm1 = _mat3(ifd[0xC714]), fm2 = _mat3(ifd[0xC715]);
  final abv = ifd[0xC627]?.values;
  final ab = abv != null && abv.length == 3 ? _diag(abv) : null;
  final t1 = _illuminantTemp[ifd[0xC65A]?.first ?? 21] ?? 6504;
  final t2 = _illuminantTemp[ifd[0xC65B]?.first ?? 21] ?? 6504;

  Mat3 abcc(Mat3? cc) {
    var m = cc ?? _diag([1, 1, 1]);
    if (ab != null) m = mulMat(ab, m);
    return m;
  }

  Mat3 cmAt(double g) {
    final a = mulMat(abcc(cc1), cm1);
    if (cm2 == null) return a;
    return _lerp(a, mulMat(abcc(cc2), cm2), g);
  }

  Vec3 neutral;
  final asShot = ifd[0xC628]?.values;
  final xyWhite = ifd[0xC629]?.values;
  var g = 0.5;
  if (asShot != null && asShot.length == 3) {
    neutral = asShot;
  } else if (xyWhite != null && xyWhite.length == 2) {
    final xyz = [xyWhite[0] / xyWhite[1], 1.0, (1 - xyWhite[0] - xyWhite[1]) / xyWhite[1]];
    neutral = mulMatVec(cmAt(g), xyz);
  } else {
    neutral = [1, 1, 1];
  }
  // Iterate: white -> temperature -> interpolation weight.
  if (cm2 != null && t1 != t2) {
    for (var k = 0; k < 8; k++) {
      final xyz = mulMatVec(invert3(cmAt(g)), neutral);
      final s = xyz[0] + xyz[1] + xyz[2];
      final x = xyz[0] / s, y = xyz[1] / s;
      final n = (x - 0.3320) / (0.1858 - y);
      final temp = (449 * n * n * n + 3525 * n * n + 6823.3 * n + 5520.33)
          .clamp(1500.0, 50000.0);
      g = ((1 / temp - 1 / t2) / (1 / t1 - 1 / t2)).clamp(0.0, 1.0);
    }
    notes.add('Matrices couleur interpolées (poids ${(g * 100).round()} % '
        'illuminant 1)');
  }
  final mx = neutral.reduce(math.max);
  final nNorm = [for (final v in neutral) v / mx];

  Mat3 result;
  if (fm1 != null) {
    final fm = fm2 == null ? fm1 : _lerp(fm1, fm2, g);
    // CameraToXYZ_D50 = FM * D * inverse(AB * CC), with D = 1/referenceNeutral.
    final abccM = cm2 == null || cc2 == null
        ? abcc(cc1)
        : _lerp(abcc(cc1), abcc(cc2), g);
    final abccInv = invert3(abccM);
    final refN = mulMatVec(abccInv, nNorm);
    final d = _diag([for (final v in refN) 1 / v]);
    // The pixels are divided by the neutral before this matrix, so undo it.
    result = mulMat(mulMat(fm, mulMat(d, abccInv)), _diag(nNorm));
  } else {
    // Colour matrix only: invert it and adapt the camera white to D50.
    result = _fromColorMatrix(cmAt(g), nNorm);
  }
  return _CamToXyz(result, nNorm);
}

Mat3 _fromColorMatrix(Mat3 xyzToCam, Vec3 neutral) {
  final camToXyz = invert3(xyzToCam);
  final whiteXyz = mulMatVec(camToXyz, neutral);
  return mulMat(
      mulMat(_bradford(whiteXyz, d50), camToXyz), _diag(neutral));
}

/// Colours of a camera known by one daylight matrix (XYZ to camera RGB) and
/// the camera RGB of white; daylight is assumed without [white].
({Mat3 matrix, Vec3 neutral}) cameraColour(Mat3 xyzToCam, Vec3? white) {
  final n = white ?? mulMatVec(xyzToCam, const [0.9505, 1.0, 1.089]);
  final mx = n.reduce(math.max);
  final neutral = [for (final v in n) v / mx];
  return (matrix: _fromColorMatrix(xyzToCam, neutral), neutral: neutral);
}

Mat3 _bradford(Vec3 src, Vec3 dst) {
  const b = [
    [0.8951, 0.2664, -0.1614],
    [-0.7502, 1.7135, 0.0367],
    [0.0389, -0.0685, 1.0296]
  ];
  final s = mulMatVec(b, src), d = mulMatVec(b, dst);
  return mulMat(invert3(b), mulMat(_diag([d[0] / s[0], d[1] / s[1], d[2] / s[2]]), b));
}
