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

  /// The four handles being adjusted, and what to do when one is dragged
  /// then let go.
  final List<math.Point<double>>? corners;
  final void Function(int corner, math.Point<double> to)? onCorner;
  final ValueChanged<int>? onCornerEnd;

  /// The photo's own pixels over part of [image], when zoomed in.
  final ui.Image? detail;
  final math.Rectangle<int>? detailArea;

  /// Shared with the caller to keep zoom and pan.
  final TransformationController? controller;

  /// When set, a one-finger drag draws a zone instead of panning.
  final ValueChanged<math.Rectangle<double>>? onZone;
  final math.Rectangle<double>? zone;

  /// Told, after each layout or zoom, which part of the photo is visible.
  /// With it, the size of a photo pixel on the screen, in screen pixels.
  final void Function(math.Rectangle<double> area, double scale)? onVisible;

  const PhotoView({
    super.key,
    this.controller,
    required this.image,
    required this.fullWidth,
    required this.fullHeight,
    this.chart,
    this.corners,
    this.onCorner,
    this.onCornerEnd,
    this.detail,
    this.detailArea,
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

  /// Handle under the finger, and where the finger holds it.
  int? _held;
  Offset _grip = Offset.zero;
  Offset _finger = Offset.zero;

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
    final density = MediaQuery.devicePixelRatioOf(context);
    final scale = s * _controller.value.getMaxScaleOnAxis() * density;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) cb(math.Rectangle(x0, y0, x1 - x0, y1 - y0), scale);
    });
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
        final corners = widget.corners;
        final ox = (box.maxWidth - w) / 2, oy = (box.maxHeight - h) / 2;
        Offset toScreen(math.Point<double> p) => MatrixUtils.transformPoint(
          _controller.value,
          Offset(ox + p.x * s, oy + p.y * s),
        );
        math.Point<double> fromScreen(Offset p) {
          final q = MatrixUtils.transformPoint(
            Matrix4.inverted(_controller.value),
            p,
          );
          return math.Point((q.dx - ox) / s, (q.dy - oy) / s);
        }

        final view = InteractiveViewer(
          transformationController: _controller,
          maxScale: 40,
          panEnabled: !drawing && _held == null,
          scaleEnabled: _held == null,
          child: Center(
            child: GestureDetector(
              // The zone starts where the finger or the mouse went down.
              dragStartBehavior: DragStartBehavior.down,
              onPanStart: drawing ? (d) => _zoneStart = d.localPosition : null,
              onPanUpdate: drawing
                  ? (d) {
                      final a = toImage(_zoneStart ?? d.localPosition);
                      final b = toImage(d.localPosition);
                      widget.onZone!(math.Rectangle.fromPoints(a, b));
                    }
                  : null,
              child: MouseRegion(
                cursor: drawing
                    ? SystemMouseCursors.precise
                    : MouseCursor.defer,
                child: CustomPaint(
                  size: Size(w, h),
                  painter: _Painter(
                    widget.image,
                    s,
                    widget.chart,
                    widget.zone,
                    _controller.value.getMaxScaleOnAxis(),
                    widget.detail,
                    widget.detailArea,
                  ),
                ),
              ),
            ),
          ),
        );
        if (corners == null) return view;

        // Handles are drawn and grabbed on the screen, not in the photo, so
        // that they keep their size at any zoom.
        final at = [for (final c in corners) toScreen(c)];
        final held = _held;
        return Listener(
          onPointerDown: (e) {
            if (_held != null) return;
            int? best;
            var bd = 44.0;
            for (var i = 0; i < 4; i++) {
              final d = (at[i] - e.localPosition).distance;
              if (d < bd) {
                bd = d;
                best = i;
              }
            }
            if (best == null) return;
            setState(() {
              _held = best;
              _grip = at[best!] - e.localPosition;
              _finger = e.localPosition;
            });
          },
          onPointerMove: (e) {
            final i = _held;
            if (i == null) return;
            _finger = e.localPosition;
            widget.onCorner?.call(i, fromScreen(e.localPosition + _grip));
          },
          onPointerUp: (_) => _letGo(),
          onPointerCancel: (_) => _letGo(),
          child: Stack(
            fit: StackFit.expand,
            children: [
              view,
              IgnorePointer(
                child: CustomPaint(painter: _HandlesPainter(at, held)),
              ),
              if (held != null)
                Positioned(
                  top: 12,
                  // Away from the finger.
                  left: _finger.dx > box.maxWidth / 2 ? 12 : null,
                  right: _finger.dx > box.maxWidth / 2 ? null : 12,
                  child: IgnorePointer(
                    child: _Loupe(
                      image: widget.image,
                      at: corners[held],
                      previewScale: widget.image.width / widget.fullWidth,
                      // Shows about two patches across.
                      span: _patchSize(corners) * 2.2,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  void _letGo() {
    final i = _held;
    if (i == null) return;
    setState(() => _held = null);
    widget.onCornerEnd?.call(i);
  }

  /// Distance between two patches, in photo pixels.
  static double _patchSize(List<math.Point<double>> c) => math.max(
    8,
    math.max(c[0].distanceTo(c[1]) / 6, c[0].distanceTo(c[2]) / 3),
  );
}

class _HandlesPainter extends CustomPainter {
  final List<Offset> at; // patches 1, 7, 22, 28, on the screen
  final int? held;
  _HandlesPainter(this.at, this.held);

  static const _ids = ['1', '7', '22', '28'];

  @override
  void paint(Canvas canvas, Size size) {
    final outline = Path()..addPolygon([at[0], at[1], at[3], at[2]], true);
    canvas.drawPath(
      outline,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = Colors.black54,
    );
    canvas.drawPath(
      outline,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.white,
    );
    for (var i = 0; i < 4; i++) {
      final on = i == held;
      canvas.drawCircle(at[i], 16, Paint()..color = const Color(0x40000000));
      canvas.drawCircle(
        at[i],
        16,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..color = Colors.black54,
      );
      canvas.drawCircle(
        at[i],
        16,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = on ? const Color(0xFF6EA8FE) : Colors.white,
      );
      canvas.drawCircle(at[i], 2, Paint()..color = Colors.white);
      final tp = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(
          text: _ids[i],
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w700,
            shadows: [Shadow(blurRadius: 4), Shadow(blurRadius: 4)],
          ),
        ),
      )..layout();
      tp.paint(canvas, at[i] + Offset(-tp.width / 2, -38));
    }
  }

  @override
  bool shouldRepaint(_HandlesPainter old) => true;
}

/// Magnified view of the photo around a handle.
class _Loupe extends StatelessWidget {
  final ui.Image image;
  final math.Point<double> at; // photo pixels
  final double previewScale, span;
  const _Loupe({
    required this.image,
    required this.at,
    required this.previewScale,
    required this.span,
  });

  @override
  Widget build(BuildContext context) => Container(
    width: 132,
    height: 132,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: Colors.black,
      border: Border.all(color: Colors.white, width: 3),
      boxShadow: const [BoxShadow(blurRadius: 8, color: Colors.black54)],
    ),
    child: ClipOval(
      child: CustomPaint(
        painter: _LoupePainter(
          image,
          Offset(at.x * previewScale, at.y * previewScale),
          span * previewScale,
        ),
      ),
    ),
  );
}

class _LoupePainter extends CustomPainter {
  final ui.Image image;
  final Offset at;
  final double span;
  _LoupePainter(this.image, this.at, this.span);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      image,
      Rect.fromCenter(center: at, width: span, height: span),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
    final c = size.center(Offset.zero);
    for (final (width, color) in const [
      (3.0, Colors.black54),
      (1.5, Colors.white),
    ]) {
      final p = Paint()
        ..color = color
        ..strokeWidth = width;
      canvas.drawLine(c - const Offset(14, 0), c + const Offset(14, 0), p);
      canvas.drawLine(c - const Offset(0, 14), c + const Offset(0, 14), p);
    }
  }

  @override
  bool shouldRepaint(_LoupePainter old) =>
      old.at != at || old.image != image || old.span != span;
}

class _Painter extends CustomPainter {
  final ui.Image image;
  final double scale; // full-res pixel -> widget
  final ChartLocation? chart;
  final math.Rectangle<double>? zone;
  final double zoom;
  final ui.Image? detail;
  final math.Rectangle<int>? detailArea;
  _Painter(
    this.image,
    this.scale,
    this.chart,
    this.zone,
    this.zoom,
    this.detail,
    this.detailArea,
  );

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
    final d = detail, a = detailArea;
    if (d != null && a != null) {
      canvas.drawImageRect(
        d,
        Rect.fromLTWH(0, 0, d.width.toDouble(), d.height.toDouble()),
        Rect.fromLTWH(
          a.left * scale,
          a.top * scale,
          a.width * scale,
          a.height * scale,
        ),
        Paint()..filterQuality = FilterQuality.low,
      );
    }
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
  }

  @override
  bool shouldRepaint(covariant _Painter old) =>
      old.image != image ||
      old.chart != chart ||
      old.detail != detail ||
      old.zone != zone ||
      old.zoom != zoom ||
      old.scale != scale;
}
