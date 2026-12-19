import 'dart:math' as math;
import 'dart:typed_data';

import 'linalg.dart';

/// D50 white, the ICC profile connection space white.
const Vec3 d50 = [0.96422, 1.0, 0.82521];

/// A tone response curve: encoded value (0..1) <-> linear light.
abstract class Trc {
  const Trc();
  double toLinear(double v);
  double toEncoded(double l);
}

class GammaTrc extends Trc {
  final double gamma;
  const GammaTrc(this.gamma);
  @override
  double toLinear(double v) =>
      v <= 0 ? 0 : math.pow(v, gamma).toDouble();
  @override
  double toEncoded(double l) =>
      l <= 0 ? 0 : math.pow(l, 1 / gamma).toDouble();
}

/// ICC parametric curve (types 0..4), Y = (aX+b)^g + e for X >= d, else cX + f.
class ParametricTrc extends Trc {
  final double g, a, b, c, d, e, f;
  const ParametricTrc(this.g,
      {this.a = 1, this.b = 0, this.c = 0, this.d = 0, this.e = 0, this.f = 0});

  @override
  double toLinear(double x) {
    if (x >= d) {
      final base = a * x + b;
      return (base <= 0 ? 0.0 : math.pow(base, g).toDouble()) + e;
    }
    return c * x + f;
  }

  @override
  double toEncoded(double y) {
    // Inverse of the piecewise function above.
    final yd = c * d + f;
    if (y < yd && c != 0) return (y - f) / c;
    final t = y - e;
    if (t <= 0) return (d > 0 && c != 0) ? d : (-b / a).clamp(0.0, 1.0);
    return (math.pow(t, 1 / g) - b) / a;
  }
}

/// Sampled curve (ICC 'curv' with n > 1 entries).
class TableTrc extends Trc {
  final Float64List table; // values 0..1, equally spaced inputs 0..1
  TableTrc(this.table);

  @override
  double toLinear(double v) {
    final n = table.length - 1;
    final x = v.clamp(0.0, 1.0) * n;
    final i = x.floor().clamp(0, n - 1);
    final t = x - i;
    return table[i] * (1 - t) + table[i + 1] * t;
  }

  @override
  double toEncoded(double l) {
    // Binary search on a (assumed) monotonically increasing table.
    final n = table.length - 1;
    if (l <= table[0]) return 0;
    if (l >= table[n]) return 1;
    var lo = 0, hi = n;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (table[mid] <= l) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final span = table[hi] - table[lo];
    final t = span == 0 ? 0 : (l - table[lo]) / span;
    return (lo + t) / n;
  }
}

const Trc srgbTrc =
    ParametricTrc(2.4, a: 1 / 1.055, b: 0.055 / 1.055, c: 1 / 12.92, d: 0.04045);

/// An RGB matrix/shaper colour space, as described by a simple ICC profile.
class ColorSpace {
  final String name;
  final Mat3 toXyz; // linear RGB -> XYZ (D50 adapted)
  final Mat3 fromXyz;
  final List<Trc> trc; // per channel
  ColorSpace(this.name, this.toXyz, this.trc) : fromXyz = invert3(toXyz);

  static final srgb = ColorSpace(
      'sRGB',
      [
        [0.4360747, 0.3850649, 0.1430804],
        [0.2225045, 0.7168786, 0.0606169],
        [0.0139322, 0.0971045, 0.7141733],
      ],
      const [srgbTrc, srgbTrc, srgbTrc]);

  static final adobeRgb = ColorSpace(
      'Adobe RGB (1998)',
      [
        [0.6097559, 0.2052401, 0.1492240],
        [0.3111242, 0.6256560, 0.0632197],
        [0.0194811, 0.0608902, 0.7448387],
      ],
      const [
        GammaTrc(2.19921875),
        GammaTrc(2.19921875),
        GammaTrc(2.19921875)
      ]);

  static final displayP3 = ColorSpace(
      'Display P3',
      [
        [0.5151187, 0.2919778, 0.1571035],
        [0.2411892, 0.6922441, 0.0665668],
        [-0.0010505, 0.0418791, 0.7840713],
      ],
      const [srgbTrc, srgbTrc, srgbTrc]);

  Vec3 encodedToLinear(Vec3 e) =>
      [trc[0].toLinear(e[0]), trc[1].toLinear(e[1]), trc[2].toLinear(e[2])];

