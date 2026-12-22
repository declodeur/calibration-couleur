import 'dart:io' show File, Platform;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../core/burst.dart';
import '../core/engine.dart';
import '../core/live_check.dart';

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
/// [toSrgb] (RAW and TIFF files often use a wide colour space).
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

/// JPEG or TIFF, in its own format.
Future<Uint8List> correctInPlaceJob(
  Uint8List bytes,
  ColorProfile profile,
  int quality,
) => Isolate.run(() => correctInPlace(bytes, profile, quality: quality));

Future<Uint8List> correctRawJob(
  RawImage raw,
  ColorProfile profile,
  RawOutput format,
  int quality,
) => Isolate.run(() => correctRaw(raw, profile, format, quality: quality));

Future<RawSensor> readSensorJob(Uint8List bytes) =>
    Isolate.run(() => readRaw(bytes));

/// The same part of a RAW photo without and with noise reduction.
Future<(img.Image, img.Image)> noisePartJob(
  RawSensor part,
  NoiseSettings noise,
  ColorProfile? profile,
) => Isolate.run(
  () async => (
    await renderPart(part, NoiseSettings.off, profile),
    await renderPart(part, noise, profile),
  ),
);

/// Opens, corrects and encodes one photo of a batch.
Future<Uint8List> correctFileJob(
  Uint8List bytes,
  ColorProfile profile,
  RawOutput format,
  NoiseSettings noise,
  int quality,
) {
  final workers = _cores;
  return Isolate.run(() async {
    final photo = await Photo.decode(bytes, noise: noise, workers: workers);
    final raw = photo.raw;
    final why = photo.mismatch(profile);
    if (why != null) throw FormatException(why);
    if (raw == null) return correctInPlace(bytes, profile, quality: quality);
    return correctRaw(raw, profile, format, quality: quality);
  });
}

Future<Uint8List> thumbnailJob(String path) =>
    Isolate.run(() async => thumbnailOf(await File(path).readAsBytes()));

/// Looks for the chart in a picture of the viewfinder (RGB bytes).
Future<LiveCheck?> viewfinderJob(
  Uint8List rgb,
  int width,
  int height,
  LiveCheck? last,
) => Isolate.run(
  () => checkViewfinder(
    img.Image.fromBytes(
      width: width,
      height: height,
      bytes: rgb.buffer,
      bytesOffset: rgb.offsetInBytes,
      numChannels: 3,
    ),
    last: last,
  ),
);

/// Merges a RAW burst into its first picture, in place.
Future<void> mergeBurstJob(String dng, List<String> frames) {
  final workers = math.min(3, _cores);
  return Isolate.run(() async {
    final merged = await mergeBurst(dng, frames, workers: workers);
    await File(dng).writeAsBytes(merged, flush: true);
  });
}
