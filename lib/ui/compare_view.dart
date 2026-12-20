import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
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
  final List<math.Point<double>>? manualPoints;
  final ValueChanged<math.Point<double>>? onPlace;
  final ValueChanged<math.Rectangle<double>>? onZone;
  final math.Rectangle<double>? zone;
  final ValueChanged<math.Rectangle<double>>? onVisible;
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
    this.manualPoints,
    this.onPlace,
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
    final busy = widget.manualPoints != null || widget.onZone != null;
    final a = widget.after;
    final showingAfter = !busy && a != null && !_pressed && !widget.forceBefore;
    final view = PhotoView(
      controller: widget.controller,
      image: showingAfter ? a : widget.before,
      fullWidth: widget.fullWidth,
      fullHeight: widget.fullHeight,
      chart: widget.chart,
      manualPoints: widget.manualPoints,
      onTap: widget.manualPoints != null ? widget.onPlace : null,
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
