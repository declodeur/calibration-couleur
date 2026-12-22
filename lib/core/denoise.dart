import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

/// Noise reduction on sensor data, before demosaicing, where the noise is
/// still simple: independent from pixel to pixel, with a known variance.
///
/// The four colours of the Bayer pattern make a half-size image with four
/// channels. A square-root-like transform gives the noise the same strength
/// everywhere, then the channels are turned into one luminance and three
/// colour differences. Small overlapping blocks go through a cosine
/// transform; coefficients that noise alone can explain are removed.

/// Strength of the noise reduction, 0..100 each.
class NoiseSettings {
  final int color, grain, detail;
  const NoiseSettings({this.color = 80, this.grain = 55, this.detail = 60});

  /// Matched to the measured noise; the same values suit any ISO.
  static const auto = NoiseSettings();
  static const off = NoiseSettings(color: 0, grain: 0);

  bool get isAuto => this == auto;
  bool get isOff => color == 0 && grain == 0;

  /// Thresholds, in noise standard deviations.
  double get colorThreshold => 3.2 * color / 80;
  double get grainThreshold => 2.7 * grain / 55;

  /// Threshold factor where the picture has structure.
  double get detailFactor => 1.15 - 0.5 * detail / 100;

  Map<String, dynamic> toJson() => {
    'color': color,
    'grain': grain,
    'detail': detail,
  };
  factory NoiseSettings.fromJson(Map<String, dynamic> j) => NoiseSettings(
    color: (j['color'] as num?)?.toInt() ?? 80,
    grain: (j['grain'] as num?)?.toInt() ?? 55,
    detail: (j['detail'] as num?)?.toInt() ?? 60,
  );

  @override
  bool operator ==(Object other) =>
      other is NoiseSettings &&
      other.color == color &&
      other.grain == grain &&
      other.detail == detail;
  @override
  int get hashCode => Object.hash(color, grain, detail);
}

/// Noise variance of a sensor value v (0..1): shot * v + read.
class NoiseModel {
  final double shot, read;
  const NoiseModel(this.shot, this.read);

  /// Standard deviation at a value.
  double at(double v) => math.sqrt(math.max(0, shot * v + read));
}

/// Measures the noise of each Bayer position from the picture itself, for
/// files that do not state it. Differences between neighbours of the same
/// colour come from noise in most of the picture; their median per
/// brightness step ignores the edges.
List<NoiseModel> estimateNoise(Float32List cfa, int w, int h) {
  const steps = 24;
  final out = <NoiseModel>[];
  for (var k = 0; k < 4; k++) {
    final diffs = List.generate(steps, (_) => <double>[]);
    final step = math.max(1, math.sqrt(w * h / 4 / 120000).floor()) * 2;
    for (var y = (k >> 1); y < h; y += step) {
      for (var x = (k & 1); x + 6 < w; x += step) {
        final o = y * w + x;
        final a = cfa[o], b = cfa[o + 2], c = cfa[o + 4], d = cfa[o + 6];
        final mean = (a + b + c + d) / 4;
        if (mean >= 0.9 || mean < -0.05) continue;
        // Third difference: cancels smooth gradients. Its variance is 20
        // times that of one pixel.
        final e = (a - 3 * b + 3 * c - d).abs();
        final i = (math.sqrt(math.max(0, mean)) * steps).floor();
        diffs[math.min(steps - 1, i)].add(e);
      }
    }
    // Weighted line through (brightness, variance).
    var sw = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0;
    for (var i = 0; i < steps; i++) {
      final l = diffs[i];
      if (l.length < 200) continue;
      l.sort();
      final sd = l[l.length ~/ 2] * 1.4826 / math.sqrt(20);
      final v = sd * sd, u = (i + 0.5) / steps, x = u * u;
      final weight = l.length / (v * v + 1e-14);
      sw += weight;
      sx += weight * x;
      sy += weight * v;
      sxx += weight * x * x;
      sxy += weight * x * v;
    }
    if (sw == 0) {
      out.add(const NoiseModel(1e-4, 1e-6));
      continue;
    }
    final det = sw * sxx - sx * sx;
    var s = det.abs() < 1e-12 * sw * sw ? 0.0 : (sw * sxy - sx * sy) / det;
    var r = (sy - s * sx) / sw;
    if (s < 0) (s, r) = (0, sy / sw);
    if (r < 0) (s, r) = (sxx > 0 ? sxy / sxx : 0, 0);
    out.add(NoiseModel(math.max(s, 1e-7), math.max(r, 1e-9)));
  }
  return out;
}

