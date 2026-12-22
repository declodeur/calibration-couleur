import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'chart.dart';
import 'color_space.dart';
import 'detection.dart';
import 'linalg.dart';

/// Second way of finding the chart, complementary to the gradient-based one
/// of detection.dart. It looks for what makes the card special: coloured
/// squares on a white border. Each pixel is compared with the white around
/// it, which cancels shadows and coloured light, and the 28 colours are
/// checked against that local white too. It finds small charts, charts with
/// a few hidden patches, and charts in very uneven light.

/// Placement found, with its score: mean dE of the 23 patches that match
/// best, plus a penalty for uneven patches. Right placements score under 9.
typedef PatchDetection = ({ChartLocation location, double score});

const _acceptScore = 9.0;

PatchDetection? detectChartByPatches(
  img.Image full,
  ColorSpace space, {
  double accept = _acceptScore,
}) {
  PatchDetection? best;
  final longSide = math.max(full.width, full.height);
  for (final side in const [1400, 2600]) {
    final scale = math.min(1.0, side / longSide);
    final im = scale < 1
        ? shrink(
            full,
            (full.width * scale).round(),
            (full.height * scale).round(),
          )
        : full;
    final found = _search(im, space);
    if (found != null && (best == null || found.score < best.score)) {
      final h = found.location.gridToImage.h;
      final sx = full.width / im.width, sy = full.height / im.height;
      best = (
        location: ChartLocation(
          Homography([
            h[0] * sx, h[1] * sx, h[2] * sx, //
            h[3] * sy, h[4] * sy, h[5] * sy, //
            h[6], h[7], h[8],
          ]),
        ),
        score: found.score,
      );
    }
    if (best != null && best.score < accept * 0.85) break;
    if (longSide <= side) break;
  }
  return best != null && best.score < accept ? best : null;
}

class _Square {
  final double x, y, area;
  _Square(this.x, this.y, this.area);
}

typedef _P = math.Point<double>;

PatchDetection? _search(img.Image im, ColorSpace space) {
  final w = im.width, h = im.height;
  if (math.min(w, h) < 24) return null;
  final px = im.getBytes(order: img.ChannelOrder.rgb);
  final squares = _squares(_median3(px, w, h), w, h);
  final scorer = _Scorer(px, w, h, space);
  PatchDetection? best;
  for (final grid in _grids(squares)) {
    final placed = <PatchDetection>[];
    // Seen at an angle, or by chance, the grid may have been walked along a
    // diagonal: try the four slanted readings of the same squares too.
    for (final (a, b) in const [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)]) {
      final read = {
        for (final e in grid.entries)
          (e.key.$1 + a * e.key.$2, e.key.$2 + b * e.key.$1): e.value,
      };
      for (final h in _placements(read)) {
        placed.add((location: ChartLocation(h), score: scorer.score(h)));
      }
    }
    placed.sort((a, b) => a.score.compareTo(b.score));
    for (final p in placed.take(3)) {
      final h = _refine(p.location.gridToImage, squares);
      final s = scorer.score(h);
      final r = s < p.score ? (location: ChartLocation(h), score: s) : p;
      if (best == null || r.score < best.score) best = r;
    }
  }
  return best;
}

