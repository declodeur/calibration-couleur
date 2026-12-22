import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'chart.dart';
import 'color_space.dart';
import 'linalg.dart';

/// Where the chart is in an image: maps chart grid coordinates (column 0..6,
/// row 0..3, patch centres at integer positions) to full-resolution pixels.
class ChartLocation {
  final Homography gridToImage;
  const ChartLocation(this.gridToImage);

  /// Locates the chart from the centres of the four corner patches
  /// (1 = top left, 7 = top right, 22 = bottom left, 28 = bottom right).
  factory ChartLocation.fromCorners(math.Point<double> p1,
      math.Point<double> p7, math.Point<double> p22, math.Point<double> p28) {
    return ChartLocation(Homography.fit(const [
      math.Point(0, 0),
      math.Point(6, 0),
      math.Point(0, 3),
      math.Point(6, 3),
    ], [
      p1,
      p7,
      p22,
      p28
    ]));
  }

  math.Point<double> center(ChartPatch p) =>
      gridToImage.map(p.col.toDouble(), p.row.toDouble());

  /// Corners of a patch's sampling area (fraction of the patch pitch).
  List<math.Point<double>> patchQuad(ChartPatch p, [double half = 0.25]) => [
        gridToImage.map(p.col - half, p.row - half),
        gridToImage.map(p.col + half, p.row - half),
        gridToImage.map(p.col + half, p.row + half),
        gridToImage.map(p.col - half, p.row + half),
      ];

  List<math.Point<double>> get cornerCenters => [
        gridToImage.map(0, 0),
        gridToImage.map(6, 0),
        gridToImage.map(0, 3),
        gridToImage.map(6, 3),
      ];

  Map<String, dynamic> toJson() => {'gridToImage': gridToImage.toJson()};
}

/// Light received at a point of the chart, read on the white border between
/// two patches (linear RGB, chart grid coordinates).
class BorderSample {
  final double col, row;
  final Vec3 linear;
  const BorderSample(this.col, this.row, this.linear);
}

/// Measured colour of each patch, encoded 0..1 values in the image's space.
class PatchSamples {
  final List<Vec3> rgb; // index = patch id - 1
  final List<double> noise; // std dev of the samples, 0..1
  final List<bool> clipped;

  /// White borders between the patches, to measure uneven light.
  final List<BorderSample> borders;

  /// Width of the patch edges, as a share of the patch pitch (0 = sharp),
  /// and the pitch in pixels.
  final double edgeWidth, pitch;
  PatchSamples(this.rgb, this.noise, this.clipped,
      {this.borders = const [], this.edgeWidth = 0, this.pitch = 100});
}

/// Reads one pixel at a time as encoded values (0..1).
class PixelSource {
  final int width, height;
  final double clipLevel; // encoded value from which a channel is saturated
  final void Function(int x, int y, List<double> out) read;
  PixelSource(this.width, this.height, this.clipLevel, this.read);

  factory PixelSource.image(img.Image im) {
    final px = im.getBytes(order: img.ChannelOrder.rgb), w = im.width;
    return PixelSource(im.width, im.height, 0.994, (x, y, out) {
      final o = (y * w + x) * 3;
      out[0] = px[o] / 255;
      out[1] = px[o + 1] / 255;
      out[2] = px[o + 2] / 255;
    });
  }
}

