// Parity re-audit widget fixes (R-042, R-091, R-103, R-131, R-165,
// R-170, R-176, R-177, R-178): property filters + card details,
// deal-card dates, deal-form date + editable draft total,
// obligations due-range + summary, accounting custom range.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/pages/accounting_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/pages/properties_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';
import 'package:paradise/ui/widgets/paradise_chip.dart';
import 'package:shared_preferences/shared_preferences.dart';

PropertyFile _file({
  String id = 'p1',
  String type = 'apartment',
  String purpose = 'sale',
  String status = 'available',
  String landKind = '',
  String apartmentScope = '',
  String title = '',
}) {
  return PropertyFile(
    id: id,
    code: '123456',
    type: type,
    purpose: purpose,
    title: title,
    landKind: landKind,
    apartmentScope: apartmentScope,
    status: status,
  );
}

Obligation _obligation({
  String id = 'o1',
  String kind = 'cheque',
  int amountRial = 10000000,
  int paidRial = 0,
  required int dueDateMillis,
  String status = 'pending',
}) {
  return Obligation(
    id: id,
    kind: kind,
    title: 'test',
    amountRial: amountRial,
    paidRial: paidRial,
    dueDateMillis: dueDateMillis,
    status: status,
  );
}

void main() {
  group('R-091 / R-131 / R-176 properties page', () {
    testWidgets('land kind shows on the card, type filter narrows',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(MemoryLedgerBackend());
      await store.upsertProperty(
        _file(
          id: 'p-land',
          type: 'land',
          landKind: 'agricultural',
          title: 'زمین کشاورزی',
        ),
      );
      await store.upsertProperty(
        _file(id: 'p-apt', type: 'apartment', apartmentScope: 'office'),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          home: PropertiesPage(store: store),
        ),
      );
      await tester.pumpAndSettle();
      // The card carries the land kind (R-091) on its type
      // spec: once in the title ('زمین کشاورزی') and once in
      // the spec ('زمین کشاورزی' again).
      expect(find.textContaining('کشاورزی'), findsNWidgets(2));
      expect(find.textContaining('اداری'), findsOneWidget);
      // Type filter (R-176): only the land file stays. R-332
      // stage 5: the type chips live in the filter sheet now —
      // open it, pick زمین, show the results.
      await tester.tap(find.byIcon(Icons.tune_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.text('زمین'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('نمایش نتایج'));
      await tester.pumpAndSettle();
      expect(find.textContaining('کشاورزی'), findsNWidgets(2));
      expect(find.textContaining('اداری'), findsNothing);
    });
  });

  group('R-177 deal cards show the date', () {
    testWidgets('deal card carries a Jalali date', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(MemoryLedgerBackend());
      await store.upsertDeal(
        Deal(
          id: 'd1',
          propertyId: 'p1',
          propertyCode: '123456',
          kind: 'sell',
          finalPriceRial: 1000000000,
          totalCommissionRial: 10000000,
          createdAtMillis: DateTime(2026, 12, 10).millisecondsSinceEpoch,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          home: DealsPage(store: store),
        ),
      );
      await tester.pumpAndSettle();
      // Stage 8 card: the Jalali date sits under the title
      // (no «تاریخ:» prefix any more).
      expect(find.textContaining('آذر ۱۴۰۵'), findsOneWidget);
    });
  });

  group('R-042 / R-103 deal form', () {
    testWidgets('date picker and editable total on a draft', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(MemoryLedgerBackend());
      final property = _file(id: 'p1');
      final draft = Deal(
        id: 'd1',
        propertyId: 'p1',
        propertyCode: '123456',
        kind: 'sell',
        finalPriceRial: 0,
        totalCommissionRial: 5000000,
        status: 'draft',
        receipts: [
          CommissionReceipt(
            id: 'r1',
            amountRial: 5000000,
            dateMillis: DateTime(2026, 12, 1).millisecondsSinceEpoch,
            kind: 'bank',
            transactionId: 'tx1',
          ),
        ],
        createdAtMillis: DateTime(2026, 12, 1).millisecondsSinceEpoch,
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          home: DealFormPage(
            store: store,
            properties: [property],
            existing: draft,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('ویرایش پیش‌نویس معامله'), findsOneWidget);
      // The draft total is editable (R-103): the field holds the
      // total in Toman (5000000 Rial = 500000 Toman, Latin digits
      // in the field, per the money-field rule).
      expect(find.text('500000'), findsOneWidget);
      // The deal date is settable (R-042).
      expect(find.text('تاریخ معامله'), findsOneWidget);
      await tester.tap(find.text('تغییر'));
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsOneWidget);
    });
  });

  group('R-178 obligations page due-range filter', () {
    testWidgets('today chip narrows the list', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(MemoryLedgerBackend());
      // Fixed instant + pinned page clock (audit Low, batch
      // 11): no midnight-boundary flake.
      final today = DateTime(2026, 12, 15, 12);
      await store.upsertObligation(
        _obligation(
          id: 'o-today',
          dueDateMillis: DateTime(
            today.year,
            today.month,
            today.day,
            12,
          ).millisecondsSinceEpoch,
        ),
      );
      await store.upsertObligation(
        _obligation(
          id: 'o-later',
          dueDateMillis: DateTime(
            today.year,
            today.month,
            today.day,
          ).add(const Duration(days: 40)).millisecondsSinceEpoch,
        ),
      );
      // One settled obligation, so the hero's settled chip shows
      // (zero-count chips are hidden — screenshot review V2, P-3).
      // Settled means fully paid: paidRial must equal amountRial.
      await store.upsertObligation(
        _obligation(
          id: 'o-settled',
          dueDateMillis: DateTime(
            today.year,
            today.month,
            today.day,
          ).subtract(const Duration(days: 5)).millisecondsSinceEpoch,
          status: 'settled',
          paidRial: 10000000,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          home: ObligationsPage(store: store, now: () => today),
        ),
      );
      await tester.pumpAndSettle();
      // Both visible before filtering; the due-summary bar tops
      // the list (R-332 stage 6) and the settled row carries its
      // «تسویه‌شده» badge.
      expect(find.text('سررسیدگذشته'), findsOneWidget);
      expect(find.text('سررسید این هفته'), findsOneWidget);
      expect(find.text('تسویه‌شده'), findsOneWidget);
      // The due-range filter lives in the filter sheet now.
      await tester.tap(find.bySemanticsLabel('فیلترها'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ParadiseChip, 'امروز'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('نمایش نتایج'));
      await tester.pumpAndSettle();
      // Only today's obligation is left in the list.
      expect(
        find.descendant(
          of: find.byType(ParadiseCard),
          matching: find.text('test'),
        ),
        findsOneWidget,
      );
    });
  });

  group('R-170 accounting page custom range', () {
    testWidgets('custom range option shows from/to pickers', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(MemoryLedgerBackend());
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          home: AccountingPage(store: store),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('گزارش‌ها'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ماه جاری'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('بازهٔ دلخواه').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('از:'), findsOneWidget);
      expect(find.textContaining('تا:'), findsOneWidget);
    });
  });
}
