// Wipe-all-data tests.
//
// The wipe must be all-or-nothing: a wrong PIN, a locked PIN, an
// offline device, or an unconfirmed server wipe all abort with
// NOTHING deleted. Only a correct PIN + online + a confirmed
// server wipe deletes the local business data — and even then the
// owner's preferences survive. Tests use in-memory fakes (a memory
// PIN store, mock SharedPreferences, a fake Edge Function
// invoker) and never touch the network.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/pages/data_wipe_page.dart';
import 'package:paradise/pages/more_page.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/sync/data_wipe.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_button.dart';

import 'isolate_test_helpers.dart';

/// In-memory [PinStore] so the tests never touch the device.
class MemoryPinStore implements PinStore {
  String? record;

  @override
  Future<String?> readRecord() async => record;

  @override
  Future<bool> writeRecord(String json) async {
    record = json;
    return true;
  }

  @override
  Future<bool> deleteRecord() async {
    record = null;
    return true;
  }
}

const _pin = '1234';

/// A confirmed server wipe, deleting the seeded counts. The call
/// arguments are recorded (not asserted here): the invoker runs
/// from widget callbacks during pumping, where `expect` is not
/// reliable — the test asserts the recorded call afterwards.
String? lastInvokeName;
Map<String, dynamic>? lastInvokeBody;

Future<Map<String, dynamic>> _serverSuccess(
  String name,
  Map<String, dynamic> body,
) async {
  lastInvokeName = name;
  lastInvokeBody = body;
  return {
    'deleted': {
      'bank_accounts': 2,
      'transactions': 3,
      'sync_outbox': 1,
      'properties': 1,
      'people': 1,
      'deals': 1,
      'obligations': 1,
      'personal_assets': 1,
      'journal_entries': 1,
      'phase5_trash': 1,
      'share_links': 0,
      'device_auth': 1,
      'property_photos': 1,
    },
    // The new wipe-data contract (F-05): every response carries
    // the operation id, the resume token and the wipe state.
    'operation_id': 'op-1',
    'resume_token': 'tok-1',
    'wipe_state': 'completed',
  };
}

Future<Map<String, dynamic>> _serverThrows(
  String name,
  Map<String, dynamic> body,
) async {
  throw Exception('server unreachable');
}

Future<Map<String, dynamic>> _serverMalformed(
  String name,
  Map<String, dynamic> body,
) async {
  return {'ok': true};
}

