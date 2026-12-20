import 'dart:math' as math;

import 'chart.dart';
import 'color_space.dart';
import 'detection.dart';
import 'linalg.dart';

/// Signed cube root: a rough perceptual scale for linear light, in which the
/// local corrections are interpolated.
double _q(double v) =>
    v >= 0 ? math.pow(v, 1 / 3).toDouble() : -math.pow(-v, 1 / 3).toDouble();
double _qi(double v) => v * v * v;
Vec3 _q3(Vec3 v) => [_q(v[0]), _q(v[1]), _q(v[2])];
Vec3 _qi3(Vec3 v) => [_qi(v[0]), _qi(v[1]), _qi(v[2])];

/// Monotone cubic (Fritsch-Carlson) interpolation through (x, y) knots.
class MonotoneCurve {
  final List<double> x, y, m;
  MonotoneCurve._(this.x, this.y, this.m);

  factory MonotoneCurve(List<double> xs, List<double> ys) {
    final n = xs.length;
    final d = [
      for (var i = 0; i < n - 1; i++) (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i]),
    ];
    final m = List<double>.filled(n, 0);
    m[0] = d.first;
    m[n - 1] = d.last;
    for (var i = 1; i < n - 1; i++) {
      m[i] = (d[i - 1] * d[i] <= 0) ? 0 : (d[i - 1] + d[i]) / 2;
    }
    for (var i = 0; i < n - 1; i++) {
      if (d[i] == 0) {
        m[i] = 0;
        m[i + 1] = 0;
        continue;
      }
      final a = m[i] / d[i], b = m[i + 1] / d[i];
      final s = a * a + b * b;
      if (s > 9) {
        final t = 3 / math.sqrt(s);
        m[i] = t * a * d[i];
        m[i + 1] = t * b * d[i];
      }
    }
    return MonotoneCurve._(xs, ys, m);
  }

  double eval(double v) {
    final n = x.length;
    if (v <= x[0]) return y[0] + m[0] * (v - x[0]);
    if (v >= x[n - 1]) return y[n - 1] + m[n - 1] * (v - x[n - 1]);
    var i = 0;
    while (v > x[i + 1]) {
      i++;
    }
    final hh = x[i + 1] - x[i];
    final t = (v - x[i]) / hh;
    final t2 = t * t, t3 = t2 * t;
    return (2 * t3 - 3 * t2 + 1) * y[i] +
        (t3 - 2 * t2 + t) * hh * m[i] +
        (-2 * t3 + 3 * t2) * y[i + 1] +
        (t3 - t2) * hh * m[i + 1];
  }

  Map<String, dynamic> toJson() => {'x': x, 'y': y};
  factory MonotoneCurve.fromJson(Map<String, dynamic> j) => MonotoneCurve(
    [for (final v in j['x'] as List) (v as num).toDouble()],
    [for (final v in j['y'] as List) (v as num).toDouble()],
  );
}

/// Gaussian radial basis correction, in cube-root space.
class RbfField {
  final double sigma;
  final List<Vec3> centers;
  final List<Vec3> weights;
  RbfField(this.sigma, this.centers, this.weights);

  static RbfField fit(
    List<Vec3> centers,
    List<Vec3> residuals,
    double sigma,
    double lambda,
  ) {
    final n = centers.length;
    final k = List.generate(
      n,
      (i) => List.generate(
        n,
        (j) => _phi(_d2(centers[i], centers[j]), sigma) + (i == j ? lambda : 0),
      ),
    );
    final w = List.generate(n, (_) => [0.0, 0.0, 0.0]);
    for (var c = 0; c < 3; c++) {
      final s = solve(k, [for (final r in residuals) r[c]]);
      for (var i = 0; i < n; i++) {
        w[i][c] = s[i];
      }
    }
    return RbfField(sigma, centers, w);
  }

  Vec3 eval(Vec3 p) {
    var a = 0.0, b = 0.0, c = 0.0;
    for (var i = 0; i < centers.length; i++) {
      final f = _phi(_d2(p, centers[i]), sigma);
      if (f < 1e-9) continue;
      a += weights[i][0] * f;
      b += weights[i][1] * f;
      c += weights[i][2] * f;
    }
    return [a, b, c];
  }