/// Samples the central part of each patch with a trimmed mean.
PatchSamples samplePatches(PixelSource im, ChartLocation loc,
    {double half = 0.25, ColorSpace? space}) {
  final rgb = <Vec3>[];
  final noise = <double>[];
  final clipped = <bool>[];
  final w = im.width, h = im.height;
  final px = List<double>.filled(3, 0);
  for (final p in ChartSpec.patches) {
    // Number of samples per side, about one per pixel, capped.
    final c = loc.center(p);
    final e = loc.gridToImage.map(p.col + half, p.row.toDouble());
    final side = (2 * c.distanceTo(e)).clamp(4, 60).round();
    final ch = [<double>[], <double>[], <double>[]];
    for (var a = 0; a < side; a++) {
      for (var b = 0; b < side; b++) {
        final gx = p.col - half + 2 * half * (a + 0.5) / side;
        final gy = p.row - half + 2 * half * (b + 0.5) / side;
        final q = loc.gridToImage.map(gx, gy);
        final x = q.x.floor(), y = q.y.floor();
        if (x < 0 || y < 0 || x >= w || y >= h) continue;
        im.read(x, y, px);
        ch[0].add(px[0]);
        ch[1].add(px[1]);
        ch[2].add(px[2]);
      }
    }
    if (ch[0].length < 4) {
      throw StateError('La mire sort de l\'image (patch ${p.id})');
    }
    final mean = <double>[];
    var sd = 0.0;
    var clip = false;
    for (final list in ch) {
      list.sort();
      final cut = list.length ~/ 10;
      final kept = list.sublist(cut, list.length - cut);
      final m = kept.reduce((s, v) => s + v) / kept.length;
      mean.add(m);
      var v = 0.0;
      for (final k in kept) {
        v += (k - m) * (k - m);
      }
      sd = math.max(sd, math.sqrt(v / kept.length));
      if (m >= im.clipLevel) clip = true;
    }
    rgb.add(mean);
    noise.add(sd);
    clipped.add(clip);
  }
  if (space == null) return PatchSamples(rgb, noise, clipped);

  // The white borders and the sharpness of the patch edges.
  Vec3? linearAt(double gx, double gy) {
    final q = loc.gridToImage.map(gx, gy);
    if (!(q.x >= 0 && q.y >= 0 && q.x < w && q.y < h)) return null;
    im.read(q.x.toInt(), q.y.toInt(), px);
    return [for (var c = 0; c < 3; c++) space.trc[c].toLinear(px[c])];
  }

  final pitch = _pitch(loc);
  final borders = <BorderSample>[];
  void border(double col, double row, double hx, double hy) {
    final ch = [<double>[], <double>[], <double>[]];
    const n = 24;
    for (var i = 0; i < n; i++) {
      for (var j = -1; j <= 1; j++) {
        final t = 2 * (i + 0.5) / n - 1;
        final v = hx > hy
            ? linearAt(col + t * hx, row + j * hy * 0.8)
            : linearAt(col + j * hx * 0.8, row + t * hy);
        if (v == null) continue;
        for (var c = 0; c < 3; c++) {
          ch[c].add(v[c]);
        }
      }
    }
    if (ch[0].length < 12) return;
    borders.add(BorderSample(col, row, [
      for (final l in ch)
        () {
          l.sort();
          final cut = l.length ~/ 10;
          final k = l.sublist(cut, l.length - cut);
          return k.reduce((a, b) => a + b) / k.length;
        }(),
    ]));
  }

  for (var r = 0; r < ChartSpec.rows; r++) {
    for (var c = 0; c < ChartSpec.cols; c++) {
      if (c + 1 < ChartSpec.cols) border(c + 0.5, r.toDouble(), 0.02, 0.3);
      if (r + 1 < ChartSpec.rows) border(c.toDouble(), r + 0.5, 0.3, 0.02);
    }
  }
  return PatchSamples(rgb, noise, clipped,
      borders: borders, edgeWidth: _edgeWidth(linearAt, pitch), pitch: pitch);
}

/// Mean distance between neighbouring patch centres, in pixels.
double _pitch(ChartLocation loc) {
  final c = loc.cornerCenters;
  return (c[0].distanceTo(c[1]) +
          c[2].distanceTo(c[3]) +
          2 * (c[0].distanceTo(c[2]) + c[1].distanceTo(c[3]))) /
      24;
}

/// Median 10-90 % width of the edges between dark patches and their white
/// border, as a share of the pitch.
double _edgeWidth(Vec3? Function(double, double) at, double pitch) {
  final widths = <double>[];
  for (final p in ChartSpec.patches.where((p) => p.lab[0] < 55)) {
    for (final side in const [-1, 1]) {
      const n = 60, from = 0.30, to = 0.50;
      final v = <double>[];
      for (var i = 0; i < n; i++) {
        var s = 0.0;
        for (var k = -3; k <= 3; k++) {
          final x =
              at(p.col + side * (from + (to - from) * i / (n - 1)), p.row + k / 12);
          if (x == null) return 0;
          s += x[1];
        }
        v.add(s);
      }
      final lo = v.first, hi = v.last;
      if (hi < lo * 1.6) continue;
      double cross(double share) {
        final t = lo + share * (hi - lo);
        final i = v.indexWhere((x) => x >= t);
        return (i < 0 ? n - 1 : i) * (to - from) / (n - 1);
      }

      widths.add(cross(0.9) - cross(0.1));
    }
  }
  if (widths.isEmpty) return 0;
  widths.sort();
  return widths[widths.length ~/ 2];
}

