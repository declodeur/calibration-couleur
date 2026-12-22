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

/// Tone correction of one channel, in the cube-root domain.
abstract interface class ToneCorrection {
  double eval(double v);
  Map<String, dynamic> toJson();

  static ToneCorrection fromJson(Map<String, dynamic> j) =>
      j.containsKey('gain')
      ? LinearTone.fromJson(j)
      : MonotoneCurve.fromJson(j);
}

/// Gain and offset on linear light: white balance, exposure and stray light
/// of a RAW file, whose values are otherwise proportional to the light.
class LinearTone implements ToneCorrection {
  final double gain, offset;
  const LinearTone(this.gain, this.offset);

  @override
  double eval(double v) => _q(gain * _qi(v) + offset);
  @override
  Map<String, dynamic> toJson() => {'gain': gain, 'offset': offset};
  factory LinearTone.fromJson(Map<String, dynamic> j) => LinearTone(
    (j['gain'] as num).toDouble(),
    (j['offset'] as num).toDouble(),
  );
}

/// Monotone cubic (Fritsch-Carlson) interpolation through (x, y) knots.
class MonotoneCurve implements ToneCorrection {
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

  @override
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

  @override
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

  /// Why the patch was left out of the fit (reflection, shadow...), if so.
  final String? excluded;
  PatchReport(
    this.patch,
    this.measuredLab,
    this.correctedLab,
    this.referenceLab,
    this.deBefore,
    this.deAfter,
    this.deLeaveOneOut,
    this.clipped, [
    this.excluded,
  ]);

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
    'excluded': ?excluded,
  };
  static List<double> _r(Vec3 v) => [for (final x in v) _r1(x)];
  static double _r1(double x) => (x * 100).roundToDouble() / 100;
}

/// How far a measurement can be trusted.
enum Reliability {
  good('bonne'),
  medium('moyenne'),
  low('faible');

  final String label;
  const Reliability(this.label);
}

/// A colour correction measured on the chart. It works on linear light in
/// the colour space of the photo it was measured on ([space]); photos in
/// other spaces are converted through XYZ.
class ColorProfile {
  static const formatId = 'calibration-couleur/profil';
  static const formatVersion = 2; // 2: gain and offset tones

  final String spaceName;
  final Mat3 spaceToXyz;
  final List<ToneCorrection> toneCurves; // per channel, cube-root domain
  final Mat3 matrix; // rows sum to 1: keeps neutrals neutral
  final RbfField? local; // null: matrix only
  final List<PatchReport> report;
  final String? sourceName;

  /// 'jpeg' or 'raw': a profile only suits photos of the same kind, as a
  /// phone's JPEG processing changes colours before the profile applies.
  final String sourceKind;

  /// Camera model of the RAW file the profile was measured on.
  final String? camera;
  final DateTime created;

  /// Trust in the measurement, and what lowers it ("reflet sur la case 7").
  final Reliability? reliability;
  final List<String> warnings;

