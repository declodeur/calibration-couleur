import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import 'app_state.dart';
import 'parts.dart';
import 'report_sheet.dart';

/// "Mire de la photo" or "Profil : …": what corrects the open photo. A side
/// with nothing in it leads to the action that fills it.
class SourceSwitch extends StatelessWidget {
  final AppState state;
  const SourceSwitch({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final active = state.activeProfile;
    return SegmentedButton<CorrectionSource>(
      style: const ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size.fromHeight(44)),
        padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)),
      ),
      showSelectedIcon: false,
      segments: [
        ButtonSegment(
          value: CorrectionSource.chart,
          label: _label(switch (state.chartState) {
            ChartState.searching => 'Mire : recherche…',
            ChartState.found => 'Mire de la photo',
            _ => 'Trouver la mire…',
          }),
        ),
        ButtonSegment(
          value: CorrectionSource.profile,
          label: _label(
            active == null
                ? 'Choisir un profil…'
                : 'Profil : ${shortProfileTitle(active)}',
          ),
        ),
      ],
      emptySelectionAllowed: true,
      selected: {if (state.usedProfile != null) state.source},
      onSelectionChanged: state.idle
          ? (v) {
              // Pressing the selected side again: nothing changes.
              if (v.isEmpty) return;
              final to = v.first;
              if (to == CorrectionSource.chart) {
                if (state.chartProfile != null) {
                  state.setSource(to);
                } else if (state.chartState != ChartState.searching) {
                  state.startDesignate();
                }
              } else if (active != null) {
                state.setSource(to);
              } else {
                showProfilePicker(context, state);
              }
            }
          : null,
    );
  }

  static Widget _label(String text) =>
      Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
}

/// One line on the correction in use: how far to trust it, and a link to
/// know more or to fix it.
class StatusLine extends StatelessWidget {
  final AppState state;
  const StatusLine({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final p = state.usedProfile;
    final busy = state.busy;
    if (busy != null) {
      return _row(context, Icons.hourglass_empty, null, busy, '', null, null);
    }
    if (state.chartState == ChartState.searching && p == null) {
      return _row(
        context,
        Icons.search,
        null,
        'Recherche de la mire…',
        '',
        null,
        null,
      );
    }
    if (p == null) {
      return _row(
        context,
        Icons.info_outline,
        const Color(0xFFFFC46B),
        'Mire non trouvée',
        '',
        'La désigner',
        state.startDesignate,
      );
    }
    if (state.source == CorrectionSource.profile) {
      final why = state.mismatch(p);
      final wrong = why != null;
      return _row(
        context,
        wrong ? Icons.warning_amber : Icons.palette_outlined,
        wrong ? const Color(0xFFFFC46B) : null,
        wrong
            ? why
            : state.chartState == ChartState.missing
            ? 'Mire non trouvée'
            : profileTitle(p),
        wrong
            ? ' : couleurs peu fiables ici'
            : state.chartState == ChartState.missing
            ? ', profil appliqué'
            : '',
        'Changer',
        () => showProfilePicker(context, state),
      );
    }
    final r = p.reliability;
    final loo = p.meanDeLeaveOneOut;
    return _row(
      context,
      r == null ? Icons.check_circle_outline : ReliabilityNote.icon(r),
      r == null ? null : ReliabilityNote.color(r),
      r == null ? 'Mire mesurée' : 'Fiabilité ${r.label}',
      loo == null ? '' : ' · écart attendu ${deText(loo)}',
      'Détails',
      () => showReport(context, p),
    );
  }

  Widget _row(
    BuildContext context,
    IconData icon,
    Color? color,
    String strong,
    String rest,
    String? link,
    VoidCallback? onLink,
  ) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 44),
    child: Row(
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: strong,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                TextSpan(text: rest),
              ],
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (link != null)
          TextButton(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(48, 44),
            ),
            onPressed: onLink,
            child: Text(link),
          ),
      ],
    ),
  );
}

