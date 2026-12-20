import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';

/// Shows the photo (zoomable) with the detected chart grid, the corners
/// being placed by hand, or the zone drawn around the chart. Taps and the
/// zone are reported in full-resolution pixels.
class PhotoView extends StatefulWidget {
  final ui.Image image;
  final int fullWidth, fullHeight;
  final ChartLocation? chart;
  final List<math.Point<double>>? manualPoints;
  final ValueChanged<math.Point<double>>? onTap;

  /// Shared with the caller to keep zoom and pan.
  final TransformationController? controller;

  /// When set, a one-finger drag draws a zone instead of panning.
  final ValueChanged<math.Rectangle<double>>? onZone;
  final math.Rectangle<double>? zone;

  /// Told, after each layout or zoom, which part of the photo is visible.
  final ValueChanged<math.Rectangle<double>>? onVisible;

  const PhotoView({
    super.key,
    this.controller,
    required this.image,
    required this.fullWidth,
    required this.fullHeight,
    this.chart,
    this.manualPoints,
    this.onTap,
    this.onZone,
    this.zone,
    this.onVisible,
  });

  @override
  State<PhotoView> createState() => _PhotoViewState();
}

class _PhotoViewState extends State<PhotoView> {
  TransformationController? _own;
  TransformationController get _controller =>
      widget.controller ?? (_own ??= TransformationController());

  Offset? _zoneStart;

  void _repaint() => setState(() {});

  @override
  void initState() {
    super.initState();
    // Repaint the overlay so lines keep the same thickness when zooming.
    _controller.addListener(_repaint);
  }

  @override
  void didUpdateWidget(PhotoView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      (old.controller ?? _own)?.removeListener(_repaint);
      _controller.addListener(_repaint);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_repaint);
    _own?.dispose();
    super.dispose();
  }

  void _reportVisible(Size viewport, double s, double w, double h) {
    final cb = widget.onVisible;
    if (cb == null) return;
    final inv = Matrix4.inverted(_controller.value);
    final r = MatrixUtils.transformRect(inv, Offset.zero & viewport);
    final ox = (viewport.width - w) / 2, oy = (viewport.height - h) / 2;
    final x0 = ((r.left - ox) / s).clamp(0.0, widget.fullWidth.toDouble());
    final y0 = ((r.top - oy) / s).clamp(0.0, widget.fullHeight.toDouble());
    final x1 = ((r.right - ox) / s).clamp(0.0, widget.fullWidth.toDouble());
    final y1 = ((r.bottom - oy) / s).clamp(0.0, widget.fullHeight.toDouble());
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => cb(math.Rectangle(x0, y0, x1 - x0, y1 - y0)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final s = math.min(
          box.maxWidth / widget.fullWidth,
          box.maxHeight / widget.fullHeight,
        );
        final w = widget.fullWidth * s, h = widget.fullHeight * s;
        _reportVisible(Size(box.maxWidth, box.maxHeight), s, w, h);
        math.Point<double> toImage(Offset p) => math.Point(
          (p.dx / s).clamp(0.0, widget.fullWidth.toDouble()),
          (p.dy / s).clamp(0.0, widget.fullHeight.toDouble()),
        );
        final drawing = widget.onZone != null;
        return InteractiveViewer(
          transformationController: _controller,
          maxScale: 20,
          panEnabled: !drawing,
          child: Center(
            child: GestureDetector(
              // The zone starts where the finger or the mouse went down.
              dragStartBehavior: DragStartBehavior.down,
              onTapUp: widget.onTap == null
                  ? null
                  : (d) => widget.onTap!(toImage(d.localPosition)),
              onPanStart: drawing ? (d) => _zoneStart = d.localPosition : null,
              onPanUpdate: drawing
                  ? (d) {
                      final a = toImage(_zoneStart ?? d.localPosition);
                      final b = toImage(d.localPosition);
                      widget.onZone!(math.Rectangle.fromPoints(a, b));
                    }
                  : null,
              child: MouseRegion(
                cursor: widget.onTap != null || drawing
                    ? SystemMouseCursors.precise
                    : MouseCursor.defer,
                child: CustomPaint(
                  size: Size(w, h),
                  painter: _Painter(
                    widget.image,
                    s,
                    widget.chart,
                    widget.manualPoints,
                    widget.zone,
                    _controller.value.getMaxScaleOnAxis(),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Painter extends CustomPainter {
  final ui.Image image;
  final double scale; // full-res pixel -> widget
  final ChartLocation? chart;
  final List<math.Point<double>>? manual;
  final math.Rectangle<double>? zone;
  final double zoom;
  _Painter(
    this.image,
    this.scale,
    this.chart,
    this.manual,
    this.zone,
    this.zoom,
  );

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
    Offset o(math.Point<double> p) => Offset(p.x * scale, p.y * scale);
    final stroke = 1.5 / zoom;

    final c = chart;
    if (c != null) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = Colors.white;
      final shadow = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke * 2.5
        ..color = Colors.black54;
      for (final p in ChartSpec.patches) {
        final q = c.patchQuad(p);
        final path = Path()..addPolygon([for (final v in q) o(v)], true);
        canvas.drawPath(path, shadow);
        canvas.drawPath(path, paint);
      }
      final tp = TextPainter(textDirection: TextDirection.ltr);
      for (final p in const [1, 7, 22, 28]) {
        final at = o(c.center(ChartSpec.patches[p - 1]));
        tp.text = TextSpan(
          text: '$p',
          style: TextStyle(
            color: Colors.white,
            fontSize: 14 / zoom,
            fontWeight: FontWeight.bold,
            shadows: const [Shadow(blurRadius: 3)],
          ),
        );
        tp.layout();
        tp.paint(canvas, at - Offset(tp.width / 2, tp.height / 2));
      }
    }

    final z = zone;
    if (z != null) {
      final r = Rect.fromLTWH(
        z.left * scale,
        z.top * scale,
        z.width * scale,
        z.height * scale,
      );
      // Darken outside the zone.
      canvas.drawPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(Offset.zero & size)
          ..addRect(r),
        Paint()..color = Colors.black45,
      );
      canvas.drawRect(
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke * 2.5
          ..color = Colors.black54,
      );
      canvas.drawRect(
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke * 1.5
          ..color = Colors.white,
      );
    }

    final m = manual;
    if (m != null) {
      final fill = Paint()..color = Colors.amber;
      final ring = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke * 2
        ..color = Colors.black;
      for (final p in m) {
        canvas.drawCircle(o(p), 6 / zoom, fill);
        canvas.drawCircle(o(p), 6 / zoom, ring);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _Painter old) =>
      old.image != image ||
      old.chart != chart ||
      old.manual != manual ||
      (old.manual?.length ?? 0) != (manual?.length ?? 0) ||
      old.zone != zone ||
      old.zoom != zoom ||
      old.scale != scale;
}
