import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import 'app_state.dart';
import 'jobs.dart';
import 'tools.dart';

/// Noise reduction of a RAW photo: the same area at 100 %, before on the
/// left and after on the right. Dragging moves the area.
class NoiseScreen extends StatefulWidget {
  final AppState state;
  const NoiseScreen({super.key, required this.state});

  static Future<void> open(BuildContext context, AppState state) {
    final size = MediaQuery.sizeOf(context);
    if (size.width < 900) {
      return Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => NoiseScreen(state: state)),
      );
    }
    return showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: math.min(1000, size.width - 80),
          height: math.min(720, size.height - 60),
          child: NoiseScreen(state: state),
        ),
      ),
    );
  }

  @override
  State<NoiseScreen> createState() => _NoiseScreenState();
}

class _NoiseScreenState extends State<NoiseScreen> {
  late NoiseSettings _set = widget.state.noise;
  late bool _auto = _set.isAuto;
  late final Photo _photo = widget.state.photo!;

  /// Centre of the area shown, in photo pixels.
  late Offset _centre = _start();
  RawSensor? _sensor;
  ui.Image? _before, _after;

  /// Centre the two pictures were made for: they follow the finger until the
  /// new ones are ready.
  Offset _madeFor = Offset.zero;
  Size _size = Size.zero; // area, photo pixels
  double _density = 1;
  bool _busy = false, _again = false;
  String? _error;

  /// Starts on the chart, whose flat colours show the noise well.
  Offset _start() {
    final c = widget.state.chart?.cornerCenters;
    if (c == null) {
      return Offset(_photo.image.width / 2, _photo.image.height / 2);
    }
    return Offset(
      c.map((p) => p.x).reduce((a, b) => a + b) / 4,
      c.map((p) => p.y).reduce((a, b) => a + b) / 4,
    );
  }

  @override
  void initState() {
    super.initState();
    readSensorJob(_photo.bytes).then(
      (s) {
        if (!mounted) return;
        _sensor = s;
        _render();
      },
      onError: (Object e) {
        if (mounted) setState(() => _error = '$e');
      },
    );
  }

