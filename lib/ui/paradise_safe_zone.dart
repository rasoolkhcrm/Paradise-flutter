// Paradise safe-zone contract (R-242).
//
// One place that decides where content and tappables may sit on
// every screen, so a button can never again end up where it cannot
// be tapped — under the notch, the status bar, the gesture bar, the
// bottom navigation bar, or a floating action button (owner field
// report 2026-11-27).
//
// Rules (enforced by test/safe_zone_scan_test.dart):
//
// 1. Page padding is [ParadiseSpacing.pagePadding] (16 dp) on every
//    side. Never invent another page padding.
// 2. System insets are never ignored. A full page that owns its
//    Scaffold body wraps its content in [ParadiseSafePage] (a
//    SafeArea with the contract behind it); a scrollable list uses
//    [ParadiseSafeZone.pageInsets] as its padding INSTEAD of a
//    SafeArea — never both, or the inset is counted twice. (A
//    Scaffold already removes the top inset when it has an AppBar
//    and the bottom inset when it has a bottomNavigationBar, so
//    pageInsets only ever adds what is actually there.)
// 3. Bottom navigation + FAB clearance: tab content ends above the
//    64 dp bottom navigation bar (the Scaffold lays the body out
//    above it — never use extendBody to draw under it), and a list
//    under a floating action button adds [ParadiseSpacing
//    .fabClearance] (88 dp) at the bottom via
//    `pageInsets(context, underFab: true)`.
// 4. No tappable element may sit under system UI. Every button's
//    centre must lie inside [ParadiseSafeZone.safeRect] — the
//    screen minus the status bar, notch, side insets and gesture
//    bar — and outside the bottom-navigation bar's own rect. The
//    navigation tabs themselves live inside that bar by design;
//    they are the one exception to rule 4's second half, and they
//    still have to satisfy its first half.
// 5. Pinned bottom actions (a primary button at the foot of a
//    form, gate or lock screen) go in [ParadiseSafeBottomBar] when
//    they are a Scaffold bottomNavigationBar, or inside a
//    SafeArea when they are pinned in the body — never as a bare
//    Padding at the bottom of a Column.
//
// Screens that still use ad-hoc SafeArea/padding instead of this
// file are listed in docs/DESIGN_SYSTEM.md; migrate them when they
// are next touched.
library;

import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';

/// The safe-zone numbers and geometry every screen must use.
class ParadiseSafeZone {
  const ParadiseSafeZone._();

  /// Standard page padding, from [ParadiseSpacing.pagePadding].
  static double get pagePadding => ParadiseSpacing.pagePadding;

  /// Height of the [ParadiseBottomNav] bar itself (64 dp). The bar
  /// also reserves the bottom system inset below it through its
  /// own SafeArea, so the full clearance is [bottomNavClearance].
  static const double bottomNavHeight = 64;

  /// Extra bottom padding for a scrollable list under a floating
  /// action button, from [ParadiseSpacing.fabClearance] (88 dp:
  /// the 56 dp FAB plus its margin).
  static double get fabClearance => ParadiseSpacing.fabClearance;

  /// Full bottom clearance of the bottom navigation bar: the bar
  /// itself plus the gesture bar / system inset below it.
  static double bottomNavClearance(BuildContext context) =>
      bottomNavHeight + MediaQuery.paddingOf(context).bottom;

  /// The rect every tappable's centre must lie inside: the screen
  /// minus the status bar, notch, side insets and gesture bar.
  static Rect safeRect(BuildContext context) {
    final media = MediaQuery.of(context);
    return Rect.fromLTWH(
      media.padding.left,
      media.padding.top,
      media.size.width - media.padding.horizontal,
      media.size.height - media.padding.vertical,
    );
  }

  /// The rect the bottom navigation bar occupies: the 64 dp bar
  /// plus the bottom system inset. No page content may be tapped
  /// through this rect (the bar's own tabs are the exception).
  static Rect bottomNavRect(BuildContext context) {
    final media = MediaQuery.of(context);
    final height = bottomNavClearance(context);
    return Rect.fromLTWH(
      0,
      media.size.height - height,
      media.size.width,
      height,
    );
  }

  /// True when [point] is inside the safe rect — reachable
  /// without fighting the notch, the status bar or the gesture
  /// bar.
  static bool isInsideSafeArea(BuildContext context, Offset point) =>
      safeRect(context).contains(point);

  /// Padding for a scrollable page body (ListView,
  /// SingleChildScrollView). It is the standard page padding PLUS
  /// whatever system inset is actually present at each edge, so
  /// content clears the status bar on a tab page and the gesture
  /// bar on a standalone page. Use INSTEAD of a SafeArea around
  /// the list — never both.
  ///
  /// Pass [underBottomNav] when the list scrolls under a bottom
  /// navigation bar (extendBody pages — none in the app today),
  /// and [underFab] when a floating action button floats over the
  /// list, so the last item never slides under it.
  static EdgeInsets pageInsets(
    BuildContext context, {
    bool underBottomNav = false,
    bool underFab = false,
  }) {
    final padding = MediaQuery.paddingOf(context);
    var bottom = pagePadding + padding.bottom;
    if (underBottomNav) {
      bottom += bottomNavClearance(context);
    }
    if (underFab) {
      bottom += fabClearance;
    }
    // Wide windows (Windows, audit F-41): content column caps
    // at 820 dp centred, the same width the properties and
    // obligations pages already used, so no screen stretches
    // full-width while its neighbour does not.
    final width = MediaQuery.sizeOf(context).width;
    final extra = (width - 820) / 2;
    final side = extra > pagePadding ? extra : pagePadding;
    return EdgeInsets.only(
      left: side + padding.left,
      top: pagePadding + padding.top,
      right: side + padding.right,
      bottom: bottom,
    );
  }
}

/// Full-page wrapper for screens that own their Scaffold body and
/// are not a scrollable list with its own padding (permission gate,
/// PIN lock). A SafeArea carrying the contract: top and bottom
/// system insets always apply, so the content — including any
/// button pinned at the foot of the page — can never sit under the
/// status bar or the gesture bar.
class ParadiseSafePage extends StatelessWidget {
  const ParadiseSafePage({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SafeArea(child: child);
  }
}

/// Pinned bottom action bar for a Scaffold's bottomNavigationBar
/// slot (properties, deals, accounting: one full-width primary
/// button). The SafeArea keeps the button above the gesture bar;
/// `top: false` because the Scaffold already removes the top
/// inset for this slot. The button keeps the standard page
/// padding on every side.
class ParadiseSafeBottomBar extends StatelessWidget {
  const ParadiseSafeBottomBar({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: child,
          ),
        ),
      ),
    );
  }
}
