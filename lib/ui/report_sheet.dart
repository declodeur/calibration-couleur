import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';

/// Accuracy of the profile, patch by patch (CIEDE2000).
class ReportSheet extends StatelessWidget {
  final ColorProfile profile;
  const ReportSheet({super.key, required this.profile});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = profile.report;
    final loo = profile.meanDeLeaveOneOut;
    final summary = profile.storedSummary;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.95,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          Text('Précision du profil', style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          if (r.isEmpty && summary == null)
            const Text('Ce profil a été chargé sans rapport de mesure.'),
          if (r.isEmpty && summary != null)
            Text('Profil chargé. ΔE2000 moyen avant ${summary['dE2000MeanBefore']}, '
                'après ${summary['dE2000MeanAfter']}'
                '${summary['dE2000MeanLeaveOneOut'] != null ? ', validation croisée ${summary['dE2000MeanLeaveOneOut']}' : ''}.'),
          if (r.isNotEmpty) ...[
            Text(
              'ΔE2000 moyen sur les 28 patchs : '
              '${profile.meanDeBefore.toStringAsFixed(1)} avant, '
              '${profile.meanDeAfter.toStringAsFixed(2)} après '
              '(max ${profile.maxDeAfter.toStringAsFixed(2)}).',
            ),
            if (loo != null) ...[
              const SizedBox(height: 4),
              Text(
                'Validation croisée : ${loo.toStringAsFixed(1)}. C\'est l\'erreur '
                'obtenue sur un patch quand on le retire du calcul, une estimation '
                'prudente de la précision sur les couleurs situées entre les patchs.',
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 4),
            Text('Sous 1, la différence est invisible ; sous 2-3, à peine '
                'perceptible côte à côte.',
                style: theme.textTheme.bodySmall),
            const SizedBox(height: 12),
            Row(children: [
              const SizedBox(width: 28),
              for (final t in const ['Avant', 'Après', 'Réf.'])
                SizedBox(
                    width: 44,
                    child: Text(t,
                        style: theme.textTheme.labelSmall,
                        textAlign: TextAlign.center)),
              const SizedBox(width: 8),
              const Expanded(child: SizedBox()),
              SizedBox(
                  width: 120,
                  child: Text('ΔE avant → après',
                      style: theme.textTheme.labelSmall,
                      textAlign: TextAlign.right)),
            ]),
            for (final p in r)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  SizedBox(
                      width: 28,
                      child: Text('${p.patch.id}',
                          style: theme.textTheme.bodySmall)),
                  _swatch(p.measuredLab),
                  _swatch(p.correctedLab),
                  _swatch(p.referenceLab),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(
                          p.patch.name + (p.clipped ? ' (écrêté)' : ''),
                          overflow: TextOverflow.ellipsis)),
                  SizedBox(
                    width: 120,
                    child: Text(
                      '${p.deBefore.toStringAsFixed(1)} → ${p.deAfter.toStringAsFixed(2)}',
                      textAlign: TextAlign.right,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ),
                ]),
              ),
          ],
        ],
      ),
    );
  }

  Widget _swatch(List<double> lab) {
    final c = labToSrgb8(lab);
    return Container(
      width: 40,
      height: 24,
      margin: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: Color.fromARGB(255, c[0], c[1], c[2]),
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: Colors.white24),
      ),
    );
  }
}
