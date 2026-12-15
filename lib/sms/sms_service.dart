import 'dart:io';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:paradise/sms/sms_models.dart';

/// The only file that imports permission_handler. Every call is guarded
/// with an Android check and try/catch, so Windows never crashes and a
/// missing plugin never crashes the app. On non-Android, [readInbox]
/// returns an empty list and [startListening] does nothing.
///
/// Permission model: the app declares READ_SMS and RECEIVE_SMS in the
/// manifest and requests the permission_handler SMS permission group
/// (Permission.sms). On Android that group requests every SMS
/// permission declared in the manifest, so both READ_SMS (inbox
/// reading) and RECEIVE_SMS (live incoming broadcast delivery) are
/// requested together. The reported status is the strictest of the
/// group, so a partial grant is surfaced as "permission needed".
///
/// PARADISE CHANGE — channel name only: the inbox read and the live
/// listener speak to the app's own native channel
/// `paradise/android/sms` (Locket used `locket/android/sms`). The
/// native side is guarded end to end: a permission failure reads as
/// an empty inbox, a listener start failure just leaves the re-scan
/// path in place, and no platform error can crash the app.
class SmsService {
  /// Test hook: force the Android behaviour in widget tests, where the
  /// real platform is the host OS. Null (the default) uses the actual
  /// platform check.
  final bool? forAndroidOverride;

  SmsService({this.forAndroidOverride});

  static const MethodChannel _channel = MethodChannel('paradise/android/sms');

  bool _listening = false;
  void Function(SmsRecord)? _onMessage;

  /// True only on Android, where SMS reading exists.
  bool get supportsSms => forAndroidOverride ?? Platform.isAndroid;

  Future<bool> get isPermissionGranted async {
    if (!supportsSms) {
      return false;
    }
    try {
      return await Permission.sms.isGranted;
    } catch (_) {
      return false;
    }
  }

  /// Requests the SMS permission and returns true when granted.
  Future<bool> requestPermission() async {
    if (!supportsSms) {
      return false;
    }
    try {
      final status = await Permission.sms.request();
      return status.isGranted;
    } catch (_) {
      return false;
    }
  }

  Future<void> openSettings() async {
    try {
      await openAppSettings();
    } catch (_) {
      // Best effort only.
    }
  }

  /// Opens the manufacturer's auto-start settings screen when
  /// one is known for this device (Xiaomi/Oppo/Vivo/Huawei/
  /// Samsung/Asus/OnePlus/Letv — audit Low, batch 11), falling
  /// back to the generic app-settings page. The native side
  /// tries each known intent and reports whether one opened.
  Future<void> openAutoStartSettings() async {
    if (!supportsSms) return;
    try {
      final opened = await _channel.invokeMethod<bool>('openAutoStartSettings');
      if (opened == true) return;
    } catch (_) {
      // Fall through to generic settings.
    }
    await openSettings();
  }

  /// Reads the inbox, most recent first, bounded by [limit].
  ///
  /// The native side runs one bounded ContentResolver query (date DESC,
  /// at most [limit] rows), so a very large inbox never has to be fully
  /// materialized. [beforeDateMillis] pages the read: when given, only
  /// messages at or before that date are returned, so the
  /// checkpoint-driven sweep (R-123) can walk the whole inbox one
  /// page at a time instead of stopping after the newest [limit].
  ///
  /// Failure THROWS (audit F-03): the sweep must tell "inbox
  /// exhausted" (an empty page, checkpoint may advance) apart
  /// from "read failed" (coverage unknown, checkpoint must not
  /// advance past unread pages). Callers already guard the whole
  /// sweep; a missing READ_SMS permission still reads as an empty
  /// list from the native side, and every caller checks the
  /// permission before sweeping. On non-Android there is no inbox
  /// and the empty list is returned. The read runs when the Bank
  /// Accounts page opens, not on a timer.
  Future<List<SmsRecord>> readInbox({
    int limit = 500,
    int? beforeDateMillis,
  }) async {
    if (!supportsSms) {
      return [];
    }
    // Bounded limit (audit Low, batch 11): the native side
    // clamps too, but a nonsense limit never leaves Dart.
    final boundedLimit = limit.clamp(1, 2000);
    final arguments = <String, dynamic>{'limit': boundedLimit};
    if (beforeDateMillis != null) {
      arguments['beforeDateMillis'] = beforeDateMillis;
    }
    // No try/catch: a platform error propagates so the sweep
    // treats the scan as incomplete (audit F-03).
    final rows = await _channel.invokeMethod<List<dynamic>>(
      'readSmsInbox',
      arguments,
    );
    if (rows == null) {
      return [];
    }
    final records = <SmsRecord>[];
    for (final row in rows) {
      if (row is Map) {
        records.add(_recordFrom(row));
        if (records.length >= boundedLimit) {
          break;
        }
      }
    }
    return records;
  }

  /// Parses one native row ({sender, body, dateMillis}) into a record.
  /// Unknown or missing fields fall back to their empty values so one
  /// malformed row cannot take down the whole read.
  static SmsRecord _recordFrom(Map<dynamic, dynamic> row) {
    return SmsRecord(
      sender: row['sender'] as String? ?? '',
      body: row['body'] as String? ?? '',
      dateMillis: (row['dateMillis'] as num?)?.toInt() ?? 0,
    );
  }

  /// Starts listening for incoming SMS. The native receiver delivers
  /// each message to [onMessage] through an onIncomingSms invoke on the
  /// same channel. Returns true only when the native receiver is
  /// actually registered (audit F-04): without the RECEIVE_SMS
  /// permission, or on any platform failure, it returns false and
  /// nothing is registered, so the caller must not claim live
  /// monitoring and may retry on the next unlock. The reliable
  /// fallback remains the checkpoint sweep, which picks up every
  /// message received while listening was off.
  Future<bool> startListening({
    required void Function(SmsRecord) onMessage,
  }) async {
    if (!supportsSms) {
      return false;
    }
    if (_listening) {
      return true;
    }
    _onMessage = onMessage;
    // The handler is wired BEFORE the native registration, so an
    // incoming message delivered between the two calls is never lost.
    _channel.setMethodCallHandler(_handleIncoming);
    try {
      final started = await _channel.invokeMethod<bool>('startSmsListening');
      _listening = started ?? false;
    } catch (_) {
      _listening = false;
    }
    if (!_listening) {
      _onMessage = null;
      _channel.setMethodCallHandler(null);
    }
    return _listening;
  }

  /// Stops the native receiver and detaches the handler.
  void stopListening() {
    if (!_listening) {
      return;
    }
    _listening = false;
    _onMessage = null;
    _channel.setMethodCallHandler(null);
    _channel
        .invokeMethod<void>('stopSmsListening')
        .then((_) {}, onError: (_) {});
  }

  /// The onIncomingSms entry point the native receiver invokes.
  Future<dynamic> _handleIncoming(MethodCall call) async {
    if (call.method != 'onIncomingSms') {
      return null;
    }
    final arguments = call.arguments;
    if (arguments is Map) {
      try {
        _onMessage?.call(_recordFrom(arguments));
      } catch (_) {
        // One broken payload must not break the caller.
      }
    }
    return null;
  }
}
