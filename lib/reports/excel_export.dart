// Excel export for the three reports (old R-170, R-180).
//
// Each report exports to a real .xlsx file through the `excel`
// package (no native code, works on Android and Windows). The
// export button lives inside each report on the Reports page
// (old R-180), and the file is saved under the user-data
// directory's `exports/` folder (R-027: outside the app folder,
// so a portable update never wipes it).
//
// Amounts are written in Toman, truncated toward zero — the same
// display rule as the screen (binding money rule) — with a header
// row saying so; the Rial source values are never rounded into
// the file. Dates are Jalali text, as on screen.
library;

import 'dart:io';

import 'package:excel/excel.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/storage/paradise_paths.dart';
import 'package:paradise/ui/paradise_format.dart';

/// Jalali date text for a millis timestamp, as on screen.
String _jalali(int millis) => formatJalaliDateMillis(millis);

/// Toman for a Rial amount, truncated toward zero (the display
/// rule). The Excel file carries Toman, like the screen.
int _toman(int rial) => rial ~/ 10;

/// One sheet with a title row, a units row and a header row.
Sheet _sheet(Excel excel, String name, List<String> headers) {
  final sheet = excel[name];
  // createExcel() ships an empty default 'Sheet1'; drop it so the
  // file holds only the report sheet.
  try {
    excel.delete('Sheet1');
  } catch (_) {
    // Already gone; the report sheet is what matters.
  }
  sheet.appendRow([TextCellValue(name)]);
  sheet.appendRow([TextCellValue('مبالغ به تومان (بدون گرد کردن)')]);
  sheet.appendRow(headers.map(TextCellValue.new).toList());
  return sheet;
}

List<int> _encode(Excel excel) {
  final bytes = excel.encode();
  if (bytes == null) {
    throw StateError('Excel encoding failed');
  }
  return bytes;
}

/// Commissions report (old R-170): received vs remaining, per deal
/// and in total. Commissions are cumulative over all deals, not
/// limited to the selected period — the same as the on-screen
/// report.
List<int> buildCommissionExcel({
  required List<Deal> deals,
  required String periodLabel,
}) {
  final excel = Excel.createExcel();
  final sheet = _sheet(excel, 'Commissions', [
    'File code',
    'Kind',
    'Final price (Toman)',
    'Total commission (Toman)',
    'Received (Toman)',
    'Remaining (Toman)',
    'Status',
    // Appended (audit F-28): over-receipt is a visible credit,
    // never folded into the total; paid-out commission is its
    // own column, never a receipt.
    'Over-received (Toman)',
    'Paid out (Toman)',
  ]);
  var total = 0;
  var received = 0;
  var remaining = 0;
  var overReceived = 0;
  var paidOut = 0;
  for (final deal in deals) {
    total += deal.totalCommissionRial;
    received += deal.receivedCommissionRial;
    remaining += deal.remainingCommissionRial;
    overReceived += deal.overReceivedCommissionRial;
    paidOut += deal.paidCommissionRial;
    sheet.appendRow([
      TextCellValue(deal.propertyCode),
      TextCellValue(deal.kind),
      IntCellValue(_toman(deal.finalPriceRial)),
      IntCellValue(_toman(deal.totalCommissionRial)),
      IntCellValue(_toman(deal.receivedCommissionRial)),
      IntCellValue(_toman(deal.remainingCommissionRial)),
      TextCellValue(deal.status),
      IntCellValue(_toman(deal.overReceivedCommissionRial)),
      IntCellValue(_toman(deal.paidCommissionRial)),
    ]);
  }
  sheet.appendRow([
    TextCellValue('Total ($periodLabel)'),
    TextCellValue(''),
    TextCellValue(''),
    IntCellValue(_toman(total)),
    IntCellValue(_toman(received)),
    IntCellValue(_toman(remaining)),
    TextCellValue(''),
    IntCellValue(_toman(overReceived)),
    IntCellValue(_toman(paidOut)),
  ]);
  return _encode(excel);
}

