/// Paged, checkpoint-driven inbox sweep (R-123, audit F-03).
///
/// Before this sweep, every open re-read the whole inbox capped at
/// 500 messages, so anything past the newest 500 was never seen.
/// The sweep instead reads the inbox newest-first in pages of
/// [SmsSweep.pageSize] until it reaches already-covered territory
/// or the inbox ends, and hands the caller every message in the
/// uncovered range plus a small overlap window behind the
/// checkpoint.
///
/// Checkpoint-after-apply (audit F-03): the checkpoint advances
/// ONLY after the caller's apply callback has completed for the
/// whole batch AND the scan provably covered everything newer
/// than the old checkpoint. A kill, crash or apply failure
/// between reading and applying therefore loses nothing: the
/// checkpoint still points at the old date and the next sweep
/// re-delivers the same messages, which the ledger's SMS-hash
/// dedupe and deterministic document ids apply exactly once. A
/// mid-sweep page failure (or the [SmsSweep.maxPages] bound, or a
/// same-millisecond block too large to page past) makes the scan
/// incomplete: the messages already read are still applied, but
/// the checkpoint does NOT advance, so the unread older pages are
/// never skipped.
///
/// Same-millisecond boundary: a message timestamped exactly at
/// the checkpoint — or up to [SmsSweep.overlapMillis] before it,
/// e.g. delivered late with an earlier timestamp — is re-delivered
/// on every sweep until the checkpoint moves past the window.
/// Dedupe makes that re-delivery a no-op for messages already
/// applied, and a same-millisecond arrival the live listener
/// missed is still caught.
library;

import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_models.dart';

class SmsSweep {
  SmsSweep({
    required this.readPage,
    required this.store,
    this.pageSize = 500,
    this.maxPages = 100,
    this.overlapMillis = defaultOverlapMillis,
  });

  /// How far behind the checkpoint each sweep re-reads (audit
  /// F-03). One minute covers a same-millisecond arrival and a
  /// late-delivered message timestamped slightly before the
  /// checkpoint; the ledger dedupe absorbs the re-delivery.
  static const int defaultOverlapMillis = 60 * 1000;

  /// Detector/parser version (R-366). Bump whenever a detector
  /// or parser fix could make previously-ignored SMS bookable:
  /// the first sweep after the upgrade re-reads
  /// [parserRecheckMillis] behind the checkpoint once, so SMS
  /// the old detector ignored (checkpoint already past them,
  /// e.g. Mellat's no-space bare format) are re-delivered and
  /// book exactly once through the ledger dedupe/stale guard.
  /// Version 1 = the R-366 Mellat no-space fix.
  static const int currentParserVersion = 1;

  /// How far behind the checkpoint a parser-version recheck
  /// re-reads: 30 days covers a detector bug noticed weeks
  /// after it shipped, bounded by the paging limits.
  static const int parserRecheckMillis = 30 * 24 * 60 * 60 * 1000;

  /// Reads one inbox page, newest first. [beforeDateMillis] caps
  /// the page to messages at or before that date; null reads from
  /// the newest message. In production this is SmsService.readInbox.
  /// A failed read must THROW (not return an empty page): an empty
  /// page means "inbox exhausted", a throw means "coverage
  /// unknown", and only the former may advance the checkpoint.
  final Future<List<SmsRecord>> Function({
    required int limit,
    int? beforeDateMillis,
  }) readPage;

  final SmsCheckpointStore store;

  /// Messages per page; 500 matches the native read bound.
  final int pageSize;

  /// Hard bound on pages per run, so a pathological inbox cannot
  /// loop forever (100 pages is 50,000 messages). Hitting the
  /// bound without reaching covered territory is an incomplete
  /// scan: nothing is skipped, the checkpoint simply stays put.
  final int maxPages;

  /// Re-delivery window behind the checkpoint; see the library
  /// comment. Zero still re-delivers messages timestamped exactly
  /// at the checkpoint.
  final int overlapMillis;