/// Reduces the noise of a Bayer plane. [models] gives the noise of the four
/// positions of the pattern, in reading order, and [order] the position of
/// red, the two greens and blue. With [workers] > 1 the work is shared
/// between isolates.
Future<Float32List> denoiseCfa(
  Float32List cfa,
  int w,
  int h,
  List<NoiseModel> models,
  List<int> order,
  NoiseSettings settings, {
  int workers = 1,
}) async {
  if (settings.isOff || w < 32 || h < 32) return cfa;
  final job = _Prepared.of(cfa, w, h, models, order, settings);
  final hh = job.h, bands = <(int, int)>[];
  final rows = workers <= 1 ? 256 : (hh / workers).ceil();
  for (var y = 0; y < hh; y += rows) {
    bands.add((y, math.min(hh, y + rows)));
  }
  final out = Float32List.fromList(cfa);
  Future<void> run((int, int) band) async {
    final (y0, y1) = band;
    // Rows the blocks of this band need.
    final top = math.max(0, y0 - 8), bottom = math.min(hh, y1 + 8);
    final part = Float32x4List.sublistView(
      job.data,
      top * job.w,
      bottom * job.w,
    );
    final Float32x4List done;
    if (workers <= 1) {
      done = _denoiseBand(
        part,
        job.w,
        top,
        hh,
        y0,
        y1,
        3,
        job.luma,
        job.chroma,
        job.detail,
      );
    } else {
      final back = await _bandInIsolate(
        TransferableTypedData.fromList([part]),
        (w: job.w, top: top, height: hh, y0: y0, y1: y1),
        (job.luma, job.chroma, job.detail),
      );
      done = Float32x4List.view(back.materialize());
    }
    job.write(done, y0, y1, out, w);
  }

  if (workers <= 1) {
    for (final b in bands) {
      await run(b);
    }
  } else {
    await Future.wait([for (final b in bands) run(b)]);
  }
  return out;
}

// Top level, so that the closure sent to the isolate holds nothing else.
Future<TransferableTypedData> _bandInIsolate(
  TransferableTypedData sent,
  ({int w, int top, int height, int y0, int y1}) b,
  (double, double, double) t,
) => Isolate.run(() {
  final d = Float32x4List.view(sent.materialize());
  final r = _denoiseBand(
    d, b.w, b.top, b.height, b.y0, b.y1, 3, t.$1, t.$2, t.$3, //
  );
  return TransferableTypedData.fromList([r]);
});

/// The plane as a half-size image of (luminance, 3 colour differences) with
/// unit noise.
class _Prepared {
  final Float32x4List data;
  final int w, h;
  final List<NoiseModel> models; // of red, green, green, blue
  final List<int> order;
  final double luma, chroma, detail;
  _Prepared(
    this.data,
    this.w,
    this.h,
    this.models,
    this.order,
    this.luma,
    this.chroma,
    this.detail,
  );

  static const _r2 = math.sqrt1_2;

  static _Prepared of(
    Float32List cfa,
    int w,
    int h,
    List<NoiseModel> models,
    List<int> order,
    NoiseSettings s,
  ) {
    final pw = w ~/ 2, ph = h ~/ 2;
    final data = Float32x4List(pw * ph);
    final m = [for (final o in order) models[o]];
    final inv = [for (final n in m) 1 / n.shot];
    final add = [for (final n in m) 0.375 + n.read / (n.shot * n.shot)];
    final at = [for (final o in order) (o >> 1) * w + (o & 1)];
    double stab(double v, int c) {
      final t = v * inv[c] + add[c];
      return t <= 0 ? 0 : 2 * math.sqrt(t);
    }

    for (var y = 0; y < ph; y++) {
      final base = 2 * y * w;
      for (var x = 0; x < pw; x++) {
        final o = base + 2 * x;
        final r = stab(cfa[o + at[0]], 0), g = stab(cfa[o + at[1]], 1);
        final g2 = stab(cfa[o + at[2]], 2), b = stab(cfa[o + at[3]], 3);
        data[y * pw + x] = Float32x4(
          (r + g + g2 + b) * 0.5,
          (r - g - g2 + b) * 0.5,
          (r - b) * _r2,
          (g - g2) * _r2,
        );
      }
    }
    final p = _Prepared(
      data,
      pw,
      ph,
      m,
      order,
      s.grainThreshold,
      s.colorThreshold,
      s.detailFactor,
    );
    if (s.color > 0) p._coarseColor();
    return p;
  }

