import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';

/// "Fiabilité bonne", with what lowers it underneath.
class ReliabilityNote extends StatelessWidget {
  final ColorProfile profile;
  const ReliabilityNote({super.key, required this.profile});

  static Color color(Reliability r) => switch (r) {
    Reliability.good => const Color(0xFF7EE2A8),
    Reliability.medium => const Color(0xFFFFC46B),
    Reliability.low => const Color(0xFFFF9A8B),
  };
  static IconData icon(Reliability r) => switch (r) {
    Reliability.good => Icons.check_circle_outline,
    Reliability.medium => Icons.info_outline,
    Reliability.low => Icons.warning_amber,
  };

  @override
  Widget build(BuildContext context) {
    final r = profile.reliability;
    if (r == null) return const SizedBox();
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon(r), size: 20, color: color(r)),
            const SizedBox(width: 8),
            Text('Fiabilité ${r.label}', style: theme.textTheme.titleMedium),
          ],
        ),
        for (final w in profile.warnings)
          Padding(
            padding: const EdgeInsets.only(left: 28, top: 2),
            child: Text('$w.', style: theme.textTheme.bodyMedium),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}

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
          ReliabilityNote(profile: profile),
          if (r.isEmpty && summary == null)
            const Text('Ce profil a été chargé sans rapport de mesure.'),
          if (r.isEmpty && summary != null)
            Text(
              'Profil chargé. ΔE2000 moyen avant ${summary['dE2000MeanBefore']}, '
              'après ${summary['dE2000MeanAfter']}'
              '${summary['dE2000MeanLeaveOneOut'] != null ? ', validation croisée ${summary['dE2000MeanLeaveOneOut']}' : ''}.',
            ),
          if (r.isNotEmpty) ...[
            Text(
              'ΔE2000 moyen sur les patchs : '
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
            Text(
              'Sous 1, la différence est invisible ; sous 2-3, à peine '
              'perceptible côte à côte.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const SizedBox(width: 28),
                for (final t in const ['Avant', 'Après', 'Réf.'])
                  SizedBox(
                    width: 44,
                    child: Text(
                      t,
                      style: theme.textTheme.labelSmall,
                      textAlign: TextAlign.center,
                    ),
                  ),
                const SizedBox(width: 8),
                const Expanded(child: SizedBox()),
                SizedBox(
                  width: 120,
                  child: Text(
                    'ΔE avant → après',
                    style: theme.textTheme.labelSmall,
                    textAlign: TextAlign.right,
                  ),
                ),
              ],
            ),
            for (final p in r)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    SizedBox(
                      width: 28,
                      child: Text(
                        '${p.patch.id}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    _swatch(p.measuredLab),
                    _swatch(p.correctedLab),
                    _swatch(p.referenceLab),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        p.patch.name +
                            (p.clipped
                                ? ' (écrêté)'
                                : p.excluded != null
                                ? ' (non utilisé)'
                                : ''),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    SizedBox(
                      width: 120,
                      child: Text(
                        '${p.deBefore.toStringAsFixed(1)} → ${p.deAfter.toStringAsFixed(2)}',
                        textAlign: TextAlign.right,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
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

/// The same report laid out like the chart itself (7 × 4), sized to fit a
/// computer screen without scrolling.
class ReportDialog extends StatelessWidget {
  final ColorProfile profile;
  const ReportDialog({super.key, required this.profile});

  static String _n(double v, int d) =>
      v.toStringAsFixed(d).replaceAll('.', ',');

  Widget _swatch(List<double> lab) {
    final c = labToSrgb8(lab);
    return Expanded(
      child: Container(
        height: 34,
        decoration: BoxDecoration(
          color: Color.fromARGB(255, c[0], c[1], c[2]),
          border: Border.all(color: Colors.white24, width: 0.5),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = profile.report;
    final loo = profile.meanDeLeaveOneOut;
    final byId = {for (final p in r) p.patch.id: p};
    final tab = theme.textTheme.bodySmall?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Précision du profil',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Fermer',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              ReliabilityNote(profile: profile),
              if (r.isEmpty)
                const Text('Ce profil a été chargé sans rapport de mesure.')
              else ...[
                Wrap(
                  spacing: 24,
                  runSpacing: 4,
                  children: [
                    Text(
                      'ΔE2000 moyen : ${_n(profile.meanDeBefore, 1)} avant, '
                      '${_n(profile.meanDeAfter, 2)} après '
                      '(max ${_n(profile.maxDeAfter, 2)})',
                    ),
                    if (loo != null) Text('Validation croisée : ${_n(loo, 1)}'),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Validation croisée : erreur sur un patch retiré du calcul, '
                  'estimation prudente pour les couleurs entre les patchs. '
                  'Sous 1, la différence est invisible ; sous 2-3, à peine '
                  'perceptible côte à côte. Chaque case : avant, après, '
                  'référence.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                for (var row = 0; row < 4; row++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      children: [
                        for (var col = 0; col < 7; col++)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                              ),
                              child: Builder(
                                builder: (_) {
                                  final p = byId[row * 7 + col + 1];
                                  if (p == null) return const SizedBox();
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(4),
                                        child: Row(
                                          children: [
                                            _swatch(p.measuredLab),
                                            _swatch(p.correctedLab),
                                            _swatch(p.referenceLab),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${p.patch.id}. ${p.patch.name}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall,
                                      ),
                                      Text(
                                        '${_n(p.deBefore, 1)} → ${_n(p.deAfter, 2)}'
                                        '${p.clipped
                                            ? ' · écrêté'
                                            : p.excluded != null
                                            ? ' · non utilisé'
                                            : ''}',
                                        style: tab,
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
