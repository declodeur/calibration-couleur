import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import '../version.dart';
import 'app_state.dart';
import 'batch_screen.dart';
import 'compare_view.dart';
import 'noise_screen.dart';
import 'parts.dart';
import 'tools.dart';

/// Windows layout: the photo and the strip of open photos, with the settings
/// in a panel on the right.
class DesktopScreen extends StatefulWidget {
  final AppState state;
  const DesktopScreen({super.key, required this.state});

  @override
  State<DesktopScreen> createState() => _DesktopScreenState();
}

class _DesktopScreenState extends State<DesktopScreen> {
  RawOutput _format = RawOutput.tiff16AdobeRgb;
  bool _dropping = false;
  Size _stageSize = Size.zero;

  /// Photos dropped on the window: they join the strip, and the first new
  /// one opens.
  void _drop(DropDoneDetails d) {
    setState(() => _dropping = false);
    final photos = [
      for (final f in d.files) (f.path, f.path.split(RegExp(r'[\\/]')).last),
    ];
    if (photos.isEmpty || s.batchRunning) return;
    if (s.addToBatch(photos) == 0) return;
    final first = photos.firstWhere((p) => AppState.isPhotoName(p.$2));
    if (s.idle) s.openPath(first.$1);
  }

  Future<void> _pick() async {
    if (!await s.pickPhoto()) return;
    final path = s.photoPath;
    if (path != null) s.addToBatch([(path, s.photo!.name ?? path)]);
  }

  /// One photo pixel for one screen pixel, or back to the whole photo.
  void _toggleFullSize() {
    final ph = s.photo;
    if (ph == null || _stageSize.isEmpty) return;
    if (s.viewer.value.getMaxScaleOnAxis() > 1.01) {
      s.viewer.value = Matrix4.identity();
      return;
    }
    final fit = math.min(
      _stageSize.width / ph.image.width,
      _stageSize.height / ph.image.height,
    );
    final k = 1 / (fit * MediaQuery.devicePixelRatioOf(context));
    if (k <= 1) return;
    // On the chart if there is one, else on the middle.
    var at = _stageSize.center(Offset.zero);
    final c = s.chart?.cornerCenters;
    if (c != null) {
      double mean(num Function(math.Point<double>) f) =>
          c.map(f).reduce((a, b) => a + b) / 4;
      at += Offset(
        (mean((p) => p.x) - ph.image.width / 2) * fit,
        (mean((p) => p.y) - ph.image.height / 2) * fit,
      );
    }
    s.viewer.value = Matrix4.identity()
      ..translateByDouble(
        _stageSize.width / 2 - at.dx * k,
        _stageSize.height / 2 - at.dy * k,
        0,
        1,
      )
      ..scaleByDouble(k, k, 1, 1);
  }

  AppState get s => widget.state;