/// 3 x 3 median, per channel: removes isolated noisy pixels, keeps edges.
Uint8List _median3(Uint8List src, int w, int h) {
  final out = Uint8List.fromList(src);
  final row = w * 3;
  for (var y = 1; y < h - 1; y++) {
    for (var o = y * row + 3; o < y * row + row - 3; o++) {
      // Median of the three columns' ordered values (Devillard's method).
      var a0 = src[o - row - 3], a1 = src[o - 3], a2 = src[o + row - 3];
      var b0 = src[o - row], b1 = src[o], b2 = src[o + row];
      var c0 = src[o - row + 3], c1 = src[o + 3], c2 = src[o + row + 3];
      int t;
      if (a0 > a1) {
        t = a0;
        a0 = a1;
        a1 = t;
      }
      if (a1 > a2) {
        t = a1;
        a1 = a2;
        a2 = t;
      }
      if (a0 > a1) {
        t = a0;
        a0 = a1;
        a1 = t;
      }
      if (b0 > b1) {
        t = b0;
        b0 = b1;
        b1 = t;
      }
      if (b1 > b2) {
        t = b1;
        b1 = b2;
        b2 = t;
      }
      if (b0 > b1) {
        t = b0;
        b0 = b1;
        b1 = t;
      }
      if (c0 > c1) {
        t = c0;
        c0 = c1;
        c1 = t;
      }
      if (c1 > c2) {
        t = c1;
        c1 = c2;
        c2 = t;
      }
      if (c0 > c1) {
        t = c0;
        c0 = c1;
        c1 = t;
      }
      // Largest of the smallest, middle of the middles, smallest of the
      // largest: their median is the median of the nine.
      var lo = a0 > b0 ? a0 : b0;
      if (c0 > lo) lo = c0;
      var hi = a2 < b2 ? a2 : b2;
      if (c2 < hi) hi = c2;
      final mn = a1 < b1 ? a1 : b1, mx = a1 < b1 ? b1 : a1;
      final mid = c1 < mn ? mn : (c1 > mx ? mx : c1);
      final l = lo < hi ? lo : hi, u = lo < hi ? hi : lo;
      out[o] = mid < l ? l : (mid > u ? u : mid);
    }
  }
  return out;
}

/// Areas darker or more coloured than the white around them, and square.
List<_Square> _squares(Uint8List px, int w, int h) {
  final found = <_Square>[];
  final longSide = math.max(w, h);
  final ratio = Uint8List(w * h), seen = Uint8List(w * h);
  final stack = Int32List(w * h);
  // The white is searched over four neighbourhood sizes, for charts from a
  // tenth of the photo to all of it.
  for (final div in const [60, 25, 11, 6]) {
    final size = math.max(5, longSide ~/ div);
    _whiteRatio(px, w, h, size, ratio);
    for (final t in const [0.93, 0.85, 0.70]) {
      _collectSquares(ratio, w, h, (t * 255).round(), size, seen, stack, found);
    }
  }
  found.sort((a, b) => b.area.compareTo(a.area));
  final kept = <_Square>[];
  for (final b in found) {
    final twice = kept.any((k) {
      final dx = b.x - k.x, dy = b.y - k.y;
      return dx * dx + dy * dy <= 0.16 * math.min(k.area, b.area * 3);
    });
    if (!twice) kept.add(b);
  }
  return kept;
}