  /// Name given by the user.
  final String? name;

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
    this.camera,
    this.storedSummary,
    this.mix = CorrectionMix.full,
    this.reliability,
    this.warnings = const [],
    this.name,
    DateTime? created,
  }) : created = created ?? DateTime.now();

  ColorProfile withMix(CorrectionMix m) => _copy(mix: m);
  ColorProfile named(String? n) => _copy(name: n, rename: true);

  ColorProfile _copy({CorrectionMix? mix, String? name, bool rename = false}) =>
      ColorProfile(
        spaceName: spaceName,
        spaceToXyz: spaceToXyz,
        toneCurves: toneCurves,
        matrix: matrix,
        local: local,
        report: report,
        sourceName: sourceName,
        sourceKind: sourceKind,
        camera: camera,
        storedSummary: storedSummary,
        mix: mix ?? this.mix,
        reliability: reliability,
        warnings: warnings,
        name: rename ? name : this.name,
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

  Iterable<double> get _usedAfter =>
      report.where((r) => r.excluded == null).map((r) => r.deAfter);
  double get meanDeAfter =>
      _usedAfter.reduce((a, b) => a + b) / _usedAfter.length;
  double get maxDeAfter => _usedAfter.reduce(math.max);
  double get meanDeBefore =>
      report.map((r) => r.deBefore).reduce((a, b) => a + b) / report.length;
  double? get meanDeLeaveOneOut {
    final v = report
        .where((r) => r.deLeaveOneOut != null && r.excluded == null)
        .toList();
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
    if (camera != null) 'camera': camera,
    'name': ?name,
    'reliability': ?reliability?.name,
    if (warnings.isNotEmpty) 'warnings': warnings,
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
          ToneCorrection.fromJson(c as Map<String, dynamic>),
      ],
      matrix: _mat(j['matrix']),
      local: j['local'] == null
          ? null
          : RbfField.fromJson(j['local'] as Map<String, dynamic>),
      report: const [],
      sourceName: j['source'] as String?,
      sourceKind: j['sourceKind'] as String? ?? 'jpeg',
      camera: j['camera'] as String?,
      storedSummary: j['summary'] as Map<String, dynamic>?,
      mix: j['mix'] == null
          ? CorrectionMix.full
          : CorrectionMix.fromJson(j['mix'] as Map<String, dynamic>),
      reliability: Reliability.values.asNameMap()[j['reliability']],
      warnings: [for (final w in j['warnings'] as List? ?? const []) '$w'],
      name: j['name'] as String?,
      created: DateTime.tryParse(j['created'] as String? ?? ''),
    );
  }
}

/// Settings of one way of fitting the correction. The best one for a photo
/// is chosen by leaving each colour out in turn (see [fitProfile]).
class _Recipe {
  final bool linearTone; // gain + offset, or a free curve per channel
  final int terms; // of the global correction (see globalFeatures)
  final double sigma, lambda; // of the local correction
  final int light; // index in the list of light maps
  const _Recipe(
    this.linearTone,
    this.terms,
    this.sigma,
    this.lambda,
    this.light,
  );
}

/// Measured colours and what they should be.
class _FitData {
  final List<Vec3> measured, target;
  final ColorSpace space;
  _FitData(this.measured, this.target, this.space);
}

/// One fitted correction.
class _Fit {
  final List<ToneCorrection> tones;
  final Mat3 matrix;
  final RbfField local;
  _Fit(this.tones, this.matrix, this.local);

  Vec3 apply(Vec3 l) {
    final x = applyGlobal(matrix, [
      for (var c = 0; c < 3; c++) _qi(tones[c].eval(_q(l[c]))),
    ]);
    final q = _q3(x);
    final r = local.eval(q);
    return _qi3([q[0] + r[0], q[1] + r[1], q[2] + r[2]]);
  }
}

List<ToneCorrection> _fitTones(_FitData d, List<int> idx, bool linear) {
  final greys = [
    for (final i in idx)
      if (ChartSpec.patches[i].isNeutral) i,
  ];
  return [
    for (var c = 0; c < 3; c++)
      linear && greys.length >= 3
          ? _linearTone(d, greys, c)
          : _curveTone(d, greys, c),
  ];
}

ToneCorrection _linearTone(_FitData d, List<int> greys, int c) {
  final rows = <List<double>>[], rhs = <double>[];
  for (final i in greys) {
    final t = d.target[i][c], w = 1 / (t + 0.03);
    rows.add([d.measured[i][c] * w, w]);
    rhs.add(t * w);
  }
  final s = leastSquares(rows, rhs, ridge: 1e-12);
  return LinearTone(s[0], s[1]);
}

ToneCorrection _curveTone(_FitData d, List<int> greys, int c) {
  final pts = <(double, double)>[(0, 0)];
  for (final i in greys) {
    pts.add((_q(d.measured[i][c]), _q(math.max(0, d.target[i][c]))));
  }
  pts.sort((a, b) => a.$1.compareTo(b.$1));
  // Keep a strictly increasing sequence (drops noisy greys).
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
  return xs.length < 2 ? MonotoneCurve([0, 1], [0, 1]) : MonotoneCurve(xs, ys);
}

/// Anchors: black, white and the cube's primaries/secondaries keep the
/// global correction, which stops the local correction from leaking to
/// extreme colours.
const _anchors = <Vec3>[
  [0, 0, 0],
  [1, 1, 1],
  [1, 0, 0],
  [0, 1, 0],
  [0, 0, 1],
  [1, 1, 0],
  [1, 0, 1],
  [0, 1, 1],
];

