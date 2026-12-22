import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:calibration_couleur/core/burst.dart';
import 'package:calibration_couleur/core/denoise.dart';
import 'package:calibration_couleur/core/linalg.dart';
import 'package:calibration_couleur/core/live_check.dart';
import 'package:calibration_couleur/core/lossless_jpeg.dart';
import 'package:calibration_couleur/core/engine.dart';
import 'package:calibration_couleur/core/icc_writer.dart';
import 'package:calibration_couleur/core/tiff.dart';
import 'package:calibration_couleur/core/tiff_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'raw_files.dart';

ColorProfile _neutralProfile() => ColorProfile(
      spaceName: 'sRGB',
      spaceToXyz: ColorSpace.srgb.toXyz,
      toneCurves: List.generate(3, (_) => MonotoneCurve([0, 1], [0, 1])),
      matrix: [
        [1, 0, 0],
        [0, 1, 0],
        [0, 0, 1]
      ],
      local: null,
      report: const [],
    );

void main() {
  test('Lab de référence calculé depuis RGB98 = Lab imprimé (patchs justes)', () {
    // Printed Lab of a few patches that are correct on the card.
    const printed = {
      1: [29.6, 5.3, -49.2],
      7: [83.6, 4.6, 83.3],
      17: [48.0, 55.4, 42.0],
      22: [97.2, 1.2, -1.8],
      28: [17.2, 0.6, 1.9],
    };
    for (final e in printed.entries) {
      final lab = ChartSpec.patches[e.key - 1].lab;
      expect(deltaE2000(lab, e.value), lessThan(1.2), reason: 'patch ${e.key}');
    }
  });

  test('CIEDE2000 : valeurs de Sharma et al.', () {
    expect(deltaE2000([50, 2.6772, -79.7751], [50, 0, -82.7485]),
        closeTo(2.0425, 1e-4));
    expect(deltaE2000([50, 2.5, 0], [73, 25, -18]), closeTo(27.1492, 1e-4));
  });

  test('TRC sRGB aller-retour', () {
    for (var v = 0.0; v <= 1; v += 0.05) {
      expect(srgbTrc.toEncoded(srgbTrc.toLinear(v)), closeTo(v, 1e-9));
    }
  });

  test('Orientation EXIF : retour à l\'orientation stockée', () {
    // 3 x 2 image with distinct pixels.
    final stored = img.Image(width: 3, height: 2);
    for (var y = 0; y < 2; y++) {
      for (var x = 0; x < 3; x++) {
        stored.setPixelRgb(x, y, x * 80, y * 200, 7);
      }
    }
    for (var o = 1; o <= 8; o++) {
      final ex = stored.clone()..exif.imageIfd.orientation = o;
      final jpg = img.encodeJpg(ex, quality: 100);
      final upright = img.decodeJpg(jpg)!; // orientation applied
      final back = toStoredOrientation(upright, o);
      expect(back.width, 3, reason: 'orientation $o');
      expect(back.height, 2, reason: 'orientation $o');
      for (var y = 0; y < 2; y++) {
        for (var x = 0; x < 3; x++) {
          final p = back.getPixel(x, y);
          expect(p.r, closeTo(x * 80, 12), reason: 'orientation $o ($x,$y)');
          expect(p.g, closeTo(y * 200, 12), reason: 'orientation $o ($x,$y)');
        }
      }
    }
  });

  test('Profil neutre : la LUT ne change pas les couleurs', () {
    final profile = _neutralProfile();
    final px = Uint8List.fromList(List.generate(3 * 4096, (i) => (i * 37) % 256));
    final orig = Uint8List.fromList(px);
    Lut3d.build(profile, ColorSpace.srgb, ColorSpace.srgb).applyRgb8(px);
    for (var i = 0; i < px.length; i++) {
      expect((px[i] - orig[i]).abs(), lessThanOrEqualTo(1));
    }
    // Through another colour space (XYZ round trip) too.
    Lut3d.build(profile, ColorSpace.displayP3, ColorSpace.displayP3).applyRgb8(px);
    for (var i = 0; i < px.length; i++) {
      expect((px[i] - orig[i]).abs(), lessThanOrEqualTo(1));
    }
  });

  test('JPEG : métadonnées et profil ICC conservés', () {
    final im = img.Image(width: 16, height: 8)..clear(img.ColorRgb8(200, 100, 50));
    im.exif.imageIfd['Make'] = 'Test';
    final src = img.encodeJpg(im);
    final out = encodeJpegLike(decodeJpeg(src), src);
    final a = JpegMetadata.read(src), b = JpegMetadata.read(out);
    expect(b.segments.length, a.segments.length);
    for (var i = 0; i < a.segments.length; i++) {
      expect(b.segments[i].data, a.segments[i].data);
    }
    expect(img.decodeJpg(out)!.width, 16);
  });

  test('Profil JSON aller-retour', () {
    final p = ColorProfile(
      spaceName: 'sRGB',
      spaceToXyz: ColorSpace.srgb.toXyz,
      toneCurves: List.generate(3, (_) => MonotoneCurve([0, 0.5, 1], [0, 0.6, 1])),
      matrix: [
        [1.1, -0.1, 0, 0, 0, 0],
        [0, 1, 0, 0, 0, 0],
        [0, 0, 0, 0, 0, 1]
      ],
      local: RbfField(0.1, [
        [0.5, 0.5, 0.5]
      ], [
        [0.01, 0, -0.01]
      ]),
      report: const [],
    );
    final q = ColorProfile.fromJson(p.toJson());
    for (final v in [
      [0.2, 0.3, 0.4],
      [0.9, 0.1, 0.5]
    ]) {
      final a = p.correctLinear(v), b = q.correctLinear(v);
      for (var c = 0; c < 3; c++) {
        expect(b[c], closeTo(a[c], 1e-12));
      }
    }
  });

  test('Correction partielle : 0 % = original, 100 % = corrigé', () {
    // A dark, bluish original and a brighter, warmer corrected colour.
    const o = [0.10, 0.09, 0.12], c = [0.30, 0.28, 0.20];
    void same(List<double> a, List<double> b) {
      for (var i = 0; i < 3; i++) {
        expect(a[i], closeTo(b[i], 1e-9));
      }
    }

    same(const CorrectionMix(lightness: 0, hue: 0, saturation: 0)
        .blendXyz(o, c), o);
    same(CorrectionMix.full.blendXyz(o, c), c);
    // Luminosité seule: the original's chromaticity, the corrected
    // luminance, as if the exposure had been changed.
    final k = c[1] / o[1];
    same(const CorrectionMix(hue: 0, saturation: 0).blendXyz(o, c),
        [o[0] * k, o[1] * k, o[2] * k]);
    // Couleurs seules: the corrected chromaticity at the original luminance.
    final j = o[1] / c[1];
    same(const CorrectionMix(lightness: 0).blendXyz(o, c),
        [c[0] * j, c[1] * j, c[2] * j]);
  });

  test('Profil ICC généré relu à l\'identique', () {
    for (final cs in [ColorSpace.srgb, ColorSpace.adobeRgb]) {
      final back = ColorSpace.fromIcc(buildIccProfile(cs, cs.name))!;
      expect(back.name, cs.name);
      for (var i = 0; i < 3; i++) {
        for (var j = 0; j < 3; j++) {
          expect(back.toXyz[i][j], closeTo(cs.toXyz[i][j], 1e-4));
        }
      }
      for (var v = 0.05; v < 1; v += 0.1) {
        expect(back.trc[0].toLinear(v), closeTo(cs.trc[0].toLinear(v), 2e-3));
      }
    }
  });

  test('TIFF écrit puis relu', () {
    final blob = Uint8List.fromList(List.generate(100, (i) => i));
    final bytes = writeTiff(OutIfd([
      OutEntry.long(0x100, [10]),
      OutEntry.ascii(0x10F, 'HONOR'),
      OutEntry.rational(0x829A, [(1, 125)]),
      OutEntry.offsetsOf(0x111, [blob, blob]),
      OutEntry.ifd(0x8769, OutIfd([OutEntry.short(0x8827, [400])])),
    ]));
    final t = TiffFile.parse(bytes);
    final ifd = t.ifds.first;
    expect(ifd[0x100]!.first, 10);
    expect(ifd[0x10F]!.string, 'HONOR');
    expect(ifd[0x829A]!.values.first, closeTo(1 / 125, 1e-12));
    final offs = ifd[0x111]!.ints;
    expect(offs.length, 2);
    expect(bytes.sublist(offs[1], offs[1] + 100), blob);
    expect(ifd.exif![0x8827]!.first, 400);
  });

  test('Réduction du bruit du capteur : bruit réduit, moyenne et bord gardés',
      () async {
    const w = 240, h = 160;
    final rnd = math.Random(1);
    double gauss() =>
        math.sqrt(-2 * math.log(1 - rnd.nextDouble())) *
        math.cos(2 * math.pi * rnd.nextDouble());
    const model = NoiseModel(8e-4, 7e-6);
    // Two areas of different brightness, with a vertical edge.
    double truth(int x, int y) =>
        (x < w / 2 ? 0.05 : 0.30) * ((x + y).isEven ? 0.5 : 1);
    final cfa = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = truth(x, y);
        cfa[y * w + x] = v + gauss() * model.at(v);
      }
    }
    final est = estimateNoise(cfa, w, h);
    expect(est[1].at(0.3), closeTo(model.at(0.3), 0.15 * model.at(0.3)));

    double rms(Float32List d, int x0, int x1) {
      var s = 0.0;
      for (var y = 8; y < h - 8; y++) {
        for (var x = x0; x < x1; x++) {
          final e = d[y * w + x] - truth(x, y);
          s += e * e;
        }
      }
      return math.sqrt(s / ((h - 16) * (x1 - x0)));
    }

    final models = List.filled(4, model);
    const order = [0, 1, 2, 3];
    final out =
        await denoiseCfa(cfa, w, h, models, order, NoiseSettings.auto);
    expect(rms(out, 8, 100), lessThan(rms(cfa, 8, 100) / 3));
    expect(rms(out, 140, 232), lessThan(rms(cfa, 140, 232) / 3));
    // The edge stays where it is, not blurred.
    expect(rms(out, 116, 124), lessThan(rms(cfa, 116, 124) * 1.2));
    double mean(Float32List d) => d.reduce((a, b) => a + b) / d.length;
    expect(mean(out), closeTo(mean(cfa), 5e-4));
    // Shared between isolates: the same result.
    final shared = await denoiseCfa(cfa, w, h, models, order,
        NoiseSettings.auto, workers: 3);
    for (var i = 0; i < out.length; i += 97) {
      expect(shared[i], closeTo(out[i], 1e-6));
    }
  });

  group('Mire dessinée', () {
    /// Draws the chart in perspective on a grey background, lit from one
    /// side, with some patches hidden.
    img.Image draw(ChartLocation loc,
        {double shade = 0, Set<int> hidden = const {}}) {
      final im = img.Image(width: 900, height: 700)
        ..clear(img.ColorRgb8(120, 110, 95));
      // Image to grid, from the same four corners.
      final c = loc.cornerCenters;
      final back = Homography.fit(c, const [
        math.Point(0, 0),
        math.Point(6, 0),
        math.Point(0, 3),
        math.Point(6, 3),
      ]);
      for (var y = 0; y < im.height; y++) {
        for (var x = 0; x < im.width; x++) {
          final g = back.map(x + 0.5, y + 0.5);
          if (g.x < -0.6 || g.x > 6.6 || g.y < -0.6 || g.y > 3.6) continue;
          final col = g.x.round().clamp(0, 6), row = g.y.round().clamp(0, 3);
          final inside =
              (g.x - col).abs() < 0.435 && (g.y - row).abs() < 0.435;
          final id = row * 7 + col + 1;
          final rgb = !inside
              ? ColorSpace.srgb.labToLinear([96, 0, -1])
              : hidden.contains(id)
                  ? [0.35, 0.18, 0.12]
                  : ColorSpace.srgb.labToLinear(ChartSpec.patches[id - 1].lab);
          final light = 0.9 * math.exp(-shade * g.x / 6);
          final e = [
            for (final v in rgb)
              (srgbTrc.toEncoded((v * light).clamp(0.0, 1.0)) * 255).round(),
          ];
          im.setPixelRgb(x, y, e[0], e[1], e[2]);
        }
      }
      return im;
    }

    final loc = ChartLocation.fromCorners(const math.Point(250, 180),
        const math.Point(640, 240), const math.Point(230, 390),
        const math.Point(600, 420));

    void expectFound(ChartLocation? found) {
      expect(found, isNotNull);
      for (var i = 0; i < 4; i++) {
        expect(
            found!.cornerCenters[i].distanceTo(loc.cornerCenters[i]),
            lessThan(6));
      }
    }

    ColorProfile measure(img.Image im) => fitProfile(
        samplePatches(PixelSource.image(im), loc, space: ColorSpace.srgb),
        ColorSpace.srgb);

    test('trouvée en perspective, avec deux cases cachées', () {
      final im = draw(loc, hidden: {5, 16});
      expectFound(locateChart(im, ColorSpace.srgb));
      final p = measure(im);
      final out = [
        for (final r in p.report)
          if (r.excluded != null) r.patch.id,
      ];
      expect(out, containsAll([5, 16]));
      expect(p.warnings, isNotEmpty);
    });

    test('viseur : mire trouvée, suivie, exposition demandée', () {
      final first = checkViewfinder(draw(loc))!;
      final im = draw(loc);
      // Darker by one stop and moved a little.
      final moved = img.Image(width: im.width, height: im.height);
      img.compositeImage(moved, im, dstX: 5, dstY: -4);
      for (final p in moved) {
        for (var c = 0; c < 3; c++) {
          final v = ColorSpace.srgb.trc[c].toLinear(p[c] / 255) / 2;
          p[c] = (ColorSpace.srgb.trc[c].toEncoded(v) * 255).round();
        }
      }
      final t = Stopwatch()..start();
      final next = checkViewfinder(moved, last: first)!;
      expect(t.elapsedMilliseconds, lessThan(5000));
      for (var i = 0; i < 4; i++) {
        expect(next.corners[i].x * im.width,
            closeTo(loc.cornerCenters[i].x + 5, 4));
        expect(next.corners[i].y * im.height,
            closeTo(loc.cornerCenters[i].y - 4, 4));
      }
      expect(next.exposure - first.exposure, closeTo(1, 0.15));
      expect(
          checkViewfinder(img.Image(width: 300, height: 400), last: first),
          isNull);
    });

    test('éclairage inégal compensé', () {
      final im = draw(loc, shade: 0.7);
      expectFound(locateChart(im, ColorSpace.srgb));
      final p = measure(im);
      expect(p.meanDeLeaveOneOut!, lessThan(2.5));
      expect(p.reliability, Reliability.good);
      expect(p.warnings.join(), contains('inégal'));
    });

    test('aucune mire : rien trouvé', () {
      final im = img.Image(width: 400, height: 300)
        ..clear(img.ColorRgb8(120, 110, 95));
      expect(locateChart(im, ColorSpace.srgb), isNull);
    });
  });

  test('Coin placé à la main : calé sur le centre de la case', () {
    final im = img.Image(width: 400, height: 300)
      ..clear(img.ColorRgb8(240, 240, 238));
    img.fillRect(
      im,
      x1: 100,
      y1: 90,
      x2: 160,
      y2: 150,
      color: img.ColorRgb8(30, 50, 160),
    );
    final p = snapToPatch(PixelSource.image(im), const math.Point(118.0, 132.0), 70);
    expect(p.x, closeTo(130, 2.5));
    expect(p.y, closeTo(120, 2.5));
  });

  test('Rafale : recalée, bruit réduit, sans fantôme', () async {
    const w = 320, h = 256, black = 64, white = 1023;
    final rnd = math.Random(7);
    double gauss() =>
        math.sqrt(-2 * math.log(1 - rnd.nextDouble())) *
        math.cos(2 * math.pi * rnd.nextDouble());
    // A smooth texture; a bright square moves between the pictures.
    double truth(int x, int y, int square) =>
        x >= square && x < square + 40 && y >= 100 && y < 140
            ? 700
            : 180 + 60 * math.sin(x / 9) * math.cos(y / 7) + 40 * math.sin(x * y / 900);
    Uint16List shot(int dx, int dy, int square) => Uint16List.fromList([
          for (var y = 0; y < h; y++)
            for (var x = 0; x < w; x++)
              (black + truth(x + dx, y + dy, square) + 6 * gauss())
                  .round()
                  .clamp(0, white),
        ]);
    final dir = await Directory.systemTemp.createTemp('rafale');
    addTearDown(() => dir.delete(recursive: true));
    final first = shot(0, 0, 60);
    final dng = writeTiff(OutIfd([
      OutEntry.long(0xFE, [0]),
      OutEntry.long(0x100, [w]),
      OutEntry.long(0x101, [h]),
      OutEntry.short(0x102, [16]),
      OutEntry.short(0x103, [1]),
      OutEntry.short(0x106, [32803]),
      OutEntry.offsetsOf(0x111, [first.buffer.asUint8List()]),
      OutEntry.long(0x116, [h]),
      OutEntry.long(0x117, [w * h * 2]),
      OutEntry.short(0x828D, [2, 2]),
      OutEntry(0x828E, 1, 4, Uint8List.fromList([0, 1, 1, 2])),
      OutEntry(0xC612, 1, 4, Uint8List.fromList([1, 4, 0, 0])),
      OutEntry.rational(0xC61A, [(black, 1)]),
      OutEntry.long(0xC61D, [white]),
      OutEntry.rational(0xC621, [
        for (var i = 0; i < 9; i++) (i % 4 == 0 ? 1 : 0, 1),
      ]),
    ]));
    final path = '${dir.path}/0.dng';
    File(path).writeAsBytesSync(dng);
    final frames = <String>[];
    for (final (i, (dx, dy, q)) in const [
      (0, 0, 90), (6, -4, 120), (-12, 8, 150), (20, 14, 180), (-2, -18, 210), //
    ].indexed) {
      final f = File('${dir.path}/$i.raw')
        ..writeAsBytesSync(shot(dx, dy, q).buffer.asUint8List());
      frames.add(f.path);
    }
    final merged = readRaw(await mergeBurst(path, frames, workers: 2));
    double rms(Float32List p, bool Function(int x, int y) where) {
      var s = 0.0, n = 0;
      for (var y = 24; y < h - 24; y++) {
        for (var x = 24; x < w - 24; x++) {
          if (!where(x, y)) continue;
          final e = p[y * w + x] * (white - black) - truth(x, y, 60);
          s += e * e;
          n++;
        }
      }
      return math.sqrt(s / n);
    }

    bool still(int x, int y) => y < 80 || y > 160;
    expect(rms(readRaw(dng).cfa, still), closeTo(6, 0.3));
    expect(rms(merged.cfa, still), lessThan(3));
    expect(rms(merged.cfa, (x, y) => !still(x, y)), lessThan(9));
    await expectLater(
        mergeBurst(path, [path]), throwsFormatException);
  });

  group('Fichiers', () {
    test('CR2 (EOS 50D) : bandes, noir, motif et balance des blancs', () {
      // A flat orange picture, red pixels on odd rows.
      const w = 400, h = 260, left = 40, top = 21;
      final cfa = Uint16List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final red = y.isOdd && x.isEven, blue = y.isEven && x.isOdd;
          final light = x >= left && y >= top;
          cfa[y * w + x] = 1024 + (!light ? 0 : red ? 6000 : blue ? 1500 : 4000);
        }
      }
      final s = readRaw(buildCr2(cfa, w, h,
          borders: [left, top, w - 5, h - 3],
          whiteBalance: [2048, 1024, 1024, 1536]));
      expect(s.pattern, [1, 2, 0, 1]);
      expect(s.width, w - 4 - left);
      expect(s.cfa[s.width], closeTo(6000 / (15763 - 1024), 1e-4));
      expect(s.cfa[1], closeTo(1500 / (15763 - 1024), 1e-4));
      expect(s.neutral[0] / s.neutral[1], closeTo(0.5, 1e-6));
      expect(s.neutral[2] / s.neutral[1], closeTo(1024 / 1536, 1e-6));
    });

    test('JPEG sans perte : prédicteurs et bruit fort', () {
      final rnd = math.Random(3);
      final s = Uint16List.fromList(
          [for (var i = 0; i < 64 * 50; i++) 6000 + rnd.nextInt(5000)]);
      for (final p in [1, 4, 6, 7]) {
        final j = LosslessJpeg.decode(
            encodeLosslessJpeg(s, 32, 50, predictor: p));
        expect(j.samples, s, reason: 'prédicteur $p');
      }
      expect(
          () => LosslessJpeg.decode(Uint8List.sublistView(
              encodeLosslessJpeg(s, 32, 50), 0, 40)),
          throwsFormatException);
    });

    for (final deep in [false, true]) {
      test('TIFF ${deep ? 16 : 8} bits : relu, corrigé, orientation gardée',
          () async {
        final max = deep ? 65535 : 255;
        final im = img.Image(
            width: 90,
            height: 70,
            format: deep ? img.Format.uint16 : img.Format.uint8);
        for (final p in im) {
          p
            ..r = p.x * max ~/ 90
            ..g = p.y * max ~/ 70
            ..b = max ~/ 3;
        }
        final px = deep ? im.buffer.asUint16List() : im.buffer.asUint8List();
        final bytes = Uint8List.sublistView(px as TypedData);
        final file = writeTiff(OutIfd([
          OutEntry.long(0x100, [90]),
          OutEntry.long(0x101, [70]),
          OutEntry.short(0x102, List.filled(3, deep ? 16 : 8)),
          OutEntry.short(0x103, [1]),
          OutEntry.short(0x106, [2]),
          OutEntry.offsetsOf(0x111, [bytes]),
          OutEntry.short(0x112, [6]),
          OutEntry.short(0x115, [3]),
          OutEntry.long(0x116, [70]),
          OutEntry.long(0x117, [bytes.length]),
          OutEntry.ascii(0x110, 'Appareil'),
        ]));
        final photo = await Photo.decode(file);
        expect(photo.kind, 'TIFF');
        expect((photo.image.width, photo.image.height), (70, 90));
        // Stored bottom left, shown top left.
        expect(photo.image.getPixel(0, 0).g, closeTo(69 * 255 / 70, 1.5));

        final out = await correctInPlace(file, _neutralProfile());
        final again = readTiff(out);
        expect(again.is16, deep);
        expect(again.orientation, 6);
        expect(again.ifd0[0x110]!.string, 'Appareil');
        final q = again.image.getPixel(45, 35);
        expect(q.r, closeTo(45 * max ~/ 90, max * 0.012));
        expect(q.g, closeTo(35 * max ~/ 70, max * 0.012));
      });
    }

    test('Table .cube : format et valeurs', () {
      final lines = profileToCube(_neutralProfile(), 'Salon').trim().split('\n');
      expect(lines[0], 'TITLE "Salon"');
      expect(lines[1], 'LUT_3D_SIZE 33');
      expect(lines.length, 4 + 33 * 33 * 33);
      final mid = lines[4 + 16 + 16 * 33 + 16 * 33 * 33].split(' ');
      for (final v in mid) {
        expect(double.parse(v), closeTo(0.5, 0.012));
      }
    });
  });

  test('Points alignés : pas de plantage de la recherche', () {
    expect(
        () => ChartLocation.fromCorners(const math.Point(0, 0),
            const math.Point(1, 0), const math.Point(2, 0),
            const math.Point(3, 0)),
        throwsStateError);
  });

  test('Orientation : indices de lecture identiques à bakeOrientation', () {
    final im = img.Image(width: 3, height: 2);
    for (var i = 0; i < 6; i++) {
      im.setPixelRgb(i % 3, i ~/ 3, i, 0, 0);
    }
    for (var o = 1; o <= 8; o++) {
      final baked = img.bakeOrientation(
          im.clone()..exif.imageIfd.orientation = o);
      final u = uprightIndex(3, 2, o);
      expect((u.width, u.height), (baked.width, baked.height));
      for (var y = 0; y < u.height; y++) {
        for (var x = 0; x < u.width; x++) {
          expect(u.start + x * u.stepX + y * u.stepY, baked.getPixel(x, y).r,
              reason: 'orientation $o');
        }
      }
    }
  });

  test('Réduction de taille : moyenne exacte', () {
    final im = img.Image(width: 7, height: 5);
    for (final p in im) {
      p
        ..r = p.x * 30
        ..g = p.y * 40
        ..b = 90;
    }
    final s = shrink(im, 3, 2);
    var r = 0.0, g = 0.0;
    for (final p in s) {
      r += p.r;
      g += p.g;
      expect(p.b, 90);
    }
    expect(r / 6, closeTo(90, 1));
    expect(g / 6, closeTo(80, 1));
  });
}
