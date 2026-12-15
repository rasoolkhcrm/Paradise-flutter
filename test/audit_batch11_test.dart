// Audit batch 11 (F-21 + Low) regression tests: PIN record
// bounds, lockout persistence failure, share fragment URLs,
// autostart re-ask validity, receivable partial suggestion and
// property-status-aware exact matches.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/reason_system.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/sync/share_links.dart';

class _Store implements PinStore {
  String? raw;
  bool failWrites = false;

  @override
  Future<String?> readRecord() async => raw;

  @override
  Future<bool> writeRecord(String json) async {
    if (failWrites) return false;
    raw = json;
    return true;
  }

  @override
  Future<bool> deleteRecord() async {
    raw = null;
    return true;
  }
}

Map<String, dynamic> _recordJson({Object? iterations = 100000}) => {
      'version': pinRecordVersion,
      'saltHex': 'a' * 32,
      'hashHex': 'b' * 64,
      'iterations': iterations,
      'pinLength': 4,
    };

LedgerDocument _doc({int amountRial = -10000000, int when = 1700000000000}) {
  return LedgerDocument(
    id: 'tx1',
    accountId: 'acc1',
    kind: 'transaction',
    amountRial: amountRial,
    description: 'Bank SMS',
    createdAtMillis: when,
    smsDateMillis: when,
  );
}

void main() {
  group('PIN record bounds (Low)', () {
    test('iterations 1 and 1e9 are corrupt, never verified', () {
      expect(
        () => PinRecord.fromJson(_recordJson(iterations: 1)),
        throwsFormatException,
      );
      expect(
        () => PinRecord.fromJson(_recordJson(iterations: 1000000000)),
        throwsFormatException,
      );
      expect(
        () => PinRecord.fromJson(_recordJson(iterations: '100000')),
        throwsFormatException,
      );
    });

    test('non-hex or wrong-length salt/hash is corrupt at load', () {
      final badSalt = _recordJson()..['saltHex'] = 'z' * 32;
      expect(() => PinRecord.fromJson(badSalt), throwsFormatException);
      final shortHash = _recordJson()..['hashHex'] = 'b' * 32;
      expect(() => PinRecord.fromJson(shortHash), throwsFormatException);
      final badLength = _recordJson()..['pinLength'] = 12;
      expect(() => PinRecord.fromJson(badLength), throwsFormatException);
    });

    test('a sane legacy/current record still parses', () {
      final record = PinRecord.fromJson(_recordJson());
      expect(record.iterations, 100000);
    });

    test('corrupt stored record routes to corrupt status', () async {
      final store = _Store()..raw = jsonEncode(_recordJson(iterations: 1));
      final auth = PinAuth(store: store);
      expect(await auth.status, PinStatus.corrupt);
    });
  });

  group('PIN lockout persistence failure (Low)', () {
    test('lockout still engages when writes keep failing', () async {
      final store = _Store();
      final auth = PinAuth(store: store, iterations: 100);
      await auth.setPin('1234', '1234');
      store.failWrites = true;
      PinCheck? last;
      for (var i = 0; i < 5; i++) {
        last = await auth.verify('9999');
      }
      expect(last!.result, PinVerifyResult.locked);
      // And the correct PIN is refused while locked.
      final during = await auth.verify('1234');
      expect(during.result, PinVerifyResult.locked);
    });
  });

  group('share fragment URLs (Low)', () {
    test('new links carry the token in the fragment', () {
      expect(
        ShareLinkService.publicUrlForToken('abc123'),
        'https://rasoolkhcrm.github.io/Paradise-flutter/share/#token=abc123',
      );
    });

    test('cached query URLs are rewritten to fragment form', () {
      expect(
        ShareLinkService.fragmentUrl(
          'https://rasoolkhcrm.github.io/Paradise-flutter/share/?token=abc123',
          'abc123',
        ),
        'https://rasoolkhcrm.github.io/Paradise-flutter/share/#token=abc123',
      );
      expect(
        ShareLinkService.fragmentUrl(
          'https://x.supabase.co/functions/v1/public-share?token=abc123',
          'abc123',
        ),
        'https://rasoolkhcrm.github.io/Paradise-flutter/share/#token=abc123',
      );
    });
  });

  group('autostart confirmation re-ask (Low)', () {
    final now = DateTime(2026, 12, 15);

    test('fresh confirmation is valid, 180+ days is re-asked', () {
      expect(
        autoStartConfirmationValid(
          confirmed: true,
          confirmedAtMillis: now.millisecondsSinceEpoch,
          nowMillis: now.millisecondsSinceEpoch,
        ),
        isTrue,
      );
      final old = now.subtract(const Duration(days: 181));
      expect(
        autoStartConfirmationValid(
          confirmed: true,
          confirmedAtMillis: old.millisecondsSinceEpoch,
          nowMillis: now.millisecondsSinceEpoch,
        ),
        isFalse,
      );
    });

    test('legacy confirmation without timestamp still counts', () {
      expect(
        autoStartConfirmationValid(
          confirmed: true,
          confirmedAtMillis: null,
          nowMillis: now.millisecondsSinceEpoch,
        ),
        isTrue,
      );
      expect(
        autoStartConfirmationValid(
          confirmed: false,
          confirmedAtMillis: now.millisecondsSinceEpoch,
          nowMillis: now.millisecondsSinceEpoch,
        ),
        isFalse,
      );
    });
  });

  group('reason system (Low)', () {
    test('overdue receivable suggests partial settlement', () {
      final obligation = Obligation(
        id: 'rec1',
        kind: 'debt',
        direction: 'receivable',
        title: 'طلب از رضا',
        amountRial: 100000000,
        paidRial: 0,
        dueDateMillis: 1699000000000, // before the transaction
        personName: 'رضا',
      );
      final doc = _doc(amountRial: 30000000);
      final options = reasonOptionsFor(doc, obligations: [obligation]);
      final match = options.where((o) => o.obligationId == 'rec1');
      expect(match, isNotEmpty);
      expect(match.first.suggested, isTrue);
    });

    test('exact rent match is not suggested for a sold property', () {
      final sold = PropertyFile(
        id: 'file1',
        code: '123456',
        type: 'apartment',
        purpose: 'rent',
        title: 'آپارتمان',
        status: 'sold',
        totalPriceRial: 100000000000,
        monthlyRentRial: 200000000,
        rentDepositRial: 5000000000,
        createdAtMillis: 1,
        updatedAtMillis: 1,
      );
      final doc = _doc(amountRial: 200000000);
      final options = reasonOptionsFor(doc, properties: [sold]);
      expect(
        options.where((o) => o.propertyId == 'file1' && o.suggested),
        isEmpty,
      );
    });

    test('archived property exact match is never suggested', () {
      final archived = PropertyFile(
        id: 'file2',
        code: '654321',
        type: 'land',
        purpose: 'sale',
        title: 'زمین',
        status: 'archived',
        totalPriceRial: 500000000,
        monthlyRentRial: 0,
        rentDepositRial: 0,
        createdAtMillis: 1,
        updatedAtMillis: 1,
      );
      final doc = _doc(amountRial: 500000000);
      final options = reasonOptionsFor(doc, properties: [archived]);
      expect(
        options.where((o) => o.propertyId == 'file2' && o.suggested),
        isEmpty,
      );
    });
  });
}
