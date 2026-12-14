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

/// Name of the on-disk property-photos folder, under whichever
/// base directory holds it.
const String paradisePhotosFolderName = 'paradise_photos';

/// The ONE canonical property-photos directory: `paradise_photos`
/// under [paradiseDataDirectory] (the app-support directory).
/// Every NEW photo is written here, and every reader/deleter must
/// resolve the folder through this helper (or
/// [paradiseAllPhotoDirectories]) — never by calling a
/// path_provider directory getter directly. Before this helper
/// existed, photos were written under the documents directory
/// while the wipe deleted under the support directory, so a full
/// wipe left the actual photo files behind.
Future<Directory> paradisePhotosDirectory() async {
  final dir = await paradiseDataDirectory();
  return Directory('${dir.path}/$paradisePhotosFolderName');
}

/// The legacy property-photos directory: `paradise_photos` under
/// the documents directory, where builds before the unification
/// wrote picked photos. Existing property records reference those
/// files by absolute path, so they still display; cleanup scans
/// this folder too, and the wipe / corrupt-PIN reset delete it
/// together with the canonical folder. Nothing new is written
/// here.
Future<Directory> paradiseLegacyPhotosDirectory() async {
  final dir = await getApplicationDocumentsDirectory();
  return Directory('${dir.path}/$paradisePhotosFolderName');
}

/// Every directory that may hold property photos on this device:
/// the canonical folder first, then the legacy one, de-duplicated
/// by path (on a platform where both bases coincide there is one
/// folder, listed once). Deleters and scanners use this list so a
/// legacy photo can neither survive a wipe nor hide from cleanup.
Future<List<Directory>> paradiseAllPhotoDirectories() async {
  final canonical = await paradisePhotosDirectory();
  final legacy = await paradiseLegacyPhotosDirectory();
  if (legacy.path == canonical.path) {
    return [canonical];
  }
  return [canonical, legacy];
}
