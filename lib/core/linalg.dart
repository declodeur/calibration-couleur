import 'dart:math' as math;

/// Small dense linear algebra helpers (row-major, double precision).

typedef Vec3 = List<double>;
typedef Mat3 = List<List<double>>;

Vec3 mulMatVec(Mat3 m, Vec3 v) => [
      m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
      m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
      m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2],
    ];

Mat3 mulMat(Mat3 a, Mat3 b) => List.generate(
    3,
    (i) => List.generate(
        3, (j) => a[i][0] * b[0][j] + a[i][1] * b[1][j] + a[i][2] * b[2][j]));

Mat3 invert3(Mat3 m) {
  final a = m[0][0], b = m[0][1], c = m[0][2];
  final d = m[1][0], e = m[1][1], f = m[1][2];
  final g = m[2][0], h = m[2][1], i = m[2][2];
  final det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
  if (det.abs() < 1e-15) throw StateError('Matrice non inversible');
  final s = 1 / det;
  return [
    [(e * i - f * h) * s, (c * h - b * i) * s, (b * f - c * e) * s],
    [(f * g - d * i) * s, (a * i - c * g) * s, (c * d - a * f) * s],
    [(d * h - e * g) * s, (b * g - a * h) * s, (a * e - b * d) * s],
  ];
}

/// Solves A x = b in place with partial pivoting. A is n x n.
List<double> solve(List<List<double>> a, List<double> b) {
  final n = b.length;
  final m = [for (final r in a) List<double>.from(r)];
  final x = List<double>.from(b);
  for (var col = 0; col < n; col++) {
    var piv = col;
    var best = m[col][col].abs();
    for (var r = col + 1; r < n; r++) {
      if (m[r][col].abs() > best) {
        best = m[r][col].abs();
        piv = r;
      }
    }
    if (best < 1e-14) throw StateError('Système singulier');
    if (piv != col) {
      final t = m[piv];
      m[piv] = m[col];
      m[col] = t;
      final tb = x[piv];
      x[piv] = x[col];
      x[col] = tb;
    }
    final inv = 1 / m[col][col];
    for (var r = col + 1; r < n; r++) {
      final f = m[r][col] * inv;
      if (f == 0) continue;
      for (var c = col; c < n; c++) {
        m[r][c] -= f * m[col][c];
      }
      x[r] -= f * x[col];
    }
  }
  for (var r = n - 1; r >= 0; r--) {
    var s = x[r];
    for (var c = r + 1; c < n; c++) {
      s -= m[r][c] * x[c];
    }
    x[r] = s / m[r][r];
  }
  return x;
}

/// Least squares: minimises |A x - b|² (+ ridge * |x|²) via normal equations.
List<double> leastSquares(List<List<double>> a, List<double> b,
    {double ridge = 0}) {
  final n = a.first.length;
  final ata = List.generate(n, (_) => List<double>.filled(n, 0));
  final atb = List<double>.filled(n, 0);
  for (var r = 0; r < a.length; r++) {
    final row = a[r];
    for (var i = 0; i < n; i++) {
      atb[i] += row[i] * b[r];
      for (var j = 0; j < n; j++) {
        ata[i][j] += row[i] * row[j];
      }
    }
  }
  for (var i = 0; i < n; i++) {
    ata[i][i] += ridge;
  }
  return solve(ata, atb);
}

/// Planar homography (3x3, h[2][2] = 1) mapping (x, y) -> (u, v).
class Homography {
  final List<double> h; // 9 values, row-major
  const Homography(this.h);

  /// Least squares DLT fit from >= 4 correspondences.
  factory Homography.fit(List<math.Point<double>> src,
      List<math.Point<double>> dst) {
    if (src.length < 4) throw ArgumentError('Il faut au moins 4 points');
    // Normalise for numerical stability.
    final ns = _Norm.of(src), nd = _Norm.of(dst);
    final rows = <List<double>>[];
    final rhs = <double>[];
    for (var i = 0; i < src.length; i++) {
      final x = ns.fx(src[i].x), y = ns.fy(src[i].y);
      final u = nd.fx(dst[i].x), v = nd.fy(dst[i].y);
      rows.add([x, y, 1, 0, 0, 0, -u * x, -u * y]);
      rhs.add(u);
      rows.add([0, 0, 0, x, y, 1, -v * x, -v * y]);
      rhs.add(v);
    }
    final p = leastSquares(rows, rhs);
    final hn = [p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7], 1.0];
    // H = Td^-1 * Hn * Ts
    final ts = [
      [ns.s, 0.0, -ns.s * ns.cx],
      [0.0, ns.s, -ns.s * ns.cy],
      [0.0, 0.0, 1.0]
    ];
    final tdInv = [
      [1 / nd.s, 0.0, nd.cx],
      [0.0, 1 / nd.s, nd.cy],
      [0.0, 0.0, 1.0]
    ];
    final hm = [
      [hn[0], hn[1], hn[2]],
      [hn[3], hn[4], hn[5]],
      [hn[6], hn[7], hn[8]]
    ];
    final r = mulMat(tdInv, mulMat(hm, ts));
    final k = r[2][2];
    return Homography([for (final row in r) ...row.map((e) => e / k)]);
  }

  math.Point<double> map(double x, double y) {
    final w = h[6] * x + h[7] * y + h[8];
    return math.Point((h[0] * x + h[1] * y + h[2]) / w,
        (h[3] * x + h[4] * y + h[5]) / w);
  }

  List<double> toJson() => h;
}

class _Norm {
  final double cx, cy, s;
  _Norm(this.cx, this.cy, this.s);
  static _Norm of(List<math.Point<double>> p) {
    var cx = 0.0, cy = 0.0;
    for (final q in p) {
      cx += q.x;
      cy += q.y;
    }
    cx /= p.length;
    cy /= p.length;
    var d = 0.0;
    for (final q in p) {
      d += math.sqrt((q.x - cx) * (q.x - cx) + (q.y - cy) * (q.y - cy));
    }
    d /= p.length;
    return _Norm(cx, cy, d == 0 ? 1 : math.sqrt2 / d);
  }

  double fx(double x) => (x - cx) * s;
  double fy(double y) => (y - cy) * s;
}
