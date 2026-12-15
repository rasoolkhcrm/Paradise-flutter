// R-332 stage 8: every remaining screen in the same design
// system as the six prototype screens.
//
// Proven here:
// - NO manual SMS-scan / refresh button anywhere in lib/pages
//   or lib/permissions (source scan + widget), and no
//   pull-to-refresh on the bank accounts page; discovery still
//   surfaces candidates automatically (banner -> review).
// - No «تخمینی» and no technical service name in page UI text.
// - Deals / accounting / bank-SMS use the segmented switcher
//   (no underlined TabBar, no chip wall); deals filters live in
//   the filter sheet.
// - The sub-page app bar title sits at the reading start.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/pages/accounting_page.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/pages/bank_sms_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/ui/paradise_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSmsService extends SmsService {
  _FakeSmsService({this.inbox = const []}) : super(forAndroidOverride: true);

  final List<SmsRecord> inbox;

  @override
  Future<bool> get isPermissionGranted async => true;

  @override
  Future<List<SmsRecord>> readInbox({
    int limit = 500,
    int? beforeDateMillis,
  }) async {
    final rows = inbox
        .where(
          (m) => beforeDateMillis == null || m.dateMillis <= beforeDateMillis,
        )
        .toList()
      ..sort((a, b) => b.dateMillis.compareTo(a.dateMillis));
    return rows.take(limit).toList();
  }

  @override
  Future<bool> startListening(
          {required void Function(SmsRecord) onMessage}) async =>
      true;
}

Widget _wrap(Widget child) {
  return MaterialApp(
    locale: const Locale('fa'),
    theme: paradiseLightTheme(),
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: child,
    ),
  );
}

void main() {
  group('stage 8 source rules', () {
    final pageFiles = [
      ...Directory('lib/pages').listSync().whereType<File>(),
      ...Directory('lib/permissions').listSync().whereType<File>(),
    ].where((f) => f.path.endsWith('.dart')).toList();

    test('no scan/refresh button text or pull-to-refresh in pages', () {
      for (final file in pageFiles) {
        final source = file.readAsStringSync();
        expect(
          source.contains('بررسی پیامک'),
          isFalse,
          reason: '${file.path} still carries the scan button wording',
        );
        expect(
          source.contains('RefreshIndicator'),
          isFalse,
          reason: '${file.path} still has pull-to-refresh',
        );
      }
    });

    test('no «تخمینی» and no technical service name in page UI', () {
      for (final file in pageFiles) {
        final source = file.readAsStringSync();
        expect(source.contains('تخمینی'), isFalse, reason: file.path);
        expect(source.contains('سوپابیس'), isFalse, reason: file.path);
        // «Supabase» may appear in code identifiers/comments and
        // in the Settings diagnostic host VALUE, but never
        // inside a UI string literal.
        for (final line in source.split('\n')) {
          if (RegExp(r"'[^']*Supabase[^']*'").hasMatch(line) &&
              !line.trimLeft().startsWith('//')) {
            fail('${file.path}: UI text names the service: $line');
          }
        }
      }
    });

    test('no underlined TabBar left in pages', () {
      for (final file in pageFiles) {
        final source = file.readAsStringSync();
        expect(
          RegExp(r'\bTabBar\(').hasMatch(source),
          isFalse,
          reason: '${file.path} still uses the old TabBar',
        );
      }
    });
  });

  group('stage 8 screens', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    testWidgets(
        'bank accounts: no scan button, live pill, automatic '
        'discovery banner opens the review', (tester) async {
      const body =
          'بانک رفاه\nحساب 000006789\nخرید -150,000\nمانده 2,000,000\n08/25-12:19';
      await tester.pumpWidget(
        _wrap(
          BankAccountsPage(
            smsService: _FakeSmsService(
              inbox: [
                SmsRecord(
                  sender: 'RighTel',
                  body: body,
                  dateMillis: 1760000000000,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('بررسی پیامک'), findsNothing);
      expect(find.byType(RefreshIndicator), findsNothing);
      // R-336: the ONE text-free connection light replaces the
      // «به‌روزرسانی لحظه‌ای» pill on this page.
      expect(find.byType(ParadiseConnectivityDot), findsOneWidget);
      expect(find.text('به‌روزرسانی لحظه‌ای'), findsNothing);
      // The candidate surfaced on its own, with no button press.
      expect(
        find.textContaining('حساب بانکی جدید پیدا شد'),
        findsOneWidget,
      );
      await tester.tap(find.text('مشاهده'));
      await tester.pumpAndSettle();
      expect(find.text('حساب‌های پیدا شده'), findsWidgets);
      expect(find.textContaining('بانک رفاه'), findsOneWidget);
    });

    testWidgets('deals: segmented kinds + filter sheet, pill FAB',
        (tester) async {
      final store = Phase5Store(JsonStore());
      await tester.pumpWidget(_wrap(DealsPage(store: store)));
      await tester.pumpAndSettle();

      expect(find.byType(ParadiseSegmentedTabs), findsOneWidget);
      expect(find.text('همه نوع‌ها'), findsNothing);
      expect(find.text('همه وضعیت‌ها'), findsNothing);

      await tester.tap(find.bySemanticsLabel('فیلترها'));
      await tester.pumpAndSettle();
      expect(find.text('فیلتر معامله‌ها'), findsOneWidget);
      expect(find.text('همهٔ وضعیت‌ها'), findsOneWidget);
      expect(find.text('نمایش نتایج'), findsOneWidget);
    });

    testWidgets('accounting: segmented tabs, no TabBar', (tester) async {
      final store = Phase5Store(JsonStore());
      await tester.pumpWidget(_wrap(AccountingPage(store: store)));
      await tester.pumpAndSettle();

      expect(find.byType(ParadiseSegmentedTabs), findsOneWidget);
      expect(find.byType(TabBar), findsNothing);
      await tester.tap(find.text('گزارش‌ها'));
      await tester.pumpAndSettle();
      expect(find.text('دورهٔ گزارش'), findsOneWidget);
      expect(find.text('گزارش کمیسیون‌ها'), findsOneWidget);
    });

    testWidgets('bank SMS: segmented views with live pill', (tester) async {
      await tester.pumpWidget(_wrap(const BankSmsPage()));
      await tester.pumpAndSettle();

      expect(find.byType(ParadiseSegmentedTabs), findsOneWidget);
      expect(find.byType(TabBar), findsNothing);
      expect(find.text('به‌روزرسانی لحظه‌ای'), findsOneWidget);
      expect(find.textContaining('نیازمند بررسی'), findsOneWidget);
    });

    testWidgets('app bar title sits at the reading start (right in RTL)',
        (tester) async {
      await tester.pumpWidget(
        _wrap(
          const Scaffold(
            appBar: ParadiseAppBar(title: 'معامله‌ها'),
            body: SizedBox.expand(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final titleRight = tester.getTopRight(find.text('معامله‌ها')).dx;
      final screenWidth =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      // Start-aligned in RTL: the title hugs the right edge,
      // it is not centred.
      expect(titleRight, greaterThan(screenWidth * 0.75));
    });
  });
}