class _Blob {
  final double x, y, area;
  _Blob(this.x, this.y, this.area);
  double get size => math.sqrt(area);
}

/// Candidate chart positions found by [detectChartCandidates]; the caller
/// picks the one whose colours best match the reference (see calibration).
class DetectionResult {
  final List<ChartLocation> candidates;
  final int blobCount;
  DetectionResult(this.candidates, this.blobCount);
}

/// Finds square uniform patches arranged on a 7 x 4 grid.
///
/// Returns every plausible placement (0/90/180/270 degree rotations and grid
/// offsets); colours decide between them.
DetectionResult detectChartCandidates(img.Image full, {int maxSide = 1400}) {
  final scale = math.min(1.0, maxSide / math.max(full.width, full.height));
  final im = scale < 1
      ? shrink(full, (full.width * scale).round(), (full.height * scale).round())
      : full;
  final w = im.width, h = im.height;
  final src = im.getBytes(order: img.ChannelOrder.rgb);

  // 1. Smooth (box blur) to remove paper texture and noise.
  final radius = math.max(1, (math.max(w, h) / 500).round());
  final blurred = _boxBlur(src, w, h, radius);

  // 2. Gradient magnitude.
  final grad = Uint8List(w * h);
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      var g = 0;
      final o = (y * w + x) * 3;
      for (var c = 0; c < 3; c++) {
        final dx = (blurred[o + 3 + c] - blurred[o - 3 + c]).abs();
        final dy = (blurred[o + 3 * w + c] - blurred[o - 3 * w + c]).abs();
        g = math.max(g, dx + dy);
      }
      grad[y * w + x] = math.min(255, g);
    }
  }
  final hist = List<int>.filled(256, 0);
  for (final g in grad) {
    hist[g]++;
  }
  var acc = 0, median = 0;
  for (var i = 0; i < 256; i++) {
    acc += hist[i];
    if (acc >= grad.length / 2) {
      median = i;
      break;
    }
  }

  final blobs = <_Blob>[];
  // Try a few thresholds: a strict one separates soft edges, a loose one
  // keeps textured patches whole.
  for (final t in {math.max(4, median * 2), math.max(6, median * 3), math.max(10, median * 5)}) {
    blobs.addAll(_squareBlobs(grad, blurred, w, h, t));
  }
  final merged = _dedupe(blobs);

  final candidates = <ChartLocation>[];
  for (final grid in _labelGrids(merged)) {
    for (final loc in _placements(grid)) {
      // Back to full-resolution coordinates.
      final hm = loc.gridToImage.h;
      final s = 1 / scale;
      candidates.add(ChartLocation(Homography([
        hm[0] * s, hm[1] * s, hm[2] * s,
        hm[3] * s, hm[4] * s, hm[5] * s,
        hm[6], hm[7], hm[8],
      ])));
    }
  }
  return DetectionResult(candidates, merged.length);
}

