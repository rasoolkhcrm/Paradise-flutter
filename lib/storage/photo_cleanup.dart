// Photo storage cleanup (old R-013, R-014) — pure logic.
//
// A photo file on disk is orphaned when no property file
// references it. Comparison is by file name, not full path:
// stored paths come from the same device, but a reinstall or a
// moved data folder changes the prefix while the file name stays
// the same. Photos referenced by ANY property — active, sold or
// trashed — are never orphans, so cleanup can never delete the
// photo of an active listing or an open deal.
//
// Age-based retention (old R-045): photos of a property whose
// deal completed longer ago than the retention policy are offered
// for deletion too — the photo files only, never the property
// data, the price, the profit or the deal history. Nothing is
// ever deleted automatically: the page shows a preview and the
// owner confirms, and the property record only loses the deleted
// photo references.
library;

import 'package:paradise/phase5/phase5_models.dart';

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

/// One photo of a property whose deal completed longer ago than
/// the retention policy. The [propertyId] lets the caller remove
/// the deleted reference from the property record; the property
/// itself, its price and its deal history are never touched.
typedef AgedDealPhoto = ({String propertyId, String photoPath});

/// Photos of properties whose deal completed at least
/// [retentionDays] ago (old R-045). A deal with no completion date
/// or a property with no completed deal never qualifies; a
/// retention of 0 or less disables the rule entirely (no policy,
/// no offers). Only the stored `photoPaths` of the property are
/// returned — one entry per photo.
List<AgedDealPhoto> findAgedDealPhotoPaths({
  required List<Deal> deals,
  required List<PropertyFile> properties,
  required int nowMillis,
  required int retentionDays,
}) {
  if (retentionDays <= 0) return const [];
  final cutoff = nowMillis - retentionDays * 24 * 60 * 60 * 1000;
  final agedPropertyIds = <String>{
    for (final deal in deals)
      if (deal.status == 'completed' &&
          deal.completedAtMillis != null &&
          deal.completedAtMillis! <= cutoff)
        deal.propertyId,
  };
  if (agedPropertyIds.isEmpty) return const [];
  return [
    for (final property in properties)
      if (agedPropertyIds.contains(property.id))
        for (final path in property.photoPaths)
          (propertyId: property.id, photoPath: path),
  ];
}

String _fileName(String path) {
  final normalized = path.replaceAll('\\', '/');
  final slash = normalized.lastIndexOf('/');
  return slash < 0 ? normalized : normalized.substring(slash + 1);
}
