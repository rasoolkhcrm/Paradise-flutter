// SMS checkpoint sweep tests (R-123, audit F-03): a durable
// checkpoint plus a paged sweep reaches messages past the newest
// 500, the checkpoint advances only after the batch is applied,
// failures/kills re-deliver instead of losing messages, and a
// re-scan never re-applies a message at the ledger.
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
          (m) => beforeDateMillis == null || m.dateMillis <= beforeDateMillis,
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

      final applied = <SmsRecord>[];
      final fresh = await sweep.run(apply: (messages) async {
        applied.addAll(messages);
      });
      expect(applied, hasLength(1200));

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

    test('re-scanning re-delivers only the overlap window', () async {
      // Messages one minute apart: after the first sweep only the
      // newest minute (the overlap window, audit F-03) may be
      // re-delivered; everything older is covered for good.
      final messages = List<SmsRecord>.generate(
        1200,
        (i) => SmsRecord(
          sender: 'bank',
          body: 'message $i',
          dateMillis: 1000000 + i * 60000,
        ),
      );
      final inbox = _FakeInbox(messages);
      final store = _MemoryCheckpointStore();
      final sweep = SmsSweep(readPage: inbox.readPage, store: store);

      final first = await sweep.run(apply: (_) async {});
      expect(first, hasLength(1200));
      final second = await sweep.run(apply: (_) async {});
      // The checkpoint message itself and the one exactly one
      // overlap window behind it; the ledger dedupe absorbs both.
      expect(
        second.map((m) => m.dateMillis),
        containsAll([1000000 + 1199 * 60000, 1000000 + 1198 * 60000]),
      );
      expect(second, hasLength(2));
      // Nothing newly covered was found, so the processed count
      // and the checkpoint are unchanged.
      expect(store.checkpoint.processedCount, 1200);
      expect(
        store.checkpoint.lastScannedMaxDateMillis,
        1000000 + 1199 * 60000,
      );
    });

    test('apply failure holds the checkpoint; batch re-delivers', () async {
      final inbox = _FakeInbox(_inbox(10));
      final store = _MemoryCheckpointStore();
      final sweep = SmsSweep(readPage: inbox.readPage, store: store);

      // Simulated kill/apply failure mid-batch: some messages
      // applied, then the apply dies. The checkpoint must not
      // have moved (audit F-03).
      var appliedBeforeDeath = 0;
      await expectLater(
        sweep.run(apply: (messages) async {
          appliedBeforeDeath = messages.length;
          throw StateError('simulated kill during apply');
        }),
        throwsStateError,
      );
      expect(appliedBeforeDeath, 10);
      expect(store.checkpoint.lastScannedMaxDateMillis, 0);
      expect(store.checkpoint.processedCount, 0);

      // The next sweep re-delivers the whole batch (the ledger
      // dedupe applies each message once) and only then does
      // the checkpoint advance.
      final redelivered = await sweep.run(apply: (_) async {});
      expect(redelivered, hasLength(10));
      expect(store.checkpoint.lastScannedMaxDateMillis, 1000009);
      expect(store.checkpoint.processedCount, 10);
    });

    test('mid-sweep page failure never skips unread older pages', () async {
      final messages = _inbox(10);
      final store = _MemoryCheckpointStore();
      var failSecondPage = true;
      Future<List<SmsRecord>> flakyRead({
        required int limit,
        int? beforeDateMillis,
      }) async {
        if (failSecondPage && beforeDateMillis != null) {
          throw StateError('native read failed');
        }
        return _FakeInbox(messages).readPage(
          limit: limit,
          beforeDateMillis: beforeDateMillis,
        );
      }

      final sweep = SmsSweep(
        readPage: flakyRead,
        store: store,
        pageSize: 4,
      );
      // Page 1 (newest 4) is read and applied, page 2 fails:
      // the checkpoint must NOT jump to page 1's newest date,
      // or the unread older 6 would be skipped forever.
      final first = await sweep.run(apply: (_) async {});
      expect(first, hasLength(4));
      expect(store.checkpoint.lastScannedMaxDateMillis, 0);
      expect(store.checkpoint.processedCount, 0);

      failSecondPage = false;
      final second = await sweep.run(apply: (_) async {});
      expect(second, hasLength(10));
      expect(store.checkpoint.lastScannedMaxDateMillis, 1000009);
      expect(store.checkpoint.processedCount, 10);
    });

    test('maxPages overflow applies but does not advance', () async {
      final inbox = _FakeInbox(_inbox(10));
      final store = _MemoryCheckpointStore();
      final sweep = SmsSweep(
        readPage: inbox.readPage,
        store: store,
        pageSize: 4,
        maxPages: 1,
      );
      final fresh = await sweep.run(apply: (_) async {});
      expect(fresh, hasLength(4));
      expect(store.checkpoint.lastScannedMaxDateMillis, 0);
      expect(store.checkpoint.processedCount, 0);
    });

    test('same-millisecond arrival at the checkpoint is caught', () async {
      final messages = [
        SmsRecord(sender: 'bank', body: 'old', dateMillis: 5000),
      ];
      final inbox = _FakeInbox(messages);
      final store = _MemoryCheckpointStore();
      final sweep = SmsSweep(readPage: inbox.readPage, store: store);
      await sweep.run(apply: (_) async {});
      expect(store.checkpoint.lastScannedMaxDateMillis, 5000);

      // A new message timestamped in the very millisecond the
      // checkpoint sits on, missed by the live listener: the
      // overlap re-delivery must still hand it over.
      messages.add(
        SmsRecord(sender: 'bank', body: 'new', dateMillis: 5000),
      );
      final fresh = await sweep.run(apply: (_) async {});
      expect(fresh.map((m) => m.body), containsAll(['old', 'new']));
    });

    test('checkpoint never moves backwards past a concurrent sweep', () async {
      final inbox = _FakeInbox(_inbox(10));
      final store = _MemoryCheckpointStore();
      final sweep = SmsSweep(readPage: inbox.readPage, store: store);
      // While this sweep applies, a concurrent sweep (background
      // engine) advances the checkpoint further.
      await sweep.run(apply: (_) async {
        store.checkpoint = const SmsCheckpoint(
          lastScannedMaxDateMillis: 2000000,
          processedCount: 99,
        );
      });
      expect(store.checkpoint.lastScannedMaxDateMillis, 2000000);
      expect(store.checkpoint.processedCount, 99);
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

    test('a failed native read throws instead of reading empty', () async {
      // Audit F-03: an empty page means "inbox exhausted" to the
      // sweep; a failed read must not masquerade as one.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'smsReadFailed');
      });
      final sms = SmsService(forAndroidOverride: true);
      await expectLater(
        sms.readInbox(limit: 5),
        throwsA(isA<PlatformException>()),
      );
    });

    test('omits beforeDateMillis when paging is not used', () async {
      final sms = SmsService(forAndroidOverride: true);
      await sms.readInbox();
      final args = calls.single.arguments as Map;
      expect(args['limit'], 500);
      expect(args.containsKey('beforeDateMillis'), isFalse);
    });
  });
  group('background time budgets (audit F-03)', () {
    test('connect timeout composes with the Dart budget', () {
      // Fresh run: the usual 20-second cap.
      expect(
        backgroundConnectTimeout(Duration.zero),
        const Duration(seconds: 20),
      );
      // Slow sweep/apply: only the budget remainder is left.
      expect(
        backgroundConnectTimeout(const Duration(seconds: 30)),
        const Duration(seconds: 15),
      );
      // Budget spent: skip the connect, report offline honestly.
      expect(
        backgroundConnectTimeout(const Duration(seconds: 44)),
        Duration.zero,
      );
      expect(
        backgroundConnectTimeout(const Duration(minutes: 2)),
        Duration.zero,
      );
    });
  });
}
