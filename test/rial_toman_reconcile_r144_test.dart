// Reconciler tests for the Rial/Toman total-balance fix (R-144,
// owner report 2026-12-09) — ported from Locket SMS Engine v0.15.0
// (locket-sms-engine/dart/tests/rial_toman_reconcile_r144_test.dart).
//
// KEPT: every Locket test case and guard (re-scan reconciles the
// stored balance from the newest balance-stating SMS re-parsed with
// the current parser; one deterministic adjustment document, never
// doubled; no-op when the balance already matches; a suspicious
// balance is held, not applied — R-116).
//
// CHANGED (Rial): Locket stored money in Toman, so its parser divided
// the Rial balance by 10 (23,223,814,512 Rial -> 2,322,381,451 Toman)
// and its stale state was the raw Rial number stored undivided as
// Toman. Paradise stores integer Rial and NEVER divides: the stated
// balance is 23,223,814,512 Rial, the ledger must end at exactly
// 23,223,814,512 Rial, and the stale state simulated here is the
// mirror-image error — the balance stored 10x too large
// (232,238,145,120 Rial). The headline assertion is the remainder:
// 23,223,814,512 is not a whole number of Tomans (it ends in 2), so
// any ÷10 truncation would lose 2 Rial and land at 23,223,814,510 —
// this test fails if that ever happens. No blind divide-by-10
// migration: the bank's latest statement is the source of truth.
//
// These are pure-Dart logic tests (package:test, not flutter_test):
// the parser and ledger import no Flutter code, so they run with the
// Dart SDK alone (`dart test`). Locket imported its
// `memory_backend.dart` (MemoryBackend); Paradise uses the in-memory
// backend already defined in lib/accounting/storage.dart
// (MemoryLedgerBackend) — no duplicate test backend is written.

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:test/test.dart';

/// The owner's Rial balance SMS, in the shape a bank states it.
/// The Rial value is 23,223,814,512 — kept exactly, never divided.
/// (In Toman that would be 2,322,381,451.2: not a whole number of
/// Tomans, so a ÷10 conversion would silently lose 2 Rial.)
const String rialBalanceSms = 'مانده: ۲۳٬۲۲۳٬۸۱۴٬۵۱۲ ریال';

void main() {
  group('R-144: reconcile a stale 10x balance from the newest SMS', () {
    test('the current parser never divides the Rial balance', () {
      // Changed from Locket: Locket divided by 10 and expected
      // 2,322,381,451 Toman. Paradise keeps 23,223,814,512 Rial —
      // and the remainder proves it: 23,223,814,512 % 10 == 2, so a
      // ÷10 truncation (which would give 23,223,814,510 Rial) fails.
      expect(parseBalance(rialBalanceSms), 23223814512);
      expect(parseBalance(rialBalanceSms)! % 10, 2);
      expect(parseBalance(rialBalanceSms), isNot(2322381451));
    });

    test('a stored 10x balance is corrected to the stated balance', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final account = await store.createAccountFromSender(
        sender: 'Mellat',
        bankName: 'Mellat',
        clue: '1234567890',
        openingBalance: 0,
        smsDateMillis: 1000,
      );
      // Simulate the stale state: the balance was stored 10x too
      // large (232,238,145,120 Rial instead of 23,223,814,512 Rial)
      // — the mirror image of Locket's pre-R-133 bug, where the Rial
      // value was stored undivided as Toman.
      final wrong = await store.applyBankSms(
        account: account,
        sender: 'Mellat',
        body: rialBalanceSms,
        smsDateMillis: 2000,
        statedBalance: 232238145120,
      );
      expect(wrong.balanceRial, 232238145120);

      // The re-scan re-parses the same SMS with the current parser
      // and reconciles the stored balance to the bank's statement.
      final corrected = await store.reconcileBalanceToStated(
        account: wrong,
        sender: 'Mellat',
        body: rialBalanceSms,
        smsDateMillis: 2000,
        statedBalance: parseBalance(rialBalanceSms)!,
      );
      expect(corrected.balanceRial, 23223814512);
      final docs = await store.documentsForAccount(account.id);
      // The stale 10x adjustment is replaced, not doubled: one
      // adjustment document with the deterministic id.
      final adjustments = docs.where((d) => d.kind == 'adjustment').toList();
      expect(adjustments, hasLength(1));
      expect(adjustments.first.statedBalanceRial, 23223814512);
      expect(await store.accountBalance(account.id), 23223814512);
    });

    test(
      'reconciliation is a no-op when the balance already matches',
      () async {
        final store = LedgerStore(backend: MemoryLedgerBackend());
        final account = await store.createAccountFromSender(
          sender: 'Mellat',
          bankName: 'Mellat',
          clue: '1234567890',
          openingBalance: 23223814512,
          smsDateMillis: 1000,
        );
        final unchanged = await store.reconcileBalanceToStated(
          account: account,
          sender: 'Mellat',
          body: rialBalanceSms,
          smsDateMillis: 2000,
          statedBalance: 23223814512,
        );
        expect(unchanged.balanceRial, 23223814512);
        final docs = await store.documentsForAccount(account.id);
        expect(docs.where((d) => d.kind == 'adjustment'), isEmpty);
      },
    );

    test(
      're-running the reconciliation does not add a second adjustment',
      () async {
        final store = LedgerStore(backend: MemoryLedgerBackend());
        final account = await store.createAccountFromSender(
          sender: 'Mellat',
          bankName: 'Mellat',
          clue: '1234567890',
          openingBalance: 0,
          smsDateMillis: 1000,
        );
        final wrong = await store.applyBankSms(
          account: account,
          sender: 'Mellat',
          body: rialBalanceSms,
          smsDateMillis: 2000,
          statedBalance: 232238145120,
        );
        expect(wrong.balanceRial, 232238145120);
        final first = await store.reconcileBalanceToStated(
          account: wrong,
          sender: 'Mellat',
          body: rialBalanceSms,
          smsDateMillis: 2000,
          statedBalance: 23223814512,
        );
        expect(first.balanceRial, 23223814512);
        final second = await store.reconcileBalanceToStated(
          account: first,
          sender: 'Mellat',
          body: rialBalanceSms,
          smsDateMillis: 2000,
          statedBalance: 23223814512,
        );
        expect(second.balanceRial, 23223814512);
        final docs = await store.documentsForAccount(account.id);
        expect(docs.where((d) => d.kind == 'adjustment'), hasLength(1));
      },
    );

    test('a suspicious balance is held, not applied', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final account = await store.createAccountFromSender(
        sender: 'Mellat',
        bankName: 'Mellat',
        clue: '1234567890',
        openingBalance: 23223814512,
        smsDateMillis: 1000,
      );
      // A tiny stated balance is suspicious (R-116): it must wait on
      // the Dashboard banner, never overwrite the stored balance.
      // Changed from Locket: 100 Toman is 1,000 Rial, below the
      // 10,000 Rial suspicious-balance maximum (was 100 Toman below
      // the 1,000 Toman maximum).
      final held = await store.reconcileBalanceToStated(
        account: account,
        sender: 'Mellat',
        body: 'مانده: ۱۰۰ تومان',
        smsDateMillis: 2000,
        statedBalance: 1000,
      );
      expect(held.balanceRial, 23223814512);
      final checks = await store.loadPendingBalanceChecks();
      expect(checks, hasLength(1));
      expect(checks.first.statedBalanceRial, 1000);
    });
  });
}