/// Smallest channel ratio of each pixel to the local white (0..255). The
/// local white is a morphological closing of width [size].
void _whiteRatio(Uint8List px, int w, int h, int size, Uint8List out) {
  final s = math.max(1, size ~/ 12);
  final sw = math.max(1, w ~/ s), sh = math.max(1, h ~/ s);
  final r = (size ~/ s) ~/ 2;
  final white = [for (var c = 0; c < 3; c++) Float32List(sw * sh)];
  for (var y = 0; y < sh; y++) {
    for (var x = 0; x < sw; x++) {
      var a = 0, b = 0, c = 0;
      for (var j = y * s; j < (y + 1) * s; j++) {
        var o = (j * w + x * s) * 3;
        for (var i = 0; i < s; i++, o += 3) {
          a += px[o];
          b += px[o + 1];
          c += px[o + 2];
        }
      }
      final k = 1 / (s * s), at = y * sw + x;
      white[0][at] = a * k;
      white[1][at] = b * k;
      white[2][at] = c * k;
    }
  }
  for (final p in white) {
    _extreme(p, sw, sh, r, true);
    _extreme(p, sw, sh, r, false);
    final br = math.max(1, (size / s / 8).round());
    for (var k = 0; k < 3; k++) {
      _mean(p, sw, sh, br);
    }
  }
  // Bilinear enlargement of the white, then the ratio.
  final x0 = Int32List(w), fx = Float32List(w);
  for (var x = 0; x < w; x++) {
    final u = ((x + 0.5) / s - 0.5)
        .clamp(0.0, math.max(0.0, sw - 1.001))
        .toDouble();
    x0[x] = u.floor();
    fx[x] = u - x0[x];
  }
  final row = Float32List(w);
  for (var y = 0; y < h; y++) {
    final v = ((y + 0.5) / s - 0.5).clamp(0.0, math.max(0.0, sh - 1.001));
    final j = v.floor(), fy = v - j;
    row.fillRange(0, w, 1);
    for (var c = 0; c < 3; c++) {
      final p = white[c];
      final o0 = j * sw, o1 = math.min(sh - 1, j + 1) * sw;
      var o = y * w * 3 + c;
      for (var x = 0; x < w; x++, o += 3) {
        final i = x0[x], i1 = i + 1 < sw ? i + 1 : i, f = fx[x];
        final a = p[o0 + i] + (p[o0 + i1] - p[o0 + i]) * f;
        final b = p[o1 + i] + (p[o1 + i1] - p[o1 + i]) * f;
        final q = (px[o] + 2) / (a + (b - a) * fy + 2);
        if (q < row[x]) row[x] = q;
      }
    }
    for (var x = 0; x < w; x++) {
      out[y * w + x] = (row[x] * 255).toInt();
    }
  }
}

/// Maximum (or minimum) over a square of radius [r], in place.
void _extreme(Float32List a, int w, int h, int r, bool max) {
  // Indices of the values that can still be an extreme, best first.
  final queue = Int32List(math.max(w, h));
  void line(int start, int step, int n, Float32List buf) {
    for (var i = 0; i < n; i++) {
      buf[i] = a[start + i * step];
    }
    var head = 0, tail = 0;
    for (var i = 0; i < n + r; i++) {
      if (i < n) {
        final v = buf[i];
        while (tail > head &&
            (max ? buf[queue[tail - 1]] <= v : buf[queue[tail - 1]] >= v)) {
          tail--;
        }
        queue[tail++] = i;
      }
      final at = i - r;
      if (at < 0) continue;
      if (queue[head] < at - r) head++;
      a[start + at * step] = buf[queue[head]];
    }
  }

  final bx = Float32List(w), by = Float32List(h);
  for (var y = 0; y < h; y++) {
    line(y * w, 1, w, bx);
  }
  for (var x = 0; x < w; x++) {
    line(x, w, h, by);
  }
}

void _mean(Float32List a, int w, int h, int r) {
  void line(int start, int step, int n, Float32List buf) {
    for (var i = 0; i < n; i++) {
      buf[i] = a[start + i * step];
    }
    var sum = 0.0;
    for (var i = -r; i <= r; i++) {
      sum += buf[i.clamp(0, n - 1)];
    }
    for (var i = 0; i < n; i++) {
      a[start + i * step] = sum / (2 * r + 1);
      sum += buf[math.min(n - 1, i + r + 1)] - buf[math.max(0, i - r)];
    }
  }

  final bx = Float32List(w), by = Float32List(h);
  for (var y = 0; y < h; y++) {
    line(y * w, 1, w, bx);
  }
  for (var x = 0; x < w; x++) {
    line(x, w, h, by);
  }
}