  Vec3 linearToEncoded(Vec3 l) =>
      [trc[0].toEncoded(l[0]), trc[1].toEncoded(l[1]), trc[2].toEncoded(l[2])];

  Vec3 linearToLab(Vec3 l) => xyzToLab(mulMatVec(toXyz, l));
  Vec3 labToLinear(Vec3 lab) => mulMatVec(fromXyz, labToXyz(lab));

  /// Parses an ICC profile. Returns null if it is not a usable RGB
  /// matrix/shaper profile (the caller then falls back to sRGB).
  static ColorSpace? fromIcc(Uint8List icc) {
    try {
      final bd = ByteData.sublistView(icc);
      if (icc.length < 132) return null;
      final colorSpace = String.fromCharCodes(icc.sublist(16, 20));
      if (colorSpace != 'RGB ') return null;
      final count = bd.getUint32(128);
      final tags = <String, (int, int)>{};
      for (var i = 0; i < count; i++) {
        final o = 132 + i * 12;
        final sig = String.fromCharCodes(icc.sublist(o, o + 4));
        tags[sig] = (bd.getUint32(o + 4), bd.getUint32(o + 8));
      }
      double s15(int off) => bd.getInt32(off) / 65536.0;
      Vec3 xyz(String tag) {
        final (off, _) = tags[tag]!;
        return [s15(off + 8), s15(off + 12), s15(off + 16)];
      }

      if (!tags.containsKey('rXYZ') ||
          !tags.containsKey('gXYZ') ||
          !tags.containsKey('bXYZ') ||
          !tags.containsKey('rTRC')) {
        return null;
      }
      final r = xyz('rXYZ'), g = xyz('gXYZ'), b = xyz('bXYZ');
      final m = [
        [r[0], g[0], b[0]],
        [r[1], g[1], b[1]],
        [r[2], g[2], b[2]],
      ];
      Trc readTrc(String tag) {
        final (off, _) = tags[tag] ?? tags['rTRC']!;
        final type = String.fromCharCodes(icc.sublist(off, off + 4));
        if (type == 'curv') {
          final n = bd.getUint32(off + 8);
          if (n == 0) return const GammaTrc(1);
          if (n == 1) return GammaTrc(bd.getUint16(off + 12) / 256.0);
          final t = Float64List(n);
          for (var i = 0; i < n; i++) {
            t[i] = bd.getUint16(off + 12 + 2 * i) / 65535.0;
          }
          return TableTrc(t);
        }
        if (type == 'para') {
          final fn = bd.getUint16(off + 8);
          final p = [
            for (var i = 0; i < 7; i++)
              off + 12 + 4 * i + 4 <= icc.length ? s15(off + 12 + 4 * i) : 0.0
          ];
          switch (fn) {
            case 0:
              return GammaTrc(p[0]);
            case 1:
              return ParametricTrc(p[0], a: p[1], b: p[2], d: -p[2] / p[1]);
            case 2:
              return ParametricTrc(p[0],
                  a: p[1], b: p[2], d: -p[2] / p[1], f: p[3], e: p[3]);
            case 3:
              return ParametricTrc(p[0], a: p[1], b: p[2], c: p[3], d: p[4]);
            case 4:
              return ParametricTrc(p[0],
                  a: p[1], b: p[2], c: p[3], d: p[4], e: p[5], f: p[6]);
          }
        }
        throw FormatException('TRC non supportée: $type');
      }

      return ColorSpace(iccDescription(icc) ?? 'Profil ICC', m,
          [readTrc('rTRC'), readTrc('gTRC'), readTrc('bTRC')]);
    } catch (_) {
      return null;
    }
  }
}

/// Reads the 'desc' tag of an ICC profile (v2 'desc' or v4 'mluc').
String? iccDescription(Uint8List icc) {
  try {
    final bd = ByteData.sublistView(icc);
    final count = bd.getUint32(128);
    for (var i = 0; i < count; i++) {
      final o = 132 + i * 12;
      if (String.fromCharCodes(icc.sublist(o, o + 4)) != 'desc') continue;
      final off = bd.getUint32(o + 4);
      final type = String.fromCharCodes(icc.sublist(off, off + 4));
      if (type == 'desc') {
        final n = bd.getUint32(off + 8);
        return String.fromCharCodes(
                icc.sublist(off + 12, off + 12 + n).where((c) => c != 0))
            .trim();
      }
      if (type == 'mluc') {
        final recSize = bd.getUint32(off + 12);
        final len = bd.getUint32(off + 16 + 4);
        final so = bd.getUint32(off + 16 + 8);
        final units = <int>[];
        for (var k = 0; k < len ~/ 2; k++) {
          units.add(bd.getUint16(off + so + 2 * k));
        }
        if (recSize > 0) return String.fromCharCodes(units).trim();
      }
    }
  } catch (_) {}
  return null;
}

