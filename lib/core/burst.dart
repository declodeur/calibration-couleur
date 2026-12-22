import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'denoise.dart';
import 'dng.dart';
import 'tiff.dart';

/// Merges a burst of RAW pictures into the first one, a DNG file.
///
/// The other frames are plain 16-bit sensor values, same size, one file each.
/// Every small area of a frame is first moved to where it is in the first
/// picture (the hand shakes), then averaged with it, unless it differs by more
/// than the noise: something that moved keeps the first picture only.
///
/// Returns the DNG with the merged pixels, everything else unchanged.
Future<Uint8List> mergeBurst(String dngPath, List<String> frames,
    {int workers = 1}) async {
  final bytes = await File(dngPath).readAsBytes();
  final target = _Target.of(bytes);
  final w = target.width, h = target.height;
  final sensor = readDng(bytes);
  final range = target.white - target.black;
  final noise = (
    shot: _mean(sensor.noise, (n) => n.shot) * range,
    read: _mean(sensor.noise, (n) => n.read) * range * range,
  );
  final black = target.black;

  final matches = <_Match>[];
  for (var i = 0; i < frames.length; i += math.max(1, workers)) {
    final group = frames.skip(i).take(math.max(1, workers));
    matches.addAll(await Future.wait([
      for (final f in group)
        workers <= 1
            ? Future(() => _match(dngPath, f, black, noise))
            : _matchInIsolate(dngPath, f, black, noise),
    ]));
  }

  // ---- weighted mean, tile by tile, with windows that add up to one
  final ref = target.read(bytes);
  final alts = [for (final f in frames) _readFrame(f, w, h)];
  final sum = Float32List(w * h);
  final win = Float32List.fromList([
    for (var i = 0; i < _tile; i++)
      0.5 - 0.5 * math.cos(2 * math.pi * (i + 0.5) / _tile),
  ]);
  final line = Float32List(_tile);
  final (across, down) = _tiles(w, h);
  for (var t = 0; t < across * down; t++) {
    final x0 = (t % across - 1) * _step, y0 = (t ~/ across - 1) * _step;
    final xa = math.max(0, x0), xb = math.min(w, x0 + _tile);
    final ya = math.max(0, y0), yb = math.min(h, y0 + _tile);
    var total = 1.0;
    for (final m in matches) {
      total += m.weight[t];
    }
    for (var y = ya; y < yb; y++) {
      final o = y * w;
      for (var x = xa; x < xb; x++) {
        line[x - xa] = ref[o + x].toDouble();
      }
      for (var k = 0; k < alts.length; k++) {
        final g = matches[k].weight[t];
        if (g == 0) continue;
        final a = alts[k];
        final p = o + matches[k].dy[t] * w + matches[k].dx[t];
        for (var x = xa; x < xb; x++) {
          line[x - xa] += g * a[p + x];
        }
      }
      final f = win[y - y0] / total;
      for (var x = xa; x < xb; x++) {
        sum[o + x] += line[x - xa] * f * win[x - x0];
      }
    }
  }
  target.write(bytes, sum);
  return bytes;
}

const _tile = 32, _step = 16; // sensor pixels

(int, int) _tiles(int w, int h) =>
    ((w + _step - 1) ~/ _step + 1, (h + _step - 1) ~/ _step + 1);

double _mean(List<NoiseModel> l, double Function(NoiseModel) f) =>
    l.map(f).reduce((a, b) => a + b) / l.length;

/// Where each tile of the first picture is in another frame, and how much of
/// that frame to use (0 to 1).
class _Match {
  final Int16List dx, dy;
  final Float32List weight;
  _Match(this.dx, this.dy, this.weight);
}

typedef _Noise = ({double shot, double read}); // in sensor values

Future<_Match> _matchInIsolate(
        String dng, String frame, double black, _Noise noise) =>
    Isolate.run(() => _match(dng, frame, black, noise));