  Future<ui.Image> _image(img.Image im) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      im.convert(numChannels: 4, alpha: 255).toUint8List(),
      im.width,
      im.height,
      ui.PixelFormat.rgba8888,
      c.complete,
    );
    return c.future;
  }

  Future<void> _render() async {
    final s = _sensor;
    if (s == null || _size.isEmpty) return;
    if (_busy) {
      _again = true; // settings changed meanwhile: once more after this one
      return;
    }
    setState(() => _busy = true);
    do {
      _again = false;
      final w = math.min(_size.width.ceil(), _photo.image.width);
      final h = math.min(_size.height.ceil(), _photo.image.height);
      final c = _centre;
      final x = (c.dx - w / 2).round().clamp(0, _photo.image.width - w);
      final y = (c.dy - h / 2).round().clamp(0, _photo.image.height - h);
      try {
        final (a, b) = await noisePartJob(
          sensorPart(s, math.Rectangle(x, y, w, h)),
          _set,
          widget.state.usedProfile,
        );
        final before = await _image(a), after = await _image(b);
        if (!mounted) return;
        setState(() {
          _before = before;
          _after = after;
          _madeFor = Offset(x + w / 2, y + h / 2);
          if (!_again) _centre = _madeFor;
        });
      } catch (e) {
        if (!mounted) return;
        setState(() => _error = '$e');
        break;
      }
    } while (_again);
    if (mounted) setState(() => _busy = false);
  }

  void _change(NoiseSettings s) {
    setState(() => _set = s);
    _render();
  }

  Widget _pill(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Text(
      text,
      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final iso = _photo.raw?.ifd0.exif?[0x8827]?.first;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Bruit', style: theme.textTheme.titleMedium),
            Text(
              'Zoom 100 % · glisse pour te déplacer',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          SizedBox(
            height: 3,
            child: _busy || _sensor == null && _error == null
                ? const LinearProgressIndicator()
                : null,
          ),
          Expanded(
            child: ColoredBox(
              color: Colors.black,
              child: LayoutBuilder(
                builder: (context, box) {
                  _density = MediaQuery.devicePixelRatioOf(context);
                  final need = Size(
                    box.maxWidth * _density,
                    box.maxHeight * _density,
                  );
                  if (need != _size) {
                    _size = need;
                    WidgetsBinding.instance.addPostFrameCallback(
                      (_) => _render(),
                    );
                  }
                  if (_error != null) {
                    return Center(child: Text('Erreur : $_error'));
                  }
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanUpdate: (d) => setState(
                      () => _centre = Offset(
                        (_centre.dx - d.delta.dx * _density).clamp(
                          0,
                          _photo.image.width.toDouble(),
                        ),
                        (_centre.dy - d.delta.dy * _density).clamp(
                          0,
                          _photo.image.height.toDouble(),
                        ),
                      ),
                    ),
                    onPanEnd: (_) => _render(),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        CustomPaint(
                          painter: _SplitPainter(
                            _before,
                            _after,
                            (_madeFor - _centre) / _density,
                            _density,
                          ),
                        ),
                        Positioned(left: 12, top: 12, child: _pill('Avant')),
                        Positioned(right: 12, top: 12, child: _pill('Après')),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: true, label: Text('Automatique')),
                      ButtonSegment(value: false, label: Text('Manuel')),
                    ],
                    selected: {_auto},
                    onSelectionChanged: (v) {
                      setState(() => _auto = v.first);
                      if (_auto) _change(NoiseSettings.auto);
                    },
                  ),
                  if (_auto)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        'Réglé d\'après le bruit mesuré sur cette photo'
                        '${iso == null ? '' : ' (ISO $iso)'}. '
                        'Les couleurs du profil ne changent pas.',
                      ),
                    )
                  else ...[
                    const SizedBox(height: 8),
                    NamedSlider(
                      label: 'Couleur',
                      value: _set.color / 100,
                      unit: '',
                      onCommit: (v) => _change(
                        NoiseSettings(
                          color: (v * 100).round(),
                          grain: _set.grain,
                          detail: _set.detail,
                        ),
                      ),
                    ),
                    NamedSlider(
                      label: 'Grain',
                      value: _set.grain / 100,
                      unit: '',
                      onCommit: (v) => _change(
                        NoiseSettings(
                          color: _set.color,
                          grain: (v * 100).round(),
                          detail: _set.detail,
                        ),
                      ),
                    ),
                    NamedSlider(
                      label: 'Détails',
                      value: _set.detail / 100,
                      unit: '',
                      onCommit: (v) => _change(
                        NoiseSettings(
                          color: _set.color,
                          grain: _set.grain,
                          detail: (v * 100).round(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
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
                          onPressed: () {
                            Navigator.pop(context);
                            widget.state.setNoise(_set);
                          },
                          child: const Text('Appliquer'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SplitPainter extends CustomPainter {
  final ui.Image? before, after;
  final Offset shift; // since the pictures were made
  final double density;
  _SplitPainter(this.before, this.after, this.shift, this.density);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final half = size.width / 2;
    for (final (im, side) in [
      (before, Rect.fromLTWH(0, 0, half, size.height)),
      (after, Rect.fromLTWH(half, 0, half, size.height)),
    ]) {
      if (im == null) continue;
      canvas.save();
      canvas.clipRect(side);
      canvas.drawImageRect(
        im,
        Rect.fromLTWH(0, 0, im.width.toDouble(), im.height.toDouble()),
        Rect.fromCenter(
          center: size.center(Offset.zero) + shift,
          width: im.width / density,
          height: im.height / density,
        ),
        Paint()..filterQuality = FilterQuality.none,
      );
      canvas.restore();
    }
    canvas.drawRect(
      Rect.fromLTWH(half - 1, 0, 2, size.height),
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(_SplitPainter old) =>
      old.before != before || old.after != after || old.shift != shift;
}
