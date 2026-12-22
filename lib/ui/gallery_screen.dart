import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'parts.dart';

/// The phone's JPEG and DNG photos, most recent first. Returns true once a
/// photo is open, or with [multiple] the list of the photos ticked.
class GalleryScreen extends StatefulWidget {
  final AppState state;
  final bool multiple;
  const GalleryScreen({super.key, required this.state, this.multiple = false});

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  late final Future<List<MediaItem>?> _items = widget.state.listMedia();

  final _picked = <MediaItem>[];

  void _toggle(MediaItem m) =>
      setState(() => _picked.remove(m) ? null : _picked.add(m));

  Future<void> _files() async {
    if (!widget.multiple) return _open(widget.state.pickPhoto);
    await widget.state.pickBatch();
    if (mounted) Navigator.pop(context, _picked);
  }

  Future<void> _open(Future<bool> Function() open) async {
    final ok = await open();
    if (ok && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          !widget.multiple
              ? 'Ouvrir une photo'
              : _picked.isEmpty
              ? 'Choisir des photos'
              : '${_picked.length} choisie${_picked.length > 1 ? 's' : ''}',
        ),
        actions: [
          TextButton.icon(
            onPressed: _files,
            icon: const Icon(Icons.folder_open),
            label: const Text('Fichiers'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: _picked.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: () => Navigator.pop(context, _picked),
              icon: const Icon(Icons.check),
              label: const Text('Ajouter'),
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
                        onPressed: _files,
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
                final picked = _picked.contains(m);
                return Semantics(
                  button: true,
                  selected: widget.multiple ? picked : null,
                  label: '${m.name}, ${frenchDate(m.date)}',
                  child: InkWell(
                    onTap: widget.multiple
                        ? () => _toggle(m)
                        : s.idle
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
                        if (picked)
                          ColoredBox(
                            color: Colors.black45,
                            child: Icon(
                              Icons.check_circle,
                              size: 36,
                              color: Theme.of(context).colorScheme.primary,
                            ),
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