  static double _phi(double d2, double s) => math.exp(-d2 / (s * s));
  static double _d2(Vec3 a, Vec3 b) {
    final x = a[0] - b[0], y = a[1] - b[1], z = a[2] - b[2];
    return x * x + y * y + z * z;
  }

  Map<String, dynamic> toJson() => {
    'sigma': sigma,
    'centers': centers,
    'weights': weights,
  };
  factory RbfField.fromJson(Map<String, dynamic> j) => RbfField(
    (j['sigma'] as num).toDouble(),
    [for (final c in j['centers'] as List) _vec(c)],
    [for (final c in j['weights'] as List) _vec(c)],
  );
}

Vec3 _vec(dynamic l) => [for (final v in l as List) (v as num).toDouble()];
Mat3 _mat(dynamic l) => [for (final r in l as List) _vec(r)];

/// Terms of the global correction: 3 = plain matrix, 6 = root-polynomial
/// (r, g, b, sqrt(rg), sqrt(gb), sqrt(rb)), which follows camera processing
/// better and, like a matrix, does not change with exposure.
List<double> globalFeatures(Vec3 x, int terms) {
  if (terms == 3) return x;
  double s(double a, double b) => math.sqrt(math.max(0, a) * math.max(0, b));
  return [x[0], x[1], s(x[0], x[1]), s(x[1], x[2]), s(x[0], x[2]), x[2]];
}

Vec3 applyGlobal(List<List<double>> m, Vec3 x) {
  final f = globalFeatures(x, m.first.length);
  return [
    for (final row in m)
      () {
        var v = 0.0;
        for (var k = 0; k < f.length; k++) {
          v += row[k] * f[k];
        }
        return v;
      }(),
  ];
}

/// Partial correction: share (0..1) of the lightness, hue and saturation
/// changes to keep, blended in CIE LCh.
class CorrectionMix {
  final double lightness, hue, saturation;
  const CorrectionMix({this.lightness = 1, this.hue = 1, this.saturation = 1});
  static const full = CorrectionMix();

  bool get isFull => lightness == 1 && hue == 1 && saturation == 1;

  /// Blends the original colour towards the corrected one, both given as
  /// XYZ (D50).
  ///
  /// Lightness acts like an exposure change: both colours are first brought
  /// to the same luminance (the blended one), keeping their chromaticity, so
  /// that their saturation is compared at equal lightness. Comparing chroma
  /// at different lightness made "Couleurs" garish on a dark photo (bright
  /// chroma on dark tones) and "Luminosité" washed out (dark chroma on
  /// brightened tones).
  Vec3 blendXyz(Vec3 o, Vec3 c) {
    final lo = xyzToLab(o)[0], lc = xyzToLab(c)[0];
    final lt = lo + lightness * (lc - lo);
    // Luminance of lightness lt (L* = 116 f(Y) - 16).
    final yt = labToXyz([lt, 0, 0])[1];
    Vec3 at(Vec3 v) {
      final y = v[1];
      if (y <= 1e-7) return [0, 0, 0];
      final k = yt / y;
      return [v[0] * k, v[1] * k, v[2] * k];
    }

    final oo = xyzToLab(at(o)), cc = xyzToLab(at(c));
    // Very dark original: its chromaticity is noise, use the corrected one.
    final ol = o[1] <= 1e-7 ? cc : oo;
    final b = blendAtSameLightness(ol, cc);
    return labToXyz([lt, b[1], b[2]]);
  }

  /// Blends hue and chroma of two Lab colours of the same lightness.
  Vec3 blendAtSameLightness(Vec3 o, Vec3 c) {
    final co = math.sqrt(o[1] * o[1] + o[2] * o[2]);
    final cc = math.sqrt(c[1] * c[1] + c[2] * c[2]);
    final ch = co + saturation * (cc - co);
    final hc = math.atan2(c[2], c[1]);
    final ho = math.atan2(o[2], o[1]);
    var d = ho - hc;
    if (d > math.pi) d -= 2 * math.pi;
    if (d < -math.pi) d += 2 * math.pi;
    // The original hue means nothing for near-greys: fade its weight out
    // below a chroma of 4, so greys follow the corrected hue smoothly.
    final t = (co / 4).clamp(0.0, 1.0);
    final h = hc + t * (1 - hue) * d;
    return [c[0], ch * math.cos(h), ch * math.sin(h)];
  }

