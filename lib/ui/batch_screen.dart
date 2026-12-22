import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import 'app_state.dart';
import 'gallery_screen.dart';
import 'parts.dart';
import 'report_sheet.dart';

/// Several photos corrected with one profile.
class BatchScreen extends StatefulWidget {
  final AppState state;
  const BatchScreen({super.key, required this.state});

  static Future<void> open(BuildContext context, AppState state) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => BatchScreen(state: state)),
      );

  @override
  State<BatchScreen> createState() => _BatchScreenState();
}

class _BatchScreenState extends State<BatchScreen> {
  RawOutput _format = RawOutput.tiff16AdobeRgb;

  AppState get s => widget.state;

  Future<void> _add() async {
    if (!Platform.isAndroid) return s.pickBatch();
    final items = await Navigator.of(context).push<List<MediaItem>>(
      MaterialPageRoute(
        builder: (_) => GalleryScreen(state: s, multiple: true),
      ),
    );
    if (items != null) s.addToBatch([for (final m in items) (m.uri, m.name)]);
  }

  (String, Color?) _status(BuildContext context, BatchItem b) =>
      switch (b.state) {
        BatchState.done => ('Terminée', const Color(0xFF7EE2A8)),
        BatchState.running => (
          'En cours…',
          Theme.of(context).colorScheme.primary,
        ),
        BatchState.failed => (b.error ?? 'Échec', const Color(0xFFFFC46B)),
        BatchState.waiting => ('${b.raw ? 'RAW' : 'JPEG'} · en attente', null),
      };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: s,
    builder: (context, _) {
      final theme = Theme.of(context);
      final p = s.usedProfile ?? s.activeProfile;
      final n = s.batch.length;
      final done = s.batch.where((b) => b.state == BatchState.done).length;
      final hasRaw = s.batch.any((b) => b.raw);
      return Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Corriger un lot', style: theme.textTheme.titleMedium),
              Text(
                n == 0 ? 'Aucune photo' : '$n photo${n > 1 ? 's' : ''}',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
          actions: [
            if (n > 0 && !s.batchRunning)
              TextButton(onPressed: s.clearBatch, child: const Text('Vider')),
            const SizedBox(width: 8),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                children: [
                  Material(
                    color: theme.colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(14),
                    child: ListTile(
                      minTileHeight: 72,
                      leading: const ChartSwatch(width: 56),
                      title: Text(
                        p == null ? 'Aucun profil' : profileTitle(p),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        p == null
                            ? 'Choisis le profil à appliquer'
                            : [
                                p.sourceKind == 'raw' ? 'RAW' : 'JPEG',
                                if (p.reliability != null)
                                  'fiabilité ${p.reliability!.label}',
                              ].join(' · '),
                      ),
                      trailing: TextButton(
                        onPressed: s.batchRunning
                            ? null
                            : () => showProfilePicker(context, s),
                        child: Text(p == null ? 'Choisir' : 'Changer'),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  for (final b in s.batch)
                    Builder(
                      builder: (context) {
                        final (text, color) = _status(context, b);
                        return ListTile(
                          contentPadding: const EdgeInsets.only(left: 4),
                          minTileHeight: 60,
                          leading: BatchThumb(state: s, item: b),
                          title: Text(
                            b.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            text,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: color),
                          ),
                          trailing: switch (b.state) {
                            BatchState.done => Padding(
                              padding: const EdgeInsets.all(12),
                              child: Icon(
                                Icons.check_circle_outline,
                                color: ReliabilityNote.color(Reliability.good),
                              ),
                            ),
                            BatchState.running => const Padding(
                              padding: EdgeInsets.all(14),
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            ),
                            _ => IconButton(
                              tooltip: 'Retirer du lot',
                              icon: const Icon(Icons.close),
                              onPressed: s.batchRunning
                                  ? null
                                  : () => s.removeFromBatch(b),
                            ),
                          },
                        );
                      },
                    ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    onPressed: s.batchRunning ? null : _add,
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    label: const Text('Ajouter des photos'),
                  ),
                ],
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hasRaw) ...[
                      SegmentedButton<RawOutput>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(
                            value: RawOutput.tiff16AdobeRgb,
                            label: Text('RAW → TIFF 16 bits'),
                          ),
                          ButtonSegment(
                            value: RawOutput.jpegSrgb,
                            label: Text('RAW → JPEG'),
                          ),
                        ],
                        selected: {_format},
                        onSelectionChanged: s.batchRunning
                            ? null
                            : (v) => setState(() => _format = v.first),
                      ),
                      const SizedBox(height: 8),
                    ],
                    Text(
                      Platform.isAndroid
                          ? 'Enregistrées dans Images / Calibration couleur. '
                                'Les originaux ne sont pas touchés.'
                          : 'Enregistrées dans un dossier « Calibrées », à '
                                'côté des originaux, qui ne sont pas touchés.',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    if (s.batchRunning) ...[
                      LinearProgressIndicator(value: n == 0 ? 0 : done / n),
                      const SizedBox(height: 10),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                        ),
                        onPressed: s.stopBatch,
                        child: const Text('Arrêter après cette photo'),
                      ),
                    ] else
                      FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                        ),
                        onPressed: p == null || n == 0 || done == n
                            ? null
                            : () => s.runBatch(p, _format),
                        child: Text(
                          n - done > 1
                              ? 'Corriger les ${n - done} photos'
                              : 'Corriger la photo',
                        ),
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

/// Small picture of a batch photo.
class BatchThumb extends StatelessWidget {
  final AppState state;
  final BatchItem item;
  final double size;
  const BatchThumb({
    super.key,
    required this.state,
    required this.item,
    this.size = 44,
  });

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: SizedBox.square(
      dimension: size,
      child: FutureBuilder(
        future: state.batchThumbnail(item),
        builder: (context, snap) {
          final bytes = snap.data;
          if (bytes != null) return Image.memory(bytes, fit: BoxFit.cover);
          return ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Icon(
              item.raw ? Icons.raw_on : Icons.image_outlined,
              size: size * 0.5,
            ),
          );
        },
      ),
    ),
  );
}
