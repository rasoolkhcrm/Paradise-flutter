// SMS checkpoint sweep tests (R-123): a durable checkpoint plus a
// paged sweep reaches messages past the newest 500, and a re-scan
// never re-applies a message.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/background/background_sms.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/sms/sms_sweep.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// In-memory checkpoint store for tests.
class _MemoryCheckpointStore implements SmsCheckpointStore {
  var checkpoint = const SmsCheckpoint();

  @override
  Future<SmsCheckpoint> load() async => checkpoint;

  @override
  Future<void> save(SmsCheckpoint value) async {
    checkpoint = value;
  }
}

/// A fake inbox that behaves like the native read: newest first,
/// at most [limit] rows, capped at [beforeDateMillis] when given.
class _FakeInbox {
  _FakeInbox(this.messages);

  final List<SmsRecord> messages;

  Future<List<SmsRecord>> readPage({
    required int limit,
    int? beforeDateMillis,
  }) async {
    final rows = messages
        .where(
          (m) =>
              beforeDateMillis == null ||
              m.dateMillis <= beforeDateMillis,
        )
        .toList()
      ..sort((a, b) => b.dateMillis.compareTo(a.dateMillis));
    return rows.take(limit).toList();
  }
}

List<SmsRecord> _inbox(int count, {int base = 1000000}) {
  return List<SmsRecord>.generate(
    count,
    (i) => SmsRecord(
      sender: 'bank',
      body: 'message $i',
      dateMillis: base + i,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SmsSweep (R-123)', () {
    test('sweep reaches a message beyond the first 500', () async {
      final inbox = _FakeInbox(_inbox(1200));
      final store = _MemoryCheckpointStore();
      final sweep = SmsSweep(readPage: inbox.readPage, store: store);

      final fresh = await sweep.run();

      // All 1200 messages, including the oldest one — a single
      // 500-message read would never have seen it.
      expect(fresh, hasLength(1200));
      expect(
        fresh.map((m) => m.dateMillis),
        containsAll([1000000, 1000499, 1000500, 1001199]),
      );
      expect(store.checkpoint.lastScannedMaxDateMillis, 1001199);
      expect(store.checkpoint.processedCount, 1200);
    });

    test('re-scanning returns nothing new', () async {
      final inbox = _FakeInbox(_inbox(1200));
      final store = _MemoryCheckpointStore();
      final sweep = SmsSweep(readPage: inbox.readPage, store: store);

      final first = await sweep.run();
      expect(first, hasLength(1200));
      final second = await sweep.run();
      expect(second, isEmpty);
      // Nothing fresh was found, so the processed count is
      // unchanged: the re-scan handed nothing over to apply.
      expect(store.checkpoint.processedCount, 1200);
      expect(store.checkpoint.lastScannedMaxDateMillis, 1001199);
    });

    test('re-scanning does not re-apply at the ledger', () async {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nواریز: 10,000,000 ریال\nاز طریق: همراه بانک\nمانده: 10,154,839 ریال\n1405/07/07\n19:27';
      final messages = [
        SmsRecord(sender: 'tejarat', body: body, dateMillis: 1000),
        SmsRecord(sender: 'tejarat', body: body, dateMillis: 2000),
        SmsRecord(sender: 'tejarat', body: body, dateMillis: 3000),
      ];
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final discovery = AccountDiscoveryStore();

      for (final message in messages) {
        await applySmsToLedger(store, message);
      }
      // Confirm-first (R-246): the messages belong to an unknown
      // account, so nothing is created and nothing is booked — the
      // three messages land in ONE discovered candidate instead.
      final docs = await store.loadDocuments();
      expect(
        docs.where((d) => d.kind == 'transaction').toList(),
        isEmpty,
      );
      expect(await store.loadAccounts(), isEmpty);
      final candidates = await discovery.load();
      expect(candidates, hasLength(1));
      expect(candidates.single.messageCount, 3);
      expect(candidates.single.bankName, 'Tejarat');

      // Applying the same three messages again books nothing new
      // and creates nothing new either: the candidate still holds
      // exactly the same three messages, never duplicated.
      for (final message in messages) {
        await applySmsToLedger(store, message);
      }
      final docsAgain = await store.loadDocuments();
      expect(
        docsAgain.where((d) => d.kind == 'transaction').toList(),
        isEmpty,
      );
      expect(await store.loadAccounts(), isEmpty);
      final candidatesAgain = await discovery.load();
      expect(candidatesAgain, hasLength(1));
      expect(candidatesAgain.single.messageCount, 3);
    });

    test('checkpoint survives in SharedPreferences', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final writer = SharedPreferencesSmsCheckpointStore();
      await writer.save(
        const SmsCheckpoint(
          lastScannedMaxDateMillis: 12345,
          processedCount: 7,
        ),
      );
      // A fresh instance reads the same values back.
      final reader = SharedPreferencesSmsCheckpointStore();
      final restored = await reader.load();
      expect(restored.lastScannedMaxDateMillis, 12345);
      expect(restored.processedCount, 7);
    });
  });

  group('SmsService.readInbox paging (R-123)', () {
    const channel = MethodChannel('paradise/android/sms');
    final calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return [
          {'sender': 's', 'body': 'b', 'dateMillis': 1},
        ];
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('passes beforeDateMillis to the channel', () async {
      final sms = SmsService(forAndroidOverride: true);
      final records = await sms.readInbox(
        limit: 5,
        beforeDateMillis: 12345,
      );
      expect(records, hasLength(1));
      expect(records.single.sender, 's');
      expect(calls.single.method, 'readSmsInbox');
      final args = calls.single.arguments as Map;
      expect(args['limit'], 5);
      expect(args['beforeDateMillis'], 12345);
    });

    test('omits beforeDateMillis when paging is not used', () async {
      final sms = SmsService(forAndroidOverride: true);
      await sms.readInbox();
      final args = calls.single.arguments as Map;
      expect(args['limit'], 500);
      expect(args.containsKey('beforeDateMillis'), isFalse);
    });
  });
}