/// Exact area average of an RGB image (8 or 16 bits) to a smaller size: each
/// source pixel counts for the part of it that a destination pixel covers.
img.Image shrink(img.Image src, int width, int height) {
  final w = src.width, h = src.height;
  assert(width <= w && height <= h);
  if (src.numChannels != 3) src = src.convert(numChannels: 3);
  final is16 = src.format == img.Format.uint16;
  final out = img.Image(
      width: width,
      height: height,
      format: is16 ? img.Format.uint16 : img.Format.uint8);
  final List<int> a =
      is16 ? src.buffer.asUint16List() : src.buffer.asUint8List();
  final List<int> d =
      is16 ? out.buffer.asUint16List() : out.buffer.asUint8List();
  final kx = width / w, ky = height / h;
  // Each source column goes to one or two destination columns.
  final to = Int32List(w), part = Float32List(w);
  for (var x = 0; x < w; x++) {
    final i = math.min(width - 1, (x * kx).floor());
    to[x] = i;
    final end = (x + 1) * kx;
    part[x] = end <= i + 1 || i + 1 >= width ? 1 : (i + 1 - x * kx) / kx;
  }
  final row = Float32List(width * 3 + 3), acc = Float32List(width * 3);
  final norm = kx * ky;
  void flush(int y) {
    final o = y * width * 3;
    for (var i = 0; i < width * 3; i++) {
      d[o + i] = (acc[i] * norm + 0.5).toInt();
    }
    acc.fillRange(0, acc.length, 0);
  }

  var j = 0;
  for (var y = 0; y < h; y++) {
    row.fillRange(0, row.length, 0);
    var o = y * w * 3;
    for (var x = 0; x < w; x++, o += 3) {
      final i = to[x] * 3;
      final f = part[x], g = 1 - f;
      row[i] += a[o] * f;
      row[i + 1] += a[o + 1] * f;
      row[i + 2] += a[o + 2] * f;
      if (g > 0) {
        row[i + 3] += a[o] * g;
        row[i + 4] += a[o + 1] * g;
        row[i + 5] += a[o + 2] * g;
      }
    }
    final end = (y + 1) * ky;
    final f = end <= j + 1 || j + 1 >= height ? 1.0 : (j + 1 - y * ky) / ky;
    for (var i = 0; i < acc.length; i++) {
      acc[i] += row[i] * f;
    }
    if (end >= j + 1 - 1e-9 && j + 1 < height) {
      flush(j++);
      if (f < 1) {
        for (var i = 0; i < acc.length; i++) {
          acc[i] = row[i] * (1 - f);
        }
      }
    }
  }
  flush(j);
  return out;
}

int _mini(int a, int b) => a < b ? a : b;
int _maxi(int a, int b) => a > b ? a : b;

Uint8List _boxBlur(Uint8List src, int w, int h, int r) {
  final tmp = Uint8List(src.length);
  final out = Uint8List(src.length);
  final n = 2 * r + 1;
  for (var y = 0; y < h; y++) {
    for (var c = 0; c < 3; c++) {
      var s = 0;
      for (var k = -r; k <= r; k++) {
        s += src[(y * w + k.clamp(0, w - 1)) * 3 + c];
      }
      for (var x = 0; x < w; x++) {
        tmp[(y * w + x) * 3 + c] = s ~/ n;
        s += src[(y * w + _mini(w - 1, x + r + 1)) * 3 + c] -
            src[(y * w + _maxi(0, x - r)) * 3 + c];
      }
    }
  }
  for (var x = 0; x < w; x++) {
    for (var c = 0; c < 3; c++) {
      var s = 0;
      for (var k = -r; k <= r; k++) {
        s += tmp[(k.clamp(0, h - 1) * w + x) * 3 + c];
      }
      for (var y = 0; y < h; y++) {
        out[(y * w + x) * 3 + c] = s ~/ n;
        s += tmp[(_mini(h - 1, y + r + 1) * w + x) * 3 + c] -
            tmp[(_maxi(0, y - r) * w + x) * 3 + c];
      }
    }
  }
  return out;
}

/// Connected regions of low gradient that look like filled squares.
List<_Blob> _squareBlobs(
    Uint8List grad, Uint8List rgb, int w, int h, int threshold) {
  final label = Int32List(w * h);
  final stack = Int32List(w * h);
  final minArea = math.max(64, (w * h) / 20000);
  final maxArea = (w * h) / 20;
  final out = <_Blob>[];
  var next = 0;
  for (var start = 0; start < w * h; start++) {
    if (label[start] != 0 || grad[start] >= threshold) continue;
    next++;
    var sp = 0;
    stack[sp++] = start;
    label[start] = next;
    var n = 0;
    var sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0;
    var minX = w, maxX = 0, minY = h, maxY = 0;
    while (sp > 0) {
      final p = stack[--sp];
      final x = p % w, y = p ~/ w;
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
      if (x > 0 && label[p - 1] == 0 && grad[p - 1] < threshold) {
        label[p - 1] = next;
        stack[sp++] = p - 1;
      }
      if (x < w - 1 && label[p + 1] == 0 && grad[p + 1] < threshold) {
        label[p + 1] = next;
        stack[sp++] = p + 1;
      }
      if (y > 0 && label[p - w] == 0 && grad[p - w] < threshold) {
        label[p - w] = next;
        stack[sp++] = p - w;
      }
      if (y < h - 1 && label[p + w] == 0 && grad[p + w] < threshold) {
        label[p + w] = next;
        stack[sp++] = p + w;
      }
    }
    if (n < minArea || n > maxArea) continue;
    if (minX == 0 || minY == 0 || maxX == w - 1 || maxY == h - 1) continue;
    final mx = sx / n, my = sy / n;
    final cxx = sxx / n - mx * mx, cyy = syy / n - my * my;
    final cxy = sxy / n - mx * my;
    final det = cxx * cyy - cxy * cxy;
    if (det <= 0) continue;
    // A filled square has area = 12 * sqrt(det(cov)); holes or ragged
    // outlines give less.
    final fill = n / (12 * math.sqrt(det));
    final tr = cxx + cyy;
    final disc = math.sqrt(math.max(0, tr * tr / 4 - det));
    final elong = (tr / 2 + disc) / math.max(1e-9, tr / 2 - disc);
    if (fill < 0.85 || fill > 1.15 || elong > 4) continue;
    out.add(_Blob(mx, my, n.toDouble()));
  }
  return out;
}

