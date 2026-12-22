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

/// "Corriger avec": one card for the chart of this photo, one for the
/// active profile. Each card is selected with a tap, and carries its own
/// actions (report and adjust the chart, load a profile). A card with
/// nothing to select (chart not found, no profile) leads to the action that
/// fills it.
class SourceCards extends StatelessWidget {
  final AppState state;
  const SourceCards({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final idle = state.idle;
    final cp = state.chartProfile;
    final active = state.activeProfile;
    final Widget chartCard;
    switch (state.chartState) {
      case ChartState.searching:
        chartCard = const SourceCard(
          title: 'La mire',
          subtitle: 'Recherche en cours…',
          selected: false,
          tools: [
            Padding(
              padding: EdgeInsets.all(18),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ],
        );
      case ChartState.found when cp != null:
        chartCard = SourceCard(
          title: 'La mire',
          subtitle: [
            if (cp.reliability != null) 'Fiabilité ${cp.reliability!.label}',
            if (cp.meanDeLeaveOneOut != null)
              'écart attendu ${deText(cp.meanDeLeaveOneOut!)}',
          ].join(' · '),
          warn: cp.reliability == Reliability.low,
          selected: state.source == CorrectionSource.chart,
          onTap: idle ? () => state.setSource(CorrectionSource.chart) : null,
          tools: [
            CardTool(
              icon: Icons.bar_chart,
              label: 'Rapport',
              onPressed: () => showReport(context, cp),
            ),
            CardTool(
              icon: Icons.crop_free,
              label: 'Ajuster',
              onPressed: idle ? state.startDesignate : null,
            ),
          ],
        );
      default:
        chartCard = SourceCard(
          title: 'Mire non trouvée',
          subtitle: 'Touche pour la désigner',
          call: true,
          selected: false,
          onTap: idle ? state.startDesignate : null,
          tools: [
            CardTool(
              icon: Icons.crop_free,
              label: 'Désigner',
              accent: true,
              onPressed: idle ? state.startDesignate : null,
            ),
          ],
        );
    }
    void pick() => showProfilePicker(context, state);
    final profileCard = active == null
        ? SourceCard(
            title: 'Aucun profil',
            subtitle: 'Touche pour en charger un',
            call: true,
            selected: false,
            onTap: idle ? pick : null,
            tools: [
              CardTool(
                icon: Icons.folder_open,
                label: 'Charger',
                accent: true,
                onPressed: idle ? pick : null,
              ),
            ],
          )
        : SourceCard(
            title: 'Profil actif',
            subtitle: state.kindMismatch(active)
                ? 'Mesuré sur un ${active.sourceKind == 'raw' ? 'RAW' : 'JPEG'}'
                : [
                    if (active.sourceName != null)
                      AppState.baseName(active.sourceName!),
                    frenchDate(active.created.toLocal()),
                  ].join(' · '),
            warn: state.kindMismatch(active),
            selected: state.source == CorrectionSource.profile,
            onTap: idle
                ? () => state.setSource(CorrectionSource.profile)
                : null,
            tools: [
              CardTool(
                icon: Icons.folder_open,
                label: 'Charger',
                onPressed: idle ? pick : null,
              ),
            ],
          );
    return Semantics(
      label: 'Corriger avec',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [chartCard, const SizedBox(height: 8), profileCard],
      ),
    );
  }
}

/// A small labelled icon button inside a [SourceCard].
class CardTool extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool accent;
  const CardTool({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.accent = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = onPressed == null
        ? scheme.onSurface.withValues(alpha: 0.38)
        : accent
        ? scheme.primary
        : scheme.onSurfaceVariant;
    return Tooltip(
      message: label,
      child: Material(
        color: accent
            ? scheme.primaryContainer.withValues(alpha: 0.5)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onPressed,
          child: SizedBox(
            width: 68,
            height: 52,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 22, color: fg),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SourceCard extends StatelessWidget {
  final String title, subtitle;
  final bool selected, warn;

  /// The card calls for an action (nothing to select yet).
  final bool call;
  final VoidCallback? onTap;
  final List<Widget> tools;
  const SourceCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    this.onTap,
    this.tools = const [],
    this.warn = false,
    this.call = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final fg = enabled || selected
        ? scheme.onSurface
        : scheme.onSurface.withValues(alpha: 0.5);
    return Semantics(
      inMutuallyExclusiveGroup: !call,
      checked: call ? null : selected,
      button: true,
      enabled: enabled,
      child: Material(
        color: selected
            ? scheme.primaryContainer.withValues(alpha: 0.35)
            : scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
              child: Row(
                children: [
                  Icon(
                    call
                        ? Icons.add_circle_outline
                        : selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 20,
                    color: selected
                        ? scheme.primary
                        : call
                        ? scheme.primary
                        : fg,
                  ),
                  const SizedBox(width: 12),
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
                            fontSize: 16,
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
                                : call
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  ...tools,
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
