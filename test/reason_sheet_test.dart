// Reason sheet tests (R-101, R-126): the reason picker is a
// clear LIST of direction-aware presets first — one list for
// money-in, a different one for money-out — with free text only
// as the "Other" preset. The commission / obligation links, the
// own-transfer chip and reject stay untouched.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/pages/reason_sheet.dart';
import 'package:paradise/ui/paradise_theme.dart';

LedgerDocument _doc({required int amountRial, String reason = ''}) {
  return LedgerDocument(
    id: 'tx1',
    accountId: 'acc1',
    kind: 'transaction',
    amountRial: amountRial,
    description: 'بانک تجارت',
    createdAtMillis: 1700000000000,
    reason: reason,
  );
}

Future<void> _openSheet(
  WidgetTester tester,
  LedgerStore store,
  LedgerDocument doc,
) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () {
                showTransactionReasonSheet(
                  context: context,
                  ledger: store,
                  doc: doc,
                );
              },
              child: const Text('باز کردن'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('باز کردن'));
  await tester.pumpAndSettle();
}

void main() {
  test('the in-list and the out-list share no preset', () {
    expect(
      moneyInReasonPresets.toSet().intersection(
            moneyOutReasonPresets.toSet(),
          ),
      isEmpty,
    );
    expect(moneyInReasonPresets, isNotEmpty);
    expect(moneyOutReasonPresets, isNotEmpty);
  });

  group('reason sheet preset list (R-101, R-126)', () {
    testWidgets('money-in shows the in-list, hides the out-list',
        (tester) async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final doc = _doc(amountRial: 10000000);
      await store.saveDocuments([doc]);
      await _openSheet(tester, store, doc);

      // Amount-aware (R-351): the plausible money-in scenarios
      // show; money-out scenarios never do.
      expect(find.text('کمیسیون معامله'), findsWidgets);
      expect(find.text('پرداخت بدهی'), findsNothing);
      expect(find.text('خرید روزانه'), findsNothing);
      await tester.ensureVisible(find.text(otherReasonPreset));
      expect(find.text(otherReasonPreset), findsOneWidget);
      // No free-text field until "Other" is tapped.
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('money-out shows the out-list, hides the in-list',
        (tester) async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final doc = _doc(amountRial: -2050000);
      await store.saveDocuments([doc]);
      await _openSheet(tester, store, doc);

      // ۲۰۵٬۰۰۰ تومان out: debt/installment scenarios lead; the
      // fee (a small-amount range) ranks below them but is never
      // hidden (audit Low batch 11); money-in scenarios hide.
      expect(find.text('پرداخت بدهی'), findsWidgets);
      expect(find.text('کارمزد'), findsWidgets);
      expect(
        tester.getTopLeft(find.text('کارمزد').first).dy,
        greaterThan(tester.getTopLeft(find.text('پرداخت بدهی').first).dy),
      );
      expect(find.text('کمیسیون معامله'), findsNothing);
      await tester.ensureVisible(find.text(otherReasonPreset));
      expect(find.text(otherReasonPreset), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('free text appears only via Other', (tester) async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final doc = _doc(amountRial: -2050000);
      await store.saveDocuments([doc]);
      await _openSheet(tester, store, doc);

      expect(find.byType(TextField), findsNothing);
      await tester.ensureVisible(find.text(otherReasonPreset));
      await tester.tap(find.text(otherReasonPreset));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('tapping a preset saves it as the reason', (tester) async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final doc = _doc(amountRial: 10000000);
      await store.saveDocuments([doc]);
      await _openSheet(tester, store, doc);

      await tester.tap(find.text('دریافت طلب').first);
      await tester.pumpAndSettle();
      // Debt repayment asks WHO paid (R-351).
      await tester.enterText(find.byType(TextField).first, 'رضا');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('ثبت دلیل'));
      await tester.tap(find.text('ثبت دلیل'));
      await tester.pumpAndSettle();

      final docs = await store.loadDocuments();
      expect(docs.single.reason, 'دریافت طلب — رضا');
      expect(docs.single.reasonKind, 'debtRepaymentReceived');
      expect(docs.single.reasonPersonName, 'رضا');
    });

    testWidgets('Other + free text saves the typed reason', (tester) async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final doc = _doc(amountRial: -2050000);
      await store.saveDocuments([doc]);
      await _openSheet(tester, store, doc);

      await tester.ensureVisible(find.text(otherReasonPreset));
      await tester.tap(find.text(otherReasonPreset));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'دلیل دستی من');
      await tester.ensureVisible(find.text('ثبت دلیل'));
      await tester.tap(find.text('ثبت دلیل'));
      await tester.pumpAndSettle();

      final docs = await store.loadDocuments();
      expect(docs.single.reason, 'دلیل دستی من');
    });
  });
}