/// Seeds realistic local business data through the real stores, so
/// the counts and the wipe read and delete exactly what the app
/// writes. Returns the preferences instance the wipe reads.
Future<SharedPreferences> _seedData() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await SharedPreferences.getInstance();
  final backend = JsonStore(prefs: prefs);
  final ledger = LedgerStore(backend: backend);
  final now = DateTime.now().millisecondsSinceEpoch;

  await ledger.saveAccounts([
    BankAccount(
      bankName: 'Tejarat',
      cardNumber: '6037991111111111',
      accountNumber: '1234567890',
      iban: 'IR000000000000000000000000',
      balanceRial: 1000000,
      id: 'acc1',
    ),
    BankAccount(
      bankName: 'Melli',
      cardNumber: '6037992222222222',
      accountNumber: '0987654321',
      iban: 'IR111111111111111111111111',
      balanceRial: 2000000,
      id: 'acc2',
    ),
  ]);
  await ledger.saveDocuments([
    for (var i = 0; i < 3; i++)
      LedgerDocument(
        id: 'doc$i',
        accountId: 'acc1',
        kind: 'transaction',
        amountRial: 100000,
        description: 'test',
        createdAtMillis: now,
        smsDateMillis: now,
        source: 'sms',
        // Derived pending count (F-19): only doc0 still needs
        // a reason.
        reasonRequested: i == 0,
        reasonKind: i == 0 ? '' : 'fee',
      ),
  ]);
  await ledger.enqueuePendingReason('doc0');
  // SMS processing state: hashes, sender lists, balance checks.
  await prefs.setString(
    'processed_sms',
    jsonEncode(['hash1', 'hash2']),
  );
  await prefs.setString(
    'monitored_sms_senders',
    jsonEncode(['Tejarat']),
  );
  await prefs.setString('ignored_sms_senders', jsonEncode(['AD']));
  await prefs.setString(
    'pending_balance_checks',
    jsonEncode([
      jsonEncode({'id': 'bc1', 'accountId': 'acc1'}),
    ]),
  );

  final phase5 = Phase5Store(backend);
  // Legacy People data (the People section was removed by owner
  // order, so the store can no longer create it): a raw row under
  // the legacy key, exactly what an upgraded install carries. The
  // wipe must still clear it and an aborted wipe must keep it.
  await prefs.setStringList(
    Phase5Store.peopleKey,
    [
      jsonEncode({
        'id': 'per1',
        'name': 'Legacy Person',
        'phone': '',
        'role': '',
        'notes': '',
        'createdAtMillis': now,
        'updatedAtMillis': now,
      }),
    ],
  );
  await phase5.saveProperties([
    PropertyFile(
      id: 'prop1',
      code: 'P-1',
      type: 'apartment',
      purpose: 'sale',
      title: 'Test flat',
    ),
  ]);
  await phase5.saveDeals([
    Deal(
      id: 'deal1',
      propertyId: 'prop1',
      propertyCode: 'P-1',
      kind: 'sale',
      finalPriceRial: 100000000,
      totalCommissionRial: 1000000,
    ),
  ]);
  await phase5.saveObligations([
    Obligation(
      id: 'obl1',
      kind: 'cheque',
      title: 'Test cheque',
      amountRial: 500000,
      dueDateMillis: now,
    ),
  ]);
  await phase5.saveAssets([
    PersonalAsset(
      id: 'asset1',
      kind: 'gold',
      name: 'Test gold',
      amount: 10,
    ),
  ]);
  await phase5.saveJournal([
    JournalEntry(
      id: 'j1',
      dateMillis: now,
      description: 'Test entry',
      kind: 'income',
      lines: [JournalLine(account: 'cash', debitRial: 1000)],
    ),
  ]);
  await phase5.saveReminders([
    Reminder(id: 'rem1', title: 'Test reminder', dueDateMillis: now),
  ]);
  await phase5.saveTrash([
    TrashRecord(
      id: 'trash1',
      kind: 'property',
      entityId: 'prop1',
      data: {'title': 'Old flat'},
      deletedAtMillis: now,
    ),
  ]);

  // Queued outbox entry, queued photo upload, discovered-account
  // candidates, cached rates, price history, due-alert record,
  // SMS checkpoint and device sync keys.
  final outbox = PersistentOutbox(prefs: prefs);
  outbox.upsert(
    OutboxEntry(
      id: 'sync-1',
      entity: 'transaction',
      entityId: 'doc0',
      payloadJson: '{}',
      createdAtMillis: now,
    ),
  );
  await outbox.flush();
  final photoQueue = PhotoUploadQueue(prefs: prefs);
  await photoQueue.enqueue('prop1', '/tmp/photo1.jpg');
  await prefs.setString(
    'discovered_bank_accounts',
    jsonEncode([
      {'key': 'disc1', 'bankName': 'Tejarat'},
    ]),
  );
  await prefs.setInt('price_dollar_rl', 1000000);
  await prefs.setInt('geram18', 5000000);
  await prefs.setString(
    tgjuHistoryKey,
    jsonEncode([
      {
        'fetchedAtMillis': now,
        'quotes': {'price_dollar_rl': 1000000},
      },
    ]),
  );
  await prefs.setString(
    'due_alerts_notified_v1',
    jsonEncode({'obl1': '2026-12-10'}),
  );
  await prefs.setInt('smsCheckpointMaxDateMillis', now);
  await prefs.setInt('smsCheckpointProcessedCount', 5);
  await prefs.setString('sync_key_hex', 'aabbcc');
  await prefs.setString('sync_key_hex_prev', 'ddeeff');
  await prefs.setBool('sync_key_registered', true);
  await prefs.setBool('sync_key_migrated', true);
  await prefs.setInt('sync_key_created_millis', now);
  await prefs.setString('sync_outbox_v1_quarantine', '{}');
  await prefs.setString('photo_upload_queue_v1_quarantine', '{}');
  await prefs.setString('share_link_tokens_v1', '{}');
  // PIN marker + background flag (set after a real unlock) and
  // the sync parity watermarks: all business/sync state the wipe
  // must delete with the data they gate (F-06).
  await prefs.setString('pin_auth_v1', '{"legacy":true}');
  await prefs.setBool('pin_auth_set', true);
  await prefs.setBool('background_processing_enabled', true);
  await prefs.setInt('parity_sync_watermark_millis', now);
  await prefs.setInt('bank_identifier_sync_watermark_millis', now);
  await prefs.setString(
    'install_moment_millis',
    jsonEncode(['$now']),
  );

  // Preferences that must SURVIVE the wipe.
  await prefs.setString('theme_mode', 'dark');
  await prefs.setBool('screenshot_block_enabled', true);
  await prefs.setBool('autostart_confirmed', true);
  await prefs.setBool('windows_autostart', true);
  await prefs.setInt('photo_retention_days', 30);
  return prefs;
}

