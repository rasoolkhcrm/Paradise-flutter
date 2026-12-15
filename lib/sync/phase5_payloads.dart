// Sync payloads for the Phase 5 entities (R-015, R-016, D-023).
//
// Turns local Phase 5 rows into the exact JSON the sync-ingest Edge
// Function accepts (see supabase/functions/sync-ingest/index.ts):
// property, deal, obligation, personal_asset,
// journal_entry and trash_record (the separate People register was
// removed by owner order; legacy person rows are never synced
// again). Every entry is validated by the
// function before anything is written; an unbalanced journal entry
// or a deal referencing an unknown property rejects the whole
// request with 400.
//
// Local ids are NOT uuids, so [syncUuidForLocalId] maps each local
// id to one stable uuid (D-019): a re-sent row upserts instead of
// duplicating. Dates are ISO-8601 UTC (old R-049). Money is whole
// Rial, never Toman.
//
// The Phase 5 store is local-first; these builders are used by the
// sync wiring in Phase 6 (R-017). Until then the rows stay on the
// device and the app says so in STATUS.md.
//
// Pure Dart (no Flutter imports), unit-tested in
// test/phase5_models_test.dart.
library;

import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/sync/sync_payloads.dart';

/// One sync-ingest entry: {entity, entity_id, payload}.
typedef Phase5SyncEntry = Map<String, dynamic>;

String _iso(int millis) =>
    DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true).toIso8601String();

String? _isoOrNull(int? millis) => millis == null ? null : _iso(millis);

Phase5SyncEntry _entry(
    String entity, String localId, Map<String, dynamic> payload) {
  return {
    'entity': entity,
    'entity_id': syncUuidForLocalId(localId),
    'payload': payload,
  };
}

Phase5SyncEntry propertyPayload(PropertyFile file) {
  return _entry('property', file.id, {
    'id': syncUuidForLocalId(file.id),
    'code': file.code,
    'type': file.type,
    'purpose': file.purpose,
    'title': file.title,
    'province': file.province,
    'city': file.city,
    'address': file.address,
    'area_sqm': file.areaSqm,
    'rooms': file.rooms,
    'floor': file.floor,
    'total_floors': file.totalFloors,
    'units_per_floor': file.unitsPerFloor,
    'year_built': file.yearBuilt,
    'deed_status': file.deedStatus,
    'land_kind': file.landKind,
    'apartment_scope': file.apartmentScope,
    'price_per_metre_rial': file.pricePerMetreRial,
    'total_price_rial': file.totalPriceRial,
    'rent_deposit_rial': file.rentDepositRial,
    'monthly_rent_rial': file.monthlyRentRial,
    'latitude': file.latitude,
    'longitude': file.longitude,
    'owner_name': file.ownerName,
    'owner_person_id': file.ownerPersonId,
    'owner_phone': file.ownerPhone,
    'description': file.description,
    'status': file.status,
    'photo_urls': file.photoUrls,
    'created_at': _iso(file.createdAtMillis),
    'updated_at': _iso(file.updatedAtMillis),
  });
}

Phase5SyncEntry dealPayload(Deal deal) {
  return _entry('deal', deal.id, {
    'id': syncUuidForLocalId(deal.id),
    'property_id':
        deal.propertyId.isEmpty ? null : syncUuidForLocalId(deal.propertyId),
    'property_code': deal.propertyCode,
    'kind': deal.kind,
    'final_price_rial': deal.finalPriceRial,
    'total_commission_rial': deal.totalCommissionRial,
    'buyer_name': deal.buyerName,
    'buyer_person_id': deal.buyerPersonId,
    'seller_name': deal.sellerName,
    'seller_person_id': deal.sellerPersonId,
    'notes': deal.notes,
    'status': deal.status,
    'receipts': deal.receipts.map((r) => r.toJson()).toList(),
    'completed_at': _isoOrNull(deal.completedAtMillis),
    'created_at': _iso(deal.createdAtMillis),
    'updated_at': _iso(deal.updatedAtMillis),
  });
}

