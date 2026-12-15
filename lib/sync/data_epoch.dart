// Data epoch / wipe quiesce guard (audit F-14).
//
// Every sync-shaped run (upload, pull, photo drain, foreground
// SMS apply) captures the current generation when it starts.
// Starting a wipe (or the corrupt-PIN local reset) bumps the
// generation and quiesces new work: a run that captured an older
// generation must discard its result instead of applying or
// uploading it, because the data it read belongs to the wiped
// data set. Without this, an upload/pull/photo drain already in
// flight when the wipe ran could land after the deletion and
// resurrect wiped records locally and, after re-registration, on
// the server.
//
// The wipe flow itself quiesces first and waits for the
// coordinator/scheduler to go idle BEFORE the server wipe is
// sent, so in the normal flow nothing is in flight at all; the
// generation checks are the second layer for work that started
// outside the coordinator (a direct pull, a photo drain, an SMS
// apply) or that outlived the idle wait.
//
// Pure Dart, process-global like ClockSkew: tests that bump it
// must restore it with [resetForTest].
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Process-global data generation + quiesce flag. See the file
/// header.
class DataEpoch {
  DataEpoch._();

  static int _generation = 0;
  static bool _quiesced = false;

  /// SharedPreferences key marking a wipe that started on the
  /// server but has not completed locally (in flight, or
  /// partial awaiting resume). The in-memory quiesce cannot
  /// reach the background SMS isolate or survive a restart, so
  /// the wipe persists this marker before the server call: the
  /// background gate refuses work while it is set, and startup
  /// restores the quiesce from it. Cleared when the wipe fails
  /// with nothing deleted, and deleted with the business data
  /// when it completes. Holds only the operation id (or
  /// 'pending'), never the resume token.
  static const String wipePendingKey = 'wipe_pending_operation';

  /// The current generation. Captured by a run at start and
  /// compared with [isCurrent] before it applies/uploads.
  static int get generation => _generation;

  /// True while a wipe/reset is in progress: no new sync-shaped
  /// work may start, and in-flight work from before must discard.
  static bool get isQuiesced => _quiesced;

  /// Captures the generation a new run belongs to.
  static int capture() => _generation;

  /// True when [captured] is still the live generation and no
  /// wipe is quiescing. A run whose capture is not current must
  /// not apply, upload, enqueue or notify from its snapshot.
  static bool isCurrent(int captured) => captured == _generation && !_quiesced;

  /// Begins a wipe/reset: bumps the generation (invalidating
  /// every in-flight capture) and quiesces new work until
  /// [endQuiesce]. Returns the new generation. Idempotent while
  /// already quiesced (a resume continues the same wipe).
  static int beginQuiesce() {
    if (!_quiesced) {
      _generation++;
      _quiesced = true;
    }
    return _generation;
  }

  /// Ends the quiesce. The generation stays bumped, so captures
  /// from before the wipe remain stale forever; only work that
  /// starts now (fresh setup / re-registration) captures the new
  /// generation and may sync.
  static void endQuiesce() {
    _quiesced = false;
  }

  /// Restores the quiesce at startup when a previous launch
  /// left a wipe pending (partial awaiting resume, or killed
  /// mid-wipe): sync/SMS work stays quiesced until the owner
  /// resumes or re-runs the wipe, so the not-yet-deleted local
  /// data cannot re-upload over the server deletion.
  static Future<void> restoreQuiesceFromPrefs(
    SharedPreferences prefs,
  ) async {
    try {
      if (prefs.containsKey(wipePendingKey)) {
        beginQuiesce();
      }
    } catch (_) {
      // An unreadable store must not block startup; the wipe
      // page remains reachable either way.
    }
  }

  /// Restores the initial state. Tests only.
  @visibleForTesting
  static void resetForTest() {
    _generation = 0;
    _quiesced = false;
  }
}
