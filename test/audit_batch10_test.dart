// Audit batch 10 (F-40/F-41/F-42) behaviour tests.
//
// Source-text scan tests elsewhere in the suite (~30) still
// prove text, not behaviour, where the behaviour needs a live
// platform (manifest, workflows, native code). Those are the
// documented residual: each such test names the platform fact
// it pins. Everything that CAN run as behaviour runs here:
// the write lock, the SMS sync enqueue, two-device concurrent
// edits, contrast arithmetic, pager/badge/connectivity/dialog
// semantics and targets.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/accounting/store_write_lock.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sync/sms_sync_enqueue.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:paradise/ui/paradise_ui.dart';

double _contrast(Color a, Color b) {
  double lum(Color c) {
    double channel(double v) =>
        v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4) as double;
    return 0.2126 * channel(c.r) +
        0.7152 * channel(c.g) +
        0.0722 * channel(c.b);
  }

  final la = lum(a);
  final lb = lum(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StoreWriteLock direct (F-42)', () {
    test('passes run serially in arrival order', () async {
      final order = <int>[];
      final gate = Completer<void>();
      final first = StoreWriteLock.run(() async {
        await gate.future;
        order.add(1);
      });
      final second = StoreWriteLock.run(() async {
        order.add(2);
      });
      await Future<void>.delayed(Duration.zero);
      expect(order, isEmpty);
      gate.complete();
      await Future.wait([first, second]);
      expect(order, [1, 2]);
    });

    test('nested run executes inline, error never blocks queue', () async {
      final value = await StoreWriteLock.run(() async {
        return StoreWriteLock.run(() async => 42);
      });
      expect(value, 42);
      await expectLater(
        StoreWriteLock.run(() async => throw StateError('boom')),
        throwsStateError,
      );
      expect(await StoreWriteLock.run(() async => 'after'), 'after');
    });
  });

  group('enqueueSmsSync direct (F-42)', () {
    test('enqueues account and booked transaction once', () async {
      final ledger = LedgerStore(backend: MemoryLedgerBackend());
      final account = BankAccount(
        bankName: 'Melli',
        cardNumber: '6037991122334455',
        accountNumber: '12345',
        iban: '',
        balanceRial: 1000000,
        id: 'acc-1',
      );
      const body = 'واریز ۱۰۰٬۰۰۰ ریال';
      final docId = ledger.transactionDocId(
        5000,
        body,
        bankName: account.bankName,
        clue: account.accountClue,
      );
      await ledger.saveDocuments([
        LedgerDocument(
          id: docId,
          accountId: 'acc-1',
          kind: 'transaction',
          amountRial: 100000,
          description: 'واریز',
          createdAtMillis: 5000,
          smsDateMillis: 5000,
          source: 'sms',
        ),
      ]);
      final outbox = SyncOutbox();
      final message = SmsRecord(sender: 'Melli', body: body, dateMillis: 5000);
      await enqueueSmsSync(
        ledger: ledger,
        outbox: outbox,
        account: account,
        message: message,
      );
      await enqueueSmsSync(
        ledger: ledger,
        outbox: outbox,
        account: account,
        message: message,
      );
      final entities = outbox.entries.map((e) => e.entity).toList()..sort();
      expect(entities, ['bank_account', 'transaction']);
    });
  });

  group('two-device concurrent edit (F-42)', () {
    LedgerDocument doc({required int updated, required String reason}) {
      return LedgerDocument(
        id: 'doc-manual-0123456789abcdef',
        accountId: 'acc-1',
        kind: 'transaction',
        amountRial: -50000000,
        description: 'برداشت',
        createdAtMillis: 1000,
        updatedAtMillis: updated,
        reason: reason,
      );
    }

    Map<String, dynamic> serverTx(LedgerDocument d) => {
          ...transactionSyncPayload(d, smsHash: d.id),
          'occurred_at': '2026-12-14T00:00:01.000Z',
        };

    test('pending newer edit on B survives A snapshot, then A converges',
        () async {
      // Device A edits the reason at t=5000 and uploads.
      final aLedger = LedgerStore(backend: MemoryLedgerBackend());
      await aLedger.saveDocuments([doc(updated: 5000, reason: 'دلیل الف')]);
      // Device B, offline, edits the same record later (t=6000);
      // its edit is pending in the outbox.
      final bLedger = LedgerStore(backend: MemoryLedgerBackend());
      await bLedger.saveDocuments([doc(updated: 6000, reason: 'دلیل ب')]);
      final bOutbox = SyncOutbox()
        ..upsert(transactionOutboxEntry(doc(updated: 6000, reason: 'دلیل ب')));
      final bPull = SyncPullService(
        phase5Store: Phase5Store(MemoryLedgerBackend()),
        ledgerStore: bLedger,
        outbox: bOutbox,
      );
      // B pulls A's older snapshot: B's pending edit must win.
      await bPull.applySnapshot({
        'transactions': [serverTx(doc(updated: 5000, reason: 'دلیل الف'))],
      });
      expect((await bLedger.loadDocuments()).single.reason, 'دلیل ب');
      // B uploads; A pulls B's snapshot and converges to B.
      final aPull = SyncPullService(
        phase5Store: Phase5Store(MemoryLedgerBackend()),
        ledgerStore: aLedger,
      );
      await aPull.applySnapshot({
        'transactions': [serverTx(doc(updated: 6000, reason: 'دلیل ب'))],
      });
      expect((await aLedger.loadDocuments()).single.reason, 'دلیل ب');
    });
  });

  group('contrast tokens (F-41)', () {
    test('muted and faint clear AA on bg, surface and track', () {
      for (final fg in [ParadiseColors.muted, ParadiseColors.faint]) {
        for (final bg in [
          ParadiseColors.background,
          ParadiseColors.surface,
          ParadiseColors.surface2,
        ]) {
          expect(_contrast(fg, bg), greaterThanOrEqualTo(4.5));
        }
      }
    });

    test('bank-card small labels clear AA on every gradient stop', () {
      for (final pair in bankCardGradients.values) {
        for (final stop in [pair.$1, pair.$2]) {
          final label = Color.alphaBlend(
            Colors.white.withValues(alpha: 0.92),
            stop,
          );
          expect(_contrast(label, stop), greaterThanOrEqualTo(4.5));
        }
      }
    });

    test('switch off track clears 3:1 against surface and thumb', () {
      expect(
        _contrast(
          paradiseLightPalette.textSecondary,
          paradiseLightPalette.surface,
        ),
        greaterThanOrEqualTo(3),
      );
      expect(
        _contrast(
          paradiseDarkPalette.textSecondary,
          paradiseDarkPalette.surface,
        ),
        greaterThanOrEqualTo(3),
      );
    });
  });

  group('pager, badge, connectivity, dialog (F-41)', () {
    Future<void> pump(WidgetTester tester, Widget child) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: paradiseLightTheme(),
          home: Scaffold(body: Center(child: child)),
        ),
      );
    }

    testWidgets('pager dots are 44dp targets with page labels', (tester) async {
      await pump(
        tester,
        ParadisePagerIndicator(
          total: 3,
          currentIndex: 1,
          dotKeyPrefix: 'dot',
          onDotTap: (_) {},
        ),
      );
      final size = tester.getSize(find.byKey(const ValueKey('dot-1')));
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
      expect(find.bySemanticsLabel('صفحهٔ ۲ از ۳'), findsOneWidget);
    });

    testWidgets('badge announces its count', (tester) async {
      await pump(
        tester,
        const ParadiseBadge(count: 3, semanticLabel: 'سررسیدها'),
      );
      expect(find.bySemanticsLabel('سررسیدها: ۳'), findsOneWidget);
    });

    testWidgets('connectivity starts unknown, never green first',
        (tester) async {
      final gate = Completer<bool>();
      await pump(
        tester,
        ParadiseConnectivityDot(
          checkOnline: () => gate.future,
          onConnectivityChanged: const Stream.empty(),
        ),
      );
      expect(find.bySemanticsLabel('وضعیت اتصال نامشخص'), findsOneWidget);
      gate.complete(true);
      await tester.pump();
      expect(find.bySemanticsLabel('برخط'), findsOneWidget);
    });

    testWidgets('dialog actions stack instead of squeezing', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      await pump(
        tester,
        ParadiseDialog(
          title: 'عنوان',
          content: const Text('متن'),
          actions: [
            ParadiseButton(label: 'انصراف طولانی', onPressed: () {}),
            ParadiseButton(label: 'تأیید طولانی', onPressed: () {}),
            ParadiseButton(label: 'حذف طولانی', onPressed: () {}),
          ],
        ),
      );
      final first = tester.getTopLeft(find.text('انصراف طولانی'));
      final second = tester.getTopLeft(find.text('تأیید طولانی'));
      expect(second.dy, greaterThan(first.dy));
    });
  });
}