  Map<String, dynamic> toJson() => {
    'lightness': lightness,
    'hue': hue,
    'saturation': saturation,
  };
  factory CorrectionMix.fromJson(Map<String, dynamic> j) => CorrectionMix(
    lightness: (j['lightness'] as num?)?.toDouble() ?? 1,
    hue: (j['hue'] as num?)?.toDouble() ?? 1,
    saturation: (j['saturation'] as num?)?.toDouble() ?? 1,
  );
}

/// Per-patch accuracy figures (CIEDE2000).
class PatchReport {
  final ChartPatch patch;
  final Vec3 measuredLab, correctedLab, referenceLab;
  final double deBefore, deAfter;
  final double? deLeaveOneOut;
  final bool clipped;
  PatchReport(
    this.patch,
    this.measuredLab,
    this.correctedLab,
    this.referenceLab,
    this.deBefore,
    this.deAfter,
    this.deLeaveOneOut,
    this.clipped,
  );

  Map<String, dynamic> toJson() => {
    'id': patch.id,
    'name': patch.name,
    'measuredLab': _r(measuredLab),
    'correctedLab': _r(correctedLab),
    'referenceLab': _r(referenceLab),
    'dE2000Before': _r1(deBefore),
    'dE2000After': _r1(deAfter),
    if (deLeaveOneOut != null) 'dE2000LeaveOneOut': _r1(deLeaveOneOut!),
    if (clipped) 'clipped': true,
  };
  static List<double> _r(Vec3 v) => [for (final x in v) _r1(x)];
  static double _r1(double x) => (x * 100).roundToDouble() / 100;
}

/// A colour correction measured on the chart. It works on linear light in
/// the colour space of the photo it was measured on ([space]); photos in
/// other spaces are converted through XYZ.
class ColorProfile {
  static const formatId = 'calibration-couleur/profil';
  static const formatVersion = 1;

  final String spaceName;
  final Mat3 spaceToXyz;
  final List<MonotoneCurve> toneCurves; // per channel, cube-root domain
  final Mat3 matrix; // rows sum to 1: keeps neutrals neutral
  final RbfField? local; // null: matrix only
  final List<PatchReport> report;
  final String? sourceName;

  /// 'jpeg' or 'raw': a profile only suits photos of the same kind, as a
  /// phone's JPEG processing changes colours before the profile applies.
  final String sourceKind;
  final DateTime created;

  /// Accuracy summary read back from a saved profile.
  final Map<String, dynamic>? storedSummary;

  /// How much of the correction to apply (lightness, hue, saturation).
  final CorrectionMix mix;

  ColorProfile({
    required this.spaceName,
    required this.spaceToXyz,
    required this.toneCurves,
    required this.matrix,
    required this.local,
    required this.report,
    this.sourceName,
    this.sourceKind = 'jpeg',
    this.storedSummary,
    this.mix = CorrectionMix.full,
    DateTime? created,
  }) : created = created ?? DateTime.now();

  /// Corrects one linear RGB triplet (profile space).
  ColorProfile withMix(CorrectionMix m) => ColorProfile(
    spaceName: spaceName,
    spaceToXyz: spaceToXyz,
    toneCurves: toneCurves,
    matrix: matrix,
    local: local,
    report: report,
    sourceName: sourceName,
    sourceKind: sourceKind,
    storedSummary: storedSummary,
    mix: m,
    created: created,
  );

  /// Corrects one linear RGB triplet (profile space), with [mix] applied.
  /// [toXyz] / [fromXyz] convert profile linear RGB to and from XYZ D50.
  Vec3 correctLinearMixed(Vec3 l, Mat3 toXyz, Mat3 fromXyz) {
    final full = correctLinear(l);
    if (mix.isFull) return full;
    return mulMatVec(
      fromXyz,
      mix.blendXyz(mulMatVec(toXyz, l), mulMatVec(toXyz, full)),
    );
  }