/// Connected areas under the threshold that are filled squares (or tilted
/// ones) of a size that goes with the neighbourhood.
void _collectSquares(
  Uint8List v,
  int w,
  int h,
  int threshold,
  int size,
  Uint8List seen,
  Int32List stack,
  List<_Square> out,
) {
  seen.fillRange(0, seen.length, 0);
  final minArea = math.max(36.0, (size * 0.18) * (size * 0.18));
  final maxArea = (size * 1.1) * (size * 1.1);
  for (var start = 0; start < w * h; start++) {
    if (seen[start] != 0 || v[start] >= threshold) continue;
    var sp = 0;
    stack[sp++] = start;
    seen[start] = 1;
    var n = 0;
    var sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0;
    var minX = w, maxX = 0, minY = h, maxY = 0;
    while (sp > 0) {
      final p = stack[--sp];
      final y = p ~/ w, x = p - y * w;
      n++;
      sx += x;
      sy += y;
      sxx += x * x;
      syy += y * y;
      sxy += x * y;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      if (x > 0 && seen[p - 1] == 0 && v[p - 1] < threshold) {
        seen[p - 1] = 1;
        stack[sp++] = p - 1;
      }
      if (x < w - 1 && seen[p + 1] == 0 && v[p + 1] < threshold) {
        seen[p + 1] = 1;
        stack[sp++] = p + 1;
      }
      if (y > 0 && seen[p - w] == 0 && v[p - w] < threshold) {
        seen[p - w] = 1;
        stack[sp++] = p - w;
      }
      if (y < h - 1 && seen[p + w] == 0 && v[p + w] < threshold) {
        seen[p + w] = 1;
        stack[sp++] = p + w;
      }
    }
    if (n < minArea || n > maxArea) continue;
    if (minX == 0 || minY == 0 || maxX == w - 1 || maxY == h - 1) continue;
    final bw = maxX - minX + 1, bh = maxY - minY + 1;
    if (math.max(bw, bh) > 5 * math.min(bw, bh)) continue;
    final mx = sx / n, my = sy / n;
    final cxx = sxx / n - mx * mx, cyy = syy / n - my * my;
    final cxy = sxy / n - mx * my;
    final det = cxx * cyy - cxy * cxy;
    if (det <= 0) continue;
    // A filled parallelogram has area = 12 * sqrt(det(cov)).
    final fill = n / (12 * math.sqrt(det));
    if (fill < 0.86 || fill > 1.12) continue;
    final half = (cxx + cyy) / 2;
    final disc = math.sqrt(math.max(0, half * half - det));
    if ((half + disc) > 9 * (half - disc)) continue;
    out.add(_Square(mx, my, n.toDouble()));
  }
}

typedef _Grid = Map<(int, int), _P>;

/// Squares arranged in rows and columns, walking from neighbour to
/// neighbour. Largest grids first.
List<_Grid> _grids(List<_Square> sq) {
  if (sq.length < 6) return const [];
  final used = <int>{};
  final out = <_Grid>[];
  double dist(int i, int j) {
    final dx = sq[i].x - sq[j].x, dy = sq[i].y - sq[j].y;
    return math.sqrt(dx * dx + dy * dy);
  }

  for (var seed = 0; seed < sq.length; seed++) {
    if (used.contains(seed)) continue;
    final side = math.sqrt(sq[seed].area);
    final near = [
      for (var j = 0; j < sq.length; j++)
        if (j != seed &&
            sq[j].area > 0.4 * sq[seed].area &&
            sq[j].area < 2.5 * sq[seed].area &&
            dist(seed, j) < 5 * side)
          j,
    ]..sort((a, b) => dist(seed, a).compareTo(dist(seed, b)));
    final close = near.take(9).toList();
    Map<(int, int), int>? best;
    // Shortest steps first: rows and columns before diagonals.
    final pairs = [
      for (var i = 0; i < close.length; i++)
        for (var j = i + 1; j < close.length; j++) (close[i], close[j]),
    ];
    double length((int, int) p) => dist(seed, p.$1) + dist(seed, p.$2);
    pairs.sort((p, q) => length(p).compareTo(length(q)));
    for (final (a, b) in pairs) {
      var u = _P(sq[a].x - sq[seed].x, sq[a].y - sq[seed].y);
      var v = _P(sq[b].x - sq[seed].x, sq[b].y - sq[seed].y);
      final cross = u.x * v.y - u.y * v.x;
      if (cross.abs() < 0.15 * u.magnitude * v.magnitude) continue;
      // One cell of the grid covers a patch and its border.
      final cell = cross.abs() / sq[seed].area;
      if (cell <= 1 || cell >= 2) continue;
      if (cross < 0) (u, v) = (v, u);
      final nodes = _walk(sq, seed, u, v);
      if (best == null || nodes.length > best.length) best = nodes;
      if (best.length >= 20) break;
    }
    if (best == null || best.length < 6) continue;
    used.addAll(best.values);
    out.add({
      for (final e in best.entries) e.key: _P(sq[e.value].x, sq[e.value].y),
    });
  }
  out.sort((a, b) => b.length.compareTo(a.length));
  return out.take(5).toList();
}

