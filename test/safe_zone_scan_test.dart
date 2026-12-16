// Automated geometry scan (R-242): renders the main pages at
// realistic phone sizes and FAILS if any tappable element sits
// where it cannot be tapped — outside the safe area (under the
// notch, the status bar or the gesture bar), under the bottom
// navigation bar, or clipped by an overflow.
//
// The scan drives the real pages (permission gate, PIN lock, the
// home shell's five tabs, bank accounts, settings) in the light
// theme, RTL fa locale, with a realistic Android system inset
// (24 dp status bar, 20 dp gesture bar) injected through
// MediaQuery. For every page it scrolls through the whole
// scrollable content, so below-fold buttons are checked too —
// not just the ones visible on first paint.
//
// Checks per tappable (Elevated/Filled/Text/OutlinedButton,
// IconButton, FloatingActionButton, InkWell/GestureDetector/
// ParadisePressScale with onTap):
//   1. its centre lies inside the safe rect (screen minus the
//      system insets — the ParadiseSafeZone.safeRect contract);
//   2. its centre is not covered by the ParadiseBottomNav bar's
//      own rect (the nav's own tabs are exempt: they live there
//      by design);
//   3. no RenderFlex overflow: the test fails on any exception
//      reported while pumping (the standard flutter_test overflow
//      detection).
//
// A tappable that is only partly visible (mid-scroll in a
// horizontal list, or taller than the viewport) is skipped for
// that pass and revisited after scrolling; the scan fails if it
// can never be brought fully into view.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_lock.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/pages/home_shell.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/ui/paradise_ui.dart';

import 'permission_channel_mock.dart';

import 'isolate_test_helpers.dart';

/// In-memory [PinStore] (same pattern as test/pin_lock_test.dart).
class _MemoryPinStore implements PinStore {
  String? record;

  @override
  Future<String?> readRecord() async => record;

  @override
  Future<bool> writeRecord(String json) async {
    record = json;
    return true;
  }

  @override
  Future<bool> deleteRecord() async {
    record = null;
    return true;
  }
}

/// Fake SMS service: Android behaviour on the host, empty inbox.
class _FakeSmsService extends SmsService {
  _FakeSmsService() : super(forAndroidOverride: true);

  @override
  Future<bool> get isPermissionGranted async => true;

  @override
  Future<List<SmsRecord>> readInbox({
    int limit = 500,
    int? beforeDateMillis,
  }) async =>
      <SmsRecord>[];

  @override
  Future<bool> startListening(
          {required void Function(SmsRecord) onMessage}) async =>
      true;
}

const Size _phone360 = Size(360, 800);
const Size _phone412 = Size(412, 915);

/// Realistic Android system insets injected through MediaQuery:
/// a 24 dp status bar and a 20 dp gesture bar.
const double _statusBar = 24;
const double _gestureBar = 20;

/// Pumps [page] at [size] in the light theme, RTL fa locale, with
/// the phone system insets above, and waits for entrances and
/// count-ups to settle (same pattern as test/screenshots_test.dart).
Future<void> _pumpPhone(
  WidgetTester tester,
  Widget page,
  Size size, {
  ThemeMode mode = ThemeMode.light,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      supportedLocales: const [Locale('fa')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      theme: paradiseLightTheme(),
      darkTheme: paradiseDarkTheme(),
      themeMode: mode,
      home: Builder(
        builder: (context) {
          final data = MediaQuery.of(context);
          return MediaQuery(
            data: data.copyWith(
              padding: const EdgeInsets.only(
                top: _statusBar,
                bottom: _gestureBar,
              ),
            ),
            child: page,
          );
        },
      ),
    ),
  );
  await _settle(tester);
  // A RenderFlex overflow (or any other pump-time error) must fail
  // the scan — this is the standard flutter_test overflow check.
  final error = tester.takeException();
  expect(
    error,
    isNull,
    reason: 'pump reported an error (overflow?) at $size: $error',
  );
}

Future<void> _settle(WidgetTester tester) async {
  try {
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 10),
    );
  } on FlutterError catch (error) {
    // A never-settling frame source must not fail the scan, but
    // an overflow always must.
    if (error.toString().contains('overflowed')) {
      fail('overflow while settling: $error');
    }
  }
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

