// R-366 regression: Mellat SMS stopped applying (owner
// 2026-12-15 «این حسابم آپدیت نمیشه. قبلا میشد»).
//
// The real Mellat bare format puts NO space between the label
// and the number. The body-only bare-format fallback required
// whitespace, so detectBank returned null and the SMS was
// ignored entirely — sender-based detection had masked this
// until the sender branch was removed. Other banks (naming
// themselves in the body) kept applying the same day.
//
// Fixtures keep the screenshot's exact shape, amounts, balances
// and date lines; the account digits are synthetic (same
// 10-digit SMS form vs 11-digit stored form), never the
// owner's real number.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/bank_detector.dart';
import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:paradise/sms/sms_sweep.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SMS-stated account number (10 digits) vs the stored number
/// (11 digits, one extra repeated digit — the identity
/// mismatch visible in the owner's screenshot).
const String _smsAccount = '1555543333';
const String _storedAccount = '15555543333';

/// The two missed withdrawals, exact screenshot shape/amounts:
/// no space after حساب/برداشت/مانده, rials, no unit word.
const String _missed1 =
    'حساب$_smsAccount\nبرداشت12,500,000\nمانده10,907,855,550\n05/09/24-16:18';
const String _missed2 =
    'حساب$_smsAccount\nبرداشت3,900,000\nمانده10,903,955,550\n05/09/24-16:30';

/// Balance before the missed pair (the last applied statement).
const int _balanceBefore = 10920355550;
const int _balanceAfter = 10903955550;

const int _t0 = 1765800000000;

SmsRecord _sms(String body, int dateMillis) =>
    SmsRecord(sender: '300033', body: body, dateMillis: dateMillis);

class _MemoryCheckpointStore implements SmsCheckpointStore {
  _MemoryCheckpointStore(this.checkpoint);

  SmsCheckpoint checkpoint;

  @override
  Future<SmsCheckpoint> load() async => checkpoint;

