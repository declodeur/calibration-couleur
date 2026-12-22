import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../core/engine.dart';

// Heavy work runs in a background isolate. These are top-level functions so
// that the closures sent to the isolate capture only their arguments, never
// a widget's state.

/// Processor cores to share the development of a RAW file between.
final _cores = math.max(1, math.min(4, Platform.numberOfProcessors - 1));

Future<Photo> decodePhotoJob(
  Uint8List bytes,
  String name,
  NoiseSettings noise,
) {
  final workers = _cores;
  return Isolate.run(
    () => Photo.decode(bytes, name: name, noise: noise, workers: workers),
  );
}

Future<img.Image> previewJob(Photo photo) =>
    Isolate.run(() => makePreview(photo));

/// Preview pixels for the screen: corrected or not, converted to sRGB when
/// [toSrgb] (RAW files are worked on in ProPhoto RGB).
Future<img.Image> displayJob(
  img.Image src,
  ColorSpace space,
  ColorProfile? profile,
  bool toSrgb,
) => Isolate.run(
  () => correctImage(
    src,
    space,
    profile,
    outSpace: toSrgb ? ColorSpace.srgb : null,
  ),
);

Future<ChartMeasurement?> measureAutoJob(Photo photo) =>
    Isolate.run(() => measureChart(photo));

Future<ChartMeasurement?> measureZoneJob(
  Photo photo,
  math.Rectangle<double> zone,
) => Isolate.run(() => measureChartIn(photo, zone));

Future<ChartMeasurement> measureManualJob(
  Photo photo,
  List<math.Point<double>> corners,
) => Isolate.run(() => measureChartAt(photo, corners));

Future<Uint8List> correctJpegJob(
  Uint8List bytes,
  ColorProfile profile,
  int quality,
) => Isolate.run(() => correctJpeg(bytes, profile, quality: quality));

Future<Uint8List> correctRawJob(
  RawImage raw,
  ColorProfile profile,
  RawOutput format,
  int quality,
) => Isolate.run(() => correctRaw(raw, profile, format, quality: quality));
