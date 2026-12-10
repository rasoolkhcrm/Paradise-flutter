/// Paged, checkpoint-driven inbox sweep (R-123).
///
/// Before this sweep, every open re-read the whole inbox capped at
/// 500 messages, so anything past the newest 500 was never seen.
/// The sweep instead reads the inbox newest-first in pages of
/// [pageSize] until it reaches the stored checkpoint (a page whose
/// oldest message is at or before it) or the inbox ends (a short
/// page), and returns only the messages newer than the checkpoint.
/// The checkpoint then advances to the newest date scanned, so the
/// next open does not re-read messages it already processed.
///
/// The ledger's SMS-hash dedupe and its lastSmsDateMillis guard
/// stay in place underneath: a message the sweep hands over twice
/// is still applied once.
library;

import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_models.dart';

class SmsSweep {
  SmsSweep({
    required this.readPage,
    required this.store,
    this.pageSize = 500,
    this.maxPages = 100,
  });

  /// Reads one inbox page, newest first. [beforeDateMillis] caps
  /// the page to messages at or before that date; null reads from
  /// the newest message. In production this is SmsService.readInbox.
  final Future<List<SmsRecord>> Function({
    required int limit,
    int? beforeDateMillis,
  }) readPage;

  final SmsCheckpointStore store;

  /// Messages per page; 500 matches the native read bound.
  final int pageSize;

  /// Hard bound on pages per run, so a pathological inbox cannot
  /// loop forever (100 pages is 50,000 messages).
  final int maxPages;

  /// Runs the sweep and returns the messages newer than the stored
  /// checkpoint, in scan order (newest first). Callers sort oldest
  /// first before applying, as before. Never throws: a failed page
  /// read ends the sweep early and the checkpoint is saved for
  /// what was scanned, so the next open resumes from there.
  Future<List<SmsRecord>> run() async {
    final checkpoint = await store.load();
    final fresh = <SmsRecord>[];
    final seen = <String>{};
    var maxDate = checkpoint.lastScannedMaxDateMillis;
    var processed = 0;
    int? before;
    for (var page = 0; page < maxPages; page++) {
      List<SmsRecord> rows;
      try {
        rows = await readPage(
          limit: pageSize,
          beforeDateMillis: before,
        );
      } catch (_) {
        break;
      }
      if (rows.isEmpty) {
        break;
      }
      var newInPage = 0;
      var oldest = rows.first.dateMillis;
      for (final message in rows) {
        if (message.dateMillis < oldest) {
          oldest = message.dateMillis;
        }
        // Paging uses `date <= before`, so a page boundary that
        // cuts through messages sharing one millisecond re-reads
        // the boundary messages; the seen set skips them here
        // instead of handing them over twice.
        if (!seen.add(_identity(message))) {
          continue;
        }
        newInPage++;
        if (message.dateMillis > maxDate) {
          maxDate = message.dateMillis;
        }
        if (message.dateMillis > checkpoint.lastScannedMaxDateMillis) {
          fresh.add(message);
          processed++;
        }
      }
      if (rows.length < pageSize) {
        break; // Inbox end: no more pages.
      }
      if (newInPage == 0) {
        // Only boundary duplicates were left; paging cannot
        // advance past a same-millisecond block this way.
        break;
      }
      if (oldest <= checkpoint.lastScannedMaxDateMillis) {
        break; // Reached already-scanned territory.
      }
      before = oldest;
    }
    await store.save(
      SmsCheckpoint(
        lastScannedMaxDateMillis: maxDate,
        processedCount: checkpoint.processedCount + processed,
      ),
    );
    return fresh;
  }

  static String _identity(SmsRecord message) =>
      '${message.sender}\n${message.dateMillis}\n${message.body}';
}