/// Builds a wipe over seeded data. [online] fakes the connectivity
/// check; [invoke] fakes the Edge Function; [dataDir] is the fake
/// app data directory holding the `paradise_photos` folder.
Future<({DataWipe wipe, SharedPreferences prefs, Directory dataDir})>
    _buildWipe({
  required PinAuth pinAuth,
  EdgeFunctionInvoker? invoke,
  Future<bool> Function()? online,
}) async {
  final prefs = await _seedData();
  // Synchronous filesystem calls on purpose: the widget tests in
  // this file await this helper inside a testWidgets body, where
  // real async dart:io never completes (only runAsync would drive
  // it) — sync calls work in every zone.
  final dataDir = Directory.systemTemp.createTempSync('paradise-wipe');
  addTearDown(() {
    if (dataDir.existsSync()) {
      dataDir.deleteSync(recursive: true);
    }
  });
  final photosDir = Directory('${dataDir.path}/paradise_photos');
  photosDir.createSync(recursive: true);
  File('${photosDir.path}/photo1.jpg').writeAsStringSync('fake photo');
  File('${dataDir.path}/paradise_local.json').writeAsStringSync('{}');
  final wipe = DataWipe(
    pinAuth: pinAuth,
    invoke: invoke ?? _serverSuccess,
    isOnline: online ?? () async => true,
    // The registration step is faked as already-registered here:
    // these tests prove the wipe order itself, and the
    // registration paths have their own tests
    // (test/wipe_registration_test.dart).
    registerDevice: (_) async => DeviceRegistration.registered,
    prefs: prefs,
    stopBackgroundService: () async {},
    // The real secure-storage wipe has no implementation under
    // widget tests (the call would never answer): a no-op here.
    clearKeyMaterial: () async {},
    dataDirectory: () async => dataDir,
  );
  return (wipe: wipe, prefs: prefs, dataDir: dataDir);
}

Future<PinAuth> _setPin(MemoryPinStore store) async {
  final auth = PinAuth(store: store, iterations: 100);
  expect(await auth.setPin(_pin, _pin), PinSetupResult.ok);
  return auth;
}

/// Every business key must be gone after a successful wipe.
void _expectBusinessDataGone(SharedPreferences prefs) {
  for (final key in DataWipe.businessDataKeys) {
    expect(
      prefs.containsKey(key),
      isFalse,
      reason: 'business key $key must be deleted',
    );
  }
}

/// Every business key must still be there after an aborted wipe.
void _expectBusinessDataIntact(SharedPreferences prefs) {
  for (final key in DataWipe.businessDataKeys) {
    // The install moment and the checkpoint are ints/lists the
    // seed writes; every seeded business key must survive.
    expect(
      prefs.containsKey(key),
      isTrue,
      reason: 'business key $key must survive an aborted wipe',
    );
  }
}

