import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import '../version.dart';
import 'app_state.dart';
import 'compare_view.dart';
import 'gallery_screen.dart';
import 'parts.dart';

/// Phone layout, first screen: the active profile, recent photos, and the
/// two ways to start, within reach of the thumb.
class HomeScreen extends StatelessWidget {
  final AppState state;
  const HomeScreen({super.key, required this.state});

  /// On Android, the phone's photos newest first; elsewhere the file dialog.
  Future<bool> _pick(BuildContext context) async {
    if (!state.canCapture) return state.pickPhoto();
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => GalleryScreen(state: state)),
    );
    return ok ?? false;
  }

  Future<void> _go(BuildContext context, Future<bool> Function() open) async {
    if (await open() && context.mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => PhotoScreen(state: state)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final theme = Theme.of(context);
        final p = state.activeProfile;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Calibration couleur'),
            actions: [_HomeMenu(state: state)],
          ),
          body: Column(
            children: [
              SizedBox(
                height: 3,
                child: state.busy != null
                    ? const LinearProgressIndicator()
                    : null,
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  children: [
                    _ProfileCard(state: state, profile: p),
                    const SizedBox(height: 20),
                    for (final (i, t) in const [
                      'Prends ou ouvre une photo',
                      'Mesure la mire, ou garde le profil actif',
                      'Enregistre la photo corrigée',
                    ].indexed)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 14,
                              backgroundColor:
                                  theme.colorScheme.surfaceContainerHighest,
                              child: Text(
                                '${i + 1}',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(t, style: theme.textTheme.bodyLarge),
                          ],
                        ),
                      ),
                    if (state.recents.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Padding(
                        padding: const EdgeInsets.only(left: 4, bottom: 4),
                        child: Text(
                          'RÉCENTES',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            letterSpacing: 0.6,
                          ),
                        ),
                      ),
                      for (final r in state.recents)
                        ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                          ),
                          minTileHeight: 56,
                          leading: _Thumb(path: r.thumbnail),
                          title: Text(
                            r.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${r.raw ? 'RAW' : 'JPEG'} · '
                            '${r.corrected ? 'corrigée' : 'ouverte'} · '
                            '${frenchDate(r.when)}',
                          ),
                          enabled: state.idle,
                          onTap: () => _go(
                            context,
                            () => state.openPath(r.path, name: r.name),
                          ),
                        ),
                    ],
                    const SizedBox(height: 16),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        'Version $appVersion',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: Column(
                    children: [
                      if (state.canCapture) ...[
                        _BigButton(
                          icon: Icons.photo_camera_outlined,
                          title: 'Photographier',
                          subtitle: state.captureRaw ? 'RAW (DNG)' : 'JPEG',
                          filled: true,
                          onPressed: state.idle
                              ? () => _go(context, state.capture)
                              : null,
                        ),
                        const SizedBox(height: 12),
                      ],
                      _BigButton(
                        icon: Icons.photo_library_outlined,
                        title: 'Ouvrir une photo',
                        subtitle: 'JPEG ou DNG',
                        filled: !state.canCapture,
                        onPressed: state.idle
                            ? () => _go(context, () => _pick(context))
                            : null,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Thumb extends StatelessWidget {
  final String? path;
  const _Thumb({required this.path});
  @override
  Widget build(BuildContext context) {
    final p = path;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 44,
        height: 44,
        child: p != null && File(p).existsSync()
            ? Image.file(File(p), fit: BoxFit.cover)
            : ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: const Icon(Icons.image_outlined),
              ),
      ),
    );
  }
}

class _HomeMenu extends StatelessWidget {
  final AppState state;
  const _HomeMenu({required this.state});
  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: 'Options',
      onSelected: (v) {
        switch (v) {
          case 'load':
            showProfilePicker(context, state);
          case 'export':
            state.exportProfile();
          case 'forget':
            state.forgetProfile();
          default:
            if (v.startsWith('q')) state.setQuality(int.parse(v.substring(1)));
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'load', child: Text('Charger un profil…')),
        PopupMenuItem(
          value: 'export',
          enabled: state.activeProfile != null,
          child: const Text('Enregistrer le profil…'),
        ),
        PopupMenuItem(
          value: 'forget',
          enabled: state.activeProfile != null,
          child: const Text('Oublier le profil'),
        ),
        const PopupMenuDivider(),
        for (final q in const [90, 95, 98, 100])
          CheckedPopupMenuItem(
            value: 'q$q',
            checked: state.quality == q,
            child: Text('Qualité JPEG $q'),
          ),
      ],
    );
  }
}

