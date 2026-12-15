// Audit F-03/F-04 regression tests (batch 2):
//
// F-03: the sweep checkpoint advances only after apply; an apply
// failure in the foreground listener's start sweep or in the
// background apply holds the checkpoint so the batch is
// re-delivered instead of lost. (The sweep mechanics themselves
// — page failure, maxPages, same-millisecond, kill-during-apply
// — are pinned in sms_sweep_test.dart.)
//
// F-04: the foreground listener claims started only when the
// native receiver actually registered, and retries on the next
// unlock when it did not. The Kotlin ownership rules are unit
// tested on the JVM (SmsEngineOwnershipTest.kt, run in CI); the
// source pins below guard the wiring, the established pattern
// when no Android SDK is available locally.
//
// SMS bodies are SYNTHETIC, never real data.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/background/background_sms.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/foreground_sms_listener.dart';
import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _tejaratBody =
    '*بانک تجارت*\nحساب: 0000000009484\nواریز: 10,000,000 ریال\n'
    'از طریق: همراه بانک\nمانده: 10,154,839 ریال\n1405/07/07\n19:27';

class _MemoryCheckpointStore implements SmsCheckpointStore {
  var checkpoint = const SmsCheckpoint();

  @override
  Future<SmsCheckpoint> load() async => checkpoint;

  @override
  Future<void> save(SmsCheckpoint value) async {
    checkpoint = value;
  }
}

/// Fake SMS service whose native listener registration can fail,
/// exactly as a revoked RECEIVE_SMS makes it fail natively.
class _FakeSmsService extends SmsService {
  _FakeSmsService({this.inbox = const []}) : super(forAndroidOverride: true);

  final List<SmsRecord> inbox;
  var listenResult = true;
  var listenAttempts = 0;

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
  Future<bool> startListening({
    required void Function(SmsRecord) onMessage,
  }) async {
    listenAttempts++;
    return listenResult;
  }

  @override
  void stopListening() {}
}

