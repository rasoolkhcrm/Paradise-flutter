// One shared "is the device online?" check for UI that cannot
// continue offline (the map picker and the property form's location
// section, R-085): map tiles need the internet, so when this says
// offline the page asks the owner to go online instead of offering
// a manual workaround. The check is injectable so widget tests can
// fake offline/online without a real network or platform channel.
// A check that throws (for example no platform channel in a widget
// test) fails open — online — matching the upload scheduler's
// fail-open rule: an undetermined connection must never block a
// page that could work.
library;

import 'package:connectivity_plus/connectivity_plus.dart';

/// True when the device reports any network connection.
Future<bool> isDeviceOnline({
  Future<bool> Function()? checkOnline,
}) async {
  if (checkOnline != null) {
    try {
      return await checkOnline();
    } catch (_) {
      return true;
    }
  }
  try {
    final results = await Connectivity().checkConnectivity();
    return results.any((r) => r != ConnectivityResult.none);
  } catch (_) {
    return true;
  }
}
