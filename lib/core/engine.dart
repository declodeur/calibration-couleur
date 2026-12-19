import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'calibration.dart';
import 'color_space.dart';
import 'detection.dart';
import 'jpeg_io.dart';
import 'linalg.dart';

export 'calibration.dart';
export 'chart.dart';
export 'color_space.dart';
export 'detection.dart';
export 'jpeg_io.dart';

/// An opened photo: original bytes, upright pixels and colour space.
class Photo {
  final Uint8List bytes;
  final img.Image image;
  final JpegMetadata metadata;
  final ColorSpace space;
  final bool spaceFromIcc;
  final String? name;

  Photo._(this.bytes, this.image, this.metadata, this.space, this.spaceFromIcc,
      this.name);

  factory Photo.decode(Uint8List bytes, {String? name}) {
    final meta = JpegMetadata.read(bytes);
    final icc = meta.iccProfile;
    final parsed = icc == null ? null : ColorSpace.fromIcc(icc);
    return Photo._(bytes, decodeJpeg(bytes), meta, parsed ?? ColorSpace.srgb,
        parsed != null, name);
  }
}

/// Chart found and profile measured on a photo.
class ChartMeasurement {
  final ChartLocation location;
  final PatchSamples samples;
  final ColorProfile profile;
  ChartMeasurement(this.location, this.samples, this.profile);
}

/// Finds the chart automatically and fits a profile. Null if not found.
ChartMeasurement? measureChart(Photo photo) {
  (ChartLocation, PatchSamples)? best;
  // A small chart in a large photo needs a finer search.
  for (final side in const [1400, 2800]) {
    final det = detectChartCandidates(photo.image, maxSide: side);
    best = chooseBestPlacement(
        det.candidates, (c) => samplePatches(photo.image, c), photo.space);
    if (best != null) break;
    if (math.max(photo.image.width, photo.image.height) <= side) break;
  }
  if (best == null) return null;
  final (loc, samples) = best;
  return ChartMeasurement(
      loc, samples, fitProfile(samples, photo.space, sourceName: photo.name));
}

/// Fits a profile with the chart placed by hand (centres of the corner
/// patches 1, 7, 22 and 28, in image pixels).
ChartMeasurement measureChartAt(Photo photo, List<math.Point<double>> corners) {
  final loc =
      ChartLocation.fromCorners(corners[0], corners[1], corners[2], corners[3]);
  final samples = samplePatches(photo.image, loc);
  return ChartMeasurement(
      loc, samples, fitProfile(samples, photo.space, sourceName: photo.name));
}

/// The profile baked into a 3D lookup table for one encoded colour space.
class Lut3d {
  static const size = 33;
  final Float32List table; // size^3 * 3, values 0..255, r fastest... see idx
  Lut3d(this.table);

  factory Lut3d.build(ColorProfile profile, ColorSpace imageSpace) {
    const n = size;
    final t = Float32List(n * n * n * 3);
    // image linear -> profile linear and back, through XYZ.
    final toProfile = mulMat(invert3(profile.spaceToXyz), imageSpace.toXyz);
    final fromProfile = invert3(toProfile);
    final same = _close(toProfile);
    final pToXyz = profile.spaceToXyz, pFromXyz = invert3(profile.spaceToXyz);
    // Per-axis linearisation, computed once.
    final lin = [
      for (var c = 0; c < 3; c++)
        [for (var i = 0; i < n; i++) imageSpace.trc[c].toLinear(i / (n - 1))]
    ];
    var o = 0;
    for (var b = 0; b < n; b++) {
      for (var g = 0; g < n; g++) {
        for (var r = 0; r < n; r++) {
          Vec3 l = [lin[0][r], lin[1][g], lin[2][b]];
          if (!same) l = mulMatVec(toProfile, l);
          var out = profile.correctLinearMixed(l, pToXyz, pFromXyz);
          if (!same) out = mulMatVec(fromProfile, out);
          for (var c = 0; c < 3; c++) {
            final e = imageSpace.trc[c].toEncoded(out[c].clamp(0.0, 1.0));
            t[o++] = (e * 255).clamp(0.0, 255.0);
          }
        }
      }
    }
    return Lut3d(t);
  }

