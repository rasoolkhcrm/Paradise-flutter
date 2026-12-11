// Serial awaited queue writes (F-09).
//
// Every outbox and photo-queue mutation routes through one serial
// writer, and the Future the mutation returns completes only after
// its snapshot is durably written. These tests prove that with a
// mock platform store whose setString takes a controllable time:
// while the write is still in flight the platform has nothing,
// and after the returned Future completes the platform has the
// snapshot. The proof reads the PLATFORM-side map, not
// prefs.getString: the SharedPreferences plugin updates its
// in-memory cache synchronously when setString is called, so the
// cache cannot tell a landed write from an in-flight one.

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:shared_preferences/shared_preferences.dart';

const MethodChannel _channel = MethodChannel(
  'plugins.flutter.io/shared_preferences',
);

/// Platform-side truth: what the (mock) platform actually stored.
/// Only changes when a setString call lands.
final Map<String, Object> _platformValues = {};

/// Controllable delay for every platform setString, and what it
/// reports: tests set a delay to prove the write is awaited, and
/// `false` to prove a failure is recorded, not swallowed.
var _setStringDelay = Duration.zero;
var _setStringResult = true;
var _setStringCalls = 0;

Future<dynamic> _handleCall(MethodCall call) async {
  switch (call.method) {
    case 'setString':
      _setStringCalls++;
      await Future.delayed(_setStringDelay);
      if (!_setStringResult) {
        return false;
      }
      final args = call.arguments as Map;
      _platformValues[args['key'] as String] = args['value'] as String;
      return true;
    case 'getAll':
    case 'getAllWithParameters':
      return Map<String, Object>.of(_platformValues);
    case 'remove':
      _platformValues.remove((call.arguments as Map)['key']);
      return true;
    case 'clear':
    case 'clearWithParameters':
      _platformValues.removeWhere((key, _) => key.startsWith('flutter.'));
      return true;
    default:
      return null;
  }
}

OutboxEntry entry({
  String id = 'sync-tx-doc-1',
  String payloadJson = '{"id":"x"}',
}) {
  return OutboxEntry(
    id: id,
    entity: 'transaction',
    entityId: '11111111-1111-5111-8111-111111111111',
    payloadJson: payloadJson,
    createdAtMillis: 1765234567000,
  );
}

String _platformOutboxJson() {
  return _platformValues['flutter.${PersistentOutbox.storageKey}']
      as String;
}