  /// Full correction of one linear RGB triplet (profile space).
  Vec3 correctLinear(Vec3 l) {
    final t = [
      _qi(toneCurves[0].eval(_q(l[0]))),
      _qi(toneCurves[1].eval(_q(l[1]))),
      _qi(toneCurves[2].eval(_q(l[2]))),
    ];
    final m = applyGlobal(matrix, t);
    if (local == null) return m;
    final qm = _q3(m);
    final r = local!.eval(qm);
    return _qi3([qm[0] + r[0], qm[1] + r[1], qm[2] + r[2]]);
  }

  double get meanDeAfter =>
      report.map((r) => r.deAfter).reduce((a, b) => a + b) / report.length;
  double get maxDeAfter => report.map((r) => r.deAfter).reduce(math.max);
  double get meanDeBefore =>
      report.map((r) => r.deBefore).reduce((a, b) => a + b) / report.length;
  double? get meanDeLeaveOneOut {
    final v = report.where((r) => r.deLeaveOneOut != null).toList();
    if (v.isEmpty) return null;
    return v.map((r) => r.deLeaveOneOut!).reduce((a, b) => a + b) / v.length;
  }

  Map<String, dynamic> toJson() => {
    'format': formatId,
    'version': formatVersion,
    'chart': ChartSpec.name,
    'created': created.toIso8601String(),
    if (sourceName != null) 'source': sourceName,
    'sourceKind': sourceKind,
    'space': {'name': spaceName, 'toXyzD50': spaceToXyz},
    'toneCurves': [for (final c in toneCurves) c.toJson()],
    'matrix': matrix,
    'mix': mix.toJson(),
    if (local != null) 'local': local!.toJson(),
    if (report.isNotEmpty)
      'summary': {
        'dE2000MeanBefore': PatchReport._r1(meanDeBefore),
        'dE2000MeanAfter': PatchReport._r1(meanDeAfter),
        'dE2000MaxAfter': PatchReport._r1(maxDeAfter),
        if (meanDeLeaveOneOut != null)
          'dE2000MeanLeaveOneOut': PatchReport._r1(meanDeLeaveOneOut!),
      },
    if (report.isNotEmpty) 'patches': [for (final r in report) r.toJson()],
    if (report.isEmpty && storedSummary != null) 'summary': storedSummary,
  };

  factory ColorProfile.fromJson(Map<String, dynamic> j) {
    if (j['format'] != formatId) {
      throw const FormatException(
        "Ce fichier n'est pas un profil de calibration",
      );
    }
    if ((j['version'] as num) > formatVersion) {
      throw const FormatException(
        'Profil créé par une version plus récente de l\'application',
      );
    }
    final space = j['space'] as Map<String, dynamic>;
    return ColorProfile(
      spaceName: space['name'] as String,
      spaceToXyz: _mat(space['toXyzD50']),
      toneCurves: [
        for (final c in j['toneCurves'] as List)
          MonotoneCurve.fromJson(c as Map<String, dynamic>),
      ],
      matrix: _mat(j['matrix']),
      local: j['local'] == null
          ? null
          : RbfField.fromJson(j['local'] as Map<String, dynamic>),
      report: const [],
      sourceName: j['source'] as String?,
      sourceKind: j['sourceKind'] as String? ?? 'jpeg',
      storedSummary: j['summary'] as Map<String, dynamic>?,
      mix: j['mix'] == null
          ? CorrectionMix.full
          : CorrectionMix.fromJson(j['mix'] as Map<String, dynamic>),
      created: DateTime.tryParse(j['created'] as String? ?? ''),
    );
  }
}