Map<(int, int), int> _walk(List<_Square> sq, int seed, _P u, _P v) {
  final nodes = <(int, int), int>{(0, 0): seed};
  final basis = <int, (_P, _P)>{seed: (u, v)};
  final queue = [(0, 0)];
  for (var head = 0; head < queue.length; head++) {
    final n = queue[head];
    final j = nodes[n]!;
    final (bu, bv) = basis[j]!;
    for (final (di, dj) in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
      final m = (n.$1 + di, n.$2 + dj);
      if (nodes.containsKey(m)) continue;
      final step = _P(di * bu.x + dj * bv.x, di * bu.y + dj * bv.y);
      final at = _P(sq[j].x + step.x, sq[j].y + step.y);
      var k = -1;
      var bd = 0.22 * step.magnitude;
      for (var i = 0; i < sq.length; i++) {
        final dx = sq[i].x - at.x, dy = sq[i].y - at.y;
        if (dx.abs() > bd || dy.abs() > bd) continue;
        final d = math.sqrt(dx * dx + dy * dy);
        if (d <= bd) {
          bd = d;
          k = i;
        }
      }
      if (k < 0 || basis.containsKey(k)) continue;
      final rel = sq[k].area / sq[j].area;
      if (rel <= 0.5 || rel >= 2) continue;
      final s = _P(sq[k].x - sq[j].x, sq[k].y - sq[j].y);
      basis[k] = (
        di != 0 ? _P(s.x / di, s.y / di) : bu,
        dj != 0 ? _P(s.x / dj, s.y / dj) : bv,
      );
      nodes[m] = k;
      queue.add(m);
    }
  }
  return nodes;
}

/// Every way of laying the chart over a grid: four quarter turns, all
/// offsets. The grid is right-handed, so no mirrored placement appears.
List<Homography> _placements(_Grid grid) {
  final keys = grid.keys.toList();
  final minI = keys.map((k) => k.$1).reduce(math.min);
  final maxI = keys.map((k) => k.$1).reduce(math.max);
  final minJ = keys.map((k) => k.$2).reduce(math.min);
  final maxJ = keys.map((k) => k.$2).reduce(math.max);
  if (minI == maxI || minJ == maxJ) return const [];
  final h0 = _ransac(
    [for (final k in keys) _P(k.$1.toDouble(), k.$2.toDouble())],
    [for (final k in keys) grid[k]!],
    3,
  );
  if (h0 == null) return const [];
  final m0 = [h0.h.sublist(0, 3), h0.h.sublist(3, 6), h0.h.sublist(6, 9)];
  const lastCol = ChartSpec.cols - 1, lastRow = ChartSpec.rows - 1;
  final out = <Homography>[];
  for (final r in const [
    [1, 0, 0, 1],
    [-1, 0, 0, -1],
    [0, -1, 1, 0],
    [0, 1, -1, 0],
  ]) {
    final extI = r[0].abs() * lastCol + r[1].abs() * lastRow;
    final extJ = r[2].abs() * lastCol + r[3].abs() * lastRow;
    final shiftI = -(math.min(0, r[0] * lastCol) + math.min(0, r[1] * lastRow));
    final shiftJ = -(math.min(0, r[2] * lastCol) + math.min(0, r[3] * lastRow));
    for (
      var oi = math.min(maxI - extI, minI);
      oi <= math.max(maxI - extI, minI);
      oi++
    ) {
      for (
        var oj = math.min(maxJ - extJ, minJ);
        oj <= math.max(maxJ - extJ, minJ);
        oj++
      ) {
        final t = <List<double>>[
          [r[0] + 0.0, r[1] + 0.0, shiftI + oi + 0.0],
          [r[2] + 0.0, r[3] + 0.0, shiftJ + oj + 0.0],
          [0.0, 0.0, 1.0],
        ];
        final m = mulMat(m0, t);
        out.add(Homography([...m[0], ...m[1], ...m[2]]));
      }
    }
  }
  return out;
}