_Match _match(String dngPath, String framePath, double black, _Noise noise) {
  final bytes = File(dngPath).readAsBytesSync();
  final target = _Target.of(bytes);
  final w = target.width, h = target.height;
  final ref = target.read(bytes), alt = _readFrame(framePath, w, h);
  final a = _pyramid(ref, w, h), b = _pyramid(alt, w, h);

  // Whole picture first, on the smallest copy.
  var best = double.infinity;
  var gx = 0, gy = 0;
  final top = a.last, topB = b.last;
  final reach = math.min(8, math.min(top.w, top.h) ~/ 4);
  for (var dy = -reach; dy <= reach; dy++) {
    for (var dx = -reach; dx <= reach; dx++) {
      final c = _difference(top, topB, 0, 0, top.w, top.h, dx, dy);
      if (c < best) (best, gx, gy) = (c, dx, dy);
    }
  }

  // Then by areas, finer and finer.
  var cols = 1, rows = 1;
  var vx = Int32List.fromList([gx]), vy = Int32List.fromList([gy]);
  var size = math.max(top.w, top.h);
  for (var level = a.length - 2; level >= 0; level--) {
    final p = a[level], q = b[level];
    final area = level == 0 ? 32 : 16;
    final nc = (p.w + area - 1) ~/ area, nr = (p.h + area - 1) ~/ area;
    final nx = Int32List(nc * nr), ny = Int32List(nc * nr);
    final r = level == 0 ? 1 : 2;
    for (var j = 0; j < nr; j++) {
      for (var i = 0; i < nc; i++) {
        final x0 = math.min(i * area, math.max(0, p.w - area));
        final y0 = math.min(j * area, math.max(0, p.h - area));
        final x1 = math.min(p.w, x0 + area), y1 = math.min(p.h, y0 + area);
        // Area of the level above around the middle of this one.
        final u = math.min(cols - 1, (x0 + x1) ~/ 4 ~/ size);
        final v = math.min(rows - 1, (y0 + y1) ~/ 4 ~/ size);
        final sx = vx[v * cols + u] * 2, sy = vy[v * cols + u] * 2;
        // In a plain area any move fits as well: keep the one of the area
        // above, unless another one is clearly better.
        var cost = _difference(p, q, x0, y0, x1, y1, sx, sy) * 0.96;
        var mx = sx, my = sy;
        for (var dy = sy - r; dy <= sy + r; dy++) {
          for (var dx = sx - r; dx <= sx + r; dx++) {
            final c = _difference(p, q, x0, y0, x1, y1, dx, dy);
            if (c < cost) (cost, mx, my) = (c, dx, dy);
          }
        }
        nx[j * nc + i] = mx;
        ny[j * nc + i] = my;
      }
    }
    (cols, rows, vx, vy, size) = (nc, nr, nx, ny, area);
  }

  // ---- how well each tile fits, compared with the noise
  final (across, down) = _tiles(w, h);
  final n = across * down;
  final out = _Match(Int16List(n), Int16List(n), Float32List(n));
  for (var t = 0; t < n; t++) {
    final x0 = (t % across - 1) * _step, y0 = (t ~/ across - 1) * _step;
    final xa = math.max(0, x0), xb = math.min(w, x0 + _tile);
    final ya = math.max(0, y0), yb = math.min(h, y0 + _tile);
    if (xb <= xa || yb <= ya) continue;
    final i = math.min(cols - 1, (xa + xb) ~/ 4 ~/ size);
    final j = math.min(rows - 1, (ya + yb) ~/ 4 ~/ size);
    final dx = vx[j * cols + i] * 2, dy = vy[j * cols + i] * 2;
    if (xa + dx < 0 || xb + dx > w || ya + dy < 0 || yb + dy > h) continue;
    var d2 = 0.0, level = 0.0;
    for (var y = ya; y < yb; y++) {
      final o = y * w, p = (y + dy) * w + dx;
      for (var x = xa; x < xb; x++) {
        final r = ref[o + x], e = r - alt[p + x];
        d2 += e * e;
        level += r;
      }
    }
    final count = (xb - xa) * (yb - ya);
    final light = math.max(0.0, level / count - black);
    final expected = 2 * (noise.shot * light + noise.read) + 0.17;
    out.dx[t] = dx;
    out.dy[t] = dy;
    out.weight[t] = 1 / (1 + 2 * math.max(0, d2 / count / expected - 1.25));
  }
  return out;
}

class _Plane {
  final Float32List v;
  final int w, h;
  _Plane(this.v, this.w, this.h);
}

/// Grey copies: one value per 2 x 2 pattern, then halves of it.
List<_Plane> _pyramid(Uint16List s, int w, int h) {
  final out = <_Plane>[];
  var pw = w ~/ 2, ph = h ~/ 2;
  var p = Float32List(pw * ph);
  for (var y = 0, o = 0; y < ph; y++) {
    var i = 2 * y * w;
    for (var x = 0; x < pw; x++, i += 2) {
      p[o++] = (s[i] + s[i + 1] + s[i + w] + s[i + w + 1]) * 0.25;
    }
  }
  out.add(_Plane(p, pw, ph));
  while (out.length < 5 && math.min(pw, ph) >= 64) {
    final nw = pw ~/ 2, nh = ph ~/ 2;
    final q = Float32List(nw * nh);
    for (var y = 0, o = 0; y < nh; y++) {
      var i = 2 * y * pw;
      for (var x = 0; x < nw; x++, i += 2) {
        q[o++] = (p[i] + p[i + 1] + p[i + pw] + p[i + pw + 1]) * 0.25;
      }
    }
    (p, pw, ph) = (q, nw, nh);
    out.add(_Plane(p, pw, ph));
  }
  return out;
}