_Fit _fitCorrection(_FitData d, List<int> idx, _Recipe r) {
  final tones = _fitTones(d, idx, r.linearTone);
  Vec3 tone(Vec3 l) => [
    for (var c = 0; c < 3; c++) _qi(tones[c].eval(_q(l[c]))),
  ];
  final toned = {for (final i in idx) i: tone(d.measured[i])};

  // Global matrix, rows summing to 1 so that greys stay grey.
  final m = <List<double>>[];
  for (var row = 0; row < 3; row++) {
    final rows = <List<double>>[], rhs = <double>[];
    for (final i in idx) {
      final x = globalFeatures(toned[i]!, r.terms);
      final last = x.length - 1;
      final w = 1 / (_lum(d.space, d.target[i]).abs() + 0.05);
      rows.add([for (var k = 0; k < last; k++) (x[k] - x[last]) * w]);
      rhs.add((d.target[i][row] - x[last]) * w);
    }
    final a = leastSquares(rows, rhs, ridge: 1e-6);
    m.add([...a, 1 - a.reduce((s, v) => s + v)]);
  }

  // Smooth local correction of what is left. lambda > 0: a patch is not
  // followed exactly, as part of its error is noise, dirt or reflection.
  final centers = <Vec3>[], res = <Vec3>[];
  for (final i in idx) {
    final c = _q3(applyGlobal(m, toned[i]!)), t = _q3(d.target[i]);
    centers.add(c);
    res.add([t[0] - c[0], t[1] - c[1], t[2] - c[2]]);
  }
  for (final a in _anchors) {
    if (centers.any((c) => RbfField._d2(c, a) < r.sigma * r.sigma * 0.5)) {
      continue;
    }
    centers.add(a);
    res.add([0, 0, 0]);
  }
  return _Fit(tones, m, RbfField.fit(centers, res, r.sigma, r.lambda));
}

/// Error on each patch of [idx] when it is left out of the fit: what to
/// expect on colours that are not on the chart.
Map<int, double> _leaveOneOut(_FitData d, List<int> idx, _Recipe r) => {
  for (final out in idx)
    out: () {
      final f = _fitCorrection(d, [
        for (final i in idx)
          if (i != out) i,
      ], r);
      return deltaE2000(
        d.space.linearToLab(f.apply(d.measured[out])),
        ChartSpec.patches[out].lab,
      );
    }(),
};

/// Relative light on each patch, from the white borders around it: a local
/// linear regression of the log light, with weights fading over [reach]
/// patches. With [coloured] false only the brightness varies.
List<Vec3> _lightMap(List<BorderSample> borders, double reach, bool coloured) {
  final logs = <Vec3>[];
  for (final p in ChartSpec.patches) {
    final v = <double>[];
    for (var c = 0; c < 3; c++) {
      final rows = <List<double>>[], rhs = <double>[];
      for (final b in borders) {
        final dx = b.col - p.col, dy = b.row - p.row;
        final w = math.exp(-(dx * dx + dy * dy) / (4 * reach * reach));
        if (w < 1e-4) continue;
        rows.add([w, dx * w, dy * w]);
        rhs.add(math.log(math.max(b.linear[c], 1e-5)) * w);
      }
      v.add(leastSquares(rows, rhs, ridge: 1e-6)[0]);
    }
    logs.add(
      coloured ? v : List.filled(3, 0.29 * v[0] + 0.7 * v[1] + 0.01 * v[2]),
    );
  }
  final mean = [
    for (var c = 0; c < 3; c++)
      logs.map((l) => l[c]).reduce((a, b) => a + b) / logs.length,
  ];
  return [
    for (final l in logs)
      [for (var c = 0; c < 3; c++) math.exp(l[c] - mean[c])],
  ];
}

