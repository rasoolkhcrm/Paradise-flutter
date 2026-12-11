import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise hero texture (R-329): the dotted-grid overlay and the
// soft gold glow the reference hero cards carry — a subtle
// 14 px dot lattice at ~13% white plus one blurred gold disc in
// the far corner. Purely decorative; it sits INSIDE the hero card
// as a background layer under the content.

/// Decorative texture layer for gradient hero cards: a white dot
/// lattice over the whole card and a soft gold radial glow in the
/// far (physical top-left) corner. Lay it out inside the hero as
/// the first child of a Stack, sized to the card, with the content
/// on top.
class ParadiseHeroTexture extends StatelessWidget {
  const ParadiseHeroTexture({super.key});

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          children: [
            // The soft gold glow: a radial gold disc fading to
            // transparent, pushed off the card's top-left corner so
            // only its heart shows inside the card (the hero card
            // clips it to its rounded bounds).
            Positioned(
              top: -64,
              left: -56,
              child: Container(
                width: 192,
                height: 192,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      ParadiseColors.gold500.withValues(alpha: 0.20),
                      ParadiseColors.gold500.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: CustomPaint(
                painter: _DotLatticePainter(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The 14 px white dot lattice (the reference's hero-dots).
class _DotLatticePainter extends CustomPainter {
  static const double _step = 14;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.13)
      ..style = PaintingStyle.fill;
    for (var y = _step / 2; y < size.height; y += _step) {
      for (var x = _step / 2; x < size.width; x += _step) {
        canvas.drawCircle(Offset(x, y), 1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotLatticePainter oldDelegate) => false;
}
