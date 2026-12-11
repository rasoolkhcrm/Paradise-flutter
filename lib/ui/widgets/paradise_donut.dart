import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise donut (R-329): a lightweight allocation donut drawn
// with one CustomPainter — rounded segment caps and small gaps
// between segments, like the reference. Values are integer Rial
// amounts; the painter only maps them to sweep angles.

/// One slice of the allocation donut.
class ParadiseDonutSegment {
  const ParadiseDonutSegment({
    required this.label,
    required this.valueRial,
    required this.color,
  });

  /// Legend label (already Persian).
  final String label;

  /// Slice weight, integer Rial (never displayed raw here).
  final int valueRial;

  /// Slice colour (the palette's semantic colour for this kind).
  final Color color;
}

/// Allocation donut: segments share one ring ([thickness] wide,
/// [size] across) with rounded caps and a small gap between
/// segments. Zero-weight segments are skipped. The legend is NOT
/// part of the widget — the page lays it out beside the donut so
/// it can add the Persian labels and values itself.
class ParadiseDonut extends StatelessWidget {
  const ParadiseDonut({
    super.key,
    required this.segments,
    this.size = 168,
    this.thickness = 20,
  });

  final List<ParadiseDonutSegment> segments;

  /// Outer diameter of the donut.
  final double size;

  /// Ring thickness.
  final double thickness;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _DonutPainter(
          segments: segments,
          track: palette.surface2,
          thickness: thickness,
        ),
      ),
    );
  }
}

class _DonutPainter extends CustomPainter {
  _DonutPainter({
    required this.segments,
    required this.track,
    required this.thickness,
  });

  final List<ParadiseDonutSegment> segments;
  final Color track;
  final double thickness;

  /// Gap between segments, in logical pixels of arc length.
  static const double _gap = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final active =
        segments.where((s) => s.valueRial > 0).toList(growable: false);
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width - thickness) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = thickness
      ..strokeCap = StrokeCap.round;
    // Track ring.
    canvas.drawArc(
      rect,
      0,
      _twoPi,
      false,
      paint..color = track,
    );
    if (active.isEmpty) return;
    final total =
        active.fold<int>(0, (sum, s) => sum + s.valueRial).clamp(1, 1 << 62);
    var start = -_pi / 2;
    for (final segment in active) {
      final sweep = (segment.valueRial / total) * _twoPi;
      // Round caps extend half the stroke width past each end; the
      // gap keeps the caps from touching.
      final drawn = (sweep - _gap / radius).clamp(0.0, sweep);
      if (drawn > 0) {
        canvas.drawArc(rect, start, drawn, false, paint..color = segment.color);
      }
      start += sweep;
    }
  }

  static const double _twoPi = 6.283185307179586;
  static const double _pi = 3.1415926535897932;

  @override
  bool shouldRepaint(_DonutPainter oldDelegate) =>
      oldDelegate.segments != segments ||
      oldDelegate.track != track ||
      oldDelegate.thickness != thickness;
}