/// Cash-flow report (old R-170): one row per journal entry in the
/// period, plus income / expense / net totals. Transfers between
/// the owner's own accounts are excluded from income and expense
/// (old R-010).
List<int> buildCashFlowExcel({
  required List<JournalEntry> entries,
  required int startMillis,
  required int endMillis,
  required String periodLabel,
}) {
  final excel = Excel.createExcel();
  final sheet = _sheet(excel, 'Cash flow', [
    'Date (Jalali)',
    'Kind',
    'Description',
    'Amount (Toman)',
  ]);
  final flow = cashFlowReport(entries, startMillis, endMillis);
  final inRange = entries
      .where(
        (e) => e.dateMillis >= startMillis && e.dateMillis < endMillis,
      )
      .toList()
    ..sort((a, b) => a.dateMillis.compareTo(b.dateMillis));
  for (final entry in inRange) {
    // Signed rows (audit F-09): income positive, expense
    // negative, own-account transfer zero — the Amount column
    // sums to the Net row instead of counting transfers as
    // positive money.
    final amount = entry.kind == 'income'
        ? entry.totalCredits
        : entry.kind == 'expense'
            ? -entry.totalDebits
            : 0;
    sheet.appendRow([
      TextCellValue(_jalali(entry.dateMillis)),
      TextCellValue(entry.kind),
      TextCellValue(entry.description),
      IntCellValue(_toman(amount)),
    ]);
  }
  sheet.appendRow([
    TextCellValue('Income ($periodLabel)'),
    TextCellValue(''),
    TextCellValue(''),
    IntCellValue(_toman(flow.incomeRial)),
  ]);
  sheet.appendRow([
    TextCellValue('Expense ($periodLabel)'),
    TextCellValue(''),
    TextCellValue(''),
    IntCellValue(_toman(flow.expenseRial)),
  ]);
  sheet.appendRow([
    TextCellValue('Net ($periodLabel)'),
    TextCellValue(''),
    TextCellValue(''),
    IntCellValue(_toman(flow.netRial)),
  ]);
  return _encode(excel);
}

/// Dues report (old R-170): one row per open due, soonest first,
/// with the remaining amount. Settled dues are listed after the
/// open ones so the file is a complete record.
List<int> buildDuesExcel({
  required List<Obligation> obligations,
  required String periodLabel,
}) {
  final excel = Excel.createExcel();
  final sheet = _sheet(excel, 'Dues', [
    'Title',
    'Kind',
    'Due date (Jalali)',
    'Amount (Toman)',
    'Paid (Toman)',
    'Remaining (Toman)',
    'Status',
    // Appended (audit F-28): overpayment credit.
    'Overpaid (Toman)',
  ]);
  final open = obligations.where((o) => !o.isSettled).toList()
    ..sort((a, b) => a.dueDateMillis.compareTo(b.dueDateMillis));
  final settled = obligations.where((o) => o.isSettled).toList()
    ..sort((a, b) => a.dueDateMillis.compareTo(b.dueDateMillis));
  for (final due in [...open, ...settled]) {
    sheet.appendRow([
      TextCellValue(due.title),
      TextCellValue(due.kind),
      TextCellValue(_jalali(due.dueDateMillis)),
      IntCellValue(_toman(due.amountRial)),
      IntCellValue(_toman(due.paidRial)),
      IntCellValue(_toman(due.remainingRial)),
      TextCellValue(due.status),
      IntCellValue(_toman(due.overpaidRial)),
    ]);
  }
  sheet.appendRow([
    TextCellValue('Open dues ($periodLabel): ${open.length}'),
    TextCellValue(''),
    TextCellValue(''),
    TextCellValue(''),
    TextCellValue(''),
    TextCellValue(''),
    TextCellValue(''),
    TextCellValue(''),
  ]);
  return _encode(excel);
}

/// Saves report bytes under `<user data>/exports/<fileName>` and
/// returns the file. The folder is created when missing.
Future<File> saveReportExcel({
  required String fileName,
  required List<int> bytes,
}) async {
  final dir = await paradiseDataDirectory();
  final exports = Directory(
    '${dir.path}${Platform.pathSeparator}exports',
  );
  await exports.create(recursive: true);
  final file = File('${exports.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}
