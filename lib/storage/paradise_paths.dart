// Where Paradise keeps user data on the device (R-027, D-014).
//
// Rule: user data NEVER lives inside the app folder. On Windows the
// app is a portable zip: the user unpacks it over the previous folder,
// so anything stored next to the exe would be wiped by an update.
// Instead, all local files live in the platform app-data directory
// returned by path_provider — on Windows that is under %APPDATA%
// (for example %APPDATA%\Paradise), on Android it is the app's
// private data directory. Replacing the portable folder never
// touches it, so an in-place upgrade cannot lose data.
//
// The ledger today stores its JSON in SharedPreferences, which the
// plugin also keeps in the platform app-data area (not next to the
// exe). When the ledger moves to a local file, that file MUST be
// created through [paradiseDataDirectory] below — never with a
// relative path next to the executable.

import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// The directory for Paradise user data (local database, settings).
/// Lives outside the app folder; survives portable-folder updates.
Future<Directory> paradiseDataDirectory() async {
  return getApplicationSupportDirectory();
}

/// The future local database file, inside [paradiseDataDirectory].
/// (Planned: the ledger still uses SharedPreferences today; when it
/// moves to a file, this is where that file goes.)
Future<File> paradiseLocalDbFile() async {
  final dir = await paradiseDataDirectory();
  return File('${dir.path}${Platform.pathSeparator}paradise_local.json');
}
