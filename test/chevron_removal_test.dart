// Chevron policy tests (R-249, amended by R-329 and R-332).
//
// R-249 removed every chevron/arrow affordance from tappable
// rows app-wide: a row needs no arrow mark. R-332 stage 7 (the
// owner-approved prototype, 06-more) reintroduces the chevron
// on the More page menu rows only — profile, the four entries
// and the danger card. This test proves no OTHER chevron
// exists: the source scan allows only lib/pages/more_page.dart
// (and the section-header file, which currently draws none),
// and Assets/Dashboard/Settings render no chevron.
// The money-direction marks (the diagonal deposit/withdrawal
// arrows on transaction rows) are not chevrons.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/pages/dashboard_page.dart';
import 'package:paradise/pages/more_page.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';

import 'isolate_test_helpers.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

Widget _wrap(Widget child) {
  return MaterialApp(
    locale: const Locale('fa'),
    theme: paradiseLightTheme(),
    home: Scaffold(body: child),
  );
}

/// No chevron icon anywhere in the currently pumped page.
void _expectNoChevron(WidgetTester tester) {
  expect(find.byIcon(Icons.chevron_left), findsNothing);
  expect(find.byIcon(Icons.chevron_right), findsNothing);
  expect(
    find.byWidgetPredicate(
      (w) =>
          w is Icon &&
          (w.icon == Icons.chevron_left || w.icon == Icons.chevron_right),
    ),
    findsNothing,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('no chevron outside the More menu (R-332 stage 7)', () {
    final offenders = <String>[];
    final lib = Directory('lib');
    for (final entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) {
        continue;
      }
      // R-332 stage 7: the ONE allowed chevron home is the More
      // page menu (approved prototype). Everything else stays
      // chevron-free (R-249).
      final allowed =
          entity.path.endsWith('lib/ui/widgets/paradise_section_header.dart') ||
              entity.path.endsWith('lib/pages/more_page.dart');
      if (allowed) continue;
      final source = entity.readAsStringSync();
      if (source.contains('ParadiseForwardChevron') ||
          source.contains('Icons.chevron_')) {
        offenders.add(entity.path);
      }
    }
    expect(offenders, isEmpty, reason: 'files still using a chevron');
  });

  group('no chevron icon is rendered', () {
    late Phase5Store store;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      store = Phase5Store(JsonStore());
    });

    Future<void> pumpAndSettle(WidgetTester tester, Widget page) async {
      await tester.pumpWidget(_wrap(page));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('AssetsPage', (tester) async {
      await pumpAndSettle(tester, AssetsPage(store: store));
      _expectNoChevron(tester);
    });

    testWidgets('DashboardPage', (tester) async {
      await pumpAndSettle(
        tester,
        DashboardPage(
          store: store,
          onOpenTab: (_) {},
        ),
      );
      _expectNoChevron(tester);
    });

    testWidgets('MorePage chevrons only on its menu rows', (tester) async {
      await pumpAndSettle(tester, MorePage(store: store));
      // Profile + four entries + danger card (06-more).
      expect(find.byIcon(Icons.chevron_right), findsNWidgets(6));
      expect(find.byIcon(Icons.chevron_left), findsNothing);
    });

    testWidgets('SettingsPage', (tester) async {
      final pinStore = _MemoryPinStore();
      final pin = PinAuth(store: pinStore, iterations: 100);
      await runIsolateWork(tester, () => pin.setPin('1234', '1234'));
      await pumpAndSettle(
        tester,
        SettingsPage(auth: pin, store: store),
      );
      _expectNoChevron(tester);
    });
  });
}