  /// Colour blotches are larger than a block: they are removed first on a
  /// quarter-size copy, where a block covers four times more.
  void _coarseColor() {
    final sw = w ~/ 4, sh = h ~/ 4;
    if (sw < 8 || sh < 8) return;
    final small = Float32x4List(sw * sh);
    final k = Float32x4.splat(1 / 16);
    for (var y = 0; y < sh; y++) {
      for (var x = 0; x < sw; x++) {
        var s = Float32x4.zero();
        for (var j = 0; j < 4; j++) {
          final o = (4 * y + j) * w + 4 * x;
          s = s + data[o] + data[o + 1] + data[o + 2] + data[o + 3];
        }
        small[y * sw + x] = s * k;
      }
    }
    final clean = _denoiseBand(small, sw, 0, sh, 0, sh, 2, 0, chroma / 4, 1);
    // What was removed, only for the two real colour differences.
    final keep = Float32x4(0, 1, 1, 0);
    for (var i = 0; i < clean.length; i++) {
      clean[i] = (clean[i] - small[i]) * keep;
    }
    for (var y = 0; y < h; y++) {
      final v = ((y + 0.5) / 4 - 0.5).clamp(0.0, sh - 1.0);
      final y0 = math.min(sh - 2, v.floor());
      final fy = Float32x4.splat(v - y0);
      for (var x = 0; x < w; x++) {
        final u = ((x + 0.5) / 4 - 0.5).clamp(0.0, sw - 1.0);
        final x0 = math.min(sw - 2, u.floor());
        final fx = Float32x4.splat(u - x0);
        final o = y0 * sw + x0;
        final a = clean[o] + (clean[o + 1] - clean[o]) * fx;
        final b = clean[o + sw] + (clean[o + sw + 1] - clean[o + sw]) * fx;
        data[y * w + x] = data[y * w + x] + a + (b - a) * fy;
      }
    }
  }

  /// Back to sensor values, rows [y0]..[y1] of the half-size image.
  void write(Float32x4List d, int y0, int y1, Float32List out, int cw) {
    final s = [for (final n in models) n.shot];
    final sub = [for (final n in models) 0.125 + n.read / (n.shot * n.shot)];
    final at = [for (final o in order) (o >> 1) * cw + (o & 1)];
    double back(double v, int c) {
      final t = v < 0.01 ? 0.01 : v;
      return s[c] * (t * t * 0.25 - sub[c]);
    }

    for (var y = y0; y < y1; y++) {
      for (var x = 0; x < w; x++) {
        final v = d[(y - y0) * w + x];
        final o = 2 * y * cw + 2 * x;
        final p = v.x * 0.5, q = v.y * 0.5, e = v.z * _r2, f = v.w * _r2;
        out[o + at[0]] = back(p + q + e, 0);
        out[o + at[1]] = back(p - q + f, 1);
        out[o + at[2]] = back(p - q - f, 2);
        out[o + at[3]] = back(p + q - e, 3);
      }
    }
  }
}

/// Block transform noise reduction of rows [y0]..[y1] of an image of
/// [height] rows, of which [src] holds those from [top]. The four channels
/// are processed together, one per lane.
Float32x4List _denoiseBand(
  Float32x4List src,
  int w,
  int top,
  int height,
  int y0,
  int y1,
  int stride,
  double luma,
  double chroma,
  double detail,
) {
  final acc = Float32x4List(w * (y1 - y0)), sum = Float32x4List(w * (y1 - y0));
  final b = Float32x4List(64);
  final flat = Float32x4(luma, chroma, chroma, chroma);
  final fine = flat.scale(detail);
  final zero = Float32x4.zero(), one = Float32x4.splat(1);
  final eighth = Float32x4.splat(0.125);

  // Blocks start on multiples of the stride over the whole image, so bands
  // join exactly; pixels past the edges are mirrored.
  int mirror(int i, int n) => i < 0 ? -i : (i >= n ? 2 * n - 2 - i : i);
  final cols = Int32List(8), rows = Int32List(8);
  var by = -7;
  while (by % stride != 0) {
    by++;
  }
  final firstX = by;
  while (by + 7 < y0) {
    by += stride;
  }
  for (; by < y1; by += stride) {
    for (var i = 0; i < 8; i++) {
      rows[i] = (mirror(by + i, height) - top) * w;
    }
    for (var bx = firstX; bx < w; bx += stride) {
      final inside = bx >= 0 && bx + 8 <= w;
      if (!inside) {
        for (var i = 0; i < 8; i++) {
          cols[i] = mirror(bx + i, w);
        }
      }
      for (var i = 0; i < 8; i++) {
        final r = rows[i], o = i * 8;
        if (inside) {
          for (var j = 0; j < 8; j++) {
            b[o + j] = src[r + bx + j];
          }
        } else {
          for (var j = 0; j < 8; j++) {
            b[o + j] = src[r + cols[j]];
          }
        }
      }
      for (var i = 0; i < 64; i += 8) {
        _dct8(b, i, 1);
      }
      for (var i = 0; i < 8; i++) {
        _dct8(b, i, 8);
      }
      // How many coefficients rise above the noise? Several in the
      // luminance mean an edge or a texture, treated more gently.
      var count = one;
      for (var i = 1; i < 64; i++) {
        count = count + b[i].abs().greaterThan(flat).select(one, zero);
      }
      final Float32x4 threshold = count.x >= 4 ? fine : flat;
      count = one;
      for (var i = 1; i < 64; i++) {
        final keep = b[i].abs().greaterThan(threshold);
        b[i] = keep.select(b[i], zero);
        count = count + keep.select(one, zero);
      }
      final weight = one / count;
      if (count.x == 1 && count.y == 1 && count.z == 1 && count.w == 1) {
        b.fillRange(0, 64, b[0] * eighth);
      } else {
        for (var i = 0; i < 8; i++) {
          _idct8(b, i, 8);
        }
        for (var i = 0; i < 64; i += 8) {
          _idct8(b, i, 1);
        }
      }
      final x0 = math.max(0, bx), x1 = math.min(w, bx + 8);
      final from = math.max(by, y0), to = math.min(by + 8, y1);
      for (var y = from; y < to; y++) {
        final o = (y - y0) * w, p = (y - by) * 8 - bx;
        for (var x = x0; x < x1; x++) {
          acc[o + x] = acc[o + x] + b[p + x] * weight;
          sum[o + x] = sum[o + x] + weight;
        }
      }
    }
  }
  for (var i = 0; i < acc.length; i++) {
    acc[i] = acc[i] / sum[i];
  }
  return acc;
}

