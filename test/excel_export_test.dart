// Excel export tests (old R-170, R-180, Phase 7).
//
// The builders produce real .xlsx bytes: a PK zip header, and the
// sheet XML contains the expected rows. Amounts are Toman,
// truncated toward zero — the same display rule as the screen.
import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/reports/excel_export.dart';

Deal _deal({
  required String id,
  required int totalCommission,
  required int received,
}) {
  return Deal(
    id: id,
    propertyId: 'prop-1',
    propertyCode: '123456',
    kind: 'sell',
    finalPriceRial: 100000000,
    totalCommissionRial: totalCommission,
    receipts: [
      if (received > 0)
        CommissionReceipt(
          id: 'rc-$id',
          amountRial: received,
          dateMillis: 1700000000000,
        ),
    ],
  );
}

/// The raw value of one decoded cell (TextCellValue/IntCellValue).
Object? _cell(List<List<Data?>> rows, int r, int c) {
  final value = rows[r][c]?.value;
  if (value is TextCellValue) return value.value.toString();
  if (value is IntCellValue) return value.value;
  return value;
}

void main() {
  test('commission export is a valid xlsx with per-deal rows', () {
    final bytes = buildCommissionExcel(
      deals: [
        _deal(id: 'd1', totalCommission: 100000000, received: 40000000),
        _deal(id: 'd2', totalCommission: 50000000, received: 0),
      ],
      periodLabel: 'test period',
    );
    expect(bytes[0], 0x50);
    expect(bytes[1], 0x4B);
    // Read it back with the excel package: the round-trip must
    // keep the rows and the truncated Toman values.
    final read = Excel.decodeBytes(bytes);
    final rows = read.tables['Commissions']!.rows;
    // Title row, units row, header row, 2 deal rows, 1 total row.
    expect(rows.length, 6);
    expect(_cell(rows, 3, 0), '123456');
    // 100000000 Rial -> 10000000 Toman.
    expect(_cell(rows, 3, 3), 10000000);
    expect(_cell(rows, 3, 4), 4000000);
    expect(_cell(rows, 3, 5), 6000000);
    expect(_cell(rows, 5, 3), 15000000);
    expect(_cell(rows, 5, 4), 4000000);
    expect(_cell(rows, 5, 5), 11000000);
    // The raw zip carries the same values: strings live in the
    // shared-strings part, numbers in the sheet XML.
    final archive = ZipDecoder().decodeBytes(bytes);
    final shared = archive.findFile('xl/sharedStrings.xml');
    expect(shared, isNotNull);
    expect(utf8.decode(shared!.content as List<int>), contains('123456'));
  });

  test('commission Toman values truncate toward zero, never round', () {
    final bytes = buildCommissionExcel(
      deals: [_deal(id: 'd9', totalCommission: 10000005, received: 0)],
      periodLabel: 'truncation',
    );
    final read = Excel.decodeBytes(bytes);
    final rows = read.tables['Commissions']!.rows;
    // 10000005 Rial is 1000000.5 Toman: the file must say
    // 1000000, never 1000001.
    expect(_cell(rows, 3, 3), 1000000);
  });

  test('cash-flow export filters to the period and excludes transfers', () {
    final start = DateTime(2026, 1, 1).millisecondsSinceEpoch;
    final end = DateTime(2026, 2, 1).millisecondsSinceEpoch;
    final entries = [
      JournalEntry.income(
        id: 'j1',
        dateMillis: DateTime(2026, 1, 10).millisecondsSinceEpoch,
        description: 'sale',
        amountRial: 20000000,
        toAccount: 'bank',
      ),
      JournalEntry.expense(
        id: 'j2',
        dateMillis: DateTime(2026, 1, 11).millisecondsSinceEpoch,
        description: 'rent',
        amountRial: 5000000,
        fromAccount: 'bank',
      ),
      JournalEntry.transfer(
        id: 'j3',
        dateMillis: DateTime(2026, 1, 12).millisecondsSinceEpoch,
        description: 'move',
        amountRial: 99999999,
        fromAccount: 'a',
        toAccount: 'b',
      ),
      JournalEntry.income(
        id: 'j4',
        dateMillis: DateTime(2026, 3, 5).millisecondsSinceEpoch,
        description: 'outside',
        amountRial: 70000000,
        toAccount: 'bank',
      ),
    ];
    final bytes = buildCashFlowExcel(
      entries: entries,
      startMillis: start,
      endMillis: end,
      periodLabel: 'Jan 2026',
    );
    final read = Excel.decodeBytes(bytes);
    final rows = read.tables['Cash flow']!.rows;
    // Title, units, header, 3 in-period rows, 3 total rows.
    expect(rows.length, 9);
    expect(_cell(rows, 3, 2), 'sale');
    expect(_cell(rows, 4, 2), 'rent');
    expect(_cell(rows, 5, 2), 'move');
    // Totals: income 2000000, expense 500000, net 1500000 Toman.
    // The transfer (9999999 Toman) must not appear in the totals.
    expect(_cell(rows, 6, 3), 2000000);
    expect(_cell(rows, 7, 3), 500000);
    expect(_cell(rows, 8, 3), 1500000);
  });

  test('dues export lists open dues first, soonest first', () {
    final obligations = [
      Obligation(
        id: 'o1',
        kind: 'cheque',
        title: 'later',
        amountRial: 10000000,
        dueDateMillis: DateTime(2026, 5, 1).millisecondsSinceEpoch,
      ),
      Obligation(
        id: 'o2',
        kind: 'debt',
        title: 'sooner',
        amountRial: 30000000,
        paidRial: 10000000,
        dueDateMillis: DateTime(2026, 2, 1).millisecondsSinceEpoch,
      ),
      Obligation(
        id: 'o3',
        kind: 'installment',
        title: 'settled one',
        amountRial: 20000000,
        paidRial: 20000000,
        dueDateMillis: DateTime(2026, 1, 1).millisecondsSinceEpoch,
        status: 'settled',
      ),
    ];
    final bytes = buildDuesExcel(
      obligations: obligations,
      periodLabel: 'today',
    );
    final read = Excel.decodeBytes(bytes);
    final rows = read.tables['Dues']!.rows;
    expect(_cell(rows, 3, 0), 'sooner');
    expect(_cell(rows, 3, 5), 2000000);
    expect(_cell(rows, 4, 0), 'later');
    expect(_cell(rows, 5, 0), 'settled one');
  });
}
