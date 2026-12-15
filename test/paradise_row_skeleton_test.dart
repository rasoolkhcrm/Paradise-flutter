// Widget tests for Paradise skeletons, badge, app bar, stat chip
// and transaction row.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_app_bar.dart';
import 'package:paradise/ui/widgets/paradise_badge.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';
import 'package:paradise/ui/widgets/paradise_skeleton.dart';
import 'package:paradise/ui/widgets/paradise_stat_chip.dart';
import 'package:paradise/ui/widgets/paradise_transaction_row.dart';

Future<void> pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

LedgerDocument testDoc({int amountRial = -250000, bool rejected = false}) {
  return LedgerDocument(
    id: 'doc-1',
    accountId: 'acc-1',
    kind: 'transaction',
    amountRial: amountRial,
    description: 'خرید',
    createdAtMillis: 1765400000000,
    smsDateMillis: 1765400000000,
    rejected: rejected,
  );
}

void main() {
  testWidgets('skeleton list renders four placeholder cards', (tester) async {
    await pump(tester, const ParadiseSkeletonList());
    expect(find.byType(ParadiseSkeletonBox), findsWidgets);
    expect(find.byType(ParadiseCard), findsNWidgets(4));
  });

  testWidgets('skeleton card and hero render', (tester) async {
    await pump(
      tester,
      const Column(
        children: [ParadiseSkeletonCard(), ParadiseSkeletonHero()],
      ),
    );
    expect(find.byType(ParadiseSkeletonCard), findsOneWidget);
    expect(find.byType(ParadiseSkeletonHero), findsOneWidget);
  });

  testWidgets('badge hides at zero and shows the count otherwise',
      (tester) async {
    await pump(
      tester,
      const Column(
        children: [
          ParadiseBadge(count: 0),
          ParadiseBadge(count: 5),
        ],
      ),
    );
    expect(find.text('۵'), findsOneWidget);
    expect(find.byType(ParadiseBadge), findsNWidgets(2));
  });

  testWidgets('badge caps the count at 99+', (tester) async {
    await pump(tester, const ParadiseBadge(count: 150));
    expect(find.text('۹۹+'), findsOneWidget);
  });

  testWidgets('app bar shows its title', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        theme: paradiseLightTheme(),
        home: const Scaffold(
          appBar: ParadiseAppBar(title: 'دارایی‌ها'),
          body: SizedBox.shrink(),
        ),
      ),
    );
    expect(find.text('دارایی‌ها'), findsOneWidget);
  });

  testWidgets('stat chip shows label and value', (tester) async {
    await pump(
      tester,
      const ParadiseStatChip(label: 'واریز', value: '۱۲٬۰۰۰'),
    );
    expect(find.text('واریز'), findsOneWidget);
    expect(find.text('۱۲٬۰۰۰'), findsOneWidget);
  });

  testWidgets('transaction row shows title, amount and reason state',
      (tester) async {
    await pump(
      tester,
      ParadiseTransactionRow(
        doc: testDoc(),
        accountLabel: 'بانک تجارت',
        locale: 'fa',
        isNew: true,
      ),
    );
    expect(find.text('خرید'), findsOneWidget);
    expect(find.text('−۲۵٬۰۰۰'), findsOneWidget);
    // Detail lines are joined into one Text widget.
    expect(find.textContaining('بانک تجارت'), findsOneWidget);
    expect(find.textContaining('در انتظار دلیل'), findsOneWidget);
  });

  testWidgets('rejected transaction row shows the rejected line',
      (tester) async {
    await pump(
      tester,
      ParadiseTransactionRow(
        doc: testDoc(rejected: true),
        accountLabel: '',
        locale: 'fa',
      ),
    );
    expect(find.textContaining('رد شده'), findsOneWidget);
  });

  testWidgets('transaction row tap fires', (tester) async {
    var tapped = false;
    await pump(
      tester,
      ParadiseTransactionRow(
        doc: testDoc(amountRial: 500000),
        accountLabel: '',
        locale: 'fa',
        onTap: () => tapped = true,
      ),
    );
    expect(find.text('+۵۰٬۰۰۰'), findsOneWidget);
    await tester.tap(find.text('خرید'));
    expect(tapped, isTrue);
  });
}
