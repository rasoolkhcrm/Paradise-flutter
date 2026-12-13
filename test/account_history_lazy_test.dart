// AccountHistoryPage gradual reveal (R-336, the owner's
// «همه رو یکجا لود نکنه، کم‌کم بکنه با اسکرول کردن به پایین»):
// the page never puts the whole history on screen at once. It
// starts with the newest 30 rows and appends another 30 while the
// owner scrolls towards the bottom. The full list itself is
// device-local, so the reveal — not the storage read — is what is
// paged here.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/account_history_page.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

int _childCount(WidgetTester tester) {
  final list = tester.widget<ListView>(find.byType(ListView));
  final delegate = list.childrenDelegate as SliverChildBuilderDelegate;
  return delegate.childCount!;
}

/// Jumps the history list to just inside the reveal trigger zone
/// (400 px above the revealed end) and lets the append build.
Future<void> _scrollNearTheEnd(WidgetTester tester) async {
  final scrollable =
      tester.state<ScrollableState>(find.byType(Scrollable).first);
  scrollable.position.jumpTo(
    (scrollable.position.maxScrollExtent - 300)
        .clamp(0.0, scrollable.position.maxScrollExtent),
  );
  await tester.pump(const Duration(milliseconds: 500));
}

/// One account with [total] transaction documents, one per day,
/// newest first by creation time: «هزینهٔ ۱» is the newest.
Future<void> _seed(int total) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final ledger = LedgerStore(backend: JsonStore());
  await ledger.saveAccounts([
    BankAccount(
      bankName: 'Tejarat',
      cardNumber: '6037991122334455',
      accountNumber: '0000123456',
      iban: '',
      balanceRial: 50000000,
      id: 'acc-tejarat',
      sender: 'Tejarat',
      createdAtMillis: 1000,
    ),
  ]);
  final base = DateTime(2026, 12, 10, 12).millisecondsSinceEpoch;
  final day = const Duration(days: 1).inMilliseconds;
  await ledger.saveDocuments([
    for (var i = 1; i <= total; i++)
      LedgerDocument(
        id: 'doc-$i',
        accountId: 'acc-tejarat',
        kind: 'transaction',
        amountRial: -1000000 * i,
        smsDateMillis: base - day * i,
        createdAtMillis: base - day * i,
        description: 'هزینهٔ ${toFaDigits('$i')}',
        reason: 'دلیل $i',
      ),
  ]);
}

Future<void> _pumpHistory(WidgetTester tester) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      theme: paradiseLightTheme(),
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: AccountHistoryPage(
          account: BankAccount(
            bankName: 'Tejarat',
            cardNumber: '6037991122334455',
            accountNumber: '0000123456',
            iban: '',
            balanceRial: 50000000,
            id: 'acc-tejarat',
            sender: 'Tejarat',
            createdAtMillis: 1000,
          ),
          locale: 'fa',
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('a short history shows everything at once', (tester) async {
    await _seed(12);
    await _pumpHistory(tester);

    // 3 fixed rows + 12 documents, no reveal footer.
    expect(_childCount(tester), 3 + 12);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('هزینهٔ ۱'), findsOneWidget);
  });

  testWidgets(
      'a long history reveals 30 rows first, then appends '
      'while scrolling down', (tester) async {
    await _seed(74);
    await _pumpHistory(tester);

    // First page: 3 fixed rows + 30 documents + the reveal footer.
    expect(_childCount(tester), 3 + 30 + 1);
    expect(find.text('هزینهٔ ۱'), findsOneWidget);

    // Scrolling close to the revealed end appends the next step.
    await _scrollNearTheEnd(tester);
    expect(_childCount(tester), 3 + 60 + 1);

    // Scrolling close to the end again reveals the rest — no more
    // steps remain, so the footer disappears.
    await _scrollNearTheEnd(tester);
    expect(_childCount(tester), 3 + 74);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
