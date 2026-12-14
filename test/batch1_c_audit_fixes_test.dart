// Batch 1 part C audit-fix regressions:
// 5. Bank detection/routing/discovery from the SMS body only —
//    a misleading sender is ignored.
// 8. Mixed-unit SMS fallback never multiplies a bare amount x10.
// 9. Deleting a property/deal/obligation clears transaction links.
// 13a. Reason edits fire the sync-upload trigger hook.
// 13b. Fee-parent matching checks direction and prior fees.
// 13c. Money edit fields preserve the Rial remainder untouched.
// 13d. needsReason fails closed without an install moment.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/reason_system.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/bank_detector.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';

LedgerDocument _doc({
  String id = 'tx1',
  int amountRial = -1000000,
  int when = 1700000000000,
  String accountId = 'acc1',
  String reasonKind = '',
  String relatedTransactionId = '',
  String propertyId = '',
  String dealId = '',
  String dueId = '',
}) {
  return LedgerDocument(
    id: id,
    accountId: accountId,
    kind: 'transaction',
    amountRial: amountRial,
    description: 'Bank SMS',
    createdAtMillis: when,
    smsDateMillis: when,
    reasonKind: reasonKind,
    relatedTransactionId: relatedTransactionId,
    propertyId: propertyId,
    dealId: dealId,
    dueId: dueId,
  );
}