/// Mean absolute difference between an area and the same one moved, on the
/// part that stays in the picture; infinite if less than half of it does.
double _difference(
    _Plane a, _Plane b, int x0, int y0, int x1, int y1, int dx, int dy) {
  final xa = math.max(x0, -dx), xb = math.min(x1, b.w - dx);
  final ya = math.max(y0, -dy), yb = math.min(y1, b.h - dy);
  final n = (xb - xa) * (yb - ya);
  if (xb <= xa || yb <= ya || n * 2 < (x1 - x0) * (y1 - y0)) {
    return double.infinity;
  }
  final va = a.v, vb = b.v;
  var s = 0.0;
  for (var y = ya; y < yb; y++) {
    final o = y * a.w, p = (y + dy) * b.w + dx;
    for (var x = xa; x < xb; x++) {
      s += (va[o + x] - vb[p + x]).abs();
    }
  }
  return s / n;
}

Uint16List _readFrame(String path, int w, int h) {
  final b = File(path).readAsBytesSync();
  if (b.length != w * h * 2) {
    throw const FormatException('Rafale : image incomplète');
  }
  return b.buffer.asUint16List(b.offsetInBytes, w * h);
}

/// The sensor values inside an uncompressed 16-bit DNG.
class _Target {
  final TiffFile tiff;
  final TiffIfd ifd;
  final int width, height;
  final double black, white;
  _Target._(this.tiff, this.ifd, this.width, this.height, this.black,
      this.white);

  factory _Target.of(Uint8List bytes) {
    final tiff = TiffFile.parse(bytes);
    final ifd = findRawIfd(tiff);
    if (ifd == null ||
        (ifd[0x103]?.first ?? 1) != 1 ||
        ifd[0x102]?.first != 16 ||
        ifd[0x111] == null ||
        ifd[0xC618] != null) {
      throw const FormatException('Rafale : DNG non pris en charge');
    }
    final black = ifd[0xC61A]?.values ?? const [0.0];
    return _Target._(
        tiff,
        ifd,
        ifd[0x100]!.first,
        ifd[0x101]!.first,
        black.reduce((a, b) => a + b) / black.length,
        (ifd[0xC61D]?.values.first ?? 65535).toDouble());
  }

  /// Calls [f] with the place in the file of each row.
  void _rows(void Function(int row, int offset) f) {
    final offs = ifd[0x111]!.ints, per = ifd[0x116]?.first ?? height;
    for (var y = 0; y < height; y++) {
      f(y, offs[y ~/ per] + (y % per) * width * 2);
    }
  }

  Uint16List read(Uint8List bytes) {
    final out = Uint16List(width * height);
    final bd = ByteData.sublistView(bytes);
    _rows((y, at) {
      for (var x = 0, o = y * width; x < width; x++, o++) {
        out[o] = bd.getUint16(at + 2 * x, tiff.endian);
      }
    });
    return out;
  }

  /// Writes averaged values, on a finer scale than the sensor's when there
  /// is room, so that the average is not rounded back to its steps.
  void write(Uint8List bytes, Float32List v) {
    final levels = [ifd[0xC61A], ifd[0xC61D]];
    var scale = 1;
    if (levels.every((e) => e != null && const {3, 4, 5}.contains(e.type)) &&
        ifd[0xC61B] == null && ifd[0xC61C] == null) {
      while (scale < 16 && white * scale * 2 <= 65535) {
        scale *= 2;
      }
      for (final e in levels) {
        final b = ByteData.sublistView(e!.bytes);
        for (var i = 0; i < e.count; i++) {
          if (e.type == 3) {
            b.setUint16(2 * i, b.getUint16(2 * i, e.endian) * scale, e.endian);
          } else {
            final o = (e.type == 5 ? 8 : 4) * i;
            b.setUint32(o, b.getUint32(o, e.endian) * scale, e.endian);
          }
        }
      }
    }
    final bd = ByteData.sublistView(bytes);
    _rows((y, at) {
      for (var x = 0, o = y * width; x < width; x++, o++) {
        final n = (v[o] * scale + 0.5).toInt();
        bd.setUint16(at + 2 * x, n > 65535 ? 65535 : n, tiff.endian);
      }
    });
  }
}