/// Homography that agrees with most points, then fitted on those.
Homography? _ransac(List<_P> src, List<_P> dst, double tolerance) {
  if (src.length < 4) return null;
  final rnd = math.Random(1);
  List<int> agreeing(Homography h) => [
    for (var i = 0; i < src.length; i++)
      if (h.map(src[i].x, src[i].y).distanceTo(dst[i]) < tolerance) i,
  ];
  Homography? fit(List<int> idx) {
    try {
      final h = Homography.fit(
        [for (final i in idx) src[i]],
        [for (final i in idx) dst[i]],
      );
      return h.h.every((v) => v.isFinite) ? h : null;
    } on StateError {
      return null; // aligned points
    }
  }

  var best = const <int>[];
  final all = List.generate(src.length, (i) => i);
  for (var k = 0; k < 80 && best.length < src.length; k++) {
    final h = fit(k == 0 ? all : ([...all]..shuffle(rnd)).sublist(0, 4));
    if (h == null) continue;
    final a = agreeing(h);
    if (a.length > best.length) best = a;
  }
  if (best.length < 4) return null;
  return fit(best);
}

/// Moves the grid onto the squares actually found near its patches.
Homography _refine(Homography start, List<_Square> sq) {
  var h = start;
  for (var pass = 0; pass < 3; pass++) {
    final at = [
      for (final p in ChartSpec.patches)
        h.map(p.col.toDouble(), p.row.toDouble()),
    ];
    final steps = [for (var i = 0; i < 6; i++) at[i].distanceTo(at[i + 1])]
      ..sort();
    final pitch = (steps[2] + steps[3]) / 2;
    if (!pitch.isFinite) break;
    final src = <_P>[], dst = <_P>[];
    for (final p in ChartSpec.patches) {
      _P? near;
      var bd = 0.25 * pitch;
      for (final s in sq) {
        final d = _P(s.x, s.y).distanceTo(at[p.id - 1]);
        if (d < bd) {
          bd = d;
          near = _P(s.x, s.y);
        }
      }
      if (near == null) continue;
      src.add(_P(p.col.toDouble(), p.row.toDouble()));
      dst.add(near);
    }
    if (src.length < 6) break;
    final n = _ransac(src, dst, math.max(1, 0.06 * pitch));
    if (n == null) break;
    h = n;
  }
  return h;
}

/// Compares the colours under a placement with the chart's.
class _Scorer {
  static const _keep = 23; // of 28: up to 5 patches may be hidden
  final Uint8List px;
  final int w, h;
  final List<Float64List> _lin;

  /// Reference colours, scaled for the least squares.
  static final List<Vec3> _ref = [
    for (final p in ChartSpec.patches) labToXyz(p.lab),
  ];
  static final List<Vec3> _refLab = [for (final p in ChartSpec.patches) p.lab];
  static final List<double> _weight = [
    for (final r in _ref) math.pow(r[1] + 0.05, -0.6).toDouble(),
  ];