List<_Blob> _dedupe(List<_Blob> blobs) {
  blobs.sort((a, b) => b.area.compareTo(a.area));
  final kept = <_Blob>[];
  for (final b in blobs) {
    if (kept.any((k) =>
        math.sqrt((k.x - b.x) * (k.x - b.x) + (k.y - b.y) * (k.y - b.y)) <
        0.4 * k.size)) {
      continue;
    }
    kept.add(b);
  }
  return kept;
}

class _Node {
  final _Blob blob;
  final int i, j;
  _Node(this.blob, this.i, this.j);
}

typedef _Vec = math.Point<double>;

/// Groups blobs into grids by walking from neighbour to neighbour.
List<List<_Node>> _labelGrids(List<_Blob> blobs) {
  final grids = <List<_Node>>[];
  final used = <_Blob>{};
  final order = [...blobs]..sort((a, b) => b.area.compareTo(a.area));
  for (final seed in order) {
    if (used.contains(seed)) continue;
    // Similar-sized blobs only.
    final peers = blobs
        .where((b) => b.area > seed.area * 0.4 && b.area < seed.area * 2.5)
        .toList();
    _Blob? nearest(_Vec at, double tol, Set<_Blob> exclude) {
      _Blob? best;
      var bd = tol;
      for (final b in peers) {
        if (exclude.contains(b)) continue;
        final d = math.sqrt((b.x - at.x) * (b.x - at.x) + (b.y - at.y) * (b.y - at.y));
        if (d < bd) {
          bd = d;
          best = b;
        }
      }
      return best;
    }

    // Local basis from the seed's two closest, roughly perpendicular,
    // neighbours.
    final near = peers.where((b) => b != seed).toList()
      ..sort((a, b) => _dist(a, seed).compareTo(_dist(b, seed)));
    if (near.isEmpty) continue;
    final n0 = near.first;
    if (_dist(n0, seed) > 2.2 * seed.size) continue;
    final u = _Vec(n0.x - seed.x, n0.y - seed.y);
    _Vec? v;
    for (final b in near.skip(1).take(6)) {
      final d = _Vec(b.x - seed.x, b.y - seed.y);
      final cos = (d.x * u.x + d.y * u.y) / (d.magnitude * u.magnitude);
      if (cos.abs() < 0.5 && d.magnitude < 1.8 * u.magnitude && d.magnitude > 0.55 * u.magnitude) {
        v = d;
        break;
      }
    }
    v ??= _Vec(-u.y, u.x); // assume square pitch

    final nodes = <_Node>[_Node(seed, 0, 0)];
    final basis = <_Blob, (_Vec, _Vec)>{seed: (u, v)};
    final pos = <(int, int)>{(0, 0)};
    final inGrid = <_Blob>{seed};
    final queue = [nodes.first];
    while (queue.isNotEmpty) {
      final n = queue.removeLast();
      final (bu, bv) = basis[n.blob]!;
      for (final (di, dj) in const [(1, 0), (-1, 0), (0, 1), (0, -1), (2, 0), (-2, 0), (0, 2), (0, -2)]) {
        final ni = n.i + di, nj = n.j + dj;
        if (pos.contains((ni, nj))) continue;
        final at = _Vec(n.blob.x + di * bu.x + dj * bv.x,
            n.blob.y + di * bu.y + dj * bv.y);
        final tol = 0.3 * math.min(bu.magnitude, bv.magnitude);
        final b = nearest(at, tol, inGrid);
        if (b == null) continue;
        final step = _Vec((b.x - n.blob.x), (b.y - n.blob.y));
        final k = (di.abs() + dj.abs()).toDouble();
        final nu = di != 0 ? _Vec(step.x / di, step.y / di) : bu;
        final nv = dj != 0 ? _Vec(step.x / dj, step.y / dj) : bv;
        if (k > 0) {
          basis[b] = (nu, nv);
        }
        final node = _Node(b, ni, nj);
        nodes.add(node);
        pos.add((ni, nj));
        inGrid.add(b);
        queue.add(node);
      }
    }
    if (nodes.length >= 8) {
      used.addAll(inGrid);
      grids.add(nodes);
    }
  }
  grids.sort((a, b) => b.length.compareTo(a.length));
  return grids.take(3).toList();
}

