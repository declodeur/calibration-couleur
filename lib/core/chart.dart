import 'color_space.dart';
import 'linalg.dart';

/// One patch of the Scuadra ColorMix Medium chart.
///
/// Reference values are the printed Adobe RGB (1998) values. The printed Lab
/// values of patches 15, 16, 19, 20 and 21 are misprinted on the card, so the
/// Lab reference is computed from Adobe RGB instead (D50, matches the 23 other
/// printed Lab values within 1.1 dE).
class ChartPatch {
  final int id; // 1..28, reading order
  final String name;
  final List<int> rgb98;
  const ChartPatch(this.id, this.name, this.rgb98);

  int get row => (id - 1) ~/ 7;
  int get col => (id - 1) % 7;
  bool get isNeutral => id >= 22;

  /// Reference colour (CIE Lab, D50).
  Vec3 get lab => _labs[id - 1];
  static final List<Vec3> _labs = [
    for (final p in ChartSpec.patches) p._computeLab(),
  ];
  Vec3 _computeLab() => ColorSpace.adobeRgb.linearToLab(
      ColorSpace.adobeRgb.encodedToLinear([for (final v in rgb98) v / 255]));
}

class ChartSpec {
  static const name = 'Scuadra ColorMix Medium';
  static const cols = 7;
  static const rows = 4;

  /// Patch side relative to the patch pitch (measured on the card: ~24 mm
  /// squares on a ~27.5 mm pitch).
  static const patchFraction = 0.87;

  static const patches = <ChartPatch>[
  ChartPatch(1, 'Bleu', [37, 73, 145]),
  ChartPatch(2, 'Turquoise clair', [147, 203, 221]),
  ChartPatch(3, 'Bleu gris', [101, 125, 158]),
  ChartPatch(4, 'Violet', [81, 55, 99]),
  ChartPatch(5, 'Orange', [209, 112, 49]),
  ChartPatch(6, 'Orange jaune', [234, 165, 37]),
  ChartPatch(7, 'Jaune', [235, 203, 50]),
  ChartPatch(8, 'Vert', [97, 144, 73]),
  ChartPatch(9, 'Vert olive foncé', [83, 95, 64]),
  ChartPatch(10, 'Vert olive', [134, 149, 48]),
  ChartPatch(11, 'Vert anis', [178, 193, 53]),
  ChartPatch(12, 'Lilas', [213, 181, 222]),
  ChartPatch(13, 'Lavande', [145, 133, 185]),
  ChartPatch(14, 'Magenta', [169, 79, 150]),
  ChartPatch(15, 'Rouge carmin', [158, 54, 63]),
  ChartPatch(16, 'Rose', [186, 90, 114]),
  ChartPatch(17, 'Rouge', [175, 65, 51]),
  ChartPatch(18, 'Chair claire', [233, 207, 181]),
  ChartPatch(19, 'Vieux rose', [185, 143, 123]),
  ChartPatch(20, 'Brun', [105, 79, 65]),
  ChartPatch(21, 'Cyan', [61, 138, 170]),
  ChartPatch(22, 'Blanc', [246, 245, 250]),
  ChartPatch(23, 'Gris 1', [208, 208, 214]),
  ChartPatch(24, 'Gris 2', [168, 170, 177]),
  ChartPatch(25, 'Gris 3', [133, 136, 142]),
  ChartPatch(26, 'Gris 4', [101, 104, 110]),
  ChartPatch(27, 'Gris 5', [69, 73, 78]),
  ChartPatch(28, 'Noir', [47, 45, 43]),
  ];
}
