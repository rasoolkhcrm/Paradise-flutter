/// Durable SMS checkpoint (R-123, audit F-03): the newest inbox
/// date the paged sweep has fully scanned AND applied, plus how
/// many messages it has handed over for applying in total. The
/// sweep saves it only after the apply completes, so it never
/// claims coverage of a message that was not applied.
///
/// The checkpoint lives in SharedPreferences as two plain ints, so
/// it survives the app being killed: the next open resumes the
/// scan where the last one stopped instead of re-reading the whole
/// inbox — and a message past the newest 500 is eventually reached
/// because the sweep pages until the checkpoint, not until one
/// page is full.
///
/// The sweep only talks to the [SmsCheckpointStore] interface, so
/// tests use an in-memory store and never touch the plugin.
library;

import 'package:shared_preferences/shared_preferences.dart';

/// One durable checkpoint value.
class SmsCheckpoint {
  const SmsCheckpoint({
    this.lastScannedMaxDateMillis = 0,
    this.processedCount = 0,
    this.parserVersion = 0,
  });

  /// The newest inbox date fully scanned and applied so far; 0
  /// when no sweep has ever completed. Messages before this date
  /// (minus the sweep's overlap window) were already handed to
  /// the ledger; its SMS-hash dedupe guards re-delivery.
  final int lastScannedMaxDateMillis;

  /// Messages the sweep has handed over for applying, in total
  /// across all runs. It only grows when fresh messages are found,
  /// so a re-scan that finds nothing leaves it unchanged.
  final int processedCount;

  /// Detector/parser version the checkpoint was last swept
  /// with (R-366). When the app ships a detector fix, the
  /// version rises and the next sweep re-reads a recent window
  /// behind the checkpoint once: SMS a detector bug ignored
  /// (checkpoint already past them) are re-delivered and book
  /// exactly once through the ledger dedupe. 0 = a checkpoint
  /// written before versioning existed.
  final int parserVersion;
}

/// Storage for the SMS checkpoint.
abstract class SmsCheckpointStore {
  Future<SmsCheckpoint> load();
  Future<void> save(SmsCheckpoint checkpoint);
}

/// The production [SmsCheckpointStore]: two plain ints in
/// SharedPreferences. A checkpoint that cannot be read reads as
/// "never scanned" (the sweep then scans the whole inbox, and the
/// ledger dedupe keeps that safe); a checkpoint that cannot be
/// saved is dropped silently, so the next open simply re-scans.
class SharedPreferencesSmsCheckpointStore implements SmsCheckpointStore {
  SharedPreferencesSmsCheckpointStore({SharedPreferences? prefs})
      : _prefs = prefs;

  /// When null, the instance is lazily obtained on first use, so a
  /// store can be constructed before the plugin is ready.
  final SharedPreferences? _prefs;

  SharedPreferences? _cached;

  static const maxDateKey = 'smsCheckpointMaxDateMillis';
  static const processedCountKey = 'smsCheckpointProcessedCount';
  static const parserVersionKey = 'smsCheckpointParserVersion';

  Future<SharedPreferences> _store() async {
    return _cached ??= _prefs ?? await SharedPreferences.getInstance();
  }

  @override
  Future<SmsCheckpoint> load() async {
    try {
      final store = await _store();
      return SmsCheckpoint(
        lastScannedMaxDateMillis: store.getInt(maxDateKey) ?? 0,
        processedCount: store.getInt(processedCountKey) ?? 0,
        parserVersion: store.getInt(parserVersionKey) ?? 0,
      );
    } catch (_) {
      return const SmsCheckpoint();
    }
  }

  @override
  Future<void> save(SmsCheckpoint checkpoint) async {
    try {
      final store = await _store();
      await store.setInt(maxDateKey, checkpoint.lastScannedMaxDateMillis);
      await store.setInt(
        processedCountKey,
        checkpoint.processedCount,
      );
      await store.setInt(parserVersionKey, checkpoint.parserVersion);
    } catch (_) {
      // A lost checkpoint only costs a full re-scan next time.
    }
  }
}
