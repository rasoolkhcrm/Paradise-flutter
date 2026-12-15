// Settings Bank-SMS-health section tests (old R-129).
//
// The Settings page was missing the ingestion-health counters the
// old requirement names. It now has a small "Bank SMS health"
// section showing the SMS counters that already exist in the
// ledger: messages processed into transactions, and messages still
// waiting for the owner (a reason, or a balance check).
//
// The page loads its counts from the real ledger store, so the
// test seeds the ledger through its public API and mocks only the
// package-info channel (no app metadata exists under test).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _packageInfoChannel = MethodChannel(
  'dev.fluttercommunity.plus/package_info',
);

void main() {
  testWidgets('settings shows the Bank SMS health counters', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_packageInfoChannel, (call) async {
      return <String, dynamic>{
        'appName': 'Paradise',
        'packageName': 'com.paradise.paradise',
        'version': '1.0.0',
        'buildNumber': '8',
        'buildSignature': '',
      };
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_packageInfoChannel, null);
    });

    // Three SMS transactions processed, one still waiting for a
    // reason — so processed shows ۳ and pending shows ۱.
    final ledger = LedgerStore(backend: JsonStore());
    final now = DateTime.now().millisecondsSinceEpoch;
    await ledger.saveDocuments([
      for (var i = 0; i < 3; i++)
        LedgerDocument(
          id: 'doc$i',
          accountId: 'acc1',
          kind: 'transaction',
          amountRial: 100000,
          description: 'test',
          smsDateMillis: now,
          createdAtMillis: now,
          source: 'sms',
          reasonRequested: i == 0,
          reasonKind: i == 0 ? '' : 'fee',
        ),
    ]);
    await ledger.enqueuePendingReason('doc0');

    await tester.pumpWidget(
      const MaterialApp(locale: Locale('fa'), home: SettingsPage()),
    );
    await tester.pumpAndSettle();

    expect(find.text('سلامت پیامک‌های بانکی'), findsOneWidget);
    expect(find.text('پیامک‌های پردازش‌شده'), findsOneWidget);
    expect(find.text('در انتظار بررسی'), findsOneWidget);
    // ۳ appears twice: the SMS-transactions row and the processed
    // row both count the same three documents.
    expect(find.text('۳'), findsNWidgets(2));
    expect(find.text('۱'), findsOneWidget);
  });
}
