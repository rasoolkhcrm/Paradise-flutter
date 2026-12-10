// Widget tests for Paradise text field, search field, chip,
// section header, empty state and error state.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_chip.dart';
import 'package:paradise/ui/widgets/paradise_empty_state.dart';
import 'package:paradise/ui/widgets/paradise_error_state.dart';
import 'package:paradise/ui/widgets/paradise_search_field.dart';
import 'package:paradise/ui/widgets/paradise_section_header.dart';
import 'package:paradise/ui/widgets/paradise_text_field.dart';

Future<void> pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  testWidgets('text field shows label and error text', (tester) async {
    await pump(
      tester,
      const ParadiseTextField(
        label: 'نام',
        hint: 'نام را بنویسید',
        errorText: 'نام لازم است',
      ),
    );
    expect(find.text('نام'), findsWidgets);
    expect(find.text('نام لازم است'), findsOneWidget);
  });

  testWidgets('digit normalization converts Persian digits to Latin',
      (tester) async {
    final controller = TextEditingController();
    await pump(
      tester,
      ParadiseTextField(
        controller: controller,
        normalizeDigits: true,
        keyboardType: TextInputType.number,
      ),
    );
    await tester.enterText(find.byType(TextField), '۱۲۳۴');
    expect(controller.text, '1234');
  });

  test('paradiseDigitsToLatin converts both digit sets', () {
    expect(paradiseDigitsToLatin('۱۲۳۴۵۶۷۸۹۰'), '1234567890');
    expect(paradiseDigitsToLatin('١٢٣٤'), '1234');
    expect(paradiseDigitsToLatin('a۱۲b'), 'a12b');
  });

  testWidgets('search field clear button empties the text',
      (tester) async {
    final controller = TextEditingController(text: 'تجارت');
    var changed = '';
    await pump(
      tester,
      ParadiseSearchField(
        controller: controller,
        onChanged: (value) => changed = value,
      ),
    );
    expect(find.byTooltip('پاک کردن جستجو'), findsOneWidget);
    await tester.tap(find.byTooltip('پاک کردن جستجو'));
    expect(controller.text, isEmpty);
    expect(changed, isEmpty);
  });

  testWidgets('chip tap toggles the selected state', (tester) async {
    var selected = false;
    await pump(
      tester,
      ParadiseChip(
        label: 'فروش',
        selected: false,
        onSelected: (value) => selected = value,
      ),
    );
    await tester.tap(find.text('فروش'));
    expect(selected, isTrue);
  });

  testWidgets('tag renders its label', (tester) async {
    await pump(
      tester,
      const ParadiseTag(label: 'سررسید', role: ParadiseTagRole.warning),
    );
    expect(find.text('سررسید'), findsOneWidget);
  });

  testWidgets('section header shows title and fires its action',
      (tester) async {
    var tapped = false;
    await pump(
      tester,
      ParadiseSectionHeader(
        title: 'تراکنش‌های اخیر',
        actionLabel: 'همه',
        onAction: () => tapped = true,
      ),
    );
    expect(find.text('تراکنش‌های اخیر'), findsOneWidget);
    await tester.tap(find.text('همه'));
    expect(tapped, isTrue);
  });

  testWidgets('empty state shows icon, title and fires its action',
      (tester) async {
    var tapped = false;
    await pump(
      tester,
      ParadiseEmptyState(
        icon: Icons.account_balance_wallet_outlined,
        title: 'حسابی ثبت نشده است',
        actionLabel: 'اسکن پیامک',
        onAction: () => tapped = true,
      ),
    );
    expect(find.text('حسابی ثبت نشده است'), findsOneWidget);
    await tester.tap(find.text('اسکن پیامک'));
    expect(tapped, isTrue);
  });

  testWidgets('error state shows message and fires retry',
      (tester) async {
    var retried = false;
    await pump(
      tester,
      ParadiseErrorState(
        message: 'بارگذاری انجام نشد',
        onRetry: () => retried = true,
      ),
    );
    expect(find.text('بارگذاری انجام نشد'), findsOneWidget);
    await tester.tap(find.text('تلاش دوباره'));
    expect(retried, isTrue);
  });
}