/// Discovery store whose upsert fails, as a corrupt store or a
/// missing plugin in the background engine would.
class _FailingDiscoveryStore extends AccountDiscoveryStore {
  @override
  Future<DiscoveredAccount> upsert(DiscoveredAccount candidate) async {
    throw StateError('discovery store unavailable');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('F-04: honest listener started state', () {
    test(
        'failed native registration does not claim started and '
        'retries on the next unlock', () async {
      final sms = _FakeSmsService()..listenResult = false;
      final listener = ForegroundSmsListener(
        smsService: sms,
        ledger: LedgerStore(backend: MemoryLedgerBackend()),
        discovery: AccountDiscoveryStore(),
        outbox: SyncOutbox(),
        checkpointStore: _MemoryCheckpointStore(),
        onSyncNeeded: () {},
        notifyTransaction: ({required bankName, required moneyIn}) async {},
        refreshNotification: () async {},
      );
      await listener.start();
      expect(listener.isStarted, isFalse);
      expect(sms.listenAttempts, 1);

      // Next unlock: registration succeeds now.
      sms.listenResult = true;
      await listener.start();
      expect(listener.isStarted, isTrue);
      expect(sms.listenAttempts, 2);

      // Started is idempotent afterwards.
      await listener.start();
      expect(sms.listenAttempts, 2);
    });
  });

  group('F-03: apply failure holds the checkpoint', () {
    test(
        'foreground start sweep: failed apply, checkpoint held, '
        'next sweep re-delivers', () async {
      final message = SmsRecord(
        sender: 'tejarat',
        body: _tejaratBody,
        dateMillis: 1000,
      );
      final checkpointStore = _MemoryCheckpointStore();
      ForegroundSmsListener build(AccountDiscoveryStore discovery) {
        return ForegroundSmsListener(
          smsService: _FakeSmsService(inbox: [message]),
          ledger: LedgerStore(backend: MemoryLedgerBackend()),
          discovery: discovery,
          outbox: SyncOutbox(),
          checkpointStore: checkpointStore,
          onSyncNeeded: () {},
          notifyTransaction: ({required bankName, required moneyIn}) async {},
          refreshNotification: () async {},
        );
      }

      // Unknown account + failing discovery store: the apply
      // fails, so the checkpoint must stay at zero.
      await build(_FailingDiscoveryStore()).start();
      expect(checkpointStore.checkpoint.lastScannedMaxDateMillis, 0);
      expect(checkpointStore.checkpoint.processedCount, 0);

      // The next sweep (working store) re-delivers the same
      // message, discovers the candidate, and only then does
      // the checkpoint advance.
      final discovery = AccountDiscoveryStore();
      await build(discovery).start();
      expect(await discovery.load(), hasLength(1));
      expect(checkpointStore.checkpoint.lastScannedMaxDateMillis, 1000);
      expect(checkpointStore.checkpoint.processedCount, 1);
    });

    test(
        'background apply: failure throws with the changed count, '
        'good messages still applied', () async {
      final ledger = LedgerStore(backend: MemoryLedgerBackend());
      await ledger.createAccountFromSender(
        sender: 'tejarat',
        bankName: 'Tejarat',
        clue: '0000000009484',
        accountNumber: '0000000009484',
        openingBalance: 0,
        smsDateMillis: 500,
      );
      final known = SmsRecord(
        sender: 'tejarat',
        body: _tejaratBody,
        dateMillis: 1000,
      );
      // A second, unknown-account message whose discovery fails.
      final unknown = SmsRecord(
        sender: 'melli',
        body: '*بانک ملی*\nحساب: 0000000001234\n'
            'واریز: 5,000,000 ریال\nمانده: 5,000,000 ریال\n'
            '1405/07/07\n20:00',
        dateMillis: 2000,
      );
      await expectLater(
        applyInboxToLedger(
          [known, unknown],
          ledger: ledger,
          discovery: _FailingDiscoveryStore(),
          outbox: SyncOutbox(),
        ),
        throwsA(
          isA<SmsApplyFailure>()
              .having((f) => f.changed, 'changed', 1)
              .having((f) => f.failures, 'failures', 1),
        ),
      );
      // The good message booked despite the failure after it.
      final transactions = (await ledger.loadDocuments())
          .where((d) => d.kind == 'transaction')
          .toList();
      expect(transactions, hasLength(1));
    });
  });

  group('F-04: Kotlin ownership wiring (source pins)', () {
    String read(String path) {
      final file = File(path);
      expect(file.existsSync(), isTrue, reason: 'missing $path');
      return file.readAsStringSync();
    }

    const dir = 'android/app/src/main/kotlin/com/paradise/paradise';

    test('channel registration is owner-aware', () {
      final channel = read('$dir/ParadiseSmsChannel.kt');
      expect(channel, contains('SmsChannelOwnership'));
      expect(channel, contains('owner: SmsEngineOwner'));
      expect(channel, contains('fun unregister(owner: SmsEngineOwner)'));
      expect(channel, contains('fun isUiListening()'));
      // Live delivery goes to the UI channel only.
      expect(channel, contains('channels[SmsEngineOwner.UI]'));
    });

    test('each engine unregisters only its own owner', () {
      final main = read('$dir/MainActivity.kt');
      expect(main, contains('SmsEngineOwner.UI'));
      expect(main, contains('ParadiseSmsChannel.isUiListening()'));
      final background = read('$dir/BackgroundSmsEngine.kt');
      expect(
        background,
        contains('unregister(SmsEngineOwner.BACKGROUND)'),
      );
      expect(background, contains('BackgroundSmsRunScheduler'));
    });

    test('time budgets compose: 45 Dart, 50 fallback, 60 watchdog', () {
      final receiver = read('$dir/ParadiseSmsReceiver.kt');
      expect(receiver, contains('FALLBACK_WAIT_MS = 50_000L'));
      final background = read('$dir/BackgroundSmsEngine.kt');
      expect(background, contains('DONE_TIMEOUT_MS = 60_000L'));
    });
  });
}