/// The obligations table has no direction column (R-351 sync
/// audit), so a receivable rides the existing notes column with
/// this machine marker; sync-pull strips it back off. Payable
/// obligations — every legacy row — send their notes unchanged.
const String receivableNotesMarker = '[paradise:receivable]';

Phase5SyncEntry obligationPayload(Obligation obligation) {
  return _entry('obligation', obligation.id, {
    'id': syncUuidForLocalId(obligation.id),
    'kind': obligation.kind,
    'title': obligation.title,
    'amount_rial': obligation.amountRial,
    'paid_rial': obligation.paidRial,
    'due_date': _iso(obligation.dueDateMillis),
    'person_name': obligation.personName,
    'person_id': obligation.personId,
    'deal_id': obligation.dealId.isEmpty
        ? null
        : syncUuidForLocalId(obligation.dealId),
    'property_id': obligation.propertyId.isEmpty
        ? null
        : syncUuidForLocalId(obligation.propertyId),
    'source_transaction_id': obligation.sourceTransactionId,
    'status': obligation.status,
    // Direction is a real column since R-352; the notes marker
    // is only read back for rows written by older builds.
    'notes': obligation.notes,
    'cheque_number': obligation.chequeNumber,
    'bank_name': obligation.bankName,
    'installment_count': obligation.installmentCount,
    'settlements': obligation.settlements.map((s) => s.toJson()).toList(),
    'direction': obligation.direction,
    'created_at': _iso(obligation.createdAtMillis),
    'updated_at': _iso(obligation.updatedAtMillis),
  });
}

Phase5SyncEntry personalAssetPayload(PersonalAsset asset) {
  return _entry('personal_asset', asset.id, {
    'id': syncUuidForLocalId(asset.id),
    'kind': asset.kind,
    'name': asset.name,
    'amount': asset.amount,
    'unit': asset.unit,
    'purchase_price_rial': asset.purchasePriceRial,
    'purchase_at': _isoOrNull(asset.purchaseAtMillis),
    'rate_key': asset.rateKey,
    'description': asset.description,
    'last_quantity_change_reason': asset.lastQuantityChangeReason,
    'estimated_sale_price_rial': asset.estimatedSalePriceRial,
    'property_kind': asset.propertyKind,
    'created_at': _iso(asset.createdAtMillis),
    'updated_at': _iso(asset.updatedAtMillis),
  });
}

Phase5SyncEntry journalEntryPayload(JournalEntry entry) {
  return _entry('journal_entry', entry.id, {
    'id': syncUuidForLocalId(entry.id),
    'date': _iso(entry.dateMillis),
    'description': entry.description,
    'kind': entry.kind,
    'lines': entry.lines.map((l) => l.toJson()).toList(),
    'deal_id': entry.dealId.isEmpty ? null : syncUuidForLocalId(entry.dealId),
    'transaction_id': entry.transactionId,
    'created_at': _iso(entry.createdAtMillis),
    // Modification clock (audit F-12): a deal-link clear or a
    // restore is newer than creation and must win LWW.
    'updated_at': _iso(entry.updatedAtMillis),
  });
}

Phase5SyncEntry trashRecordPayload(TrashRecord record) {
  // F-30: local absolute photo paths never sync to the server
  // or the other device (they name this device's filesystem).
  // Storage references stay, so a restore elsewhere still
  // finds the photos. The local trash row keeps its paths.
  final data = Map<String, dynamic>.of(record.data)
    ..remove('photoPaths')
    ..remove('photo_paths');
  return _entry('trash_record', record.id, {
    'id': syncUuidForLocalId(record.id),
    'kind': record.kind,
    'entity_id': record.entityId,
    'data': data,
    'deleted_at': _iso(record.deletedAtMillis),
    'reason': record.reason,
  });
}

Phase5SyncEntry reminderPayload(Reminder reminder) {
  return _entry('reminder', reminder.id, {
    'id': syncUuidForLocalId(reminder.id),
    'title': reminder.title,
    'due_date': _iso(reminder.dueDateMillis),
    'done': reminder.done,
    'created_at': _iso(reminder.createdAtMillis),
    'updated_at': _iso(reminder.updatedAtMillis),
  });
}
