// R-332 stage 7: More page redesign (approved prototype
// 06-more) — profile card with honest sync subtitle, the four
// menu rows with chevrons and a gear for Settings, the danger
// zone card, the real version line, no technical service name
// in More/Settings/wipe UI text, and every previous entry
// still reachable.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/more_page.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/ui/paradise_theme.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    locale: const Locale('fa'),
    theme: paradiseLightTheme(),
    home: Directionality(textDirection: TextDirection.rtl, child: child),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Phase5Store store;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    store = Phase5Store(JsonStore());
    SupabaseService.isConnected.value = false;
    // Secure storage has no implementation under widget tests;
    // answer "no record" so device-registration and wipe-count
    // reads complete instead of hanging on a spinner.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (MethodCall call) async {
        if (call.method == 'read') return null;
        if (call.method == 'containsKey') return false;
        if (call.method == 'readAll') return <String, String>{};
        return null;
      },
    );
    // The real current version, read from pubspec.yaml, so the
    // version line is proven against the shipped version and
    // never the prototype's sample number.
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(r'^version:\s*([0-9.]+)\+(\d+)', multiLine: true)
        .firstMatch(pubspec)!;
    PackageInfo.setMockInitialValues(
      appName: 'Paradise',
      packageName: 'com.paradise.paradise',
      version: version.group(1)!,
      buildNumber: version.group(2)!,
      buildSignature: '',
    );
  });

  Future<void> pumpMore(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(MorePage(store: store)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets('profile card, four rows, gear icon, chevrons', (tester) async {
    await pumpMore(tester);
    expect(find.text('بیشتر'), findsOneWidget);
    // Profile: avatar letter + owner name.
    expect(find.text('م'), findsOneWidget);
    expect(find.text('میلاد'), findsOneWidget);
    // Honest offline subtitle: never claims active sync.
    expect(
      find.text('حساب شخصی · آفلاین'),
      findsOneWidget,
    );
    expect(find.textContaining('همگام‌سازی فعال'), findsNothing);
    // The four approved rows with their descriptions.
    for (final (title, subtitle) in [
      ('معامله‌ها', 'دفتر معامله‌ها و کمیسیون‌ها'),
      ('حسابداری و گزارش‌ها', 'تراکنش‌ها، کمیسیون، جریان نقد و سررسیدها'),
      ('سطل زباله', 'بازیابی موارد حذف‌شده'),
      ('تنظیمات', 'رمز عبور، اثر انگشت و سایر تنظیمات'),
    ]) {
      expect(find.text(title), findsOneWidget, reason: title);
      expect(find.text(subtitle), findsOneWidget, reason: subtitle);
    }
    // Settings icon is a gear; every row (profile + 4 + danger)
    // carries a chevron.
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right), findsNWidgets(6));
  });

  testWidgets('danger zone card and real version line', (tester) async {
    await pumpMore(tester);
    expect(find.text('منطقهٔ خطر'), findsOneWidget);
    expect(find.text('پاک کردن همهٔ اطلاعات'), findsOneWidget);
    expect(
      find.text('حذف همهٔ اطلاعات از دستگاه و فضای ابری — غیرقابل بازگشت'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.warning_amber_outlined), findsOneWidget);
    // Real version from pubspec, Persian digits, never ۱٫۴٫۰.
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(r'^version:\s*([0-9.]+)\+', multiLine: true)
        .firstMatch(pubspec)!
        .group(1)!;
    const fa = ['۰', '۱', '۲', '۳', '۴', '۵', '۶', '۷', '۸', '۹'];
    final faVersion = version
        .replaceAllMapped(RegExp(r'[0-9]'), (m) => fa[int.parse(m.group(0)!)])
        .replaceAll('.', '٫');
    expect(find.text('Paradise · نسخهٔ $faVersion'), findsOneWidget);
    expect(find.textContaining('۱٫۴٫۰'), findsNothing);
  });

  testWidgets('no technical service name rendered on More', (tester) async {
    await pumpMore(tester);
    expect(find.textContaining('سوپابیس'), findsNothing);
    expect(find.textContaining('Supabase'), findsNothing);
    expect(find.textContaining('supabase'), findsNothing);
  });

  test('no technical service name in More/Settings/wipe UI strings', () {
    for (final path in [
      'lib/pages/more_page.dart',
      'lib/pages/settings_page.dart',
      'lib/pages/data_wipe_page.dart',
    ]) {
      final source = File(path).readAsStringSync();
      // Persian UI wording must never name the service. (Code
      // identifiers like SupabaseService are not UI text; the
      // Settings server-host row is a diagnostic value.)
      expect(source.contains('سوپابیس'), isFalse, reason: path);
      for (final line in source.split('\n')) {
        final trimmed = line.trim();
        if (trimmed.startsWith('//')) continue;
        // A quoted UI string containing the Latin name.
        expect(
          RegExp(r"'[^']*Supabase[^']*'").hasMatch(line),
          isFalse,
          reason: '$path: $line',
        );
      }
    }
  });

  testWidgets('every previous More entry is still reachable', (tester) async {
    await pumpMore(tester);

    // Deals.
    await tester.tap(find.text('معامله‌ها'));
    await tester.pumpAndSettle();
    expect(find.text('معامله‌ها'), findsWidgets);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Accounting and reports.
    await tester.tap(find.text('حسابداری و گزارش‌ها'));
    await tester.pumpAndSettle();
    expect(find.text('حسابداری'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Trash.
    await tester.tap(find.text('سطل زباله'));
    await tester.pumpAndSettle();
    expect(find.text('سطل زباله خالی است'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Settings keeps photo cleanup (with retention) and the sync
    // diagnostics with retry. The one-time bootstrap code entry
    // is gone (R-334): registration is automatic now.
    await tester.tap(find.text('تنظیمات'));
    await tester.pumpAndSettle();
    expect(find.text('تنظیمات'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('پاک‌سازی عکس‌های اضافی'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('پاک‌سازی عکس‌های اضافی'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('وضعیت اتصال'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('وضعیت اتصال'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('تلاش دوباره برای اتصال'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('تلاش دوباره برای اتصال'), findsOneWidget);
    expect(find.text('وارد کردن کد راه‌اندازی'), findsNothing);
    // No service name in Settings UI wording (the server-host
    // diagnostic value is the one allowed exception).
    expect(find.textContaining('سوپابیس'), findsNothing);
  });

  testWidgets('danger card opens the single wipe flow', (tester) async {
    await pumpMore(tester);
    await tester.ensureVisible(find.text('پاک کردن همهٔ اطلاعات'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('پاک کردن همهٔ اطلاعات'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('این کار غیرقابل بازگشت است'), findsOneWidget);
    expect(find.textContaining('سوپابیس'), findsNothing);
    expect(find.textContaining('فضای ابری'), findsWidgets);
  });
}