void main() {
  group('DataWipe.countLocalData', () {
    test('counts every category from the real stores', () async {
      final pinStore = MemoryPinStore();
      final auth = await _setPin(pinStore);
      final built = await _buildWipe(pinAuth: auth);
      final counts = await built.wipe.countLocalData();

      expect(counts.bankAccounts, 2);
      expect(counts.transactions, 3);
      expect(counts.properties, 1);
      expect(counts.deals, 1);
      expect(counts.obligations, 1);
      expect(counts.personalAssets, 1);
      expect(counts.journalEntries, 1);
      expect(counts.reminders, 1);
      expect(counts.trashRecords, 1);
      expect(counts.queuedOutboxEntries, 1);
      expect(counts.discoveredAccounts, 1);
      expect(counts.pendingPhotoUploads, 1);
      expect(counts.photoFiles, 1);
      expect(counts.priceHistoryEntries, 1);
      expect(counts.processedSms, 2);
      expect(counts.pendingReasons, 1);
      expect(counts.pendingBalanceChecks, 1);
      expect(counts.dueAlerts, 1);
      expect(counts.isEmpty, isFalse);
      expect(counts.totalRecords, greaterThan(0));
    });

    test('empty stores count zero', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final auth = PinAuth(store: MemoryPinStore(), iterations: 100);
      final emptyDir = Directory.systemTemp.createTempSync(
        'paradise-wipe-empty',
      );
      addTearDown(() {
        if (emptyDir.existsSync()) {
          emptyDir.deleteSync(recursive: true);
        }
      });
      final wipe = DataWipe(
        pinAuth: auth,
        prefs: prefs,
        dataDirectory: () async => emptyDir,
      );
      final counts = await wipe.countLocalData();
      expect(counts.isEmpty, isTrue);
      expect(counts.totalRecords, 0);
    });
  });

  group('DataWipe.wipeAll aborts', () {
    test('wrong PIN aborts with nothing deleted', () async {
      final pinStore = MemoryPinStore();
      final auth = await _setPin(pinStore);
      final built = await _buildWipe(pinAuth: auth);
      final before = await built.wipe.countLocalData();

      final result = await built.wipe.wipeAll(pin: '0000');
      expect(result.outcome, WipeOutcome.wrongPin);
      expect(result.remainingAttempts, 4);

      _expectBusinessDataIntact(built.prefs);
      expect(await auth.isSet, isTrue);
      final after = await built.wipe.countLocalData();
      expect(after.totalRecords, before.totalRecords);
      expect(
        await Directory('${built.dataDir.path}/paradise_photos').exists(),
        isTrue,
      );
    });

    test('locked PIN aborts with nothing deleted', () async {
      final pinStore = MemoryPinStore();
      final auth = await _setPin(pinStore);
      final built = await _buildWipe(pinAuth: auth);

      WipeResult? last;
      for (var i = 0; i < 5; i++) {
        last = await built.wipe.wipeAll(pin: '0000');
      }
      expect(last?.outcome, WipeOutcome.locked);
      expect(last?.retryAfterSeconds, greaterThan(0));

      // Even the correct PIN is refused while locked.
      final locked = await built.wipe.wipeAll(pin: _pin);
      expect(locked.outcome, WipeOutcome.locked);
      _expectBusinessDataIntact(built.prefs);
      expect(await auth.isSet, isTrue);
    });

    test('offline aborts with nothing deleted', () async {
      final pinStore = MemoryPinStore();
      final auth = await _setPin(pinStore);
      final built = await _buildWipe(
        pinAuth: auth,
        online: () async => false,
      );

      final result = await built.wipe.wipeAll(pin: _pin);
      expect(result.outcome, WipeOutcome.offline);
      _expectBusinessDataIntact(built.prefs);
      expect(await auth.isSet, isTrue);
      expect(
        await Directory('${built.dataDir.path}/paradise_photos').exists(),
        isTrue,
      );
    });

    test('server throw aborts with nothing deleted', () async {
      final pinStore = MemoryPinStore();
      final auth = await _setPin(pinStore);
      final built = await _buildWipe(pinAuth: auth, invoke: _serverThrows);

      final result = await built.wipe.wipeAll(pin: _pin);
      expect(result.outcome, WipeOutcome.serverFailed);
      _expectBusinessDataIntact(built.prefs);
      expect(await auth.isSet, isTrue);
    });

    test('malformed server response aborts with nothing deleted', () async {
      final pinStore = MemoryPinStore();
      final auth = await _setPin(pinStore);
      final built = await _buildWipe(
        pinAuth: auth,
        invoke: _serverMalformed,
      );

      final result = await built.wipe.wipeAll(pin: _pin);
      expect(result.outcome, WipeOutcome.serverFailed);
      _expectBusinessDataIntact(built.prefs);
      expect(await auth.isSet, isTrue);
    });

    test('invalid PIN format aborts with nothing deleted', () async {
      final pinStore = MemoryPinStore();
      final auth = await _setPin(pinStore);
      final built = await _buildWipe(pinAuth: auth);

      final result = await built.wipe.wipeAll(pin: '12');
      expect(result.outcome, WipeOutcome.invalidPin);
      _expectBusinessDataIntact(built.prefs);
    });
  });

  group('DataWipe.wipeAll success', () {
    test('deletes every local key, the photos and the PIN record', () async {
      final pinStore = MemoryPinStore();
      final auth = await _setPin(pinStore);
      final built = await _buildWipe(pinAuth: auth);

      final result = await built.wipe.wipeAll(pin: _pin);
      expect(result.outcome, WipeOutcome.success);
      expect(result.serverDeleted.bankAccounts, 2);
      expect(result.serverDeleted.transactions, 3);
      // The server may still report a people count (the legacy
      // table is dropped in a later DB phase); the app no longer
      // counts it, so the total excludes it (15 - 1 people row).
      expect(result.serverDeleted.total, 14);
      expect(lastInvokeName, 'wipe-data');
      expect(lastInvokeBody, isEmpty);

      _expectBusinessDataGone(built.prefs);
      expect(await auth.isSet, isFalse);
      expect(pinStore.record, isNull);
      final counts = await built.wipe.countLocalData();
      expect(counts.isEmpty, isTrue);
      expect(
        await Directory('${built.dataDir.path}/paradise_photos').exists(),
        isFalse,
      );
      expect(
        await File('${built.dataDir.path}/paradise_local.json').exists(),
        isFalse,
      );
    });

    test(
        'keeps theme, screenshot-block, autostart and photo-retention preferences',
        () async {
      final pinStore = MemoryPinStore();
      final auth = await _setPin(pinStore);
      final built = await _buildWipe(pinAuth: auth);

      final result = await built.wipe.wipeAll(pin: _pin);
      expect(result.succeeded, isTrue);
      for (final key in DataWipe.keptPreferenceKeys) {
        expect(
          built.prefs.containsKey(key),
          isTrue,
          reason: 'preference $key must survive the wipe',
        );
      }
      expect(built.prefs.getString('theme_mode'), 'dark');
      expect(built.prefs.getBool('screenshot_block_enabled'), isTrue);
      expect(built.prefs.getBool('autostart_confirmed'), isTrue);
      expect(built.prefs.getBool('windows_autostart'), isTrue);
      expect(built.prefs.getInt('photo_retention_days'), 30);
    });
  });

  group('DataWipePage widget', () {
    testWidgets('the three steps appear in order and end in success',
        (tester) async {
      final pinStore = MemoryPinStore();
      final auth = await runIsolateWork(tester, () => _setPin(pinStore));
      final built = await _buildWipe(pinAuth: auth);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: DataWipePage(wipe: built.wipe),
        ),
      );
      await tester.pumpAndSettle();

      // Step 1: the warning sheet with the exact counts. The
      // continue button sits below the fold (the counts card is
      // long), so scroll it into view before tapping.
      expect(find.text('چه چیزی پاک می‌شود'), findsOneWidget);
      expect(find.text('این کار غیرقابل بازگشت است'), findsOneWidget);
      expect(find.text('حساب بانکی'), findsOneWidget);
      expect(find.text('ادامه'), findsOneWidget);

      await tester.ensureVisible(find.text('ادامه'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ادامه'));
      await tester.pumpAndSettle();

      // Step 2: the explicit confirmation; the delete button is
      // disabled until the checkbox is checked.
      expect(find.text('تأیید نهایی'), findsOneWidget);
      expect(
        find.text('می‌دانم همهٔ اطلاعات پاک می‌شود'),
        findsOneWidget,
      );
      final deleteButton = find.widgetWithText(
        ParadiseButton,
        'پاک کردن',
      );
      expect(deleteButton, findsOneWidget);
      expect(
        tester.widget<ParadiseButton>(deleteButton).onPressed,
        isNull,
      );
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(
        tester.widget<ParadiseButton>(deleteButton).onPressed,
        isNotNull,
      );
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();

      // Step 3: PIN entry. Typing the full PIN never submits
      // (audit F-20): only the explicit final button does.
      // verify runs on a worker isolate (P-09): the wipe
      // deletes the record only after it lands, so the record
      // going away is the signal to wait for.
      expect(find.text('رمز خود را وارد کنید'), findsOneWidget);
      await tester.enterText(find.byType(TextField), _pin);
      await tester.pumpAndSettle();
      expect(find.text('همهٔ اطلاعات پاک شد'), findsNothing);
      expect(pinStore.record, isNotNull);
      await runIsolateInteraction(
        tester,
        () async {
          final wipeButton = find.widgetWithText(
            ParadiseButton,
            'پاک کردن همهٔ اطلاعات',
          );
          await tester.ensureVisible(wipeButton);
          await tester.tap(wipeButton);
        },
        () => pinStore.record == null,
      );

      // Success screen with the close-app button.
      expect(find.text('همهٔ اطلاعات پاک شد'), findsOneWidget);
      expect(find.text('بستن برنامه'), findsOneWidget);
      expect(lastInvokeName, 'wipe-data');
      expect(lastInvokeBody, isEmpty);
      expect(await auth.isSet, isFalse);
    });

    testWidgets('a wrong PIN shows the honest reason and deletes nothing',
        (tester) async {
      final pinStore = MemoryPinStore();
      final auth = await runIsolateWork(tester, () => _setPin(pinStore));
      final built = await _buildWipe(pinAuth: auth);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: DataWipePage(wipe: built.wipe),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('ادامه'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ادامه'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      await tester.tap(find.text('پاک کردن'));
      await tester.pumpAndSettle();

      // A wrong verify writes the failed attempt back, so
      // the record changing is the signal the isolate work
      // landed.
      final before = pinStore.record;
      await tester.enterText(find.byType(TextField), '0000');
      await tester.pumpAndSettle();
      expect(pinStore.record, before);
      await runIsolateInteraction(
        tester,
        () async {
          final wipeButton = find.widgetWithText(
            ParadiseButton,
            'پاک کردن همهٔ اطلاعات',
          );
          await tester.ensureVisible(wipeButton);
          await tester.tap(wipeButton);
        },
        () => pinStore.record != before,
      );

      expect(find.textContaining('رمز اشتباه است'), findsOneWidget);
      expect(find.text('همهٔ اطلاعات پاک شد'), findsNothing);
      _expectBusinessDataIntact(built.prefs);
      expect(await auth.isSet, isTrue);
    });
  });

  group('MorePage danger zone', () {
    testWidgets('the danger zone opens the wipe page', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      // DataWipePage (with its default wipe) reads the app data
      // directory for the photo count; give path_provider a
      // harmless path instead of a missing-plugin error.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async {
          if (call.method == 'getApplicationSupportDirectory' ||
              call.method == 'getApplicationDocumentsDirectory' ||
              call.method == 'getTemporaryDirectory') {
            return Directory.systemTemp.path;
          }
          return null;
        },
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
      });
      // The default wipe reads the PIN record from secure
      // storage (P-03): the real channel has no implementation
      // under widget tests, so a read would never answer and the
      // page would stay on its loading spinner forever. Answer
      // "no record" here, like an unset PIN.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel(
          'plugins.it_nomads.com/flutter_secure_storage',
        ),
        (MethodCall call) async {
          if (call.method == 'read') {
            return null;
          }
          if (call.method == 'containsKey') {
            return false;
          }
          if (call.method == 'readAll') {
            return <String, String>{};
          }
          return null;
        },
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel(
            'plugins.it_nomads.com/flutter_secure_storage',
          ),
          null,
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: MorePage(store: Phase5Store(MemoryLedgerBackend())),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('منطقهٔ خطر'), findsOneWidget);
      expect(find.text('پاک کردن همهٔ اطلاعات'), findsOneWidget);
      expect(
        find.text(
          'حذف همهٔ اطلاعات از دستگاه و فضای ابری — غیرقابل بازگشت',
        ),
        findsOneWidget,
      );

      // The danger zone sits at the bottom of the list, below
      // the fold: scroll it into view before tapping.
      await tester.ensureVisible(find.text('پاک کردن همهٔ اطلاعات'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('پاک کردن همهٔ اطلاعات'));
      await tester.pumpAndSettle();

      expect(find.text('این کار غیرقابل بازگشت است'), findsOneWidget);
      expect(find.text('چه چیزی پاک می‌شود'), findsOneWidget);
    });
  });
}
