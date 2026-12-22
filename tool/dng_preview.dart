// ignore_for_file: avoid_print
// Develops a RAW file and writes an sRGB preview, for checking the decoder.
//   dart run tool/dng_preview.dart in.dng out.jpg
import 'dart:io';
import 'dart:typed_data';

import 'package:calibration_couleur/core/color_space.dart';
import 'package:calibration_couleur/core/dng.dart';
import 'package:calibration_couleur/core/linalg.dart';
import 'package:image/image.dart' as img;

Future<void> main(List<String> args) async {
  final sw = Stopwatch()..start();
  final r = await developSensor(readRaw(File(args[0]).readAsBytesSync()));
  print('${r.width}x${r.height} orientation ${r.orientation} '
      'en ${sw.elapsedMilliseconds} ms; ${r.notes.join('; ')}');
  final m = mulMat(ColorSpace.srgb.fromXyz, proPhotoLinear.toXyz);
  final im = img.Image(width: r.width, height: r.height);
  final enc = Uint8List(4097);
  for (var i = 0; i <= 4096; i++) {
    enc[i] = (srgbTrc.toEncoded(i / 4096) * 255).round();
  }
  final px = im.buffer.asUint8List();
  for (var i = 0; i < r.rgb.length; i += 3) {
    final a = r.rgb[i] / 65535, b = r.rgb[i + 1] / 65535, c = r.rgb[i + 2] / 65535;
    for (var k = 0; k < 3; k++) {
      final v = (m[k][0] * a + m[k][1] * b + m[k][2] * c).clamp(0.0, 1.0);
      px[i + k] = enc[(v * 4096).round()];
    }
  }
  File(args[1]).writeAsBytesSync(img.encodeJpg(img.copyResize(im, width: 1600), quality: 90));
  print('total ${sw.elapsedMilliseconds} ms');
}