/// Fits a profile from measured chart patches.
///
/// 0. The light on the chart is evened out, from its white borders.
/// 1. Per-channel tones through the neutral patches (exposure, white
///    balance, contrast): gain and offset for a RAW file, curves for a JPEG.
/// 2. A global correction whose rows sum to 1, so greys stay grey.
/// 3. A smooth local correction (Gaussian RBF) that brings the patches close
///    to their references and fades out away from the chart's colours.
///
/// Several settings of these steps are tried; the one that best predicts
/// patches left out of the fit is kept. Patches that disagree strongly with
/// all others (reflection, shadow, object in front) are left out.
ColorProfile fitProfile(
  PatchSamples samples,
  ColorSpace space, {
  String? sourceName,
  String sourceKind = 'jpeg',
  String? camera,
}) {
  final patches = ChartSpec.patches;
  final raw = [for (final s in samples.rgb) space.encodedToLinear(s)];
  final target = [for (final p in patches) space.labToLinear(p.lab)];

  // Light maps to choose from: none, then from the white borders.
  final lights = <List<Vec3>?>[null];
  if (samples.borders.length >= 30) {
    for (final (reach, coloured) in const [
      (0.5, false),
      (0.8, false),
      (0.8, true),
    ]) {
      try {
        lights.add(_lightMap(samples.borders, reach, coloured));
      } on StateError {
        // Unusable borders: keep the light as it is.
      }
    }
  }
  final data = [
    for (final l in lights)
      _FitData(
        [
          for (var i = 0; i < raw.length; i++)
            l == null
                ? raw[i]
                : [for (var c = 0; c < 3; c++) raw[i][c] / l[i][c]],
        ],
        target,
        space,
      ),
  ];

  final usable = [
    for (var i = 0; i < patches.length; i++)
      if (!samples.clipped[i]) i,
  ];
  if (usable.length < 12) {
    throw StateError('trop de cases saturées sur la mire');
  }
  double score(Map<int, double> loo) {
    final e = [
      for (final x in loo.entries)
        if (!patches[x.key].isNeutral) x.value,
    ];
    return e.reduce((a, b) => a + b) / e.length;
  }

  // Coordinate search: light and tone first, then the smoothing.
  (_Recipe, Map<int, double>) choose() {
    final isRaw = sourceKind == 'raw';
    late _Recipe best;
    late Map<int, double> bestLoo;
    var bestScore = double.infinity;
    void attempt(_Recipe r) {
      final Map<int, double> loo;
      try {
        loo = _leaveOneOut(data[r.light], usable, r);
      } on StateError {
        return;
      }
      final s = score(loo);
      // A later recipe must be clearly better, not better by luck.
      if (s.isFinite && s < bestScore * (bestScore.isFinite ? 0.98 : 1)) {
        best = r;
        bestLoo = loo;
        bestScore = s;
      }
    }

    for (var l = 0; l < data.length; l++) {
      for (final terms in const [6, 3]) {
        attempt(_Recipe(isRaw, terms, 0.35, 0.1, l));
        attempt(_Recipe(!isRaw, terms, 0.35, 0.1, l));
      }
    }
    if (!bestScore.isFinite) throw StateError('mire inexploitable');
    final b = best;
    for (final (sigma, lambda) in const [
      (0.35, 0.03),
      (0.22, 0.1),
      (0.22, 0.03),
      (0.35, 0.4),
    ]) {
      attempt(_Recipe(b.linearTone, b.terms, sigma, lambda, b.light));
    }
    return (best, bestLoo);
  }

  var (recipe, loo) = choose();
  final excluded = <int, String>{};
  while (excluded.length < 5 && usable.length > 16) {
    final errors = loo.values.toList()..sort();
    final median = errors[errors.length ~/ 2];
    final worst = loo.entries.reduce((a, b) => a.value >= b.value ? a : b);
    // Blue is alone at its end of the chart: left out, it is badly predicted
    // even when nothing is wrong with it.
    final limit = worst.key == 0 ? 25.0 : 15.0;
    if (worst.value < math.max(limit, 4 * median)) break;
    final i = worst.key;
    usable.remove(i);
    final f = _fitCorrection(data[recipe.light], usable, recipe);
    final got = space.linearToLab(f.apply(data[recipe.light].measured[i]));
    excluded[i] = _oddity(got, patches[i].lab);
    (recipe, loo) = choose();
  }

  final d = data[recipe.light];
  final fit = _fitCorrection(d, usable, recipe);
  final report = <PatchReport>[
    for (var i = 0; i < patches.length; i++)
      () {
        final p = patches[i];
        final mLab = space.linearToLab(raw[i]);
        final cLab = space.linearToLab(fit.apply(d.measured[i]));
        return PatchReport(
          p,
          mLab,
          cLab,
          p.lab,
          deltaE2000(mLab, p.lab),
          deltaE2000(cLab, p.lab),
          p.isNeutral ? null : loo[i],
          samples.clipped[i],
          excluded[i],
        );
      }(),
  ];

  final (reliability, warnings) = _judge(samples, score(loo), excluded);
  return ColorProfile(
    spaceName: space.name,
    spaceToXyz: space.toXyz,
    toneCurves: fit.tones,
    matrix: fit.matrix,
    local: fit.local,
    report: report,
    sourceName: sourceName,
    sourceKind: sourceKind,
    camera: camera,
    reliability: reliability,
    warnings: warnings,
  );
}

