import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import 'photo_view.dart';

enum CompareMode { before, split, after }

/// The photo before and after correction: one or the other, or both split
/// by a handle that can be dragged. Zoom and pan apply to both halves.
class CompareView extends StatefulWidget {
  final ui.Image before;
  final ui.Image? after;
  final CompareMode mode;
  final int fullWidth, fullHeight;
  final ChartLocation? chart;
  final List<math.Point<double>>? manualPoints;
  final ValueChanged<math.Point<double>>? onTap;

  const CompareView({
    super.key,
    required this.before,
    required this.after,
    required this.mode,
    required this.fullWidth,
    required this.fullHeight,
    this.chart,
    this.manualPoints,
    this.onTap,
  });

  @override
  State<CompareView> createState() => _CompareViewState();
}

class _CompareViewState extends State<CompareView> {
  final _controller = TransformationController();
  double _split = 0.5;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  PhotoView _view(ui.Image image, {bool interactive = true}) => PhotoView(
        controller: _controller,
        image: image,
        fullWidth: widget.fullWidth,
        fullHeight: widget.fullHeight,
        chart: widget.chart,
        manualPoints: widget.manualPoints,
        onTap: interactive ? widget.onTap : null,
      );

  Widget _tag(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(12)),
        child: Text(text,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600)),
      );

  @override
  Widget build(BuildContext context) {
    final after = widget.after;
    // Placing corners: always on the original, without split.
    if (widget.manualPoints != null || after == null) {
      return _view(widget.before);
    }
    switch (widget.mode) {
      case CompareMode.before:
        return Stack(children: [
          Positioned.fill(child: _view(widget.before)),
          Positioned(left: 12, top: 12, child: _tag('Avant')),
        ]);
      case CompareMode.after:
        return Stack(children: [
          Positioned.fill(child: _view(after)),
          Positioned(right: 12, top: 12, child: _tag('Après')),
        ]);
      case CompareMode.split:
        break;
    }
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final x = _split * w;
      return Stack(children: [
        Positioned.fill(child: _view(after)),
        Positioned.fill(
          child: IgnorePointer(
            child: ClipRect(
              clipper: _LeftClip(x),
              child: _view(widget.before, interactive: false),
            ),
          ),
        ),
        Positioned(
          left: x - 1,
          top: 0,
          bottom: 0,
          width: 2,
          child: const IgnorePointer(
              child: ColoredBox(color: Color(0xE6FFFFFF))),
        ),
        Positioned(left: 12, top: 12, child: _tag('Avant')),
        Positioned(right: 12, top: 12, child: _tag('Après')),
        // A 48-pixel-wide grip, so that the line is easy to catch.
        Positioned(
          left: x - 24,
          width: 48,
          top: 0,
          bottom: 0,
          child: Semantics(
            label: 'Séparation avant / après',
            slider: true,
            value: '${(_split * 100).round()} %',
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragUpdate: (d) => setState(() =>
                    _split = (_split + d.delta.dx / w).clamp(0.02, 0.98)),
                child: Center(
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: const BoxDecoration(
                        color: Colors.white, shape: BoxShape.circle),
                    child: const Icon(Icons.code,
                        size: 20, color: Color(0xFF121316)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ]);
    });
  }
}

class _LeftClip extends CustomClipper<Rect> {
  final double x;
  _LeftClip(this.x);
  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, x, size.height);
  @override
  bool shouldReclip(_LeftClip old) => old.x != x;
}