/// Fits a profile from measured chart patches.
///
/// 1. Per-channel tone curves through the 7 neutral patches (exposure,
///    white balance, contrast).
/// 2. A 3x3 matrix (rows summing to 1, so greys stay grey) for the colours.
/// 3. A smooth local correction (Gaussian RBF) that brings each patch onto
///    its reference and fades out away from the chart's colours, so colours
///    far from any patch keep the global correction only.
ColorProfile fitProfile(
  PatchSamples samples,
  ColorSpace space, {
  String? sourceName,
  String sourceKind = 'jpeg',
  bool localCorrection = true,
  int globalTerms = 6,
}) {
  final patches = ChartSpec.patches;
  final measured = [for (final s in samples.rgb) space.encodedToLinear(s)];
  final target = [for (final p in patches) space.labToLinear(p.lab)];

  // 1. Tone curves on neutrals, in the cube-root domain.
  final curves = <MonotoneCurve>[];
  for (var c = 0; c < 3; c++) {
    final pts = <(double, double)>[(0, 0)];
    for (final p in patches.where((p) => p.isNeutral)) {
      if (samples.clipped[p.id - 1]) continue;
      pts.add((
        _q(measured[p.id - 1][c]),
        _q(math.max(0, target[p.id - 1][c])),
      ));
    }
    pts.sort((a, b) => a.$1.compareTo(b.$1));
    // Keep a strictly increasing sequence (drops noisy / clipped greys).
    final xs = <double>[], ys = <double>[];
    for (final (x, y) in pts) {
      if (xs.isNotEmpty && (x <= xs.last + 1e-4 || y <= ys.last + 1e-4)) {
        continue;
      }
      xs.add(x);
      ys.add(y);
    }
    if (xs.last < 0.999 && ys.last < 0.999) {
      xs.add(1);
      ys.add(1);
    }
    if (xs.length < 2) {
      xs
        ..clear()
        ..addAll([0, 1]);
      ys
        ..clear()
        ..addAll([0, 1]);
    }
    curves.add(MonotoneCurve(xs, ys));
  }
  Vec3 tone(Vec3 l) => [
    _qi(curves[0].eval(_q(l[0]))),
    _qi(curves[1].eval(_q(l[1]))),
    _qi(curves[2].eval(_q(l[2]))),
  ];
  final toned = [for (final m in measured) tone(m)];

  final usable = [
    for (var i = 0; i < patches.length; i++)
      if (!samples.clipped[i]) i,
  ];

  Mat3 fitMatrix(List<int> idx) {
    final m = <List<double>>[];
    for (var r = 0; r < 3; r++) {
      final rows = <List<double>>[];
      final rhs = <double>[];
      for (final i in idx) {
        final x = globalFeatures(toned[i], globalTerms);
        final last = x.length - 1;
        final wgt = 1 / (_lum(space, target[i]).abs() + 0.05);
        rows.add([for (var k = 0; k < last; k++) (x[k] - x[last]) * wgt]);
        rhs.add((target[i][r] - x[last]) * wgt);
      }
      final a = leastSquares(rows, rhs, ridge: 1e-6);
      m.add([...a, 1 - a.reduce((s, v) => s + v)]);
    }
    return m;
  }

  // Anchors: black, white and the cube's primaries/secondaries keep the
  // global correction, which stops the local correction from leaking to
  // extreme colours.
  const anchors = <Vec3>[
    [0, 0, 0],
    [1, 1, 1],
    [1, 0, 0],
    [0, 1, 0],
    [0, 0, 1],
    [1, 1, 0],
    [1, 0, 1],
    [0, 1, 1],
  ];

  RbfField? fitLocal(Mat3 m, List<int> idx, double sigma) {
    final centers = <Vec3>[];
    final res = <Vec3>[];
    for (final i in idx) {
      final c = _q3(applyGlobal(m, toned[i]));
      final t = _q3(target[i]);
      centers.add(c);
      res.add([t[0] - c[0], t[1] - c[1], t[2] - c[2]]);
    }
    for (final a in anchors) {
      if (centers.any((c) => RbfField._d2(c, a) < sigma * sigma * 0.5)) {
        continue;
      }
      centers.add(a);
      res.add([0, 0, 0]);
    }
    return RbfField.fit(centers, res, sigma, 1e-3);
  }

  Vec3 apply(Mat3 m, RbfField? f, Vec3 t) {
    final x = applyGlobal(m, t);
    if (f == null) return x;
    final q = _q3(x);
    final r = f.eval(q);
    return _qi3([q[0] + r[0], q[1] + r[1], q[2] + r[2]]);
  }

  final matrix = fitMatrix(usable);

  // Choose the width of the local correction by leave-one-out on the colour
  // patches: the error on a patch left out of the fit is what to expect on
  // colours between the patches.
  double? bestSigma;
  var bestLoo = double.infinity;
  final looBySigma = <double, List<double>>{};
  if (localCorrection) {
    final chromatic = usable.where((i) => !patches[i].isNeutral).toList();
    for (final sigma in const [0.08, 0.12, 0.18, 0.25, 0.35]) {
      final errs = <double>[];
      for (final out in chromatic) {
        final idx = usable.where((i) => i != out).toList();
        final m = fitMatrix(idx);
        final f = fitLocal(m, idx, sigma);
        final got = space.linearToLab(apply(m, f, toned[out]));
        errs.add(deltaE2000(got, patches[out].lab));
      }
      final mean = errs.reduce((a, b) => a + b) / errs.length;
      looBySigma[sigma] = errs;
      if (mean < bestLoo) {
        bestLoo = mean;
        bestSigma = sigma;
      }
    }
  }
  final local = bestSigma == null ? null : fitLocal(matrix, usable, bestSigma);

  final chromaticOrder = usable.where((i) => !patches[i].isNeutral).toList();
  final report = <PatchReport>[];
  for (var i = 0; i < patches.length; i++) {
    final p = patches[i];
    final mLab = space.linearToLab(measured[i]);
    final cLab = space.linearToLab(apply(matrix, local, toned[i]));
    final k = chromaticOrder.indexOf(i);
    report.add(
      PatchReport(
        p,
        mLab,
        cLab,
        p.lab,
        deltaE2000(mLab, p.lab),
        deltaE2000(cLab, p.lab),
        (bestSigma != null && k >= 0) ? looBySigma[bestSigma]![k] : null,
        samples.clipped[i],
      ),
    );
  }

  return ColorProfile(
    spaceName: space.name,
    spaceToXyz: space.toXyz,
    toneCurves: curves,
    matrix: matrix,
    local: local,
    report: report,
    sourceName: sourceName,
    sourceKind: sourceKind,
  );
}

