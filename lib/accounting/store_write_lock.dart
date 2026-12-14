// Process-wide write serialisation for the local stores.
//
// Every local list (ledger accounts/documents, Phase 5 records,
// discovered candidates) is stored as one whole JSON list, so
// every mutation is a read-modify-write over the whole list. The
// app creates many short-lived store instances over the same
// backend (one per page, one for the sync pull, one for the SMS
// listener), so a per-instance queue cannot serialise them
// against each other: a sync pull that loaded its lists, then
// saved them back unconditionally, used to clobber a reason edit
// or a live SMS that landed in between (audit Batch 1, item 4).
//
// This lock is therefore static: one queue for the whole
// isolate, shared by every store instance. Callers wrap a whole
// read-modify-write pass in [StoreWriteLock.run]; passes queue
// in arrival order and a failed pass never blocks the queue.
//
// Re-entrancy: a pass that calls another locked method (a delete
// that moves a record to trash, an SMS apply that enqueues a
// pending reason) must not deadlock on itself. The running pass
// carries a zone token; a nested [run] in the same zone runs
// inline while the token is active. The token is deactivated
// when the pass completes, so a fire-and-forget future spawned
// inside a pass (the sync scheduler trigger a store hook fires)
// does NOT inherit the lock: when it later reaches a locked
// pass it queues normally instead of running concurrently with
// whatever holds the lock then.
//
// The queue is explicit, not a chained future: a chained tail
// future completes through microtasks in the zone that created
// it, and a discarded zone (a widget test's fake-async zone at
// test end) would leave the tail forever incomplete, wedging
// every later pass behind a dead future. Here a finished pass
// simply flips [_running] and pumps the next entry, and any
// later [run] call pumps again, so no zone's death can wedge
// the queue while no pass is actually running.
//
// Scope limit, stated honestly: this serialises one isolate.
// The background SMS engine is a separate isolate and cannot
// take this lock; the sync pull therefore also re-reads and
// three-way-merges the ledger lists at save time (see
// lib/sync/sync_pull.dart), so a cross-isolate write that lands
// during a pull still survives it.
library;

import 'dart:async';

/// One running locked pass. [active] is true only while the
/// pass itself is executing (see the file header).
class _LockToken {
  bool active = true;
}

/// One queued pass: the zone it must run in (its caller's, so
/// timers and platform replies behave as the caller expects)
/// and the runner that executes it under a fresh token.
class _QueuedPass {
  _QueuedPass(this.zone, this.execute);

  final Zone zone;
  final Future<void> Function(_LockToken token) execute;
}

/// The shared serialiser. See the file header.
class StoreWriteLock {
  StoreWriteLock._();

  static const Symbol _zoneKey = #paradiseStoreWriteLock;

  static final List<_QueuedPass> _queue = [];
  static bool _running = false;

  /// Runs [action] after every previously queued pass finishes,
  /// or inline when called from inside a running pass. Returns
  /// the action's result; an error propagates to the caller and
  /// never blocks the queue.
  static Future<T> run<T>(Future<T> Function() action) {
    final token = Zone.current[_zoneKey];
    if (token is _LockToken && token.active) {
      return action();
    }
    final completer = Completer<T>();
    _queue.add(
      _QueuedPass(Zone.current, (own) async {
        try {
          completer.complete(
            await runZoned<Future<T>>(
              action,
              zoneValues: {_zoneKey: own},
            ),
          );
        } catch (error, stackTrace) {
          completer.completeError(error, stackTrace);
        }
      }),
    );
    _pump();
    return completer.future;
  }

  /// Starts the next queued pass when none is running.
  static void _pump() {
    if (_running || _queue.isEmpty) {
      return;
    }
    _running = true;
    final pass = _queue.removeAt(0);
    final token = _LockToken();
    pass.zone.run(() async {
      try {
        await pass.execute(token);
      } finally {
        token.active = false;
        _running = false;
        // Schedule, do not recurse: a chain of passes that
        // complete synchronously must not grow the stack. If
        // this zone is discarded before the microtask runs,
        // the next [run] call pumps again (see the header).
        pass.zone.scheduleMicrotask(_pump);
      }
    });
  }
}
