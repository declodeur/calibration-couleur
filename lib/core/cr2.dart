import 'dart:math' as math;
import 'dart:typed_data';

import 'denoise.dart';
import 'dng.dart';
import 'linalg.dart';
import 'lossless_jpeg.dart';
import 'tiff.dart';

/// Canon RAW file (.CR2).
bool isCr2(Uint8List b) =>
    b.length > 16 &&
    b[0] == 0x49 &&
    b[1] == 0x49 &&
    b[2] == 42 &&
    b[8] == 0x43 &&
    b[9] == 0x52;

/// Known cameras: XYZ (D65) to camera RGB, times 10000, the value of a
/// saturated pixel, and a red pixel (row, column) of the sensor. Figures from
/// LibRaw.
const _cameras = <String, (List<int>, int, (int, int))>{
  'Canon EOS 50D': (
    [4920, 616, -593, -6493, 13964, 2784, -1774, 3178, 7005],
    15763,
    (51, 62),
  ),
};

/// Reads the sensor data of a Canon CR2.
RawSensor readCr2(Uint8List bytes) {
  final tiff = TiffFile.parse(bytes);
  final ifd0 = tiff.ifds.first;
  final raw = tiff.ifds.length > 3 ? tiff.ifds[3] : tiff.ifds.last;
  final offset = raw[0x111]?.first, count = raw[0x117]?.first;
  if (offset == null || count == null || (raw[0x103]?.first ?? 6) != 6 ||
      offset + count > bytes.length) {
    throw const FormatException('CR2 incomplet ou non pris en charge');
  }
  final j = LosslessJpeg.decode(
      Uint8List.sublistView(bytes, offset, offset + count));
  if (j.components == 3) {
    throw const FormatException(
        'CR2 au format réduit (sRAW / mRAW) non pris en charge : '
        'règle le boîtier sur RAW');
  }
  final w = j.rowLength, h = j.height;
  final data = _unslice(j.samples, w, h, raw[0xC640]?.ints);
  final notes = <String>[];

  // ---- the picture inside the sensor: a masked border gives the black level
  final maker = _makerNote(tiff, ifd0);
  final info = maker?[0xE0]?.values;
  var left = 0, top = 0, right = w, bottom = h;
  if (info != null && info.length > 8 &&
      info[7] > info[5] && info[8] > info[6] &&
      info[7] < w && info[8] < h) {
    left = info[5].round();
    top = info[6].round();
    right = info[7].round() + 1;
    bottom = info[8].round() + 1;
  }
  final masked = left >= 16;
  final model = ifd0[0x110]?.string ?? '';
  final known = _cameras[model];
  // On Canon sensors the picture starts with a red pixel.
  final (redRow, redCol) = known?.$3 ?? (top, left);
  // On the 2 x 2 pattern.
  left += left & 1;
  top += top & 1;
  right -= (right - left) & 1;
  bottom -= (bottom - top) & 1;
  final aw = right - left, ah = bottom - top;

  final black = List<double>.filled(4, 0);
  if (masked) {
    final n = List<int>.filled(4, 0);
    for (var y = top; y < bottom; y++) {
      for (var x = 4; x < left - 6; x++) {
        final k = (y & 1) * 2 + (x & 1);
        black[k] += data[y * w + x];
        n[k]++;
      }
    }
    for (var k = 0; k < 4; k++) {
      black[k] /= n[k];
    }
  } else {
    black.fillRange(0, 4, j.precision >= 14 ? 1024 : 128);
  }

  if (known == null) {
    notes.add('$model : couleurs de base approchées (seul l\'EOS 50D est '
        'réglé), à corriger avec la mire');
  }
  final (matrix, limit, _) = known ?? _cameras.values.first;
  final white = known != null || j.precision == 14
      ? limit.toDouble()
      : (1 << j.precision) * 0.95;

  // A masked border far from black means the borders are not where we think.
  if (black.any((b) => b > white / 4)) {
    throw const FormatException('CR2 : niveau de noir introuvable');
  }

  final plane = Float32List(aw * ah);
  for (var y = 0; y < ah; y++) {
    var s = (y + top) * w + left, o = y * aw;
    for (var x = 0; x < aw; x++) {
      final b = black[(y & 1) * 2 + (x & 1)];
      plane[o++] = (data[s++] - b) / (white - b);
    }
  }

  // ---- colours, with the DNG model
  final m = [
    for (var r = 0; r < 3; r++)
      [for (var c = 0; c < 3; c++) matrix[r * 3 + c] / 10000],
  ];
  final colour = cameraColour(m, _whiteBalance(maker));

  return RawSensor(
    cfa: plane,
    width: aw,
    height: ah,
    fullWidth: aw,
    fullHeight: ah,
    pattern: [
      for (var k = 0; k < 4; k++)
        (((k >> 1) ^ redRow) & 1) + (((k & 1) ^ redCol) & 1),
    ],
    noise: estimateNoise(plane, aw, ah),
    crop: [0, 0, aw, ah],
    neutral: colour.neutral,
    camToXyz: colour.matrix,
    exposure: 1,
    gainMaps: null,
    orientation: ifd0[0x112]?.first ?? 1,
    ifd0: ifd0,
    notes: notes,
  );
}

/// Canon stores the picture as vertical bands, one after the other.
/// [slices] is: number of bands before the last, their width, width of the
/// last.
Uint16List _unslice(Uint16List s, int w, int h, List<int>? slices) {
  if (slices == null || slices.length < 3 || slices[0] == 0) return s;
  final [n, each, last, ...] = slices;
  if (n * each + last != w) {
    throw const FormatException('CR2 : découpage inattendu');
  }
  final out = Uint16List(w * h);
  var p = 0;
  for (var k = 0; k <= n; k++) {
    final x = k * each, bw = k < n ? each : last;
    for (var y = 0; y < h; y++, p += bw) {
      out.setRange(y * w + x, y * w + x + bw, s, p);
    }
  }
  return out;
}

TiffIfd? _makerNote(TiffFile tiff, TiffIfd ifd0) {
  final e = ifd0.exif?[0x927C];
  if (e == null) return null;
  try {
    return tiff.ifdAt(e.bytes.offsetInBytes - tiff.data.offsetInBytes);
  } catch (_) {
    return null;
  }
}

/// Camera RGB of white, green at 1, from the white balance chosen by the
/// camera. Null if it is not where it should be.
Vec3? _whiteBalance(TiffIfd? maker) {
  final e = maker?[0x4001];
  if (e == null || e.type != 3) return null;
  final at = switch (e.count) { 582 => 25, 653 => 34, 5120 => 71, _ => 63 };
  if (e.count < at + 4) return null;
  final v = e.values;
  final r = v[at], g = (v[at + 1] + v[at + 2]) / 2, b = v[at + 3];
  if (g < 256 || r < g / 2 || b < g / 2 || math.max(r, b) > g * 8) return null;
  return [g / r, 1, g / b];
}