  static bool _close(Mat3 m) {
    for (var i = 0; i < 3; i++) {
      for (var j = 0; j < 3; j++) {
        if ((m[i][j] - (i == j ? 1 : 0)).abs() > 1e-4) return false;
      }
    }
    return true;
  }

  /// Applies the table to 8-bit RGB pixels in place (tetrahedral
  /// interpolation).
  void applyRgb8(Uint8List px) {
    const n = size;
    final idx = Int32List(256);
    final frac = Float32List(256);
    for (var v = 0; v < 256; v++) {
      final x = v / 255 * (n - 1);
      final i = math.min(n - 2, x.floor());
      idx[v] = i;
      frac[v] = x - i;
    }
    const sr = 3, sg = 3 * n, sb = 3 * n * n;
    final t = table;
    for (var p = 0; p < px.length; p += 3) {
      final r = px[p], g = px[p + 1], b = px[p + 2];
      final fr = frac[r], fg = frac[g], fb = frac[b];
      final base = idx[r] * sr + idx[g] * sg + idx[b] * sb;
      // Tetrahedral interpolation: pick the tetrahedron by ordering the
      // fractions, then walk from corner 000 to 111 along it.
      int s1, s2;
      double w0, w1, w2, w3;
      if (fr >= fg) {
        if (fg >= fb) {
          s1 = sr; s2 = sr + sg; w0 = 1 - fr; w1 = fr - fg; w2 = fg - fb; w3 = fb;
        } else if (fr >= fb) {
          s1 = sr; s2 = sr + sb; w0 = 1 - fr; w1 = fr - fb; w2 = fb - fg; w3 = fg;
        } else {
          s1 = sb; s2 = sb + sr; w0 = 1 - fb; w1 = fb - fr; w2 = fr - fg; w3 = fg;
        }
      } else {
        if (fb >= fg) {
          s1 = sb; s2 = sb + sg; w0 = 1 - fb; w1 = fb - fg; w2 = fg - fr; w3 = fr;
        } else if (fb >= fr) {
          s1 = sg; s2 = sg + sb; w0 = 1 - fg; w1 = fg - fb; w2 = fb - fr; w3 = fr;
        } else {
          s1 = sg; s2 = sg + sr; w0 = 1 - fg; w1 = fg - fr; w2 = fr - fb; w3 = fb;
        }
      }
      const s3 = sr + sg + sb;
      for (var c = 0; c < 3; c++) {
        final v = w0 * t[base + c] +
            w1 * t[base + s1 + c] +
            w2 * t[base + s2 + c] +
            w3 * t[base + s3 + c];
        px[p + c] = (v + 0.5).toInt().clamp(0, 255);
      }
    }
  }
}

/// Returns a corrected copy of the photo's upright pixels.
img.Image correctImage(img.Image src, ColorSpace space, ColorProfile profile) {
  final out = src.clone();
  final lut = Lut3d.build(profile, space);
  lut.applyRgb8(out.buffer.asUint8List());
  return out;
}

/// Corrects a JPEG file: same size, same metadata and ICC profile, new
/// colours.
Uint8List correctJpeg(Uint8List jpeg, ColorProfile profile,
    {int quality = 95}) {
  final photo = Photo.decode(jpeg);
  final corrected = correctImage(photo.image, photo.space, profile);
  return encodeJpegLike(corrected, jpeg, quality: quality);
}

/// Downscaled copy for display.
img.Image makePreview(img.Image src, {int maxSide = 2048}) {
  final s = maxSide / math.max(src.width, src.height);
  if (s >= 1) return src;
  return img.copyResize(src,
      width: (src.width * s).round(),
      height: (src.height * s).round(),
      interpolation: img.Interpolation.average);
}

/// Display colour (8-bit sRGB) of a Lab value, for swatches.
List<int> labToSrgb8(Vec3 lab) {
  final l = ColorSpace.srgb.labToLinear(lab);
  final e = ColorSpace.srgb.linearToEncoded([
    for (final v in l) v.clamp(0.0, 1.0),
  ]);
  return [for (final v in e) (v * 255).round().clamp(0, 255)];
}