  @override
  Future<void> save(SmsCheckpoint value) async {
    checkpoint = value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LedgerStore ledger;
  late AccountDiscoveryStore discovery;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ledger = LedgerStore(backend: MemoryLedgerBackend());
    discovery = AccountDiscoveryStore();
  });

  group('Mellat bare-format detection (R-366)', () {
    test('no-space format detects Mellat from the body alone', () {
      expect(detectBank('', _missed1)?.englishName, 'Mellat');
      expect(detectBank('', _missed2)?.englishName, 'Mellat');
      // A misleading sender changes nothing.
      expect(detectBank('Blu', _missed1)?.englishName, 'Mellat');
    });

    test('spaced and colon variants still detect', () {
      expect(
        detectBank(
          '',
          'حساب $_smsAccount\nبرداشت 12,500,000\nمانده 10,907,855,550\n05/09/24-16:18',
        )?.englishName,
        'Mellat',
      );
      expect(
        detectBank(
          '',
          'حساب:$_smsAccount\nبرداشت:12,500,000\nمانده:10,907,855,550\n05/09/24-16:18',
        )?.englishName,
        'Mellat',
      );
    });

    test('Persian digits with no space detect too', () {
      expect(
        detectBank(
          '',
          'حساب۱۵۵۵۵۴۳۳۳۳\nبرداشت۱۲,۵۰۰,۰۰۰\nمانده۱۰,۹۰۷,۸۵۵,۵۵۰\n05/09/24-16:18',
        )?.englishName,
        'Mellat',
      );
    });

    test('amount, balance and clue parse from the no-space body', () {
      expect(parseTransaction(_missed1)?.amount, -12500000);
      expect(parseBalance(_missed1), 10907855550);
      expect(extractAccountClues(_missed1), [_smsAccount]);
      expect(isOtpOrAd(_missed1), isFalse);
      expect(candidateFromMessage(_sms(_missed1, _t0)), isNotNull);
    });
  });

  group('applying the missed pair (R-366)', () {
    Future<void> seedMellat({required String storedNumber}) async {
      final account = await ledger.createAccountFromSender(
        sender: '300033',
        bankName: 'Mellat',
        clue: storedNumber,
        accountNumber: storedNumber,
        openingBalance: _balanceBefore,
        smsDateMillis: _t0 - 86400000,
      );
      expect(account.balanceRial, _balanceBefore);
      // Installed long before the missed pair: both are new
      // transactions that ask for a reason, never historical.
      await ledger.recordInstallMomentIfAbsent(
        nowMillis: _t0 - 86400000,
      );
    }

    test(
        'stored number differs from SMS number: balance chain '
        'routes, books once, heals the clue', () async {
      await seedMellat(storedNumber: _storedAccount);

      final first = await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: _sms(_missed1, _t0),
      );
      expect(first.outcome, SmsApplyOutcome.applied);
      final second = await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: _sms(_missed2, _t0 + 720000),
      );
      expect(second.outcome, SmsApplyOutcome.applied);

      final accounts = await ledger.loadAccounts();
      expect(accounts, hasLength(1));
      expect(accounts.single.balanceRial, _balanceAfter);
      // Routing clue repaired to the number the bank states;
      // the stored full number is left untouched.
      expect(accounts.single.accountClue, _smsAccount);
      expect(accounts.single.accountNumber, _storedAccount);

      final documents = await ledger.loadDocuments();
      final transactions =
          documents.where((d) => d.kind == 'transaction').toList();
      expect(transactions, hasLength(2));
      expect(
        transactions.map((d) => d.amountRial),
        containsAll(<int>[-12500000, -3900000]),
      );
      // Both ask for a reason.
      expect(await ledger.loadPendingReasons(), hasLength(2));
      // No candidate was created for the existing account.
      expect(await discovery.load(), isEmpty);

      // Re-scan of the same pair books nothing twice.
      await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: _sms(_missed1, _t0),
      );
      await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: _sms(_missed2, _t0 + 720000),
      );
      final after = await ledger.loadDocuments();
      expect(after.where((d) => d.kind == 'transaction'), hasLength(2));
      expect((await ledger.loadAccounts()).single.balanceRial, _balanceAfter);
    });

    test('exact stored identity books normally', () async {
      await seedMellat(storedNumber: _smsAccount);
      final result = await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: _sms(_missed1, _t0),
      );
      expect(result.outcome, SmsApplyOutcome.applied);
      expect(
        (await ledger.loadAccounts()).single.balanceRial,
        _balanceBefore - 12500000,
      );
    });

    test('broken balance chain never guesses: candidate held', () async {
      await seedMellat(storedNumber: _storedAccount);
      // Same shape, but the stated balance does not continue
      // this account's chain — a different real account.
      const other =
          'حساب$_smsAccount\nبرداشت12,500,000\nمانده9,000,000,000\n05/09/24-16:18';
      final result = await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: _sms(other, _t0),
      );
      expect(result.outcome, SmsApplyOutcome.discovered);
      expect(
        (await ledger.loadAccounts()).single.balanceRial,
        _balanceBefore,
      );
    });

    test('two same-bank accounts: chain heal never fires', () async {
      await seedMellat(storedNumber: _storedAccount);
      await ledger.createAccountFromSender(
        sender: '300033',
        bankName: 'Mellat',
        clue: '2999987777',
        accountNumber: '2999987777',
        openingBalance: 5000000,
        smsDateMillis: _t0 - 86400000,
      );
      final result = await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: _sms(_missed1, _t0),
      );
      expect(result.outcome, SmsApplyOutcome.discovered);
    });
  });

  group('parser-version recheck self-heal (R-366)', () {
    test(
        'checkpoint past the missed SMS re-delivers them once '
        'after the detector fix, then never again', () async {
      final inbox = [
        _sms(_missed2, _t0 + 720000),
        _sms(_missed1, _t0),
        _sms('old message', _t0 - 40 * 24 * 60 * 60 * 1000),
      ];
      Future<List<SmsRecord>> readPage({
        required int limit,
        int? beforeDateMillis,
      }) async {
        final rows = inbox
            .where(
              (m) =>
                  beforeDateMillis == null || m.dateMillis <= beforeDateMillis,
            )
            .toList()
          ..sort((a, b) => b.dateMillis.compareTo(a.dateMillis));
        return rows.take(limit).toList();
      }

      // Checkpoint already past both missed SMS, written by the
      // old detector (parserVersion 0).
      final store = _MemoryCheckpointStore(
        const SmsCheckpoint(
          lastScannedMaxDateMillis: _t0 + 3600000,
          processedCount: 10,
        ),
      );
      final sweep = SmsSweep(readPage: readPage, store: store);
      final delivered = <SmsRecord>[];
      await sweep.run(apply: (messages) async {
        delivered.addAll(messages);
      });
      expect(
        delivered.map((m) => m.body),
        containsAll(<String>[_missed1, _missed2]),
      );
      // Older than the 30-day recheck window: not re-delivered.
      expect(delivered.map((m) => m.body), isNot(contains('old message')));
      expect(
        store.checkpoint.parserVersion,
        SmsSweep.currentParserVersion,
      );

      // Next sweep: version current, only the 60s overlap.
      delivered.clear();
      await sweep.run(apply: (messages) async {
        delivered.addAll(messages);
      });
      expect(delivered, isEmpty);
    });
  });
}
