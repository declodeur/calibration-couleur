import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import 'photo_view.dart';

/// The photo before or after correction. A click (a tap on a phone) on the
/// photo switches from one to the other; zoom and pan are kept.
class CompareView extends StatelessWidget {
  final ui.Image before;
  final ui.Image? after;
  final bool showAfter;
  final VoidCallback onToggle;
  final int fullWidth, fullHeight;
  final ChartLocation? chart;
  final List<math.Point<double>>? manualPoints;
  final ValueChanged<math.Point<double>>? onPlace;
  final TransformationController controller;
  final bool touch;

  const CompareView({
    super.key,
    required this.before,
    required this.after,
    required this.showAfter,
    required this.onToggle,
    required this.fullWidth,
    required this.fullHeight,
    required this.controller,
    this.chart,
    this.manualPoints,
    this.onPlace,
    this.touch = false,
  });

  @override
  Widget build(BuildContext context) {
    final placing = manualPoints != null;
    final a = after;
    final showingAfter = !placing && a != null && showAfter;
    final view = PhotoView(
      controller: controller,
      image: showingAfter ? a : before,
      fullWidth: fullWidth,
      fullHeight: fullHeight,
      chart: chart,
      manualPoints: manualPoints,
      onTap: placing ? onPlace : (a == null ? null : (_) => onToggle()),
      pointer: !placing && a != null,
    );
    if (placing || a == null) return view;
    final verb = touch ? 'touche' : 'clic';
    return Stack(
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
                  color: Colors.black.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: showingAfter ? 'Après' : 'Avant',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      TextSpan(
                        text: showingAfter
                            ? '  ·  $verb pour voir l\'avant'
                            : '  ·  $verb pour voir l\'après',
                      ),
                    ],
                  ),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