double _dist(_Blob a, _Blob b) =>
    math.sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y));

/// All ways of laying the 7 x 4 chart over a labelled grid, keeping only
/// non-mirrored placements.
List<ChartLocation> _placements(List<_Node> nodes) {
  final minI = nodes.map((n) => n.i).reduce(math.min);
  final maxI = nodes.map((n) => n.i).reduce(math.max);
  final minJ = nodes.map((n) => n.j).reduce(math.min);
  final maxJ = nodes.map((n) => n.j).reduce(math.max);

  final src = [for (final n in nodes) math.Point<double>(n.i.toDouble(), n.j.toDouble())];
  final dst = [for (final n in nodes) math.Point<double>(n.blob.x, n.blob.y)];
  // labelled grid (i, j) -> image
  final Homography lab;
  try {
    lab = Homography.fit(src, dst);
  } catch (_) {
    return const [];
  }

  final out = <ChartLocation>[];
  // chart (col, row) -> labelled (i, j) = A * (col, row) + t, with A one of
  // the 8 signed axis permutations.
  const perms = [
    [1, 0, 0, 1], [-1, 0, 0, -1], [1, 0, 0, -1], [-1, 0, 0, 1],
    [0, 1, 1, 0], [0, -1, -1, 0], [0, 1, -1, 0], [0, -1, 1, 0],
  ];
  for (final a in perms) {
    // Extent of the chart in (i, j) under this permutation.
    final extI = a[0] != 0 ? ChartSpec.cols : ChartSpec.rows;
    final extJ = a[2] != 0 ? ChartSpec.cols : ChartSpec.rows;
    // The grid found can be larger than the chart (its reflection on a
    // shelf, a neighbouring grid of squares): then try every 7 x 4 window
    // inside it; colours choose.
    final loI = math.min(maxI - extI + 1, minI), hiI = math.max(maxI - extI + 1, minI);
    final loJ = math.min(maxJ - extJ + 1, minJ), hiJ = math.max(maxJ - extJ + 1, minJ);
    for (var oi = loI; oi <= hiI; oi++) {
      for (var oj = loJ; oj <= hiJ; oj++) {
        // Map chart corners into (i, j), then into the image.
        math.Point<double> ij(double col, double row) {
          final i = a[0] * col + a[1] * row;
          final j = a[2] * col + a[3] * row;
          // shift so the chart's (i, j) range starts at (oi, oj)
          final iMin = math.min(0, a[0] * (ChartSpec.cols - 1)) +
              math.min(0, a[1] * (ChartSpec.rows - 1));
          final jMin = math.min(0, a[2] * (ChartSpec.cols - 1)) +
              math.min(0, a[3] * (ChartSpec.rows - 1));
          return math.Point(i - iMin + oi, j - jMin + oj);
        }

        final corners = [
          for (final (c, r) in const [(0.0, 0.0), (6.0, 0.0), (0.0, 3.0), (6.0, 3.0)])
            () {
              final q = ij(c, r);
              return lab.map(q.x, q.y);
            }()
        ];
        // Reject mirrored placements: in the image (y down) the chart's
        // column axis turned onto its row axis must be clockwise.
        final ux = corners[1].x - corners[0].x, uy = corners[1].y - corners[0].y;
        final vx = corners[2].x - corners[0].x, vy = corners[2].y - corners[0].y;
        if (ux * vy - uy * vx <= 0) continue;
        try {
          out.add(ChartLocation.fromCorners(
              corners[0], corners[1], corners[2], corners[3]));
        } on StateError {
          // Corners on one line: not a chart, try the next placement.
        }
      }
    }
  }
  return out;
}
