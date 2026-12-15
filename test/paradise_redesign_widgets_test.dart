// Widget tests for the R-329 redesign shared widgets: the list
// group (hairline dividers between rows), the single-row filter
// bar, the lightweight charts (cashflow bars, allocation donut),
// the glass icon button, the restyled chip / section header /
// empty state, and the transaction row's framed/unframed modes.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/ui/paradise_ui.dart';

Widget _wrap(Widget child) => MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: Scaffold(body: child),
    );

void main() {
  testWidgets('list group separates rows with n-1 hairlines', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(const ParadiseListGroup(children: [
      ListTile(title: Text('ردیف یک')),
      ListTile(title: Text('ردیف دو')),
      ListTile(title: Text('ردیف سه')),
    ])));
    expect(find.text('ردیف یک'), findsOneWidget);
    expect(find.text('ردیف سه'), findsOneWidget);
    expect(find.byType(Divider), findsNWidgets(2));
  });

  testWidgets('list group with no children collapses', (tester) async {
    await tester.pumpWidget(_wrap(const ParadiseListGroup(children: [])));
    expect(find.byType(Container), findsNothing);
  });

  testWidgets('filter bar is one horizontal scrolling row', (tester) async {
    await tester.pumpWidget(_wrap(ParadiseFilterBar(groups: [
      [
        ParadiseChip(
          label: 'همه',
          selected: true,
          onSelected: (_) {},
        ),
      ],
      [
        ParadiseChip(label: 'فروش', selected: false, onSelected: (_) {}),
        ParadiseChip(label: 'اجاره', selected: false, onSelected: (_) {}),
      ],
    ])));
    expect(find.byType(ListView), findsOneWidget);
    final scroll = tester.widget<ListView>(find.byType(ListView));
    expect(scroll.scrollDirection, Axis.horizontal);
    // One vertical hairline between the two groups.
    expect(find.byType(VerticalDivider), findsOneWidget);
  });

  testWidgets('cashflow bars render the day labels', (tester) async {
    await tester.pumpWidget(_wrap(const ParadiseCashflowBars(days: [
      ParadiseCashflowDay(label: 'ش', incomeRial: 100, expenseRial: 50),
      ParadiseCashflowDay(label: 'ی', incomeRial: 0, expenseRial: 0),
    ])));
    expect(find.text('ش'), findsOneWidget);
    expect(find.text('ی'), findsOneWidget);
  });

  testWidgets('cashflow bars with no data stay empty', (tester) async {
    await tester.pumpWidget(_wrap(const ParadiseCashflowBars(days: [])));
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('donut paints without segments and never throws', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(const ParadiseDonut(segments: [])));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(_wrap(const ParadiseDonut(segments: [
      ParadiseDonutSegment(label: 'طلا', valueRial: 10, color: Colors.green),
      ParadiseDonutSegment(label: 'دلار', valueRial: 0, color: Colors.red),
    ])));
    expect(tester.takeException(), isNull);
  });

  testWidgets('glass icon button fires its tap', (tester) async {
    var tapped = false;
    await tester.pumpWidget(_wrap(ParadiseGlassIconButton(
      icon: Icons.visibility_outlined,
      tooltip: 'نمایش',
      onTap: () => tapped = true,
    )));
    await tester.tap(find.byIcon(Icons.visibility_outlined));
    expect(tapped, isTrue);
  });

  testWidgets('selected chip is a solid pine pill', (tester) async {
    await tester.pumpWidget(_wrap(Center(
      child: ParadiseChip(
        label: 'همه',
        selected: true,
        onSelected: (_) {},
      ),
    )));
    final container = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(ParadiseChip),
            matching: find.byType(Container),
          )
          .first,
    );
    final decoration = container.decoration as BoxDecoration;
    expect(decoration.color, paradiseLightPalette.primary);
  });

  testWidgets('section header shows the plain brand action, no chevron', (
    tester,
  ) async {
    var fired = false;
    await tester.pumpWidget(_wrap(ParadiseSectionHeader(
      title: 'فعالیت‌های اخیر',
      actionLabel: 'همه',
      onAction: () => fired = true,
    )));
    expect(find.text('فعالیت‌های اخیر'), findsOneWidget);
    await tester.tap(find.text('همه'));
    expect(fired, isTrue);
    // R-332 prototype .sec-head: plain text action, no chevron.
    expect(find.byIcon(Icons.chevron_left_rounded), findsNothing);
  });

  testWidgets('empty state shows icon, title and primary action', (
    tester,
  ) async {
    var fired = false;
    await tester.pumpWidget(_wrap(ParadiseEmptyState(
      icon: Icons.home_outlined,
      title: 'فایلی ثبت نشده است',
      message: 'اولین فایل ملکی را بسازید.',
      actionLabel: 'فایل جدید',
      onAction: () => fired = true,
    )));
    expect(find.byIcon(Icons.home_outlined), findsOneWidget);
    expect(find.text('فایلی ثبت نشده است'), findsOneWidget);
    await tester.tap(find.text('فایل جدید'));
    expect(fired, isTrue);
  });

  testWidgets('transaction row keeps its content unframed', (tester) async {
    final doc = LedgerDocument(
      id: 'd1',
      accountId: 'acc-1',
      kind: 'transaction',
      amountRial: -500000,
      description: 'خرید',
      createdAtMillis: 1770000000000,
    );
    await tester.pumpWidget(_wrap(ListView(
      children: [
        ParadiseListGroup(children: [
          ParadiseTransactionRow(
            doc: doc,
            accountLabel: 'بانک ملت',
            locale: 'fa_IR',
            framed: false,
            isNew: true,
          ),
        ]),
      ],
    )));
    // The row content renders inside the group, and the R-332
    // straight up arrow (money out) plus pending badge show.
    expect(find.byIcon(Icons.arrow_upward_rounded), findsOneWidget);
    expect(find.text('در انتظار دلیل'), findsOneWidget);
    expect(find.text('تومان'), findsOneWidget);
  });

  testWidgets('transaction row money-in shows the incoming arrow', (
    tester,
  ) async {
    final doc = LedgerDocument(
      id: 'd2',
      accountId: 'acc-1',
      kind: 'transaction',
      amountRial: 320000,
      description: 'واریز حقوق',
      createdAtMillis: 1770000000000,
    );
    await tester.pumpWidget(_wrap(Center(
      child: ParadiseTransactionRow(
        doc: doc,
        accountLabel: '',
        locale: 'fa_IR',
      ),
    )));
    expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget);
  });
}
