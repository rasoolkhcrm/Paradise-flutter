import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';

// Paradise icon tile (UI-UX-Trigen visual structure, 2026-12-11
// redesign): a soft-tinted rounded square holding a leading icon —
// the standard opening element for tappable menu and list rows.
//
// Repeated rows share one opening motif so the eye scans by tile
// colour and shape instead of reading every row. The tone maps to
// the fixed financial/semantic colours of the palette; there is no
// arbitrary-colour constructor, so a row can never drift off-token.
//
// The tile is DECORATIVE: it sits inside a ParadiseCard (or an
// InkWell row) that owns the tap target, so it carries no
// semantics of its own — the row's text carries the meaning.
// No chevron ever follows (R-249): the whole row is the button.

/// Semantic tone of a tile: picks the foreground colour and its
/// matching soft background from the current palette.
enum ParadiseTileTone {
  primary,
  gold,
  success,
  warning,
  danger,
  info,
  neutral,
}

/// A soft-tinted rounded square holding one icon. 40 dp by
/// default with corners at a fifth of the box (40 → 8, the
/// nested-corner harmony inside a 14 dp card) and the icon at
/// 55% of the box.
class ParadiseIconTile extends StatelessWidget {
  const ParadiseIconTile({
    super.key,
    required this.icon,
    this.tone = ParadiseTileTone.primary,
    this.size = 40,
  });

  final IconData icon;
  final ParadiseTileTone tone;

  /// Box side in dp; corners and icon size scale with it.
  final double size;

  (Color, Color) _colors(ParadisePalette p) {
    switch (tone) {
      case ParadiseTileTone.primary:
        return (p.primary, p.primarySoft);
      case ParadiseTileTone.gold:
        return (p.gold, p.goldSoft);
      case ParadiseTileTone.success:
        return (p.success, p.successSoft);
      case ParadiseTileTone.warning:
        return (p.warning, p.warningSoft);
      case ParadiseTileTone.danger:
        return (p.danger, p.dangerSoft);
      case ParadiseTileTone.info:
        return (p.info, p.infoSoft);
      case ParadiseTileTone.neutral:
        return (p.textSecondary, p.surface2);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final (foreground, background) = _colors(palette);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(size / 5),
      ),
      child: Center(
        child: Icon(
          icon,
          size: size * 0.55,
          color: foreground,
        ),
      ),
    );
  }
}
