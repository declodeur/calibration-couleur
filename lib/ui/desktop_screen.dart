import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import '../version.dart';
import 'app_state.dart';
import 'compare_view.dart';
import 'parts.dart';

/// Windows layout: the photo takes the window, a panel on the right walks
/// through the four steps.
class DesktopScreen extends StatefulWidget {
  final AppState state;
  const DesktopScreen({super.key, required this.state});

  @override
  State<DesktopScreen> createState() => _DesktopScreenState();
}

class _DesktopScreenState extends State<DesktopScreen> {
  RawOutput _format = RawOutput.tiff16AdobeRgb;

  AppState get s => widget.state;

  bool get _canSave => s.idle && s.photo != null && s.usedProfile != null;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): () {
          if (s.idle) s.pickPhoto();
        },
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          if (_canSave) s.savePhoto(_format);
        },
        const SingleActivator(LogicalKeyboardKey.keyG): () {
          if (s.chart != null) s.toggleGrid();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (s.manual != null) s.cancelManual();
          if (s.designating) s.cancelDesignate();
        },
      },
      child: Focus(
        autofocus: true,
        // Space held: the original, as long as the key is down.
        onKeyEvent: (node, e) {
          if (e.logicalKey != LogicalKeyboardKey.space) {
            return KeyEventResult.ignored;
          }
          if (e is KeyDownEvent) s.setPeek(true);
          if (e is KeyUpEvent) s.setPeek(false);
          return KeyEventResult.handled;
        },
        child: ListenableBuilder(
          listenable: s,
          builder: (context, _) => Scaffold(
            body: Column(
              children: [
                _topBar(context),
                SizedBox(
                  height: 3,
                  child: s.busy != null
                      ? const LinearProgressIndicator()
                      : null,
                ),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: _stage(context)),
                      const VerticalDivider(width: 1),
                      SizedBox(width: 360, child: _panel(context)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _topBar(BuildContext context) {
    final theme = Theme.of(context);
    final ph = s.photo;
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Row(
        children: [
          Text('Calibration couleur', style: theme.textTheme.titleMedium),
          const SizedBox(width: 8),
          Text(
            'v$appVersion',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          const SizedBox(width: 16),
          if (ph != null)
            Expanded(
              child: Text(
                '${ph.name ?? 'Photo'} · ${ph.isRaw ? 'RAW' : 'JPEG'} · '
                '${ph.image.width} × ${ph.image.height}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            )
          else
            const Spacer(),
          if (ph != null && s.chart != null) ...[
            const SizedBox(width: 8),
            IconButton(
              tooltip: s.showGrid
                  ? 'Masquer les carrés de la mire (G)'
                  : 'Afficher les carrés de la mire (G)',
              isSelected: s.showGrid,
              icon: const Icon(Icons.grid_off),
              selectedIcon: const Icon(Icons.grid_on),
              onPressed: s.toggleGrid,
            ),
          ],
          const SizedBox(width: 8),
          PopupMenuButton<String>(
            tooltip: 'Options',
            onSelected: (v) {
              if (v == 'forget') s.forgetProfile();
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'forget',
                enabled: s.activeProfile != null,
                child: const Text('Oublier le profil actif'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stage(BuildContext context) {
    final theme = Theme.of(context);
    final ph = s.photo;
    if (ph == null || s.shownOriginal == null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.photo_outlined,
                size: 48,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(height: 12),
              Text(
                'Ouvre une photo JPEG ou DNG (Ctrl+O).',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                'Si elle contient la mire, elle est trouvée et mesurée '
                'automatiquement. Sinon, le profil actif est appliqué.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (s.recents.isNotEmpty) ...[
                const SizedBox(height: 20),
                for (final r in s.recents.take(4))
                  TextButton.icon(
                    onPressed: s.idle ? () => s.openPath(r.path) : null,
                    icon: const Icon(Icons.history, size: 18),
                    label: Text('${r.name} · ${frenchDate(r.when)}'),
                  ),
              ],
            ],
          ),
        ),
      );
    }
    final placing = s.manual != null;
    return Stack(
      children: [
        Positioned.fill(
          child: ColoredBox(
            color: const Color(0xFF0B0C0E),
            child: CompareView(
              before: s.shownOriginal!,
              after: s.shownCorrected,
              controller: s.viewer,
              forceBefore: s.peekBefore,
              fullWidth: ph.image.width,
              fullHeight: ph.image.height,
              chart: placing || !s.showGrid ? null : s.chart,
              manualPoints: s.manual,
              onPlace: s.tapManual,
              onZone: s.designating ? s.setZone : null,
              zone: s.designating ? s.zone : null,
              onVisible: s.setVisible,
            ),
          ),
        ),
        if (s.designating)
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: Center(
              child: Material(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          s.busy ??
                              'Entoure la mire à la souris, ou zoome dessus '
                                  '(molette) : la vue sert alors de zone.',
                        ),
                      ),
                      const SizedBox(width: 12),
                      FilledButton(
                        onPressed: s.idle ? s.searchZone : null,
                        child: Text(
                          s.zone == null
                              ? 'Chercher dans la vue'
                              : 'Chercher dans la zone',
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: s.idle ? s.startManual : null,
                        child: const Text('Placer les 4 coins'),
                      ),
                      TextButton(
                        onPressed: s.idle ? s.cancelDesignate : null,
                        child: const Text('Annuler (Échap)'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (placing)
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: Center(
              child: Material(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Coin ${s.manual!.length + 1} sur 4 · '
                        '${AppState.cornerHelp[s.manual!.length.clamp(0, 3)]}',
                      ),
                      const SizedBox(width: 12),
                      TextButton(
                        onPressed: s.cancelManual,
                        child: const Text('Annuler (Échap)'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _title(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        letterSpacing: 0.6,
      ),
    ),
  );

  Widget _shortcut(BuildContext context, String keys) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(keys, style: const TextStyle(fontSize: 12)),
  );

  Widget _panel(BuildContext context) {
    final theme = Theme.of(context);
    final ph = s.photo;
    final used = s.usedProfile;
    final idle = s.idle;
    const tall = Size.fromHeight(44);
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            children: [
              _title(context, '1 · PHOTO'),
              OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: tall),
                onPressed: idle ? s.pickPhoto : null,
                child: Row(
                  children: [
                    const Expanded(child: Text('Ouvrir une photo…')),
                    _shortcut(context, 'Ctrl+O'),
                  ],
                ),
              ),
              _title(context, '2 · CORRECTION'),
              if (ph != null) ...[
                if (s.busy != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(s.busy!),
                  )
                else
                  ChartStatus(state: s),
                const SizedBox(height: 4),
                SourceChoice(state: s, vertical: true),
                const SizedBox(height: 10),
              ] else if (s.activeProfile != null) ...[
                Row(
                  children: [
                    const ChartSwatch(),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Profil actif : ${profileTitle(s.activeProfile!)}',
                          ),
                          Text(
                            profileDetail(s.activeProfile!),
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
              ] else
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    'Aucun profil actif : ouvre une photo de la mire, '
                    'ou charge un profil.',
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (ph != null)
                    OutlinedButton(
                      onPressed: idle ? s.startDesignate : null,
                      child: const Text('Désigner la mire'),
                    ),
                  OutlinedButton(
                    onPressed: idle
                        ? () => showProfilePicker(context, s)
                        : null,
                    child: const Text('Charger un profil…'),
                  ),
                  OutlinedButton(
                    onPressed: idle && (used ?? s.activeProfile) != null
                        ? s.exportProfile
                        : null,
                    child: const Text('Enregistrer le profil…'),
                  ),
                ],
              ),
              _title(context, '3 · DOSAGE'),
              IgnorePointer(
                ignoring: used == null || !idle,
                child: Opacity(
                  opacity: used == null ? 0.4 : 1,
                  child: MixControls(
                    compact: true,
                    mix: used?.mix ?? CorrectionMix.full,
                    onChanged: s.setMix,
                  ),
                ),
              ),
              _title(context, '4 · ENREGISTRER'),
              if (ph != null && ph.isRaw) ...[
                SegmentedButton<RawOutput>(
                  segments: [
                    ButtonSegment(
                      value: RawOutput.tiff16AdobeRgb,
                      label: Text('TIFF 16 bits'),
                    ),
                    ButtonSegment(
                      value: RawOutput.jpegSrgb,
                      label: Text('JPEG'),
                    ),
                  ],
                  selected: {_format},
                  showSelectedIcon: false,
                  onSelectionChanged: (v) => setState(() => _format = v.first),
                ),
                const SizedBox(height: 6),
                Text(
                  _format == RawOutput.tiff16AdobeRgb
                      ? 'Adobe RGB, toute la précision du RAW, pour la retouche '
                            '(≈ ${s.estimatedSizeMb(_format).round()} Mo).'
                      : 'sRGB, léger, s\'affiche correctement partout '
                            '(≈ ${s.estimatedSizeMb(_format).round()} Mo).',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
              ],
              if (ph == null || !ph.isRaw || _format == RawOutput.jpegSrgb)
                Row(
                  children: [
                    const Expanded(child: Text('Qualité JPEG')),
                    DropdownButton<int>(
                      value: s.quality,
                      items: [
                        for (final q in const [90, 95, 98, 100])
                          DropdownMenuItem(value: q, child: Text('$q')),
                      ],
                      onChanged: (q) => s.setQuality(q!),
                    ),
                  ],
                ),
            ],
          ),
        ),
        Container(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
          ),
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 10),
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: _canSave ? () => s.savePhoto(_format) : null,
                child: Row(
                  children: [
                    const Icon(Icons.download, size: 20),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('Enregistrer la photo…')),
                    Text(
                      'Ctrl+S',
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.onPrimary.withValues(
                          alpha: 0.8,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Même définition que l\'original. Date, appareil, exposition et '
                'orientation sont conservés.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
