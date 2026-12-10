// Transaction title tests (R-270).
//
// Stored ledger descriptions are English internal keys
// ('Bank SMS', 'Adjustment to stated bank balance', ...). They
// must never reach the owner's eyes: every title the app shows
// is Persian, including rows already stored on the phone with
// the English keys (display-time mapping — storage is never
// rewritten). A long Persian title must ellipsize correctly in
// RTL, so the row title is explicitly RTL.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/transaction_titles.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_transaction_row.dart';

/// True when [text] holds any Latin letter (A-Z/a-z).
bool _hasLatinLetters(String text) => RegExp(r'[A-Za-z]').hasMatch(text);

LedgerDocument _doc({
  String id = 'doc-1',
  String kind = 'transaction',
  String description = 'Bank SMS',
  int amountRial = -100000,
}) {
  return LedgerDocument(
    id: id,
    accountId: 'acc-1',
    kind: kind,
    amountRial: amountRial,
    description: description,
    createdAtMillis: 1765400000000,
    smsDateMillis: 1765400000000,
  );
}

Future<void> _pumpRow(WidgetTester tester, LedgerDocument doc) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: ParadiseTransactionRow(
            doc: doc,
            accountLabel: 'بانک ملت',
            locale: 'fa',
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Every Text widget rendered inside the row.
List<String> _rowTexts(WidgetTester tester) {
  return tester
      .widgetList<Text>(find.byType(Text))
      .map((w) => w.data ?? '')
      .toList();
}

void main() {
  group('displayTransactionTitle', () {
    test('maps every stored English key to Persian', () {
      expect(displayTransactionTitle('Bank SMS'), 'پیامک بانکی');
      expect(
        displayTransactionTitle('Adjustment to stated bank balance'),
        'تعدیل به موجودی اعلام‌شده',
      );
      expect(
        displayTransactionTitle('Opening balance from SMS'),
        'موجودی اولیه',
      );
      expect(displayTransactionTitle('Manual transaction'), 'تراکنش دستی');
    });

    test('empty description falls back to the Persian kind label', () {
      expect(displayTransactionTitle('', kind: 'transaction'), 'تراکنش');
      expect(displayTransactionTitle('', kind: 'adjustment'), 'اصلاحیه');
      expect(displayTransactionTitle('', kind: 'opening'), 'موجودی اولیه');
      expect(displayTransactionTitle(null, kind: 'transaction'), 'تراکنش');
    });

    test('a Persian description the owner typed is shown verbatim', () {
      expect(displayTransactionTitle('خرید روزانه'), 'خرید روزانه');
    });

    test('surrounding whitespace does not stop the mapping', () {
      expect(displayTransactionTitle('  Bank SMS  '), 'پیامک بانکی');
    });
  });

  group('ParadiseTransactionRow titles', () {
    testWidgets('a stored "Bank SMS" row shows Persian, no Latin',
        (tester) async {
      await _pumpRow(tester, _doc(description: 'Bank SMS'));
      expect(find.text('پیامک بانکی'), findsOneWidget);
      expect(find.text('Bank SMS'), findsNothing);
      for (final text in _rowTexts(tester)) {
        expect(_hasLatinLetters(text), isFalse, reason: text);
      }
    });

    testWidgets('a stored adjustment row shows Persian, no Latin',
        (tester) async {
      await _pumpRow(
        tester,
        _doc(
          kind: 'adjustment',
          description: 'Adjustment to stated bank balance',
        ),
      );
      expect(find.text('تعدیل به موجودی اعلام‌شده'), findsOneWidget);
      expect(find.textContaining('Adjustment'), findsNothing);
      for (final text in _rowTexts(tester)) {
        expect(_hasLatinLetters(text), isFalse, reason: text);
      }
    });

    testWidgets('opening and manual rows show Persian, no Latin',
        (tester) async {
      await _pumpRow(
        tester,
        _doc(kind: 'opening', description: 'Opening balance from SMS'),
      );
      expect(find.text('موجودی اولیه'), findsOneWidget);
      for (final text in _rowTexts(tester)) {
        expect(_hasLatinLetters(text), isFalse, reason: text);
      }

      await _pumpRow(
        tester,
        _doc(kind: 'transaction', description: 'Manual transaction'),
      );
      expect(find.text('تراکنش دستی'), findsOneWidget);
      for (final text in _rowTexts(tester)) {
        expect(_hasLatinLetters(text), isFalse, reason: text);
      }
    });

    testWidgets('a long Persian title is RTL and ellipsized',
        (tester) async {
      await _pumpRow(
        tester,
        _doc(description: 'تعدیل به موجودی اعلام‌شده از سوی بانک'),
      );
      final title = tester.widget<Text>(find.textContaining('تعدیل'));
      expect(title.textDirection, TextDirection.rtl);
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
    });
  });
}
