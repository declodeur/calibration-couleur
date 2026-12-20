import 'dart:math' as math;
import 'dart:typed_data';

import 'color_space.dart';
import 'linalg.dart';
import 'tiff.dart';

/// A developed DNG: scene-linear ProPhoto RGB (D50), 16 bits per channel,
/// in the file's stored orientation, cropped to the DNG default crop.
class RawImage {
  final int width, height;
  final Uint16List rgb; // linear ProPhoto, 0..65535
  final int orientation; // EXIF orientation of the stored pixels
  final TiffIfd ifd0; // metadata source
  final List<String> notes; // what was applied, for the user / debugging
  RawImage(this.width, this.height, this.rgb, this.orientation, this.ifd0,
      this.notes);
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

/// Develops a Bayer DNG (uncompressed or packed) to linear ProPhoto RGB.
RawImage developDng(Uint8List bytes) {
  final tiff = TiffFile.parse(bytes);
  final ifd0 = tiff.ifds.first;
  if (ifd0[0xC612] == null) {
    throw const FormatException("Ce fichier n'est pas un DNG");
  }
  final notes = <String>[];

  // ---- the raw (CFA) image
  TiffIfd? raw;
  for (final ifd in [...tiff.ifds, ...tiff.ifds.expand((i) => i.subIfds)]) {
    final type = ifd[0xFE]?.first ?? 0;
    final photometric = ifd[0x106]?.first;
    if (type == 0 && photometric == 32803) {
      raw = ifd;
      break;
    }
  }
  if (raw == null) {
    throw const FormatException(
        'DNG non pris en charge : pas d\'image RAW à matrice de Bayer');
  }
  final w = raw[0x100]!.first, h = raw[0x101]!.first;
  final bps = raw[0x102]?.first ?? 16;
  final compression = raw[0x103]?.first ?? 1;
  if (compression != 1) {
    throw FormatException(
        'DNG compressé (compression $compression) pas encore pris en charge');
  }
  if ((raw[0x115]?.first ?? 1) != 1) {
    throw const FormatException('DNG à plusieurs plans non pris en charge');
  }
  final cfa = _readUncompressed(tiff, raw, w, h, bps);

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

  // ---- OpcodeList2: lens shading gain maps
  final op2 = raw[0xC741] ?? ifd0[0xC741];
  if (op2 != null) notes.addAll(_applyOpcodes2(op2.bytes, plane, aw, ah));

  // ---- demosaic (Malvar-He-Cutler)
  // CFA pattern relative to the active area origin.
  int colorAt(int y, int x) =>
      pat[((y + area[0]) & 1) * 2 + ((x + area[1]) & 1)];
  final rgb = _demosaic(plane, aw, ah, colorAt);

  // ---- default crop
  final cropO = ifd0[0xC61F]?.values ?? raw[0xC61F]?.values ?? const [0.0, 0.0];
  final cropS = ifd0[0xC620]?.values ?? raw[0xC620]?.values;
  final cx = cropO[0].round().clamp(0, aw - 1), cy = cropO[1].round().clamp(0, ah - 1);
  final cw = (cropS?[0].round() ?? aw).clamp(1, aw - cx);
  final ch = (cropS?[1].round() ?? ah).clamp(1, ah - cy);

  // ---- colour: camera -> XYZ D50 -> ProPhoto
  final camToXyz = _cameraToXyz(ifd0, notes);
  final toPp = mulMat(proPhotoLinear.fromXyz, camToXyz.matrix);
  final neutral = camToXyz.neutral;
  final exposure = math.pow(2, ifd0[0xC62A]?.values.first ?? 0).toDouble();
  final out = Uint16List(cw * ch * 3);
  final m = [for (final r in toPp) ...r];
  final g0 = exposure / neutral[0], g1 = exposure / neutral[1], g2 = exposure / neutral[2];

  // ---- chroma noise reduction (the camera's own JPEGs always get one)
  final nr = chromaDenoise(rgb, aw, cx, cy, cw, ch, [g0, g1, g2]);
  if (nr.radius > 0) {
    notes.add('Réduction du bruit de chrominance (bruit ${nr.sigma.toStringAsFixed(4)}, rayon ${nr.radius} px)');
  }
  var o = 0;
  for (var y = cy; y < cy + ch; y++) {
    var p = (y * aw + cx) * 3;
    for (var x = 0; x < cw; x++) {
      // White balance, then clip: a channel at sensor saturation must not
      // turn highlights magenta.
      final r = math.min(1.0, math.max(0.0, rgb[p] * g0));
      final g = math.min(1.0, math.max(0.0, rgb[p + 1] * g1));
      final b = math.min(1.0, math.max(0.0, rgb[p + 2] * g2));
      p += 3;
      out[o++] = _u16(m[0] * r + m[1] * g + m[2] * b);
      out[o++] = _u16(m[3] * r + m[4] * g + m[5] * b);
      out[o++] = _u16(m[6] * r + m[7] * g + m[8] * b);
    }
  }
  final op3 = raw[0xC74E] ?? ifd0[0xC74E];
  if (op3 != null) notes.addAll(_describeOpcodes3(op3.bytes));

  return RawImage(cw, ch, out, ifd0[0x112]?.first ?? 1, ifd0, notes);
}

/// Chroma noise reduction on demosaiced camera RGB, in place.
///
/// Works on white-balanced values in a square-root domain, where shot noise
/// is about even from shadows to highlights. The image is split into a
/// luminance and two colour differences; only the colour differences are
/// smoothed (three box passes, close to a Gaussian), with a radius chosen
/// from the measured chroma noise. Luminance, and so detail, is untouched.
/// Averages over large areas, such as chart patches, do not change.
({double sigma, int radius}) chromaDenoise(Float32List rgb, int stride,
    int x0, int y0, int w, int h, Vec3 gains, {int? radius}) {
  final n = w * h;
  final c1 = Float32List(n), c2 = Float32List(n);
  for (var y = 0; y < h; y++) {
    var p = ((y + y0) * stride + x0) * 3;
    var q = y * w;
    for (var x = 0; x < w; x++, p += 3, q++) {
      final r = _sq(rgb[p] * gains[0]);
      final g = _sq(rgb[p + 1] * gains[1]);
      final b = _sq(rgb[p + 2] * gains[2]);
      c1[q] = r - g;
      c2[q] = b - g;
    }
  }
  // Noise: median absolute difference between pixels 2 apart (demosaicing
  // correlates neighbours), on a sparse grid.
  final diffs = <double>[];
  final step = math.max(1, math.sqrt(n / 200000).floor());
  for (var y = 0; y < h; y += step) {
    for (var x = 0; x + 2 < w; x += step) {
      final q = y * w + x;
      diffs.add((c1[q] - c1[q + 2]).abs());
      diffs.add((c2[q] - c2[q + 2]).abs());
    }
  }
  diffs.sort();
  final sigma = diffs.isEmpty ? 0.0 : diffs[diffs.length ~/ 2] * 1.4826 / math.sqrt2;
  // Radius grows with the noise and with the image size.
  final scale = math.max(w, h) / 4000;
  final r = radius ?? (sigma < 0.002 ? 0 : (sigma * 500 * scale).round().clamp(1, (12 * scale).ceil()));
  if (r == 0) return (sigma: sigma, radius: 0);
  for (final c in [c1, c2]) {
    for (var pass = 0; pass < 3; pass++) {
      _boxLines(c, h, w, w, 1, r); // rows
      _boxColumns(c, w, h, r);
    }
  }
  for (var y = 0; y < h; y++) {
    var p = ((y + y0) * stride + x0) * 3;
    var q = y * w;
    for (var x = 0; x < w; x++, p += 3, q++) {
      final r0 = _sq(rgb[p] * gains[0]);
      final g0 = _sq(rgb[p + 1] * gains[1]);
      final b0 = _sq(rgb[p + 2] * gains[2]);
      // Keep the luminance (r + 2g + b) / 4, take the smoothed differences.
      final l = (r0 + 2 * g0 + b0) / 4;
      final g = l - (c1[q] + c2[q]) / 4;
      final rr = math.max(0.0, g + c1[q]), gg = math.max(0.0, g), bb = math.max(0.0, g + c2[q]);
      rgb[p] = rr * rr / gains[0];
      rgb[p + 1] = gg * gg / gains[1];
      rgb[p + 2] = bb * bb / gains[2];
    }
  }
  return (sigma: sigma, radius: r);
}

double _sq(double v) => v <= 0 ? 0.0 : (v >= 1 ? 1.0 : math.sqrt(v));

/// Box mean of radius [r] along [count] lines of [len] samples, in place.
/// Line k starts at k * [lineStep]; samples are [step] apart.
void _boxLines(Float32List a, int count, int len, int lineStep, int step, int r) {
  final buf = Float32List(len);
  final inv = 1 / (2 * r + 1);
  for (var k = 0; k < count; k++) {
    final base = k * lineStep;
    for (var i = 0; i < len; i++) {
      buf[i] = a[base + i * step];
    }
    var sum = 0.0;
    for (var i = -r; i <= r; i++) {
      sum += buf[i.clamp(0, len - 1)];
    }
    for (var i = 0; i < len; i++) {
      a[base + i * step] = sum * inv;
      sum += buf[math.min(len - 1, i + r + 1)] - buf[math.max(0, i - r)];
    }
  }
}

/// Box mean of radius [r] down the columns of a [w] x [h] plane, in place,
/// row by row so memory is read in order.
void _boxColumns(Float32List a, int w, int h, int r) {
  final src = Float32List.fromList(a);
  final sum = Float64List(w);
  final inv = 1 / (2 * r + 1);
  for (var i = -r; i <= r; i++) {
    final o = i.clamp(0, h - 1) * w;
    for (var x = 0; x < w; x++) {
      sum[x] += src[o + x];
    }
  }
  for (var y = 0; y < h; y++) {
    final o = y * w;
    final add = math.min(h - 1, y + r + 1) * w, sub = math.max(0, y - r) * w;
    for (var x = 0; x < w; x++) {
      a[o + x] = sum[x] * inv;
      sum[x] += src[add + x] - src[sub + x];
    }
  }
}

int _u16(double v) => v <= 0 ? 0 : (v >= 1 ? 65535 : (v * 65535 + 0.5).toInt());

Uint16List _readUncompressed(TiffFile tiff, TiffIfd ifd, int w, int h, int bps) {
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
    if (bps == 16) {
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
    if (count <= 0) continue;
  }
  return out;
}

/// Applies the GainMap opcodes (lens shading) of OpcodeList2.
List<String> _applyOpcodes2(Uint8List list, Float32List plane, int w, int h) {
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
    double gainAt(int y, int x) {
      var v = ((y / h) - ov) / spv;
      var u = ((x / w) - oh) / sph;
      v = v.clamp(0.0, (mpv - 1).toDouble());
      u = u.clamp(0.0, (mph - 1).toDouble());
      final i0 = math.min(v.floor(), mpv - 2 < 0 ? 0 : mpv - 2);
      final j0 = math.min(u.floor(), mph - 2 < 0 ? 0 : mph - 2);
      final i1 = math.min(i0 + 1, mpv - 1), j1 = math.min(j0 + 1, mph - 1);
      final fv = v - i0, fu = u - j0;
      final a = gains[i0 * mph + j0], b = gains[i0 * mph + j1];
      final c = gains[i1 * mph + j0], d = gains[i1 * mph + j1];
      return (a * (1 - fu) + b * fu) * (1 - fv) + (c * (1 - fu) + d * fu) * fv;
    }

    for (var y = top; y < math.min(bottom, h); y += rowPitch) {
      for (var x = left; x < math.min(right, w); x += colPitch) {
        plane[y * w + x] *= gainAt(y, x);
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

/// Malvar-He-Cutler demosaicing. Returns interleaved RGB.
Float32List _demosaic(
    Float32List c, int w, int h, int Function(int y, int x) colorAt) {
  final out = Float32List(w * h * 3);
  // Reflect by 2 so the CFA colour is preserved past the edges.
  int rx(int x) => x < 0 ? -x : (x >= w ? 2 * w - 2 - x : x);
  int ry(int y) => y < 0 ? -y : (y >= h ? 2 * h - 2 - y : y);
  double at(int y, int x) => c[ry(y) * w + rx(x)];
  final pc = [
    [colorAt(0, 0), colorAt(0, 1)],
    [colorAt(1, 0), colorAt(1, 1)]
  ];

  for (var y = 0; y < h; y++) {
    final inner = y >= 2 && y < h - 2;
    for (var x = 0; x < w; x++) {
      final col = pc[y & 1][x & 1];
      final o = (y * w + x) * 3;
      double v(int dy, int dx) => (inner && x >= 2 && x < w - 2)
          ? c[(y + dy) * w + x + dx]
          : at(y + dy, x + dx);
      final cc = v(0, 0);
      if (col == 1) {
        // Green pixel: which colour is on its row?
        final rowColor = pc[y & 1][(x + 1) & 1];
        final horiz = (5 * cc +
                4 * (v(0, -1) + v(0, 1)) -
                (v(0, -2) + v(0, 2)) -
                (v(-1, -1) + v(-1, 1) + v(1, -1) + v(1, 1)) +
                0.5 * (v(-2, 0) + v(2, 0))) /
            8;
        final vert = (5 * cc +
                4 * (v(-1, 0) + v(1, 0)) -
                (v(-2, 0) + v(2, 0)) -
                (v(-1, -1) + v(-1, 1) + v(1, -1) + v(1, 1)) +
                0.5 * (v(0, -2) + v(0, 2))) /
            8;
        out[o + 1] = cc;
        if (rowColor == 0) {
          out[o] = horiz;
          out[o + 2] = vert;
        } else {
          out[o + 2] = horiz;
          out[o] = vert;
        }
      } else {
        final g = (4 * cc +
                2 * (v(-1, 0) + v(1, 0) + v(0, -1) + v(0, 1)) -
                (v(-2, 0) + v(2, 0) + v(0, -2) + v(0, 2))) /
            8;
        final other = (6 * cc +
                2 * (v(-1, -1) + v(-1, 1) + v(1, -1) + v(1, 1)) -
                1.5 * (v(-2, 0) + v(2, 0) + v(0, -2) + v(0, 2))) /
            8;
        out[o + 1] = g;
        out[o + col] = cc;
        out[o + 2 - col] = other;
      }
    }
  }
  return out;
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
    final camToXyz = invert3(cmAt(g));
    final whiteXyz = mulMatVec(camToXyz, nNorm);
    result = mulMat(mulMat(_bradford(whiteXyz, d50), camToXyz), _diag(nNorm));
  }
  return _CamToXyz(result, nNorm);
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
