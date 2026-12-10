// Widget tests for Paradise bottom navigation, sheet, dialog and
// snackbar.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_bottom_nav.dart';
import 'package:paradise/ui/widgets/paradise_dialog.dart';
import 'package:paradise/ui/widgets/paradise_sheet.dart';
import 'package:paradise/ui/widgets/paradise_snackbar.dart';

const _items = [
  ParadiseBottomNavItem(
    label: 'خانه',
    icon: Icons.home_outlined,
    activeIcon: Icons.home,
  ),
  ParadiseBottomNavItem(
    label: 'دارایی‌ها',
    icon: Icons.account_balance_wallet_outlined,
    activeIcon: Icons.account_balance_wallet,
  ),
  ParadiseBottomNavItem(
    label: 'فایل‌ها',
    icon: Icons.folder_outlined,
    activeIcon: Icons.folder,
  ),
  ParadiseBottomNavItem(
    label: 'تعهدات',
    icon: Icons.receipt_long_outlined,
    activeIcon: Icons.receipt_long,
  ),
  ParadiseBottomNavItem(
    label: 'بیشتر',
    icon: Icons.more_horiz,
    activeIcon: Icons.more_horiz,
  ),
];

Future<void> pumpNav(
  WidgetTester tester, {
  int currentIndex = 0,
  ValueChanged<int>? onTap,
  List<ParadiseBottomNavItem> items = _items,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: Scaffold(
        body: const SizedBox.shrink(),
        bottomNavigationBar: ParadiseBottomNav(
          items: items,
          currentIndex: currentIndex,
          onTap: onTap ?? (_) {},
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('bottom nav shows five tabs and fires the tapped index',
      (tester) async {
    var tappedIndex = -1;
    await pumpNav(tester, onTap: (index) => tappedIndex = index);
    for (final item in _items) {
      expect(find.text(item.label), findsOneWidget);
    }
    await tester.tap(find.text('فایل‌ها'));
    expect(tappedIndex, 2);
  });

  testWidgets('bottom nav shows the badge count on a tab',
      (tester) async {
    await pumpNav(
      tester,
      items: const [
        ParadiseBottomNavItem(
          label: 'خانه',
          icon: Icons.home_outlined,
          activeIcon: Icons.home,
          badgeCount: 3,
        ),
        ParadiseBottomNavItem(
          label: 'دارایی‌ها',
          icon: Icons.account_balance_wallet_outlined,
          activeIcon: Icons.account_balance_wallet,
        ),
        ParadiseBottomNavItem(
          label: 'فایل‌ها',
          icon: Icons.folder_outlined,
          activeIcon: Icons.folder,
        ),
        ParadiseBottomNavItem(
          label: 'تعهدات',
          icon: Icons.receipt_long_outlined,
          activeIcon: Icons.receipt_long,
        ),
        ParadiseBottomNavItem(
          label: 'بیشتر',
          icon: Icons.more_horiz,
          activeIcon: Icons.more_horiz,
        ),
      ],
    );
    expect(find.text('3'), findsOneWidget);
  });

  testWidgets('sheet shows its title and child', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        theme: paradiseLightTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showParadiseSheet(
                context: context,
                title: 'دلیل تراکنش',
                child: const Text('محتوای شیت'),
              ),
              child: const Text('باز کردن'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('باز کردن'));
    await tester.pumpAndSettle();
    expect(find.text('دلیل تراکنش'), findsOneWidget);
    expect(find.text('محتوای شیت'), findsOneWidget);
  });

  testWidgets('confirm dialog returns true on confirm, false on cancel',
      (tester) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        theme: paradiseLightTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showParadiseConfirmDialog(
                  context: context,
                  title: 'حذف شود؟',
                  message: 'این مورد حذف می‌شود.',
                );
              },
              child: const Text('باز کردن'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('باز کردن'));
    await tester.pumpAndSettle();
    expect(find.text('حذف شود؟'), findsOneWidget);
    await tester.tap(find.text('تایید'));
    await tester.pumpAndSettle();
    expect(result, isTrue);

    await tester.tap(find.text('باز کردن'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('لغو'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });

  testWidgets('snackbar shows its message and fires its action',
      (tester) async {
    var actionFired = false;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        theme: paradiseLightTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showParadiseSnackBar(
                context,
                'ذخیره شد',
                actionLabel: 'بازگردانی',
                onAction: () => actionFired = true,
              ),
              child: const Text('نمایش'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('نمایش'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('ذخیره شد'), findsOneWidget);
    await tester.tap(find.byType(SnackBarAction));
    await tester.pump();
    expect(actionFired, isTrue);
  });
}