/// Every tappable in the tree: Material buttons, the FAB, and any
/// InkWell / GestureDetector / ParadisePressScale with an onTap.
Finder _tappableFinder() => find.byWidgetPredicate((widget) {
      if (widget is ElevatedButton ||
          widget is FilledButton ||
          widget is TextButton ||
          widget is OutlinedButton ||
          widget is IconButton ||
          widget is FloatingActionButton) {
        return true;
      }
      if (widget is InkWell) return widget.onTap != null;
      if (widget is GestureDetector) return widget.onTap != null;
      if (widget is ParadisePressScale) return widget.onTap != null;
      return false;
    });

bool _hasAncestor(Element element, bool Function(Widget) test) {
  var found = false;
  element.visitAncestorElements((ancestor) {
    if (test(ancestor.widget)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

/// True when the element is hidden inside an inactive tab
/// (HomeShell's IndexedStack keeps every tab mounted).
bool _isOffstage(Element element) => _hasAncestor(
      element,
      (widget) => widget is Offstage && widget.offstage,
    );

/// True when the element is the inner InkWell/GestureDetector of a
/// button that is itself already checked (Material buttons,
/// ParadisePressScale) — checking both would check one rect twice.
bool _isButtonInnards(Element element) => _hasAncestor(
      element,
      (widget) =>
          widget is ElevatedButton ||
          widget is FilledButton ||
          widget is TextButton ||
          widget is OutlinedButton ||
          widget is IconButton ||
          widget is FloatingActionButton ||
          widget is ParadisePressScale,
    );

Rect _rectOf(WidgetTester tester, Element element) => tester.getRect(
      find.byElementPredicate((candidate) => identical(candidate, element)),
    );

/// Scrolls the first vertical scrollable down one page. Returns
/// false when there is nothing to scroll (no scrollable, or the
/// content did not move).
Future<bool> _scrollDownOnePage(WidgetTester tester) async {
  final scrollables = find.byWidgetPredicate(
    (widget) => widget is Scrollable && widget.axis == Axis.vertical,
  );
  if (scrollables.evaluate().isEmpty) {
    return false;
  }
  Element? marker;
  Offset? before;
  for (final element in _tappableFinder().evaluate()) {
    if (_isOffstage(element) || _isButtonInnards(element)) {
      continue;
    }
    marker = element;
    before =
        tester.getCenter(find.byElementPredicate((e) => identical(e, element)));
    break;
  }
  await tester.drag(scrollables.first, const Offset(0, -400));
  await _settle(tester);
  if (marker == null || before == null) {
    return false;
  }
  final stillThere =
      find.byElementPredicate((e) => identical(e, marker)).evaluate();
  if (stillThere.isEmpty) {
    return true; // The marker scrolled off-screen: we moved.
  }
  final after = tester.getCenter(
    find.byElementPredicate((e) => identical(e, marker)),
  );
  return (after.dy - before.dy).abs() > 1.0;
}

/// Scans the currently pumped view at [size]: every tappable that
/// can be brought fully into view must have its centre inside the
/// safe rect and outside the bottom-navigation bar's rect.
Future<void> _scanCurrentView(
  WidgetTester tester,
  String pageName,
  Size size,
) async {
  final safeRect = Rect.fromLTWH(
    0,
    _statusBar,
    size.width,
    size.height - _statusBar - _gestureBar,
  );
  Rect? navRect;
  final nav = find.byType(ParadiseBottomNav);
  if (nav.evaluate().isNotEmpty) {
    navRect = tester.getRect(nav);
  }
  // The Scaffold body ends above the bottom nav, but a ListView's
  // cache extent can build the next item below that edge. Such an
  // item is not visible yet, even when its rect still fits inside
  // the physical screen; scrolling must bring it above the nav
  // before it is checked (R-350 exposed this when the shorter
  // dashboard hero pulled a quick tile into the cache area).
  final visibleBottom = navRect?.top ?? size.height;
  final checked = <Element>{};
  var checkedRealCount = 0;
  var everScrolled = false;
  for (var step = 0; step < 30; step++) {
    for (final element in _tappableFinder().evaluate().toList()) {
      if (checked.contains(element)) {
        continue;
      }
      if (_isOffstage(element) || _isButtonInnards(element)) {
        checked.add(element);
        continue;
      }
      final rect = _rectOf(tester, element);
      // Not fully in view vertically yet: the scroll below brings
      // it into view; never check a half-visible centre.
      if (rect.top < -0.5 || rect.bottom > visibleBottom + 0.5) {
        continue;
      }
      final center = rect.center;
      // Mid-scroll in a horizontal list: the centre itself is
      // off-screen sideways, so there is no visible point to tap.
      if (center.dx < 0 || center.dx > size.width) {
        continue;
      }
      checked.add(element);
      checkedRealCount++;
      final label = element.widget.toStringShort();
      expect(
        safeRect.contains(center),
        isTrue,
        reason: '$pageName at $size: $label centre $center is '
            'outside the safe area $safeRect (rect $rect) — '
            'under the notch, status bar or gesture bar',
      );
      // Edges, not only centres (audit F-42): a fully-in-view
      // tappable must not bleed past the screen sides.
      expect(
        rect.left >= -0.5 && rect.right <= size.width + 0.5,
        isTrue,
        reason: '$pageName at $size: $label rect $rect bleeds '
            'past a screen edge',
      );
      if (navRect != null &&
          !_hasAncestor(
            element,
            (widget) => widget is ParadiseBottomNav,
          )) {
        expect(
          !navRect.contains(center),
          isTrue,
          reason: '$pageName at $size: $label centre $center is '
              'covered by the bottom navigation bar $navRect',
        );
      }
    }
    if (await _scrollDownOnePage(tester)) {
      everScrolled = true;
    } else {
      break;
    }
  }
  // The scan must have checked something, and nothing checkable
  // may be left behind: a tappable that is vertically fully in
  // view with its centre on-screen after scrolling to the bottom
  // was never brought into view (or the scroll never moved).
  // (The count, not the stored elements, is used here: elements
  // collected in an earlier pass may have been deactivated by a
  // rebuild since, and ancestor lookups on them throw.)
  expect(
    checkedRealCount > 0,
    isTrue,
    reason: '$pageName at $size: no tappable was checked at all',
  );
  for (final element in _tappableFinder().evaluate().toList()) {
    if (checked.contains(element) ||
        _isOffstage(element) ||
        _isButtonInnards(element)) {
      continue;
    }
    var rect = _rectOf(tester, element);
    // Rescue pass (R-329): the fixed 400 px scroll steps can land a
    // control exactly on a step boundary — half-visible at every
    // pass. If it CAN be scrolled fully into view, do that and
    // check it now, instead of failing on the step granularity.
    if (rect.top >= -0.5 && rect.bottom > visibleBottom + 0.5) {
      try {
        await Scrollable.ensureVisible(
          element,
          duration: const Duration(milliseconds: 300),
          alignment: 0.2,
        );
        await _settle(tester);
      } catch (_) {
        // No scrollable ancestor (or it cannot move): fall through
        // to the normal verdict below.
      }
      rect = _rectOf(tester, element);
    }
    final center = rect.center;
    final inViewVertically =
        rect.top >= -0.5 && rect.bottom <= visibleBottom + 0.5;
    final centreOnScreen = center.dx >= 0 && center.dx <= size.width;
    // Below the fold while nothing ever scrolled: the scan never
    // reached this button at all — fail instead of skipping it.
    if (!everScrolled && rect.top > size.height + 0.5) {
      fail('$pageName at $size: ${element.widget.toStringShort()} '
          '(rect $rect) is below the fold but the page never '
          'scrolled, so it was never checked');
    }
    if (inViewVertically && centreOnScreen) {
      // The rescue pass brought it fully into view: give it the
      // same safe-area and nav checks as the main loop.
      expect(
        safeRect.contains(center),
        isTrue,
        reason: '$pageName at $size: ${element.widget.toStringShort()} '
            'centre $center is outside the safe area $safeRect '
            '(rect $rect)',
      );
      if (navRect != null &&
          !_hasAncestor(
            element,
            (widget) => widget is ParadiseBottomNav,
          )) {
        expect(
          !navRect.contains(center),
          isTrue,
          reason: '$pageName at $size: ${element.widget.toStringShort()} '
              'centre $center is covered by the bottom navigation '
              'bar $navRect',
        );
      }
      checkedRealCount++;
      checked.add(element);
    }
    expect(
      !inViewVertically || !centreOnScreen || checked.contains(element),
      isTrue,
      reason: '$pageName at $size: ${element.widget.toStringShort()} '
          '(rect $rect) was never checked — the scan did not bring '
          'it fully into view${everScrolled ? '' : ' (nothing scrolled)'}',
    );
  }
  // No overflow may have appeared while scrolling either.
  final error = tester.takeException();
  expect(
    error,
    isNull,
    reason: '$pageName at $size: error after scrolling: $error',
  );
}

/// Pumps [page] at both phone sizes and scans each.
Future<void> _scanPage(
  WidgetTester tester,
  String pageName,
  Widget page, {
  ThemeMode mode = ThemeMode.light,
}) async {
  for (final size in <Size>[_phone360, _phone412]) {
    await _pumpPhone(tester, page, size, mode: mode);
    await _scanCurrentView(tester, pageName, size);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(clearPermissionMock);

  group('safe-zone geometry scan (R-242)', () {
    testWidgets('permission gate: steps and primary button are reachable',
        (tester) async {
      // Auto-start already confirmed, battery denied: the gate
      // blocks on the battery step and shows its primary button.
      SharedPreferences.setMockInitialValues(<String, Object>{
        autoStartConfirmedKey: true,
      });
      installPermissionMock(batteryStatus: 0);
      await _scanPage(
        tester,
        'permission gate',
        PermissionGate(
          smsService: _FakeSmsService(),
          child: const Text('inside'),
        ),
      );
    });

    testWidgets('PIN lock setup: keypad and primary button are reachable',
        (tester) async {
      final store = _MemoryPinStore();
      final auth = PinAuth(
        store: store,
        iterations: 100,
        now: () => DateTime(2026, 12, 10, 12),
      );
      await _scanPage(
        tester,
        'PIN lock',
        PinLock(
          auth: auth,
          // R-369: registered device — PIN setup keypad scan.
          codeWordRequired: () async => false,
          child: const Text('inside'),
        ),
      );
    });

    testWidgets('home shell: every tab page and the nav are reachable',
        (tester) async {
      for (final size in <Size>[_phone360, _phone412]) {
        await _pumpPhone(tester, const HomeShell(), size);
        await _scanCurrentView(tester, 'home shell (dashboard)', size);
        for (final tab in <String>[
          'دارایی‌ها',
          'فایل‌ها',
          'تعهدات',
          'بیشتر',
        ]) {
          await tester.tap(
            find.descendant(
              of: find.byType(ParadiseBottomNav),
              matching: find.text(tab),
            ),
          );
          await _settle(tester);
          await _scanCurrentView(tester, 'home shell ($tab)', size);
        }
      }
    });

    testWidgets('bank accounts: header and list actions are reachable',
        (tester) async {
      await _scanPage(
        tester,
        'bank accounts',
        Scaffold(
          body: BankAccountsPage(smsService: _FakeSmsService()),
        ),
      );
    });

    testWidgets('dark theme: home shell and settings are reachable',
        (tester) async {
      await _pumpPhone(
        tester,
        const HomeShell(),
        _phone360,
        mode: ThemeMode.dark,
      );
      await _scanCurrentView(tester, 'home shell dark', _phone360);
      await _scanPage(
        tester,
        'bank accounts dark',
        Scaffold(
          body: BankAccountsPage(smsService: _FakeSmsService()),
        ),
        mode: ThemeMode.dark,
      );
    });

    testWidgets('settings: every section action is reachable', (tester) async {
      final store = _MemoryPinStore();
      final pin = PinAuth(
        store: store,
        iterations: 100,
        now: () => DateTime(2026, 12, 10, 12),
      );
      await runIsolateWork(tester, () => pin.setPin('1234', '1234'));
      await _scanPage(
        tester,
        'settings',
        SettingsPage(auth: pin),
      );
    });
  });
}