double _lum(ColorSpace s, Vec3 l) =>
    s.toXyz[1][0] * l[0] + s.toXyz[1][1] * l[1] + s.toXyz[1][2] * l[2];

/// Picks, among detection candidates, the placement whose colours match the
/// chart best after a quick fit. Returns null if none is convincing.
(ChartLocation, PatchSamples)? chooseBestPlacement(
  List<ChartLocation> candidates,
  PatchSamples Function(ChartLocation) sample,
  ColorSpace space, {
  bool lenient = false,
}) {
  (ChartLocation, PatchSamples)? best;
  var bestScore = double.infinity, second = double.infinity;
  for (final c in candidates) {
    final PatchSamples s;
    try {
      s = sample(c);
    } catch (_) {
      continue;
    }
    final score = placementScore(s, space);
    if (score < bestScore) {
      second = bestScore;
      bestScore = score;
      best = (c, s);
    } else if (score < second) {
      second = score;
    }
  }
  if (best == null) return null;
  if (bestScore <= 12) return best;
  // Uneven light or a strong tone curve raise the score of the right
  // placement too; it still stands out clearly from the wrong ones. In a
  // zone the user drew around the chart, the rule can be looser.
  if (bestScore <= 18 && second >= 2 * bestScore) return best;
  if (lenient && bestScore <= 25 && second >= 1.5 * bestScore) return best;
  return null;
}

/// Mean dE2000 after an unconstrained 3x3 matrix fit in linear light, plus a
/// penalty when patches are not uniform (the grid is off the patches).
double placementScore(PatchSamples s, ColorSpace space) {
  final m = [for (final v in s.rgb) space.encodedToLinear(v)];
  final t = [for (final p in ChartSpec.patches) space.labToLinear(p.lab)];
  final mat = <List<double>>[];
  for (var r = 0; r < 3; r++) {
    mat.add(leastSquares(m, [for (final v in t) v[r]], ridge: 1e-6));
  }
  var e = 0.0;
  for (var i = 0; i < m.length; i++) {
    e += deltaE2000(
      space.linearToLab(mulMatVec(mat, m[i])),
      ChartSpec.patches[i].lab,
    );
  }
  final noise = s.noise.reduce((a, b) => a + b) / s.noise.length;
  return e / m.length + noise * 100;
}
