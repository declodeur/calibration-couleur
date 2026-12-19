import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';

/// Sliders choosing how much of the correction to apply.
class MixSheet extends StatefulWidget {
  final CorrectionMix initial;
  final ValueChanged<CorrectionMix> onChanged;
  const MixSheet({super.key, required this.initial, required this.onChanged});

  @override
  State<MixSheet> createState() => _MixSheetState();
}

class _MixSheetState extends State<MixSheet> {
  late CorrectionMix _mix = widget.initial;

  void _set(CorrectionMix m, {bool commit = true}) {
    setState(() => _mix = m);
    if (commit) widget.onChanged(m);
  }

  Widget _slider(String label, String help, double value,
      CorrectionMix Function(double) make) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Expanded(
              child: Text(label, style: Theme.of(context).textTheme.titleSmall)),
          Text('${(value * 100).round()} %'),
        ]),
        Text(help, style: Theme.of(context).textTheme.bodySmall),
        Slider(
          value: value,
          divisions: 20,
          onChanged: (v) => _set(make(v), commit: false),
          onChangeEnd: (v) => _set(make(v)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = _mix;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Doser la correction',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              ActionChip(
                  label: const Text('Complète'),
                  onPressed: () => _set(CorrectionMix.full)),
              ActionChip(
                  label: const Text('Couleurs seules'),
                  onPressed: () => _set(const CorrectionMix(lightness: 0))),
              ActionChip(
                  label: const Text('Luminosité seule'),
                  onPressed: () =>
                      _set(const CorrectionMix(hue: 0, saturation: 0))),
            ]),
            const SizedBox(height: 12),
            _slider('Luminosité', 'Exposition et contraste', m.lightness,
                (v) => CorrectionMix(lightness: v, hue: m.hue, saturation: m.saturation)),
            _slider('Teinte', 'Balance des blancs et justesse des teintes', m.hue,
                (v) => CorrectionMix(lightness: m.lightness, hue: v, saturation: m.saturation)),
            _slider('Saturation', 'Intensité des couleurs', m.saturation,
                (v) => CorrectionMix(lightness: m.lightness, hue: m.hue, saturation: v)),
            Text(
                'Le dosage est enregistré avec le profil et s\'applique aussi '
                'aux photos enregistrées.',
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}
