// Photo storage cleanup (old R-013, R-014) — pure logic.
//
// A photo file on disk is orphaned when no property file
// references it. Comparison is by file name, not full path:
// stored paths come from the same device, but a reinstall or a
// moved data folder changes the prefix while the file name stays
// the same. Photos referenced by ANY property — active, sold or
// trashed — are never orphans, so cleanup can never delete the
// photo of an active listing or an open deal.
library;

/// File names of the on-disk photos that no property references.
/// [referencedPaths] are the stored `photoPaths` of all properties;
/// [diskPaths] are the files found in the photos folder.
List<String> findOrphanPhotoPaths({
  required Iterable<String> referencedPaths,
  required Iterable<String> diskPaths,
}) {
  final referencedNames = <String>{
    for (final path in referencedPaths) _fileName(path),
  };
  return [
    for (final path in diskPaths)
      if (!referencedNames.contains(_fileName(path))) path,
  ];
}

String _fileName(String path) {
  final normalized = path.replaceAll('\\', '/');
  final slash = normalized.lastIndexOf('/');
  return slash < 0 ? normalized : normalized.substring(slash + 1);
}
