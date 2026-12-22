// ignore_for_file: avoid_print
// Command-line front end of the calibration engine, used for tests.
//   dart run tool/calibrate.dart measure chart.jpg profile.json
//   dart run tool/calibrate.dart apply profile.json in.jpg out.jpg
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:calibration_couleur/core/engine.dart';

Future<void> main(List<String> args) async {
  final sw = Stopwatch()..start();
  if (args.length == 3 && args[0] == 'measure') {
    final bytes = File(args[1]).readAsBytesSync();
    final photo = await Photo.decode(bytes, name: args[1]);
    final m = measureChart(photo);
    if (m == null) {
      stderr.writeln('Mire non trouvée');
      exit(2);
    }
    final p = m.profile;
    File(args[2]).writeAsStringSync(
        const JsonEncoder.withIndent(' ').convert(p.toJson()));
    print('Coins (centres des patchs 1, 7, 22, 28): '
        '${m.location.cornerCenters.map((c) => '(${c.x.round()}, ${c.y.round()})').join(' ')}');
    print('dE2000 avant ${p.meanDeBefore.toStringAsFixed(2)}  après moyen '
        '${p.meanDeAfter.toStringAsFixed(2)} max ${p.maxDeAfter.toStringAsFixed(2)}  '
        'validation croisée ${p.meanDeLeaveOneOut?.toStringAsFixed(2)}  sigma ${p.local?.sigma}');
    for (final r in p.report) {
      print('${r.patch.id.toString().padLeft(2)} ${r.patch.name.padRight(18)} '
          'avant ${r.deBefore.toStringAsFixed(1).padLeft(5)}  après ${r.deAfter.toStringAsFixed(2).padLeft(5)}'
          '  LOO ${r.deLeaveOneOut?.toStringAsFixed(2) ?? '-'}${r.clipped ? '  ÉCRÊTÉ' : ''}');
    }
  } else if (args.length == 4 && args[0] == 'apply') {
    final profile = ColorProfile.fromJson(
        jsonDecode(File(args[1]).readAsStringSync()) as Map<String, dynamic>);
    final bytes = File(args[2]).readAsBytesSync();
    final Uint8List out;
    if (isRawFile(bytes)) {
      final photo = await Photo.decode(bytes);
      out = correctRaw(photo.raw!, profile,
          args[3].toLowerCase().endsWith('.tif') || args[3].toLowerCase().endsWith('.tiff')
              ? RawOutput.tiff16AdobeRgb
              : RawOutput.jpegSrgb);
    } else {
      out = await correctInPlace(bytes, profile);
    }
    File(args[3]).writeAsBytesSync(out);
  } else {
    stderr.writeln('usage: measure chart.jpg profile.json | apply profile.json in.jpg out.jpg');
    exit(64);
  }
  stderr.writeln('${sw.elapsedMilliseconds} ms');
}
