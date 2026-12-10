// Home-shell due-badge resume test (R-148).
//
// The due bell badge used to refresh only on shell init and on a
// tab change, so a due that became due while the app sat on
// another tab (or in the background) never showed until the owner
// switched tabs. The shell now refreshes the badge every time the
// app returns to the foreground.
//
// The test parks the shell on the More tab, adds a due obligation
// behind its back, and proves the badge is still absent — then
// simulates the app returning to the foreground and proves the
// badge appears without any tab tap.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/home_shell.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('due badge refreshes when the app returns to foreground',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.pumpWidget(
      const MaterialApp(locale: Locale('fa'), home: HomeShell()),
    );
    await tester.pumpAndSettle();

    // Park on the More tab, so the dashboard (and its own due
    // bell) is offstage and only the tab badge can show a count.
    await tester.tap(find.text('بیشتر').first);
    await tester.pumpAndSettle();
    expect(find.text('2'), findsNothing);

    // A due becomes due while the app sits on another tab: two
    // overdue obligations, added straight to the store.
    final store = Phase5Store(JsonStore());
    final yesterday =
        DateTime.now().millisecondsSinceEpoch - 24 * 60 * 60 * 1000;
    for (final id in ['o1', 'o2']) {
      await store.upsertObligation(
        Obligation(
          id: id,
          kind: 'debt',
          title: 'قسط',
          amountRial: 100000,
          dueDateMillis: yesterday,
        ),
      );
    }

    // No refresh yet: the badge still shows nothing.
    await tester.pump();
    expect(find.text('2'), findsNothing);

    // The app returns to the foreground — the badge refreshes.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(find.text('2'), findsOneWidget);
  });
}
