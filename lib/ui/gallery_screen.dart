import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'parts.dart';

/// The phone's JPEG and DNG photos, most recent first. Returns true once a
/// photo is open.
class GalleryScreen extends StatefulWidget {
  final AppState state;
  const GalleryScreen({super.key, required this.state});

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  late final Future<List<MediaItem>?> _items = widget.state.listMedia();

  Future<void> _open(Future<bool> Function() open) async {
    final ok = await open();
    if (ok && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ouvrir une photo'),
        actions: [
          TextButton.icon(
            onPressed: () => _open(s.pickPhoto),
            icon: const Icon(Icons.folder_open),
            label: const Text('Fichiers'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListenableBuilder(
        listenable: s,
        builder: (context, child) => Column(
          children: [
            SizedBox(
              height: 3,
              child: s.busy != null ? const LinearProgressIndicator() : null,
            ),
            Expanded(child: child!),
          ],
        ),
        child: FutureBuilder<List<MediaItem>?>(
          future: _items,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final items = snap.data;
            if (items == null || items.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        items == null
                            ? 'L\'accès aux photos n\'est pas autorisé.'
                            : 'Aucune photo JPEG ou DNG trouvée.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => _open(s.pickPhoto),
                        icon: const Icon(Icons.folder_open),
                        label: const Text('Parcourir les fichiers'),
                      ),
                    ],
                  ),
                ),
              );
            }
            return GridView.builder(
              padding: const EdgeInsets.all(2),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 2,
                crossAxisSpacing: 2,
              ),
              itemCount: items.length,
              itemBuilder: (context, i) {
                final m = items[i];
                return Semantics(
                  button: true,
                  label: '${m.name}, ${frenchDate(m.date)}',
                  child: InkWell(
                    onTap: s.idle
                        ? () => _open(() => s.openPath(m.uri, name: m.name))
                        : null,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        FutureBuilder<Uint8List?>(
                          future: s.thumbnail(m.uri),
                          builder: (context, t) => t.data == null
                              ? ColoredBox(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHigh,
                                )
                              : Image.memory(
                                  t.data!,
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                ),
                        ),
                        if (m.raw)
                          const Positioned(
                            right: 4,
                            top: 4,
                            child: KindBadge(raw: true),
                          ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
