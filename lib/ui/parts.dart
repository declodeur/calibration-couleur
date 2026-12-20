import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import 'app_state.dart';
import 'report_sheet.dart';

const _months = [
  'janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', //
  'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.',
];

String frenchDate(DateTime d) {
  final hh = d.hour.toString().padLeft(2, '0');
  final mm = d.minute.toString().padLeft(2, '0');
  return '${d.day} ${_months[d.month - 1]}, $hh:$mm';
}

String profileTitle(ColorProfile p) =>
    'Mire du ${frenchDate(p.created.toLocal())}';

String deText(double v, {int digits = 1}) =>
    v.toStringAsFixed(digits).replaceAll('.', ',');

String profileDetail(ColorProfile p) {
  final parts = <String>[];
  final loo = p.meanDeLeaveOneOut;
  if (loo != null) parts.add('précision estimée ΔE ${deText(loo)}');
  parts.add(p.mix.isFull ? 'correction complète' : 'correction dosée');
  return parts.join(' · ');
}

void showReport(BuildContext context, ColorProfile p) {
  if (MediaQuery.sizeOf(context).width >= 900) {
    showDialog<void>(
      context: context,
      builder: (_) => ReportDialog(profile: p),
    );
    return;
  }
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => ReportSheet(profile: p),
  );
}

/// The 28 reference colours, as a small picture of the chart.
class ChartSwatch extends StatelessWidget {
  final double width;
  const ChartSwatch({super.key, this.width = 44});

