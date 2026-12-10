// Shared mock for the permission_handler platform channel, used by
// the permission-gate widget tests.
//
// permission_handler checks a permission through the
// 'flutter.baseflow.com/permissions/methods' channel, method
// 'checkPermissionStatus', with the permission's integer value as
// the argument (17 = notification, 16 = ignore-battery-
// optimizations) and an integer status back (1 = granted,
// 0 = denied). Installing this mock keeps widget tests off the
// real platform channel, where the call would throw
// MissingPluginException.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const MethodChannel _permissionChannel = MethodChannel(
  'flutter.baseflow.com/permissions/methods',
);

/// Installs a mock permission channel.
///
/// [notificationStatus] / [batteryStatus] are the integer statuses
/// returned for the notification and battery checks (1 = granted,
/// 0 = denied). [hang] makes every check never complete, like a
/// hung platform channel. [throwError] makes every check throw,
/// like a broken platform channel.
void installPermissionMock({
  int notificationStatus = 1,
  int batteryStatus = 1,
  bool hang = false,
  bool throwError = false,
}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_permissionChannel, (call) async {
    if (call.method != 'checkPermissionStatus') {
      return null;
    }
    if (throwError) {
      throw PlatformException(code: 'error');
    }
    if (hang) {
      return Completer<int>().future;
    }
    final value = call.arguments as int?;
    if (value == 17) {
      return notificationStatus;
    }
    if (value == 16) {
      return batteryStatus;
    }
    return 1;
  });
}

/// Removes the mock permission channel.
void clearPermissionMock() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_permissionChannel, null);
}
