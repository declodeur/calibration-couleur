import 'dart:math' as math;
import 'dart:typed_data';

import 'package:calibration_couleur/core/dng.dart';
import 'package:calibration_couleur/core/engine.dart';
import 'package:calibration_couleur/core/icc_writer.dart';
import 'package:calibration_couleur/core/tiff.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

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
    final profile = ColorProfile(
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

  test('Bruit de chrominance réduit, moyenne conservée', () {
    const w = 400, h = 300;
    final rnd = math.Random(1);
    final rgb = Float32List(w * h * 3);
    for (var i = 0; i < rgb.length; i += 3) {
      final l = 0.04 * (rnd.nextDouble() - 0.5);
      rgb[i] = 0.20 + l + 0.03 * (rnd.nextDouble() - 0.5);
      rgb[i + 1] = 0.15 + l + 0.03 * (rnd.nextDouble() - 0.5);
      rgb[i + 2] = 0.10 + l + 0.03 * (rnd.nextDouble() - 0.5);
    }
    double mean(int c) {
      var s = 0.0;
      for (var i = c; i < rgb.length; i += 3) {
        s += rgb[i];
      }
      return s / (w * h);
    }

    double chromaSd() {
      var s = 0.0, s2 = 0.0;
      for (var i = 0; i < rgb.length; i += 3) {
        final d = rgb[i] - rgb[i + 2];
        s += d;
        s2 += d * d;
      }
      final m = s / (w * h);
      return math.sqrt(s2 / (w * h) - m * m);
    }

    final before = [mean(0), mean(1), mean(2)], sd0 = chromaSd();
    final nr = chromaDenoise(rgb, w, 0, 0, w, h, [1, 1, 1]);
    expect(nr.radius, greaterThan(0));
    expect(chromaSd(), lessThan(sd0 / 2));
    for (var c = 0; c < 3; c++) {
      expect(mean(c), closeTo(before[c], 0.002));
    }
  });
}