void main() {
  group('5: bank from body only, never sender', () {
    const tejaratBody =
        '*بانک تجارت*\nحساب: 0000000009484\nبرداشت: 500,000 ریال\n'
        'مانده: 10,154,839 ریال';

    test('a misleading sender is ignored; the body decides', () {
      expect(detectBank('BankMellat', tejaratBody)?.englishName, 'Tejarat');
      expect(detectBank('300033', tejaratBody)?.englishName, 'Tejarat');
      expect(detectBank('Blu', tejaratBody)?.englishName, 'Tejarat');
    });

    test('a sender naming a bank cannot detect a bankless body', () {
      const body = 'برداشت 500,000\nمانده 10,000,000';
      expect(detectBank('BankMellat', body), isNull);
      expect(detectBank('300033', body), isNull);
    });

    test('Mellat bare format still detects from its body shape', () {
      const body =
          'حساب 0000003014\nبرداشت 1,250,000\nمانده 103,777,322\n03/05/29-18:31';
      expect(detectBank('BankMelli', body)?.englishName, 'Mellat');
    });

    test('routing ignores a spoofed sender and follows bank + clue', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final tejarat = await store.createAccountFromSender(
        sender: 'Tejarat',
        bankName: 'Tejarat',
        clue: '0000000009484',
        openingBalance: 10000000,
        smsDateMillis: 1000,
      );
      await store.createAccountFromSender(
        sender: 'BankMellat',
        bankName: 'Mellat',
        clue: '0000003014',
        openingBalance: 10000000,
        smsDateMillis: 1000,
      );
      final routed = await store.findAccountForSms(
        sender: 'BankMellat',
        body: tejaratBody,
      );
      expect(routed?.id, tejarat.id);
    });

    test('discovery identity carries no sender', () {
      expect(discoveryKey(bankName: 'Blu'), 'Blu|');
      expect(discoveryKey(bankName: 'Blu', clue: '1234'), 'Blu|1234');
      const bluBody = 'بلو\nبرداشت پول\n1,500,000 ریال از حساب شما پرید.\n'
          'موجودی: 20,000,000 ریال';
      final a = candidateFromMessage(
        SmsRecord(sender: 'Blu', body: bluBody, dateMillis: 1000),
      );
      final b = candidateFromMessage(
        SmsRecord(sender: '3000999', body: bluBody, dateMillis: 2000),
      );
      expect(a, isNotNull);
      expect(b?.key, a?.key);
    });
  });

  group('8: mixed-unit fallback', () {
    test('bare amount in a mixed-unit message is Rial, never x10', () {
      // Balance stated bare, a Toman fee line and a Rial line
      // elsewhere: the fallback used to call this Toman and
      // multiply the bare balance by 10.
      const body = 'بانک تجارت\nبرداشت 500,000\nکارمزد: 700 تومان\n'
          'مانده: 10,154,839\nمبلغ قبلی 1,000 ریال بود';
      expect(isRialDenominated(body), isTrue);
      expect(parseBalance(body), 10154839);
      expect(parseTransaction(body)?.amount, -500000);
    });

    test('pure Toman message still converts; no unit is Rial', () {
      expect(isRialDenominated('برداشت 500,000 تومان'), isFalse);
      expect(parseTransaction('برداشت 500,000 تومان')?.amount, -5000000);
      expect(isRialDenominated('برداشت 500,000'), isTrue);
      expect(parseTransaction('برداشت 500,000')?.amount, -500000);
    });

    test('unit immediately after the number wins over the message', () {
      const body = 'برداشت 500,000 تومان\nمانده: 10,000,000 ریال';
      expect(parseTransaction(body)?.amount, -5000000);
      expect(parseBalance(body), 10000000);
    });
  });

  group('9: deleting an entity clears transaction links', () {
    late MemoryLedgerBackend backend;
    late LedgerStore ledger;
    late Phase5Store phase5;

    setUp(() {
      backend = MemoryLedgerBackend();
      ledger = LedgerStore(backend: backend);
      phase5 = Phase5Store(backend);
    });

    test(
      'property, deal and obligation deletes leave no dangling link',
      () async {
        final file = PropertyFile(
          id: 'file1',
          code: '123456',
          type: 'land',
          purpose: 'sale',
          title: 'زمین',
          status: 'available',
          createdAtMillis: 1,
          updatedAtMillis: 1,
        );
        final deal = Deal(
          id: 'deal1',
          propertyId: 'file1',
          propertyCode: '123456',
          kind: 'sell',
          finalPriceRial: 1000000,
          totalCommissionRial: 100000,
          status: 'active',
        );
        final obligation = Obligation(
          id: 'obl1',
          kind: 'debt',
          title: 'بدهی',
          amountRial: 5000000,
          paidRial: 1000000,
          dueDateMillis: 1700000000000,
          settlements: [
            SettlementRecord(
              amountRial: 1000000,
              dateMillis: 1700000000000,
              transactionId: 'tx1',
            ),
          ],
        );
        await phase5.upsertProperty(file);
        await phase5.upsertDeal(deal);
        await phase5.upsertObligation(obligation);
        await ledger.saveDocuments([
          _doc(propertyId: 'file1', dealId: 'deal1', dueId: 'obl1'),
          _doc(id: 'tx2', propertyId: 'other', dealId: 'other', dueId: 'other'),
        ]);

        expect(await phase5.deleteProperty(file, 'test'), isTrue);
        var docs = await ledger.loadDocuments();
        expect(docs.first.propertyId, '');
        expect(docs.first.dealId, 'deal1');
        expect(docs.last.propertyId, 'other');

        expect(await phase5.deleteDeal(deal, 'test'), isTrue);
        docs = await ledger.loadDocuments();
        expect(docs.first.dealId, '');
        expect(docs.first.dueId, 'obl1');

        expect(await phase5.deleteObligation(obligation, 'test'), isTrue);
        docs = await ledger.loadDocuments();
        expect(docs.first.dueId, '');
        expect(docs.last.dueId, 'other');

        // Settlement derivation reads the links: the cleared
        // document no longer counts toward the obligation, so a
        // recompute (e.g. after a restore) starts from the manual
        // base only instead of resurrecting the deleted link.
        expect(transactionsForObligation(docs, 'obl1'), isEmpty);
        final recomputed = recomputeObligationFromLinks(obligation, docs);
        expect(recomputed.paidRial, 0);
        expect(recomputed.remainingRial, 5000000);
      },
    );
  });

  group('13a: reason edit triggers sync upload', () {
    tearDown(() => LedgerStore.onMetadataChanged = null);

    test('setDocumentReason/link/rejected fire the hook on save', () async {
      final ledger = LedgerStore(backend: MemoryLedgerBackend());
      await ledger.saveDocuments([_doc()]);
      var fired = 0;
      LedgerStore.onMetadataChanged = () => fired++;
      expect(await ledger.setDocumentReason('tx1', 'خرید روزانه'), isTrue);
      expect(fired, 1);
      expect(await ledger.setDocumentLink('tx1', dealId: 'deal1'), isTrue);
      expect(fired, 2);
      expect(await ledger.setDocumentRejected('tx1', true), isTrue);
      expect(fired, 3);
      // A failed edit (unknown document) triggers nothing.
      expect(await ledger.setDocumentReason('nope', 'x'), isFalse);
      expect(fired, 3);
    });
  });

  group('13b: fee-parent matching', () {
    final fee = _doc(id: 'fee', amountRial: -700, when: 1700000060000);

    test('a deposit is never the parent of a fee', () {
      final salary = _doc(id: 'salary', amountRial: 500000000);
      expect(feeParentCandidate(fee, [salary, fee]), isNull);
    });

    test('a prior fee is never the parent', () {
      final priorFee = _doc(
        id: 'priorFee',
        amountRial: -500000,
        reasonKind: ReasonKind.fee.id,
      );
      expect(feeParentCandidate(fee, [priorFee, fee]), isNull);
    });

    test('a parent that already has a fee child is skipped', () {
      final parent = _doc(id: 'parent', amountRial: -50000000);
      final firstFee = _doc(
        id: 'firstFee',
        amountRial: -700,
        when: 1700000030000,
        reasonKind: ReasonKind.fee.id,
        relatedTransactionId: 'parent',
      );
      expect(feeParentCandidate(fee, [parent, firstFee, fee]), isNull);
      // The same parent without the recorded fee child matches.
      expect(feeParentCandidate(fee, [parent, fee])?.id, 'parent');
    });
  });

  group('13c: money fields preserve the Rial remainder', () {
    test('unchanged detection ignores separators and digit script', () {
      expect(moneyFieldUnchanged('2177539', '2177539'), isTrue);
      expect(moneyFieldUnchanged('2,177,539', '2177539'), isTrue);
      expect(moneyFieldUnchanged('۲۱۷۷۵۳۹', '2177539'), isTrue);
      expect(moneyFieldUnchanged('2177540', '2177539'), isFalse);
      expect(moneyFieldUnchanged('', ''), isTrue);
      expect(moneyFieldUnchanged('', '2177539'), isFalse);
    });

    testWidgets('untouched field returns exact stored Rial', (tester) async {
      // Stored 21,775,398 Rial seeds the field as 2177539 Toman
      // (truncated). Re-saving untouched must keep 21,775,398,
      // not 21,775,390.
      final controller = TextEditingController(text: '2177539');
      int? untouched;
      int? edited;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              untouched = readTomanFieldPreserving(
                context,
                controller,
                seededText: '2177539',
                seededRial: 21775398,
              );
              controller.text = '2177540';
              edited = readTomanFieldPreserving(
                context,
                controller,
                seededText: '2177539',
                seededRial: 21775398,
              );
              return const SizedBox();
            },
          ),
        ),
      );
      expect(untouched, 21775398);
      expect(edited, 21775400);
    });
  });

  group('13d: install-moment fail-closed', () {
    test('needsReason is false while the install moment is unknown', () {
      final historical = _doc(when: 1000);
      expect(LedgerStore.needsReason(historical), isFalse);
      expect(
        LedgerStore.needsReason(historical, installMomentMillis: 2000),
        isFalse,
      );
      expect(
        LedgerStore.needsReason(historical, installMomentMillis: 500),
        isTrue,
      );
    });

    test('pendingReasonDocuments records the moment before counting', () async {
      final ledger = LedgerStore(backend: MemoryLedgerBackend());
      final queued = _doc(id: 'queued', when: 1000);
      await ledger.saveDocuments([queued]);
      await ledger.enqueuePendingReason('queued');
      // No install moment recorded yet: counting records it, but
      // the already-queued entry was judged new when its SMS
      // arrived, so the just-recorded moment must not
      // retroactively drop it.
      expect(
        (await ledger.pendingReasonDocuments()).map((d) => d.id),
        ['queued'],
      );
      final moment = await ledger.loadInstallMoment();
      expect(moment, 1000);
      // The queued entry stays pending on later counts too, and
      // a genuinely historical transaction (SMS before the
      // moment) queued later is filtered out.
      final historical = _doc(id: 'historical', when: 500);
      await ledger.saveDocuments([queued, historical]);
      await ledger.enqueuePendingReason('historical');
      expect(
        (await ledger.pendingReasonDocuments()).map((d) => d.id),
        ['queued'],
      );
    });
  });
}