class _ProfileCard extends StatelessWidget {
  final AppState state;
  final ColorProfile? profile;
  const _ProfileCard({required this.state, required this.profile});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = profile;
    return Card(
      margin: EdgeInsets.zero,
      color: theme.colorScheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'PROFIL ACTIF',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
                if (p != null) KindBadge(raw: p.sourceKind == 'raw'),
              ],
            ),
            const SizedBox(height: 10),
            if (p == null)
              Text(
                'Aucun profil pour l\'instant. Photographie la mire : '
                'sa correction servira ensuite aux photos sans mire.',
                style: theme.textTheme.bodyMedium,
              )
            else
              Row(
                children: [
                  const ChartSwatch(),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          profileTitle(p),
                          style: theme.textTheme.titleMedium,
                        ),
                        Text(
                          profileDetail(p),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (p != null)
                  OutlinedButton(
                    onPressed: () => showReport(context, p),
                    child: const Text('Voir le rapport'),
                  ),
                OutlinedButton(
                  onPressed: state.idle
                      ? () => showProfilePicker(context, state)
                      : null,
                  child: Text(
                    p == null ? 'Charger un profil' : 'Changer de profil',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BigButton extends StatelessWidget {
  final IconData icon;
  final String title, subtitle;
  final bool filled;
  final VoidCallback? onPressed;
  const _BigButton({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.filled,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final child = Row(
      children: [
        Icon(icon, size: 26),
        const SizedBox(width: 16),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            Text(subtitle, style: const TextStyle(fontSize: 13)),
          ],
        ),
      ],
    );
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size.fromHeight(68)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 20),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
    );
    return filled
        ? FilledButton(onPressed: onPressed, style: style, child: child)
        : FilledButton.tonal(onPressed: onPressed, style: style, child: child);
  }
}

/// Phone layout, second screen: the photo, what corrects it, and saving.
class PhotoScreen extends StatelessWidget {
  final AppState state;
  const PhotoScreen({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final ph = state.photo;
        if (ph == null || state.shownOriginal == null) {
          return const Scaffold(body: SizedBox());
        }
        final theme = Theme.of(context);
        final placing = state.manual != null;
        final used = state.usedProfile;
        return Scaffold(
          appBar: AppBar(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ph.name ?? 'Photo',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
                Text(
                  '${ph.isRaw ? 'RAW' : 'JPEG'} · ${ph.image.width} × ${ph.image.height}',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
            actions: [
              if (state.chart != null)
                IconButton(
                  tooltip: state.showGrid
                      ? 'Masquer les carrés de la mire'
                      : 'Afficher les carrés de la mire',
                  isSelected: state.showGrid,
                  icon: const Icon(Icons.grid_off),
                  selectedIcon: const Icon(Icons.grid_on),
                  onPressed: state.toggleGrid,
                ),
              PopupMenuButton<String>(
                tooltip: 'Options',
                onSelected: (v) {
                  if (v == 'export') state.exportProfile();
                  if (v == 'load') showProfilePicker(context, state);
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'export',
                    enabled: used != null,
                    child: const Text('Enregistrer le profil…'),
                  ),
                  const PopupMenuItem(
                    value: 'load',
                    child: Text('Charger un profil…'),
                  ),
                ],
              ),
            ],
          ),
          body: Column(
            children: [
              SizedBox(
                height: 3,
                child: state.busy != null
                    ? const LinearProgressIndicator()
                    : null,
              ),
              Expanded(
                child: ColoredBox(
                  color: Colors.black,
                  child: CompareView(
                    before: state.shownOriginal!,
                    after: state.shownCorrected,
                    controller: state.viewer,
                    touch: true,
                    fullWidth: ph.image.width,
                    fullHeight: ph.image.height,
                    chart: placing || !state.showGrid ? null : state.chart,
                    manualPoints: state.manual,
                    onPlace: state.tapManual,
                    onZone: state.designating ? state.setZone : null,
                    zone: state.designating ? state.zone : null,
                    onVisible: state.setVisible,
                  ),
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: placing
                      ? _placing(context)
                      : state.designating
                      ? _designating(context)
                      : _panel(context),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _designating(BuildContext context) {
    final theme = Theme.of(context);
    final idle = state.idle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Désigner la mire', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          state.busy ??
              'Entoure-la à peu près d\'un glisser du doigt. Ou zoome dessus '
                  '(deux doigts) : la vue affichée sert alors de zone.',
        ),
        const SizedBox(height: 12),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: idle ? state.searchZone : null,
          child: Text(
            state.zone == null
                ? 'Chercher dans la vue'
                : 'Chercher dans la zone',
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: idle ? state.cancelDesignate : null,
                child: const Text('Annuler'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: idle ? state.startManual : null,
                child: const Text('Placer les 4 coins'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _placing(BuildContext context) {
    final n = state.manual!.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Coin ${n + 1} sur 4',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(AppState.cornerHelp[n.clamp(0, 3)]),
        const SizedBox(height: 4),
        Text(
          'Pince pour zoomer si besoin.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        OutlinedButton(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
          ),
          onPressed: state.cancelManual,
          child: const Text('Annuler'),
        ),
      ],
    );
  }

  Widget _panel(BuildContext context) {
    final theme = Theme.of(context);
    final used = state.usedProfile;
    final idle = state.idle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.busy != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(state.busy!, style: theme.textTheme.bodyMedium),
          ),
        Text(
          'CORRIGER AVEC',
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            letterSpacing: 0.6,
          ),
        ),
        const SizedBox(height: 6),
        SourceCards(state: state),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: idle && used != null ? () => _dose(context) : null,
                icon: const Icon(Icons.tune),
                label: const Text('Doser'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  textStyle: const TextStyle(fontSize: 14),
                ),
                onPressed: idle && used != null ? state.exportProfile : null,
                icon: const Icon(Icons.save_outlined),
                label: const Text('Exporter le profil'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: idle && used != null ? () => _save(context) : null,
          icon: const Icon(Icons.download),
          label: const Text('Enregistrer la photo'),
        ),
      ],
    );
  }

  void _dose(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      barrierColor: Colors.black26,
      builder: (context) => ListenableBuilder(
        listenable: state,
        builder: (context, _) {
          final p = state.usedProfile;
          if (p == null) return const SizedBox();
          return SafeArea(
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
                          'Doser la correction',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      TextButton(
                        onPressed: p.mix.isFull
                            ? null
                            : () => state.setMix(CorrectionMix.full),
                        child: const Text('Réinitialiser'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  MixControls(mix: p.mix, onChanged: state.setMix),
                  const SizedBox(height: 8),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Terminé'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _save(BuildContext context) async {
    final ph = state.photo;
    if (ph == null) return;
    final choice = await showModalBottomSheet<SaveChoice>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SaveSheet(state: state),
    );
    if (choice == null) return;
    await state.savePhoto(choice.format);
  }
}

/// What the save sheet confirmed: the format (null for a JPEG photo).
class SaveChoice {
  final RawOutput? format;
  const SaveChoice(this.format);
}

/// Format, size and metadata, then the system's save dialog.
class SaveSheet extends StatefulWidget {
  final AppState state;
  const SaveSheet({super.key, required this.state});

  @override
  State<SaveSheet> createState() => _SaveSheetState();
}

class _SaveSheetState extends State<SaveSheet> {
  RawOutput _format = RawOutput.tiff16AdobeRgb;

  Widget _option(RawOutput f, String title, String sub) {
    final scheme = Theme.of(context).colorScheme;
    final on = _format == f;
    final mb = widget.state.estimatedSizeMb(f).round();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: on
            ? scheme.primaryContainer.withValues(alpha: 0.35)
            : scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: on ? scheme.primary : scheme.outlineVariant,
            width: on ? 2 : 1,
          ),
        ),
        child: RadioListTile<RawOutput>(
          value: f,
          // ignore: deprecated_member_use
          groupValue: _format,
          // ignore: deprecated_member_use
          onChanged: (v) => setState(() => _format = v!),
          title: Text(title),
          subtitle: Text(sub),
          secondary: Text('≈ $mb Mo'),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ph = widget.state.photo!;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Enregistrer la photo', style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            if (ph.isRaw) ...[
              Text(
                'FORMAT',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  letterSpacing: 0.6,
                ),
              ),
              const SizedBox(height: 6),
              _option(
                RawOutput.tiff16AdobeRgb,
                'TIFF 16 bits · Adobe RGB',
                'Pour la retouche, sans perte',
              ),
              _option(
                RawOutput.jpegSrgb,
                'JPEG · sRGB',
                'Pour partager, lisible partout',
              ),
            ] else
              Text(
                'JPEG, qualité ${widget.state.quality}, dans l\'espace '
                'couleur de l\'original (≈ ${widget.state.estimatedSizeMb(null).round()} Mo).',
              ),
            const SizedBox(height: 8),
            Text(
              'Même définition que l\'original. Date, appareil, exposition '
              'et orientation sont conservés. Tu choisis le nom et le dossier '
              'à l\'étape suivante.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Annuler'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                    onPressed: () => Navigator.pop(
                      context,
                      SaveChoice(ph.isRaw ? _format : null),
                    ),
                    child: const Text('Enregistrer'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