String _platformPhotoJson() {
  return _platformValues['flutter.${PhotoUploadQueue.storageKey}']
      as String;
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    _platformValues.clear();
    _setStringDelay = Duration.zero;
    _setStringResult = true;
    _setStringCalls = 0;
    // Reset the cached instance, then point the platform at the
    // method-channel store with the delayed mock above, so
    // setString really is async with a controllable delay (the
    // default in-memory mock answers synchronously and could not
    // prove anything about awaiting). No setMockInitialValues
    // here: it would replace the platform store with the
    // in-memory one. resetStatic only clears the cached
    // SharedPreferences instance, leaving the method-channel
    // store in place.
    SharedPreferences.resetStatic();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, _handleCall);
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
    SharedPreferences.resetStatic();
  });

  group('PersistentOutbox serial writes', () {
    test('enqueue returns only after the platform write lands',
        () async {
      _setStringDelay = const Duration(milliseconds: 150);
      final outbox = PersistentOutbox(prefs: prefs);
      final saved = outbox.enqueue(entry());
      // The write is in flight, not landed: the platform has
      // nothing yet, even though the in-memory queue already
      // holds the entry.
      expect(outbox.pendingCount, 1);
      expect(
        _platformValues
            .containsKey('flutter.${PersistentOutbox.storageKey}'),
        isFalse,
      );
      await saved;
      expect(_platformOutboxJson(), contains('sync-tx-doc-1'));
    });

    test('rapid mutations serialize: the stored value is the latest',
        () async {
      _setStringDelay = const Duration(milliseconds: 100);
      final outbox = PersistentOutbox(prefs: prefs);
      final first = outbox.enqueue(
        entry(payloadJson: '{"balance_rial":100}'),
      );
      // A second mutation while the first write is still in
      // flight: its write is queued, not started. (upsert keeps
      // the base class's sync bool signature, so its save is
      // awaited through flush() below.)
      outbox.upsert(
        entry(payloadJson: '{"balance_rial":200}'),
      );
      expect(_setStringCalls, 1);
      await first;
      // The queued write started the moment the first landed.
      expect(_setStringCalls, 2);
      await outbox.flush();
      final stored = jsonDecode(_platformOutboxJson())
          as Map<String, dynamic>;
      final entries = stored['entries'] as List;
      expect(entries.length, 1);
      expect(
        (entries.single as Map)['payloadJson'],
        '{"balance_rial":200}',
      );
    });

    test('flush waits for a write started without awaiting', () async {
      _setStringDelay = const Duration(milliseconds: 100);
      final outbox = PersistentOutbox(prefs: prefs);
      outbox.enqueue(entry());
      expect(
        _platformValues
            .containsKey('flutter.${PersistentOutbox.storageKey}'),
        isFalse,
      );
      await outbox.flush();
      expect(_platformOutboxJson(), contains('sync-tx-doc-1'));
    });

    test('a failed write is recorded, never thrown', () async {
      _setStringResult = false;
      final outbox = PersistentOutbox(prefs: prefs);
      // Completes normally: a failed save must never crash a
      // caller that awaited it.
      await outbox.enqueue(entry());
      expect(outbox.lastSaveError, isNotNull);
      // The in-memory queue keeps working.
      expect(outbox.pendingCount, 1);
      // A later successful save clears the error.
      _setStringResult = true;
      await outbox.enqueue(entry(id: 'sync-tx-doc-2'));
      expect(outbox.lastSaveError, isNull);
      expect(_platformOutboxJson(), contains('sync-tx-doc-2'));
    });
  });

  group('PhotoUploadQueue serial writes', () {
    test('enqueue returns only after the platform write lands',
        () async {
      _setStringDelay = const Duration(milliseconds: 150);
      final queue = PhotoUploadQueue(prefs: prefs);
      final saved = queue.enqueue('prop-1', '/photos/a.jpg');
      expect(queue.pendingCount, 1);
      expect(
        _platformValues
            .containsKey('flutter.${PhotoUploadQueue.storageKey}'),
        isFalse,
      );
      await saved;
      expect(_platformPhotoJson(), contains('/photos/a.jpg'));
    });

    test('remove returns only after the removal is durable', () async {
      final queue = PhotoUploadQueue(prefs: prefs);
      await queue.enqueue('prop-1', '/photos/a.jpg');
      expect(_platformPhotoJson(), contains('/photos/a.jpg'));
      _setStringDelay = const Duration(milliseconds: 150);
      final pending = queue.pending.single;
      final removed = queue.remove(pending);
      // The entry is already gone in memory, but the platform
      // still holds the old snapshot until the write lands.
      expect(queue.pendingCount, 0);
      expect(_platformPhotoJson(), contains('/photos/a.jpg'));
      await removed;
      final stored =
          jsonDecode(_platformPhotoJson()) as Map<String, dynamic>;
      expect((stored['items'] as List), isEmpty);
    });

    test('a failed photo-queue write is recorded, never thrown',
        () async {
      _setStringResult = false;
      final queue = PhotoUploadQueue(prefs: prefs);
      await queue.enqueue('prop-1', '/photos/a.jpg');
      expect(queue.lastSaveError, isNotNull);
      expect(queue.pendingCount, 1);
      _setStringResult = true;
      await queue.enqueue('prop-1', '/photos/b.jpg');
      expect(queue.lastSaveError, isNull);
      expect(_platformPhotoJson(), contains('/photos/b.jpg'));
    });
  });
}