/// What probably happened to a patch seen as [got] instead of [ref]: light
/// added to it, light missing, or another colour in front.
String _oddity(Vec3 got, Vec3 ref) {
  final l = got[0] - ref[0];
  final share = math.max(got[1].abs(), got[2].abs());
  final k = labToXyz(got)[1] / labToXyz(ref)[1];
  // Same surface with more or less light: only the lightness changes much.
  final hue = math.sqrt(
    math.pow(got[1] - ref[1], 2) + math.pow(got[2] - ref[2], 2),
  );
  if (l > 5 && k > 1.2 && share < 25) return 'reflet';
  if (l < -5 && hue < 1.5 * l.abs()) return 'ombre';
  return 'couleur masquée';
}

/// Trust in a measurement, from the error on colours left out and from what
/// was seen on the chart. The reasons are shown to the user.
(Reliability, List<String>) _judge(
  PatchSamples s,
  double error,
  Map<int, String> excluded,
) {
  final why = <String>[];
  var level = error <= 4.5 ? 0 : (error <= 8 ? 1 : 2);
  String cases(Iterable<int> ids) {
    final l = [for (final i in ids) i + 1]..sort();
    return l.length == 1 ? 'la case ${l.first}' : 'les cases ${l.join(', ')}';
  }

  for (final (kind, text) in const [
    ('reflet', 'Reflet'),
    ('ombre', 'Ombre ou objet'),
    ('couleur masquée', 'Objet ou salissure'),
  ]) {
    final ids = excluded.keys.where((k) => excluded[k] == kind);
    if (ids.isNotEmpty) why.add('$text sur ${cases(ids)}, non utilisé');
  }
  if (excluded.length >= 2) level = math.max(level, 1);
  if (excluded.length >= 4) level = 2;

  final clipped = [
    for (var i = 0; i < s.clipped.length; i++)
      if (s.clipped[i]) i,
  ];
  if (clipped.isNotEmpty) {
    why.add(
      'Trop clair : ${cases(clipped)} ${clipped.length == 1 ? 'est saturée' : 'sont saturées'}',
    );
    if (clipped.length >= 3) level = math.max(level, 1);
  }
  if (s.borders.isNotEmpty) {
    final g = [for (final b in s.borders) b.linear[1]]..sort();
    final lo = g[g.length ~/ 20], hi = g[g.length - 1 - g.length ~/ 20];
    if (lo > 0 && hi / lo > 1.4) {
      why.add(
        'Éclairage inégal sur la mire (écart de ${((1 - lo / hi) * 100).round()} %), compensé',
      );
      if (hi / lo > 2.5) level = math.max(level, 1);
    }
  }
  if (s.pitch < 18) {
    why.add('Mire très petite dans la photo');
    level = math.max(level, 1);
  } else if (s.edgeWidth > 0.12) {
    why.add('Mire floue');
    level = math.max(level, 1);
  }
  if (level > 0 && why.isEmpty) {
    why.add(
      'Les couleurs de la mire se corrigent mal ensemble : lumières de couleurs différentes ou photo très sombre',
    );
  }
  return (Reliability.values[level], why);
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