double _f(double t) =>
    t > 216 / 24389 ? math.pow(t, 1 / 3).toDouble() : (24389 / 27 * t + 16) / 116;
double _fi(double t) =>
    t * t * t > 216 / 24389 ? t * t * t : (116 * t - 16) / (24389 / 27);

Vec3 xyzToLab(Vec3 xyz) {
  final fx = _f(xyz[0] / d50[0]);
  final fy = _f(xyz[1] / d50[1]);
  final fz = _f(xyz[2] / d50[2]);
  return [116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)];
}

Vec3 labToXyz(Vec3 lab) {
  final fy = (lab[0] + 16) / 116;
  final fx = fy + lab[1] / 500;
  final fz = fy - lab[2] / 200;
  return [_fi(fx) * d50[0], _fi(fy) * d50[1], _fi(fz) * d50[2]];
}

/// CIEDE2000 colour difference.
double deltaE2000(Vec3 lab1, Vec3 lab2) {
  final l1 = lab1[0], a1 = lab1[1], b1 = lab1[2];
  final l2 = lab2[0], a2 = lab2[1], b2 = lab2[2];
  final c1 = math.sqrt(a1 * a1 + b1 * b1), c2 = math.sqrt(a2 * a2 + b2 * b2);
  final cm = (c1 + c2) / 2;
  final cm7 = math.pow(cm, 7);
  final g = 0.5 * (1 - math.sqrt(cm7 / (cm7 + math.pow(25, 7))));
  final a1p = (1 + g) * a1, a2p = (1 + g) * a2;
  final c1p = math.sqrt(a1p * a1p + b1 * b1);
  final c2p = math.sqrt(a2p * a2p + b2 * b2);
  double hp(double b, double a) {
    if (a == 0 && b == 0) return 0;
    final h = math.atan2(b, a) * 180 / math.pi;
    return h < 0 ? h + 360 : h;
  }

  final h1p = hp(b1, a1p), h2p = hp(b2, a2p);
  final dlp = l2 - l1;
  final dcp = c2p - c1p;
  double dhp;
  if (c1p * c2p == 0) {
    dhp = 0;
  } else if ((h2p - h1p).abs() <= 180) {
    dhp = h2p - h1p;
  } else if (h2p - h1p > 180) {
    dhp = h2p - h1p - 360;
  } else {
    dhp = h2p - h1p + 360;
  }
  final dHp = 2 * math.sqrt(c1p * c2p) * math.sin(dhp / 2 * math.pi / 180);
  final lmp = (l1 + l2) / 2;
  final cmp = (c1p + c2p) / 2;
  double hmp;
  if (c1p * c2p == 0) {
    hmp = h1p + h2p;
  } else if ((h1p - h2p).abs() <= 180) {
    hmp = (h1p + h2p) / 2;
  } else if (h1p + h2p < 360) {
    hmp = (h1p + h2p + 360) / 2;
  } else {
    hmp = (h1p + h2p - 360) / 2;
  }
  final rad = math.pi / 180;
  final t = 1 -
      0.17 * math.cos((hmp - 30) * rad) +
      0.24 * math.cos(2 * hmp * rad) +
      0.32 * math.cos((3 * hmp + 6) * rad) -
      0.20 * math.cos((4 * hmp - 63) * rad);
  final dTheta = 30 * math.exp(-math.pow((hmp - 275) / 25, 2));
  final cmp7 = math.pow(cmp, 7);
  final rc = 2 * math.sqrt(cmp7 / (cmp7 + math.pow(25, 7)));
  final lm50 = (lmp - 50) * (lmp - 50);
  final sl = 1 + 0.015 * lm50 / math.sqrt(20 + lm50);
  final sc = 1 + 0.045 * cmp;
  final sh = 1 + 0.015 * cmp * t;
  final rt = -math.sin(2 * dTheta * rad) * rc;
  final x = dlp / sl, y = dcp / sc, z = dHp / sh;
  return math.sqrt(x * x + y * y + z * z + rt * y * z);
}