/// Icon over a word, as wide as its share of the row.
class ToolButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  /// A dot shows that the setting is not the default one.
  final bool changed;
  const ToolButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.changed = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = onPressed == null
        ? scheme.onSurface.withValues(alpha: 0.38)
        : scheme.onSurface;
    return Expanded(
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onPressed,
          child: SizedBox(
            height: 60,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Badge(
                  isLabelVisible: changed,
                  smallSize: 8,
                  backgroundColor: scheme.primary,
                  child: Icon(icon, size: 24, color: fg),
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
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

/// A slider with its name and value on one line.
class NamedSlider extends StatefulWidget {
  final String label;
  final double value, max;
  final String unit;
  final ValueChanged<double> onCommit;
  const NamedSlider({
    super.key,
    required this.label,
    required this.value,
    required this.onCommit,
    this.max = 1,
    this.unit = ' %',
  });

  @override
  State<NamedSlider> createState() => _NamedSliderState();
}

class _NamedSliderState extends State<NamedSlider> {
  double? _moving;

  @override
  Widget build(BuildContext context) {
    final v = _moving ?? widget.value;
    final text = '${(v / widget.max * 100).round()}${widget.unit}';
    return Row(
      children: [
        SizedBox(width: 88, child: Text(widget.label)),
        Expanded(
          child: Slider(
            value: v.clamp(0, widget.max),
            max: widget.max,
            divisions: 20,
            semanticFormatterCallback: (_) => '${widget.label} $text',
            onChanged: (x) => setState(() => _moving = x),
            onChangeEnd: (x) {
              setState(() => _moving = null);
              widget.onCommit(x);
            },
          ),
        ),
        SizedBox(
          width: 48,
          child: Text(
            text,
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
}

/// Hue and saturation of the correction.
class ColorControls extends StatelessWidget {
  final AppState state;
  const ColorControls({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final m = state.usedProfile?.mix ?? CorrectionMix.full;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        NamedSlider(
          label: 'Teinte',
          value: m.hue,
          onCommit: (v) => state.setMix(
            CorrectionMix(
              lightness: m.lightness,
              hue: v,
              saturation: m.saturation,
            ),
          ),
        ),
        NamedSlider(
          label: 'Saturation',
          value: m.saturation,
          onCommit: (v) => state.setMix(
            CorrectionMix(lightness: m.lightness, hue: m.hue, saturation: v),
          ),
        ),
      ],
    );
  }
}

/// Exposure and contrast of the correction.
class LightControls extends StatelessWidget {
  final AppState state;
  const LightControls({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final m = state.usedProfile?.mix ?? CorrectionMix.full;
    return NamedSlider(
      label: 'Luminosité',
      value: m.lightness,
      onCommit: (v) => state.setMix(
        CorrectionMix(lightness: v, hue: m.hue, saturation: m.saturation),
      ),
    );
  }
}

/// A sheet that leaves the photo visible above it.
Future<void> showToolSheet(
  BuildContext context,
  AppState state, {
  required String title,
  required String help,
  required Widget child,
  VoidCallback? onReset,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  barrierColor: Colors.transparent,
  builder: (context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                if (onReset != null)
                  TextButton(
                    onPressed: onReset,
                    child: const Text('Réinitialiser'),
                  ),
              ],
            ),
            Text(help, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    ),
  ),
);

/// Everything about the chart of the open photo.
Future<void> showChartSheet(BuildContext context, AppState state) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => ListenableBuilder(
        listenable: state,
        builder: (context, _) {
          final cp = state.chartProfile;
          final kept = state.storedOf(state.usedProfile);
          void close(VoidCallback then) {
            Navigator.pop(context);
            then();
          }

          return SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (state.chart != null)
                    SwitchListTile(
                      secondary: const Icon(Icons.grid_on),
                      title: const Text('Afficher les carrés mesurés'),
                      value: state.showGrid,
                      onChanged: (_) => state.toggleGrid(),
                    ),
                  ListTile(
                    leading: const Icon(Icons.open_with),
                    title: const Text('Ajuster les 4 coins'),
                    subtitle: Text(
                      cp == null
                          ? 'Pose quatre poignées sur la mire'
                          : 'À partir de la position trouvée',
                    ),
                    onTap: () => close(state.startCorners),
                  ),
                  ListTile(
                    leading: const Icon(Icons.crop_free),
                    title: const Text('Chercher dans une zone'),
                    subtitle: const Text('Entoure la mire du doigt'),
                    onTap: () => close(state.startDesignate),
                  ),
                  if (cp != null)
                    ListTile(
                      leading: const Icon(Icons.bar_chart),
                      title: const Text('Rapport de mesure'),
                      onTap: () => close(() => showReport(context, cp)),
                    ),
                  if (kept != null)
                    ListTile(
                      leading: const Icon(Icons.edit_outlined),
                      title: const Text('Nommer ce profil'),
                      subtitle: const Text(
                        'Pour le retrouver, par exemple « Salon »',
                      ),
                      onTap: () => renameProfile(context, state, kept),
                    ),
                  if (state.usedProfile != null)
                    ListTile(
                      leading: const Icon(Icons.save_outlined),
                      title: const Text('Exporter le profil…'),
                      onTap: () => close(state.exportProfile),
                    ),
                  if (state.usedProfile != null)
                    ListTile(
                      leading: const Icon(Icons.view_in_ar_outlined),
                      title: const Text('Exporter en .cube…'),
                      subtitle: const Text('Pour un logiciel photo ou vidéo'),
                      onTap: () => close(state.exportCube),
                    ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          );
        },
      ),
    );

/// Asks for a profile's name.
Future<void> renameProfile(
  BuildContext context,
  AppState state,
  StoredProfile sp,
) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _NameDialog(initial: sp.profile.name ?? ''),
  );
  if (name != null) await state.renameStoredProfile(sp, name);
}

class _NameDialog extends StatefulWidget {
  final String initial;
  const _NameDialog({required this.initial});
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Nom du profil'),
    content: TextField(
      controller: _text,
      autofocus: true,
      maxLength: 40,
      textCapitalization: TextCapitalization.sentences,
      decoration: const InputDecoration(
        hintText: 'Salon, Flash, Extérieur nuageux…',
      ),
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Annuler'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _text.text),
        child: const Text('Enregistrer'),
      ),
    ],
  );
}
