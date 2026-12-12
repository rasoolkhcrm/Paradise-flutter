import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';

// Paradise design tokens (R-332) — the single source of truth
// for every visual constant that is not a colour in
// paradise_theme.dart. Screens must use these instead of literal
// numbers: a literal radius, shadow, icon size or duration in a
// page is a bug.
//
// Colours live in [ParadiseColors] / [ParadisePalette]
// (lib/ui/paradise_theme.dart). Typography lives in
// [ParadiseTypography]. Spacing and radii live there too and are
// re-exported here only through their original classes — this file
// adds the scales the theme did not have yet: elevation/shadows,
// borders, icon sizes and motion.

/// Elevation and shadow scale (R-332): shadows are minimal and
/// soft, ink-tinted (rgba(23,32,28,...)). Most cards are FLAT —
/// white surface + the 1 px line border is the separation, and
/// [ParadiseCard] defaults to [none]. [soft] is the prototype's
/// card shadow, [raised] the file-card lift, [strong] dialogs and
/// bottom sheets, [hero] the dark hero / bank gradient cards.
class ParadiseElevation {
  const ParadiseElevation._();

  /// No shadow: flat surface, border only (dividers, inset rows).
  static const List<BoxShadow> none = <BoxShadow>[];

  /// Prototype card shadow: 0 1px 2px rgba(23,32,28,.04).
  static const List<BoxShadow> soft = <BoxShadow>[
    BoxShadow(
      color: Color(0x0A17201C),
      blurRadius: 2,
      offset: Offset(0, 1),
    ),
  ];

  /// Raised card (prototype file card): 0 10px 26px -14px
  /// rgba(23,32,28,.28).
  static const List<BoxShadow> raised = <BoxShadow>[
    BoxShadow(
      color: Color(0x4717201C),
      blurRadius: 26,
      spreadRadius: -14,
      offset: Offset(0, 10),
    ),
  ];

  /// Raised card / pressed sheet: a second, wider layer.
  static const List<BoxShadow> medium = <BoxShadow>[
    BoxShadow(
      color: Color(0x1417201C),
      blurRadius: 12,
      offset: Offset(0, 4),
    ),
    BoxShadow(
      color: Color(0x0F17201C),
      blurRadius: 28,
      offset: Offset(0, 12),
    ),
  ];

  /// Dialogs and bottom sheets: the strongest lift in the app.
  static const List<BoxShadow> strong = <BoxShadow>[
    BoxShadow(
      color: Color(0x2617201C),
      blurRadius: 16,
      offset: Offset(0, 8),
    ),
    BoxShadow(
      color: Color(0x1417201C),
      blurRadius: 40,
      offset: Offset(0, 20),
    ),
  ];

  /// The hero gradient card: the same soft lift, slightly deeper
  /// so the brand moment reads as one raised surface.
  static const List<BoxShadow> hero = <BoxShadow>[
    BoxShadow(
      color: Color(0x3317201C),
      blurRadius: 16,
      offset: Offset(0, 6),
    ),
  ];
}

/// Border scale. The hairline is the default card separation
/// (R-207); the strong width is for focused inputs and selected
/// chips. Widths are the only values here — the colour always
/// comes from the palette (`border` / `borderStrong` / `primary`).
class ParadiseBorders {
  const ParadiseBorders._();

  /// Hairline: 1 dp card and divider border.
  static const double hairline = 1;

  /// Strong: 2 dp focused input / selected state border.
  static const double strong = 2;

  /// The default card border for the current theme.
  static BorderSide hairlineSide(BuildContext context) =>
      BorderSide(color: context.paradisePalette.border);

  /// The strong border for the current theme.
  static BorderSide strongSide(BuildContext context) => BorderSide(
        color: context.paradisePalette.borderStrong,
        width: strong,
      );

  /// The focused/primary border for the current theme.
  static BorderSide primarySide(BuildContext context) => BorderSide(
        color: context.paradisePalette.primary,
        width: strong,
      );
}

/// Icon sizes. One scale so icons stop drifting between 18, 20
/// and 24 across pages.
class ParadiseIconSizes {
  const ParadiseIconSizes._();

  /// Small inline icon (inside a chip, a row, a caption).
  static const double sm = 16;

  /// Default icon: buttons, list leading icons, app-bar actions.
  static const double md = 20;

  /// Large icon: empty/error states, section headers.
  static const double lg = 24;

  /// Hero icon: empty-state artwork.
  static const double xl = 48;
}

/// Motion durations and curves (R-332): 200–300 ms ease-out for
/// state changes and entrances, 100–150 ms for press feedback.
/// Every motion helper in lib/ui/paradise_motion.dart reads these
/// and respects `MediaQuery.disableAnimations`.
class ParadiseMotion {
  const ParadiseMotion._();

  /// Fastest micro-interaction: press scale, chip select, toggle.
  static const Duration instant = Duration(milliseconds: 120);

  /// Standard micro-interaction: button state, fade, sheet slide.
  static const Duration fast = Duration(milliseconds: 200);

  /// Page transition and staggered list entrance per item.
  static const Duration standard = Duration(milliseconds: 250);

  /// Slowest allowed: money count-up, hero entrance (300 ms).
  static const Duration slow = Duration(milliseconds: 300);

  /// Hard ceiling: no entrance in the app runs longer than this.
  static const Duration maxEntrance = Duration(milliseconds: 300);

  /// Delay between staggered list items.
  static const Duration staggerStep = Duration(milliseconds: 40);

  /// Default easing for entrances (gentle ease-out).
  static const Curve easeOut = Curves.easeOutCubic;

  /// Default easing for exits and state changes.
  static const Curve easeInOut = Curves.easeInOutCubic;

  /// Press feedback easing.
  static const Curve press = Curves.easeOut;
}

/// Minimum touch-target size: at least 44 x 44 dp (R-332);
/// Paradise keeps 48 dp for its controls. Icon-only buttons use
/// [ParadiseIconSizes.md] inside a 48 dp hit area.
class ParadiseTargets {
  const ParadiseTargets._();

  static const double min = 48;
}

/// On-screen PIN keypad (R-252). The keys are deliberately much
/// larger than the 48 dp minimum: the PIN is typed many times a
/// day, on a small phone, often one-handed. The digit font is the
/// display style (28 dp) from [ParadiseTypography].
class ParadiseKeypad {
  const ParadiseKeypad._();

  /// Diameter of one round key.
  static const double keySize = 76;

  /// Gap between keys, in a row and between rows.
  static const double keyGap = 16;

  /// Width of one full keypad row (3 keys + 2 gaps).
  static const double rowWidth = keySize * 3 + keyGap * 2;
}