  /// Runs the sweep, hands the found messages to [apply] (scan
  /// order, newest first — callers sort oldest first before
  /// applying, as before), and only then advances the checkpoint.
  ///
  /// Returns the messages handed to [apply]. Throws whatever
  /// [apply] throws, with the checkpoint left untouched so the
  /// next sweep re-delivers the batch. A failed page read never
  /// throws out of here: the messages read so far are still
  /// applied and returned, but the checkpoint does not advance.
  Future<List<SmsRecord>> run({
    required Future<void> Function(List<SmsRecord> messages) apply,
  }) async {
    final checkpoint = await store.load();
    // R-366: a detector/parser upgrade re-reads a recent window
    // behind the checkpoint once (see [currentParserVersion]).
    // A never-scanned checkpoint needs no recheck: the whole
    // inbox is uncovered anyway.
    final recheck = checkpoint.lastScannedMaxDateMillis > 0 &&
        checkpoint.parserVersion < currentParserVersion;
    final effectiveOverlap = recheck && parserRecheckMillis > overlapMillis
        ? parserRecheckMillis
        : overlapMillis;
    final coveredFrom = checkpoint.lastScannedMaxDateMillis - effectiveOverlap;
    final fresh = <SmsRecord>[];
    final seen = <String>{};
    var maxDate = checkpoint.lastScannedMaxDateMillis;
    var newlyCovered = 0;
    var complete = false;
    int? before;
    for (var page = 0; page < maxPages; page++) {
      List<SmsRecord> rows;
      try {
        rows = await readPage(
          limit: pageSize,
          beforeDateMillis: before,
        );
      } catch (_) {
        // Coverage unknown past this page: apply what was read,
        // but never advance past the unread older pages.
        break;
      }
      if (rows.isEmpty) {
        // No messages at or before the paging bound: everything
        // newer was read, so coverage is complete.
        complete = true;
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
        if (message.dateMillis >= coveredFrom) {
          fresh.add(message);
          if (message.dateMillis > checkpoint.lastScannedMaxDateMillis) {
            newlyCovered++;
          }
        }
      }
      if (rows.length < pageSize) {
        complete = true; // Inbox end: no more pages.
        break;
      }
      if (oldest < coveredFrom) {
        // Reached territory older than the overlap window: every
        // message at or after coveredFrom has been read. Strictly
        // older is required — a page ending exactly at coveredFrom
        // may have cut through more messages at that millisecond.
        complete = true;
        break;
      }
      if (newInPage == 0) {
        // Only boundary duplicates were left; paging cannot
        // advance past a same-millisecond block this way, so
        // coverage past it is unknown.
        break;
      }
      before = oldest;
    }
    // Apply first, checkpoint after (audit F-03). If apply throws
    // — or the process dies anywhere in here — the checkpoint
    // still holds the old date and the next sweep re-delivers.
    await apply(fresh);
    if (complete) {
      // Merge with whatever is stored now: a concurrent sweep
      // (UI + background engine) may already have advanced past
      // us, and the checkpoint must never move backwards.
      final current = await store.load();
      final mergedMax = maxDate > current.lastScannedMaxDateMillis
          ? maxDate
          : current.lastScannedMaxDateMillis;
      final mergedCount =
          checkpoint.processedCount + newlyCovered > current.processedCount
              ? checkpoint.processedCount + newlyCovered
              : current.processedCount;
      await store.save(
        SmsCheckpoint(
          lastScannedMaxDateMillis: mergedMax,
          processedCount: mergedCount,
          parserVersion: current.parserVersion > currentParserVersion
              ? current.parserVersion
              : currentParserVersion,
        ),
      );
    }
    return fresh;
  }

  // Audit F-05: identity is date + body, never the sender — the
  // same SMS under a different sender form is the same message.
  static String _identity(SmsRecord message) =>
      '${message.dateMillis}\n${message.body}';
}
