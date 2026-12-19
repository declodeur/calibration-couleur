import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../core/engine.dart';

// Heavy work runs in a background isolate. These are top-level functions so
// that the closures sent to the isolate capture only their arguments, never
// a widget's state.

Future<Photo> decodePhotoJob(Uint8List bytes, String name) =>
    Isolate.run(() => Photo.decode(bytes, name: name));

Future<img.Image> previewJob(img.Image src) =>
    Isolate.run(() => makePreview(src));

Future<img.Image> correctPreviewJob(
        img.Image src, ColorSpace space, ColorProfile profile) =>
    Isolate.run(() => correctImage(src, space, profile));

Future<ChartMeasurement?> measureAutoJob(Photo photo) =>
    Isolate.run(() => measureChart(photo));

Future<ChartMeasurement> measureManualJob(
        Photo photo, List<math.Point<double>> corners) =>
    Isolate.run(() => measureChartAt(photo, corners));

Future<Uint8List> correctJpegJob(
        Uint8List bytes, ColorProfile profile, int quality) =>
    Isolate.run(() => correctJpeg(bytes, profile, quality: quality));