  @override
  Widget build(BuildContext context) {
    final cell = (width - 6) / 7;
    return ExcludeSemantics(
      child: Container(
        width: width,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: const Color(0xFFECEBE7),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Wrap(
          children: [
            for (final p in ChartSpec.patches)
              Builder(
                builder: (_) {
                  final c = labToSrgb8(p.lab);
                  return Container(
                    width: cell,
                    height: cell,
                    color: Color.fromARGB(255, c[0], c[1], c[2]),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

class KindBadge extends StatelessWidget {
  final bool raw;
  const KindBadge({super.key, required this.raw});
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        raw ? 'RAW' : 'JPEG',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: scheme.onSecondaryContainer,
        ),
      ),
    );
  }
}

/// What the automatic search found, with the actions that follow from it.
class ChartStatus extends StatelessWidget {
  final AppState state;
  const ChartStatus({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cp = state.chartProfile;
    final Widget icon;
    final String text;
    Widget? action;
    switch (state.chartState) {
      case ChartState.searching:
        icon = const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
        text = 'Recherche de la mire…';
      case ChartState.found when cp != null:
        icon = const Icon(
          Icons.check_circle,
          color: Color(0xFF7EE2A8),
          size: 20,
        );
        text =
            'Mire détectée · ΔE ${deText(cp.meanDeBefore)} → '
            '${deText(cp.meanDeAfter)}';
        action = TextButton(
          onPressed: () => showReport(context, cp),
          child: const Text('Rapport'),
        );
      case ChartState.missing:
        icon = Icon(
          Icons.search_off,
          color: theme.colorScheme.outline,
          size: 20,
        );
        text = 'Pas de mire trouvée';
        action = TextButton(
          onPressed: state.idle ? state.startDesignate : null,
          child: const Text('Désigner la mire'),
        );
      default:
        icon = const SizedBox(width: 20);
        text = '';
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(
        children: [
          icon,
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
          ?action,
        ],
      ),
    );
  }
}

/// "Corriger avec" : the chart of this photo, or the active profile.
class SourceChoice extends StatelessWidget {
  final AppState state;
  final bool vertical;
  const SourceChoice({super.key, required this.state, this.vertical = false});

  @override
  Widget build(BuildContext context) {
    final chartOk = state.chartProfile != null;
    final active = state.activeProfile;
    final chartSub = switch (state.chartState) {
      ChartState.searching => 'recherche…',
      ChartState.missing => 'non trouvée',
      _ => 'de cette photo',
    };
    final profileSub = active == null
        ? 'aucun'
        : state.kindMismatch(active)
        ? 'mesuré sur un ${active.sourceKind == 'raw' ? 'RAW' : 'JPEG'}'
        : frenchDate(active.created.toLocal());
    final cards = [
      _SourceCard(
        title: 'La mire',
        subtitle: chartSub,
        selected: state.source == CorrectionSource.chart,
        enabled: chartOk && state.idle,
        onTap: () => state.setSource(CorrectionSource.chart),
      ),
      _SourceCard(
        title: 'Profil actif',
        subtitle: profileSub,
        warn: state.kindMismatch(active),
        selected: state.source == CorrectionSource.profile,
        enabled: active != null && state.idle,
        onTap: () => state.setSource(CorrectionSource.profile),
      ),
    ];
    return Semantics(
      label: 'Corriger avec',
      child: vertical
          ? Column(children: [cards[0], const SizedBox(height: 8), cards[1]])
          : Row(
              children: [
                Expanded(child: cards[0]),
                const SizedBox(width: 8),
                Expanded(child: cards[1]),
              ],
            ),
    );
  }
}

class _SourceCard extends StatelessWidget {
  final String title, subtitle;
  final bool selected, enabled, warn;
  final VoidCallback onTap;
  const _SourceCard({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.enabled,
    required this.onTap,
    this.warn = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = enabled
        ? scheme.onSurface
        : scheme.onSurface.withValues(alpha: 0.4);
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      button: true,
      enabled: enabled,
      child: Material(
        color: selected
            ? scheme.primaryContainer.withValues(alpha: 0.35)
            : scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: enabled ? onTap : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 20,
                    color: selected ? scheme.primary : fg,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            color: fg,
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                          ),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: warn
                                ? const Color(0xFFFFB86B)
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Presets and the three sliders that dose the correction.
class MixControls extends StatefulWidget {
  final CorrectionMix mix;
  final ValueChanged<CorrectionMix> onChanged;
  final bool compact;
  const MixControls({
    super.key,
    required this.mix,
    required this.onChanged,
    this.compact = false,
  });

  @override
  State<MixControls> createState() => _MixControlsState();
}

class _MixControlsState extends State<MixControls> {
  late CorrectionMix _mix = widget.mix;

  @override
  void didUpdateWidget(MixControls old) {
    super.didUpdateWidget(old);
    if (old.mix != widget.mix) _mix = widget.mix;
  }

  static const _presets = [
    CorrectionMix.full,
    CorrectionMix(lightness: 0),
    CorrectionMix(hue: 0, saturation: 0),
  ];

  bool _same(CorrectionMix a, CorrectionMix b) =>
      a.lightness == b.lightness &&
      a.hue == b.hue &&
      a.saturation == b.saturation;

  void _commit(CorrectionMix m) {
    setState(() => _mix = m);
    widget.onChanged(m);
  }

  Widget _slider(
    String label,
    String help,
    double value,
    CorrectionMix Function(double) make,
  ) {
    final theme = Theme.of(context);
    final pct = '${(value * 100).round()} %';
    if (widget.compact) {
      return Row(
        children: [
          SizedBox(width: 88, child: Text(label)),
          Expanded(
            child: Slider(
              value: value,
              divisions: 20,
              semanticFormatterCallback: (_) => pct,
              onChanged: (v) => setState(() => _mix = make(v)),
              onChangeEnd: (v) => _commit(make(v)),
            ),
          ),
          SizedBox(
            width: 48,
            child: Text(
              pct,
              textAlign: TextAlign.right,
              softWrap: false,
              style: const TextStyle(
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(label, style: theme.textTheme.titleSmall)),
            Text(pct),
          ],
        ),
        Text(help, style: theme.textTheme.bodySmall),
        Slider(
          value: value,
          divisions: 20,
          semanticFormatterCallback: (_) => pct,
          onChanged: (v) => setState(() => _mix = make(v)),
          onChangeEnd: (v) => _commit(make(v)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = _mix;
    final preset = [
      for (var i = 0; i < 3; i++)
        if (_same(m, _presets[i])) i,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Complète')),
            ButtonSegment(value: 1, label: Text('Couleurs')),
            ButtonSegment(value: 2, label: Text('Luminosité')),
          ],
          selected: preset.toSet(),
          emptySelectionAllowed: true,
          showSelectedIcon: false,
          style: const ButtonStyle(
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 4),
            ),
            textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 13)),
          ),
          onSelectionChanged: (s) {
            if (s.isNotEmpty) _commit(_presets[s.first]);
          },
        ),
        SizedBox(height: widget.compact ? 4 : 12),
        _slider(
          'Luminosité',
          'Exposition et contraste',
          m.lightness,
          (v) =>
              CorrectionMix(lightness: v, hue: m.hue, saturation: m.saturation),
        ),
        _slider(
          'Teinte',
          'Balance des blancs et justesse des teintes',
          m.hue,
          (v) => CorrectionMix(
            lightness: m.lightness,
            hue: v,
            saturation: m.saturation,
          ),
        ),
        _slider(
          'Saturation',
          'Intensité des couleurs',
          m.saturation,
          (v) =>
              CorrectionMix(lightness: m.lightness, hue: m.hue, saturation: v),
        ),
      ],
    );
  }
}

/// Listens to [AppState.messages] and shows them as snack bars.
class MessageListener extends StatefulWidget {
  final AppState state;
  final Widget child;
  const MessageListener({super.key, required this.state, required this.child});

  @override
  State<MessageListener> createState() => _MessageListenerState();
}

class _MessageListenerState extends State<MessageListener> {
  late final _sub = widget.state.messages.listen((text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  });

  @override
  void initState() {
    super.initState();
    _sub;
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Kept profiles, newest first, and a way to load one from a file.
Future<void> showProfilePicker(BuildContext context, AppState state) {
  final wide = MediaQuery.sizeOf(context).width >= 900;
  Widget body(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) {
      final theme = Theme.of(context);
      final active = state.activeProfile;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Choisir un profil', style: theme.textTheme.titleLarge),
          ),
          if (state.library.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Aucun profil gardé pour l\'instant : chaque mire mesurée '
                'est ajoutée ici.',
              ),
            ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final sp in state.library)
                  ListTile(
                    minTileHeight: 64,
                    leading: const ChartSwatch(),
                    title: Text(profileTitle(sp.profile)),
                    subtitle: Text(
                      '${sp.profile.sourceKind == 'raw' ? 'RAW' : 'JPEG'}'
                      '${sp.profile.sourceName != null ? ' · ${sp.profile.sourceName}' : ''}'
                      '${sp.profile.meanDeLeaveOneOut != null ? ' · ΔE ${deText(sp.profile.meanDeLeaveOneOut!)}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    selected:
                        active != null && active.created == sp.profile.created,
                    trailing: IconButton(
                      tooltip: 'Retirer de la liste',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => state.deleteStoredProfile(sp),
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      state.useStoredProfile(sp);
                    },
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              icon: const Icon(Icons.folder_open),
              label: const Text('Ouvrir un fichier .json…'),
              onPressed: () {
                Navigator.pop(context);
                state.loadProfile();
              },
            ),
          ),
        ],
      );
    },
  );
  if (wide) {
    return showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640),
          child: Padding(
            padding: const EdgeInsets.only(top: 20),
            child: body(context),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.8,
      ),
      child: SafeArea(child: body(context)),
    ),
  );
}