  bool get _canSave => s.idle && s.photo != null && s.usedProfile != null;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): () {
          if (s.idle) _pick();
        },
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          if (_canSave) s.savePhoto(_format);
        },
        const SingleActivator(LogicalKeyboardKey.keyG): () {
          if (s.chart != null) s.toggleGrid();
        },
        const SingleActivator(LogicalKeyboardKey.digit1, control: true):
            _toggleFullSize,
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (s.corners != null) s.cancelCorners();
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
                      Expanded(
                        child: DropTarget(
                          onDragEntered: (_) =>
                              setState(() => _dropping = true),
                          onDragExited: (_) =>
                              setState(() => _dropping = false),
                          onDragDone: _drop,
                          child: Column(
                            children: [
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    LayoutBuilder(
                                      builder: (context, box) {
                                        _stageSize = box.biggest;
                                        return _stage(context);
                                      },
                                    ),
                                    if (_dropping) _dropHint(context),
                                  ],
                                ),
                              ),
                              if (s.photo != null || s.batch.isNotEmpty)
                                _strip(context),
                            ],
                          ),
                        ),
                      ),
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
                '${ph.name ?? 'Photo'} · ${ph.kind} · '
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
          if (ph != null) ...[
            const SizedBox(width: 8),
            ListenableBuilder(
              listenable: s.viewer,
              builder: (_, _) => OutlinedButton(
                onPressed: _toggleFullSize,
                child: Text(
                  s.viewer.value.getMaxScaleOnAxis() > 1.01
                      ? 'Photo entière'
                      : '100 %',
                ),
              ),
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

  Widget _dropHint(BuildContext context) => IgnorePointer(
    child: Container(
      margin: const EdgeInsets.all(12),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Theme.of(context).colorScheme.primary,
          width: 3,
        ),
      ),
      child: const Text(
        'Dépose tes photos ici',
        style: TextStyle(
          color: Colors.white,
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );

  /// The photos of this session, to go from one to the other and to correct
  /// them together.
  Widget _strip(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 92,
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        children: [
          for (final b in s.batch)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Tooltip(
                message: b.error == null ? b.name : '${b.name}\n${b.error}',
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: s.idle && !s.batchRunning && b.path != s.photoPath
                      ? () => s.openPath(b.path)
                      : null,
                  child: Container(
                    width: 68,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        width: 3,
                        color: b.path == s.photoPath
                            ? scheme.primary
                            : Colors.transparent,
                      ),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        BatchThumb(state: s, item: b, size: 62),
                        if (b.state == BatchState.done)
                          const Positioned(
                            right: 3,
                            bottom: 3,
                            child: CircleAvatar(
                              radius: 9,
                              backgroundColor: Color(0xFF1C7A46),
                              child: Icon(
                                Icons.check,
                                size: 13,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        if (b.state == BatchState.running)
                          const Center(
                            child: CircularProgressIndicator(strokeWidth: 3),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          OutlinedButton.icon(
            onPressed: s.batchRunning ? null : s.pickBatch,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 20),
            label: const Text('Ajouter'),
          ),
          const SizedBox(width: 12),
          Center(
            child: Text(
              'ou glisse des photos dans la fenêtre',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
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
                'Ouvre une photo JPEG, TIFF ou RAW (Ctrl+O), ou glisse-la ici.',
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
    final placing = s.corners != null;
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
              corners: s.corners,
              onCorner: s.moveCorner,
              onCornerEnd: s.releaseCorner,
              detail: s.detail,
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
                        onPressed: s.idle ? s.startCorners : null,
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
                      Flexible(
                        child: Text(
                          s.busy ??
                              'Glisse les poignées sur les cases 1 (bleu), '
                                  '7 (jaune), 22 (blanc) et 28 (noir).',
                        ),
                      ),
                      const SizedBox(width: 12),
                      FilledButton(
                        onPressed: s.idle ? s.validateCorners : null,
                        child: const Text('Valider'),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: s.idle ? s.rotateCorners : null,
                        child: const Text('Pivoter'),
                      ),
                      TextButton(
                        onPressed: s.cancelCorners,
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
              const SizedBox(height: 16),
              OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: tall),
                onPressed: idle ? _pick : null,
                child: Row(
                  children: [
                    const Expanded(child: Text('Ouvrir une photo…')),
                    _shortcut(context, 'Ctrl+O'),
                  ],
                ),
              ),
              _title(context, 'PROFIL DE COULEUR'),
              if (ph != null) ...[
                SourceSwitch(state: s),
                StatusLine(state: s),
                Row(
                  children: [
                    ToolButton(
                      icon: Icons.open_with,
                      label: 'Ajuster',
                      onPressed: idle ? s.startCorners : null,
                    ),
                    ToolButton(
                      icon: Icons.crop_free,
                      label: 'Chercher',
                      onPressed: idle ? s.startDesignate : null,
                    ),
                    ToolButton(
                      icon: Icons.edit_outlined,
                      label: 'Nommer',
                      onPressed: idle && s.storedOf(used) != null
                          ? () => renameProfile(context, s, s.storedOf(used)!)
                          : null,
                    ),
                    Expanded(
                      child: MenuAnchor(
                        menuChildren: [
                          MenuItemButton(
                            onPressed: s.exportProfile,
                            child: const Text('Profil de cette application…'),
                          ),
                          MenuItemButton(
                            onPressed: s.exportCube,
                            child: const Text('Table .cube (photo, vidéo)…'),
                          ),
                        ],
                        builder: (_, menu, _) => Row(
                          children: [
                            ToolButton(
                              icon: Icons.save_outlined,
                              label: 'Exporter',
                              onPressed: idle && used != null
                                  ? () =>
                                        menu.isOpen ? menu.close() : menu.open()
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ] else
                OutlinedButton(
                  style: OutlinedButton.styleFrom(minimumSize: tall),
                  onPressed: idle ? () => showProfilePicker(context, s) : null,
                  child: Text(
                    s.activeProfile == null
                        ? 'Choisir un profil…'
                        : profileTitle(s.activeProfile!),
                  ),
                ),
              _title(context, 'CORRECTION'),
              IgnorePointer(
                ignoring: used == null || !idle,
                child: Opacity(
                  opacity: used == null ? 0.4 : 1,
                  child: Column(
                    children: [
                      LightControls(state: s),
                      ColorControls(state: s),
                    ],
                  ),
                ),
              ),
              if (ph != null && ph.isRaw) ...[
                _title(context, 'BRUIT'),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.noise.isAuto
                            ? 'Automatique'
                            : 'Couleur ${s.noise.color} · Grain '
                                  '${s.noise.grain} · Détails '
                                  '${s.noise.detail}',
                      ),
                    ),
                    OutlinedButton(
                      onPressed: idle
                          ? () => NoiseScreen.open(context, s)
                          : null,
                      child: const Text('Régler…'),
                    ),
                  ],
                ),
              ],
              _title(context, 'ENREGISTRER'),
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
              if (ph == null ||
                  ph.kind == 'JPEG' ||
                  _format == RawOutput.jpegSrgb && ph.isRaw)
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
                    const Expanded(child: Text('Enregistrer cette photo…')),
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
              if (s.batch.length > 1) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: idle ? () => BatchScreen.open(context, s) : null,
                  icon: const Icon(Icons.photo_library_outlined, size: 20),
                  label: Text(
                    s.batchRunning
                        ? 'Lot en cours…'
                        : 'Corriger les ${s.batch.length} photos…',
                  ),
                ),
              ],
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
