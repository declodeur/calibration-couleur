import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import 'app_state.dart' show PhotoDetail;
import 'photo_view.dart';

/// The corrected photo; the original shows only while the photo is pressed
/// (mouse button or finger held down), and comes back to the correction on
/// release. Dragging or pinching zooms and pans as usual.
class CompareView extends StatefulWidget {
  final ui.Image before;
  final ui.Image? after;

  /// Original shown from outside (Space key held on Windows).
  final bool forceBefore;
  final int fullWidth, fullHeight;
  final ChartLocation? chart;
  final List<math.Point<double>>? corners;
  final void Function(int corner, math.Point<double> to)? onCorner;
  final ValueChanged<int>? onCornerEnd;
  final ValueChanged<math.Rectangle<double>>? onZone;
  final math.Rectangle<double>? zone;
  final void Function(math.Rectangle<double> area, double scale)? onVisible;

  /// The photo's own pixels where it is zoomed in.
  final PhotoDetail? detail;
  final TransformationController controller;
  final bool touch;

  const CompareView({
    super.key,
    required this.before,
    required this.after,
    required this.fullWidth,
    required this.fullHeight,
    required this.controller,
    this.forceBefore = false,
    this.chart,
    this.corners,
    this.onCorner,
    this.onCornerEnd,
    this.detail,
    this.onZone,
    this.zone,
    this.onVisible,
    this.touch = false,
  });

  @override
  State<CompareView> createState() => _CompareViewState();
}

class _CompareViewState extends State<CompareView> {
  bool _pressed = false;
  int _pointers = 0;
  Offset? _downAt;

  @override
  void initState() {
    super.initState();
    if (widget.corners != null) _frameChart();
  }

  @override
  void didUpdateWidget(CompareView old) {
    super.didUpdateWidget(old);
    if (old.corners == null && widget.corners != null) {
      _frameChart();
    } else if (old.corners != null && widget.corners == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.controller.value = Matrix4.identity();
      });
    }
  }

  /// Brings the chart close enough for its handles to stand apart.
  void _frameChart() => WidgetsBinding.instance.addPostFrameCallback((_) {
    final c = widget.corners;
    final size = mounted ? context.size : null;
    if (c == null || size == null || size.isEmpty) return;
    final xs = c.map((p) => p.x), ys = c.map((p) => p.y);
    final left = xs.reduce(math.min), right = xs.reduce(math.max);
    final top = ys.reduce(math.min), bottom = ys.reduce(math.max);
    final fit = math.min(
      size.width / widget.fullWidth,
      size.height / widget.fullHeight,
    );
    final k = math.min(
      size.width * 0.6 / math.max(1, (right - left) * fit),
      size.height * 0.5 / math.max(1, (bottom - top) * fit),
    );
    if (k <= 1) return;
    final zoom = math.min(k, 20.0);
    final at =
        size.center(Offset.zero) +
        Offset(
          ((left + right) / 2 - widget.fullWidth / 2) * fit,
          ((top + bottom) / 2 - widget.fullHeight / 2) * fit,
        );
    double keep(double t, double side) => t.clamp(side * (1 - zoom), 0.0);
    widget.controller.value = Matrix4.identity()
      ..translateByDouble(
        keep(size.width / 2 - at.dx * zoom, size.width),
        keep(size.height / 2 - at.dy * zoom, size.height),
        0,
        1,
      )
      ..scaleByDouble(zoom, zoom, 1, 1);
  });

  void _down(PointerDownEvent e) {
    _pointers++;
    if (_pointers == 1) {
      _downAt = e.position;
      setState(() => _pressed = true);
    } else if (_pressed) {
      setState(() => _pressed = false); // a pinch: zooming, not comparing
    }
  }

  void _move(PointerMoveEvent e) {
    final d = _downAt;
    if (_pressed && d != null && (e.position - d).distance > 12) {
      setState(() => _pressed = false); // a drag: panning, not comparing
    }
  }

  void _up(PointerEvent e) {
    _pointers = math.max(0, _pointers - 1);
    if (_pointers == 0 && _pressed) setState(() => _pressed = false);
  }

  @override
  Widget build(BuildContext context) {
    final busy = widget.corners != null || widget.onZone != null;
    final a = widget.after;
    final showingAfter = !busy && a != null && !_pressed && !widget.forceBefore;
    final view = PhotoView(
      controller: widget.controller,
      image: showingAfter ? a : widget.before,
      fullWidth: widget.fullWidth,
      fullHeight: widget.fullHeight,
      chart: widget.chart,
      corners: widget.corners,
      onCorner: widget.onCorner,
      onCornerEnd: widget.onCornerEnd,
      detail: showingAfter ? widget.detail?.after : widget.detail?.before,
      detailArea: widget.detail?.area,
      onZone: widget.onZone,
      zone: widget.zone,
      onVisible: widget.onVisible,
    );
    if (busy || a == null) return view;
    final hint = widget.touch
        ? 'maintiens appuyé pour voir l\'avant'
        : 'maintiens le clic (ou Espace) pour voir l\'avant';
    return Listener(
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _up,
      onPointerCancel: _up,
      child: Stack(
        children: [
          Positioned.fill(child: view),
          Positioned(
            top: 12,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: showingAfter
                        ? Colors.black.withValues(alpha: 0.65)
                        : const Color(0xE6B4561F),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text.rich(
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    TextSpan(
                      children: [
                        TextSpan(
                          text: showingAfter ? 'Après' : 'Avant',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        if (showingAfter) TextSpan(text: '  ·  $hint'),
                      ],
                    ),
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