// Orthonormal 8-point cosine transform: c[k] = cos(k pi / 16) / 2.
final _c1 = Float32x4.splat(math.cos(math.pi / 16) / 2);
final _c2 = Float32x4.splat(math.cos(2 * math.pi / 16) / 2);
final _c3 = Float32x4.splat(math.cos(3 * math.pi / 16) / 2);
final _c4 = Float32x4.splat(math.cos(4 * math.pi / 16) / 2);
final _c5 = Float32x4.splat(math.cos(5 * math.pi / 16) / 2);
final _c6 = Float32x4.splat(math.cos(6 * math.pi / 16) / 2);
final _c7 = Float32x4.splat(math.cos(7 * math.pi / 16) / 2);

@pragma('vm:prefer-inline')
void _dct8(Float32x4List b, int o, int s) {
  final x0 = b[o], x1 = b[o + s], x2 = b[o + 2 * s], x3 = b[o + 3 * s];
  final x4 = b[o + 4 * s], x5 = b[o + 5 * s];
  final x6 = b[o + 6 * s], x7 = b[o + 7 * s];
  final a0 = x0 + x7, a1 = x1 + x6, a2 = x2 + x5, a3 = x3 + x4;
  final d0 = x0 - x7, d1 = x1 - x6, d2 = x2 - x5, d3 = x3 - x4;
  final e0 = a0 + a3, e1 = a1 + a2, f0 = a0 - a3, f1 = a1 - a2;
  b[o] = (e0 + e1) * _c4;
  b[o + 4 * s] = (e0 - e1) * _c4;
  b[o + 2 * s] = f0 * _c2 + f1 * _c6;
  b[o + 6 * s] = f0 * _c6 - f1 * _c2;
  b[o + s] = d0 * _c1 + d1 * _c3 + d2 * _c5 + d3 * _c7;
  b[o + 3 * s] = d0 * _c3 - d1 * _c7 - d2 * _c1 - d3 * _c5;
  b[o + 5 * s] = d0 * _c5 - d1 * _c1 + d2 * _c7 + d3 * _c3;
  b[o + 7 * s] = d0 * _c7 - d1 * _c5 + d2 * _c3 - d3 * _c1;
}

@pragma('vm:prefer-inline')
void _idct8(Float32x4List b, int o, int s) {
  final y0 = b[o], y1 = b[o + s], y2 = b[o + 2 * s], y3 = b[o + 3 * s];
  final y4 = b[o + 4 * s], y5 = b[o + 5 * s];
  final y6 = b[o + 6 * s], y7 = b[o + 7 * s];
  final p = (y0 + y4) * _c4, q = (y0 - y4) * _c4;
  final u = y2 * _c2 + y6 * _c6, v = y2 * _c6 - y6 * _c2;
  final a0 = p + u, a3 = p - u, a1 = q + v, a2 = q - v;
  final d0 = y1 * _c1 + y3 * _c3 + y5 * _c5 + y7 * _c7;
  final d1 = y1 * _c3 - y3 * _c7 - y5 * _c1 - y7 * _c5;
  final d2 = y1 * _c5 - y3 * _c1 + y5 * _c7 + y7 * _c3;
  final d3 = y1 * _c7 - y3 * _c5 + y5 * _c3 - y7 * _c1;
  b[o] = a0 + d0;
  b[o + 7 * s] = a0 - d0;
  b[o + s] = a1 + d1;
  b[o + 6 * s] = a1 - d1;
  b[o + 2 * s] = a2 + d2;
  b[o + 5 * s] = a2 - d2;
  b[o + 3 * s] = a3 + d3;
  b[o + 4 * s] = a3 - d3;
}