  _Scorer(this.px, this.w, this.h, ColorSpace space)
    : _lin = [
        for (var c = 0; c < 3; c++)
          Float64List.fromList([
            for (var i = 0; i < 256; i++) space.trc[c].toLinear(i / 255),
          ]),
      ];

  static final _inside = <(double, double)>[
    for (var a = -3; a <= 3; a++)
      for (var b = -3; b <= 3; b++) (a / 12, b / 12),
  ];

  /// Middle of the white borders on the four sides of a patch.
  static const _around = <(double, double)>[
    (-0.5, -0.2), (-0.5, 0), (-0.5, 0.2), (0.5, -0.2), (0.5, 0), (0.5, 0.2), //
    (-0.2, -0.5), (0, -0.5), (0.2, -0.5), (-0.2, 0.5), (0, 0.5), (0.2, 0.5),
  ];

  /// Median of each channel at some points of a patch, and the spread.
  ({Vec3 median, Vec3 sd})? _read(
    Homography m,
    ChartPatch p,
    List<(double, double)> at,
  ) {
    final v = [<double>[], <double>[], <double>[]];
    for (final (dx, dy) in at) {
      final q = m.map(p.col + dx, p.row + dy);
      if (!(q.x >= 0 && q.y >= 0 && q.x < w - 1 && q.y < h - 1)) continue;
      final o = (q.y.toInt() * w + q.x.toInt()) * 3;
      for (var c = 0; c < 3; c++) {
        v[c].add(_lin[c][px[o + c]]);
      }
    }
    final n = v[0].length;
    if (n < at.length / 3) return null;
    final med = <double>[], sd = <double>[];
    for (final l in v) {
      final mean = l.reduce((a, b) => a + b) / n;
      var s = 0.0;
      for (final x in l) {
        s += (x - mean) * (x - mean);
      }
      sd.add(math.sqrt(s / n));
      l.sort();
      med.add((l[(n - 1) ~/ 2] + l[n ~/ 2]) / 2);
    }
    return (median: med, sd: sd);
  }

  double score(Homography m) {
    if (!m.h.every((v) => v.isFinite)) return 99;
    final ids = <int>[];
    final x = List<Vec3>.filled(28, const [0, 0, 0]);
    final spread = <double>[];
    for (final p in ChartSpec.patches) {
      final c = _read(m, p, _inside), white = _read(m, p, _around);
      if (c == null || white == null) continue;
      ids.add(p.id - 1);
      final wm = white.median;
      x[p.id - 1] = [
        for (var k = 0; k < 3; k++)
          (c.median[k] / math.max(wm[k], 1e-3) * 0.92).clamp(0.0, 1.5),
      ];
      spread.add(
        [for (var k = 0; k < 3; k++) c.sd[k] / (wm[k] + 1e-3)].reduce(math.max),
      );
    }
    if (ids.length < _keep) return 99;
    var keep = ids;
    var errors = <double>[];
    for (var pass = 0; pass < 3; pass++) {
      final a = [
        for (final i in keep) [for (final v in x[i]) v * _weight[i]],
      ];
      final Mat3 mat;
      try {
        mat = [
          for (var r = 0; r < 3; r++)
            leastSquares(a, [
              for (final i in keep) _ref[i][r] * _weight[i],
            ], ridge: 1e-4),
        ];
      } on StateError {
        return 99;
      }
      final e = {
        for (final i in ids)
          i: deltaE2000(
            xyzToLab([for (final v in mulMatVec(mat, x[i])) math.max(0, v)]),
            _refLab[i],
          ),
      };
      keep = ([
        ...ids,
      ]..sort((p, q) => e[p]!.compareTo(e[q]!))).sublist(0, _keep);
      errors = [for (final i in keep) e[i]!];
    }
    spread.sort();
    return errors.reduce((a, b) => a + b) / _keep +
        20 * spread[spread.length ~/ 2];
  }
}
