import 'dart:math' as math;

import 'package:image/image.dart' as img;

import 'calibration.dart';
import 'color_space.dart';
import 'detection.dart';
import 'engine.dart' show snapToPatch;
import 'patch_detection.dart';

/// What the camera screen shows about the chart in the viewfinder.
class LiveCheck {
  /// Centres of patches 1, 7, 22 and 28, as shares of the picture's width and
  /// height.
  final List<math.Point<double>> corners;

  /// Exposure change, in EV, that puts the white patch just under
  /// saturation.
  final double exposure;

  /// What to fix before taking the photo, most important first.
  final List<String> warnings;
  LiveCheck(this.corners, this.exposure, this.warnings);
}

/// Encoded value wanted for the brightest channel of the white patch: close
/// to the top, with some room for a brighter spot.
const _whiteTarget = 0.9;

/// The chart where it was a moment ago, moved a little. Much faster than a
/// new search.
ChartLocation? _follow(img.Image im, LiveCheck last, ColorSpace space) {
  final px = PixelSource.image(im);
  final from = [
    for (final c in last.corners) math.Point(c.x * im.width, c.y * im.height),
  ];
  final pitch = from[0].distanceTo(from[1]) / 6;
  final to = [for (final p in from) snapToPatch(px, p, pitch)];
  // The white patch does not stand out: it moves like the others.
  final moves = [for (final i in const [0, 1, 3]) to[i] - from[i]];
  to[2] = from[2] +
      moves.reduce((a, b) => a + b) * (1 / 3);
  final loc = ChartLocation.fromCorners(to[0], to[1], to[2], to[3]);
  return chooseBestPlacement([loc], (c) => samplePatches(px, c), space)?.$1;
}

/// Looks for the chart in a small picture of the viewfinder, first where it
/// was in the [last] one.
LiveCheck? checkViewfinder(img.Image im, {LiveCheck? last}) {
  final space = ColorSpace.srgb;
  final loc = (last == null ? null : _follow(im, last, space)) ??
      detectChartByPatches(im, space)?.location;
  if (loc == null) return null;
  final s = samplePatches(PixelSource.image(im), loc, space: space);
  final warnings = <String>[];

  final white = s.rgb[21].reduce(math.max);
  final trc = space.trc[0];
  final double exposure;
  if (white > 0.985) {
    exposure = -1; // saturated: how much too bright is unknown
    warnings.add('Mire trop claire');
  } else {
    final x = trc.toLinear(_whiteTarget) / math.max(1e-3, trc.toLinear(white));
    exposure = (math.log(x) / math.ln2).clamp(-2.0, 2.0);
    if (exposure > 1.5) warnings.add('Mire très sombre');
  }

  // Saturated patches spoil neither the search for reflections nor the
  // light: they are only told apart.
  final p = fitProfile(s, space);
  final spots = {
    for (final r in p.report)
      if (r.excluded != null) r.excluded!: r.patch.id,
  };
  if (spots.containsKey('reflet')) {
    warnings.add('Reflet sur la mire : incline-la un peu');
  }
  if (spots.containsKey('ombre')) warnings.add('Ombre sur la mire');
  if (spots.containsKey('couleur masquée')) {
    warnings.add('Une case est cachée');
  }
  if (s.borders.isNotEmpty) {
    final g = [for (final b in s.borders) b.linear[1]]..sort();
    final lo = g[g.length ~/ 20], hi = g[g.length - 1 - g.length ~/ 20];
    if (lo > 0 && hi / lo > 1.8) warnings.add('Éclairage inégal sur la mire');
  }
  final long = loc.cornerCenters[0].distanceTo(loc.cornerCenters[1]);
  if (long < math.max(im.width, im.height) * 0.12) {
    warnings.add('Mire petite : rapproche-toi');
  }
  return LiveCheck([
    for (final c in loc.cornerCenters)
      math.Point(c.x / im.width, c.y / im.height),
  ], exposure, warnings);
}
