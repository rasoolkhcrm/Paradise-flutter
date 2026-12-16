// Phase 5 core models and pure logic (R-015, R-016; old R-039..R-041,
// R-042..R-044, R-097..R-105, R-152..R-154, R-165, R-169, R-170, R-180,
// R-004, R-035, R-065..R-067, R-036, R-119, R-047, R-048, R-020, R-010).
//
// Pure Dart: no Flutter imports, so it is unit-tested with `dart test`.
//
// MONEY RULE (binding): all money is stored as integer Rial
// (1 Toman = 10 Rial). Display converts Rial to whole Toman,
// truncated toward zero, never rounded — see
// lib/ui/paradise_format.dart. Nothing in this file divides money
// for display; [parseTomanInput] is the only Toman->Rial step and it
// multiplies a human-entered Toman amount by 10.
//
// SINGLE MANAGER (D-018): one owner only. No roles, no second
// manager, no solo/shared visibility anywhere in this file.
library;

import 'dart:math';

// ---------------------------------------------------------------------------
// Small shared helpers
// ---------------------------------------------------------------------------

/// Persian and Arabic-Indic digits become Latin digits, so typed
/// input validates the same way whatever keyboard produced it.
String normalizeDigits(String text) {
  const fa = '۰۱۲۳۴۵۶۷۸۹';
  const ar = '٠١٢٣٤٥٦٧٨٩';
  var out = text;
  for (var i = 0; i < 10; i++) {
    out = out.replaceAll(fa[i], '$i').replaceAll(ar[i], '$i');
  }
  return out;
}

/// Parses a human-entered Toman amount (Persian digits and commas
/// allowed) into stored Rial. Returns null when the text is not a
/// plain POSITIVE whole number (audit A-06: zero, negative and
/// overflow values are rejected here, at the one Toman->Rial
/// step, so no caller can store them and wedge the sync queue).
/// A Toman amount is multiplied by 10; a sub-Toman remainder
/// cannot be typed, so nothing is lost.
int? parseTomanInput(String text) {
  final cleaned =
      normalizeDigits(text.trim()).replaceAll(RegExp(r'[,\s٬]'), '');
  if (cleaned.isEmpty || !RegExp(r'^\d+$').hasMatch(cleaned)) {
    return null;
  }
  // BigInt first: a digit string past the 64-bit range must be
  // rejected, never wrapped by the x10 into a negative Rial.
  final toman = BigInt.tryParse(cleaned);
  if (toman == null || toman <= BigInt.zero) return null;
  final rial = toman * BigInt.from(10);
  if (rial > BigInt.from(9223372036854775807)) return null;
  return rial.toInt();
}

/// Largest quantity the asset form accepts (audit A-06): far
/// beyond any real grams/coins/dollars/cash holding, small
/// enough that quantity x price can never overflow downstream.
const double maxQuantityInput = 1e15;

/// Parses a plain decimal quantity (grams, coin count, dollars).
/// Persian digits, ٬/, thousand separators and the ٫ decimal
/// separator are accepted (the edit form seeds the field with
/// exactly that display form). Returns null for anything that is
/// not a plain positive decimal (audit A-06): Infinity, NaN,
/// exponent forms, signs, zero, negatives and overflow are all
/// rejected, so a bad quantity can never be stored or queued
/// for sync (JSON cannot even encode Infinity/NaN).
double? parseQuantityInput(String text) {
  final cleaned = normalizeDigits(text.trim())
      .replaceAll(RegExp(r'[,\s٬]'), '')
      .replaceAll('٫', '.');
  if (!RegExp(r'^\d+(\.\d+)?$').hasMatch(cleaned)) return null;
  final value = double.tryParse(cleaned);
  if (value == null ||
      !value.isFinite ||
      value <= 0 ||
      value > maxQuantityInput) {
    return null;
  }
  return value;
}

/// A new local id: kind prefix + millis + a random suffix, unique
/// enough for on-device rows. Server ids are uuids, mapped by
/// syncUuidForLocalId when a row is queued for sync (D-019).
String newPhase5Id(String prefix) {
  final rnd = Random();
  final suffix = List.generate(6, (_) => rnd.nextInt(10)).join();
  return '$prefix-${DateTime.now().millisecondsSinceEpoch}-$suffix';
}

/// A random 6-digit file code (old R-086): the form never asks for
/// one; every property file gets one automatically.
String randomFileCode() {
  final rnd = Random();
  return '${100000 + rnd.nextInt(900000)}';
}

/// Trash purge rule (old R-047): a deleted record is permanently
/// purged one month after deletion.
const int trashPurgeAfterMillis = 30 * 24 * 60 * 60 * 1000;

/// True when a trash record deleted at [deletedAtMillis] must be
/// permanently purged at [nowMillis].
bool trashIsPurgeable(int deletedAtMillis, int nowMillis) {
  return nowMillis - deletedAtMillis >= trashPurgeAfterMillis;
}

// ---------------------------------------------------------------------------
// Jalali month range (old R-049, R-170: dates stored ISO/epoch, shown
// Jalali; reports run over a Jalali month). The conversion is the
// arithmetic Persian calendar, the same math as
// lib/ui/paradise_format.dart (jalaali-js reference), in the reverse
// direction: Jalali -> day number -> Gregorian.
// ---------------------------------------------------------------------------

const List<int> _jalaliBreaks = [
  -61,
  9,
  38,
  199,
  426,
  686,
  756,
  818,
  1111,
  1181,
  1210,
  1635,
  2060,
  2097,
  2192,
  2262,
  2324,
  2394,
  2456,
  3178,
];

int _div(int a, int b) => (a / b).truncate();
int _mod(int a, int b) => a - (a / b).truncate() * b;

({int leap, int gy, int march}) _jalCal(int jy) {
  final gy = jy + 621;
  var leapJ = -14;
  var jp = _jalaliBreaks[0];
  var jump = 0;
  for (var i = 1; i < _jalaliBreaks.length; i++) {
    final jm = _jalaliBreaks[i];
    jump = jm - jp;
    if (jy < jm) break;
    leapJ += _div(jump, 33) * 8 + _div(_mod(jump, 33), 4);
    jp = jm;
  }
  var n = jy - jp;
  leapJ += _div(n, 33) * 8 + _div(_mod(n, 33) + 3, 4);
  if (_mod(jump, 33) == 4 && jump - n == 4) leapJ += 1;
  final leapG = _div(gy, 4) - _div((_div(gy, 100) + 1) * 3, 4) - 150;
  final march = 20 + leapJ - leapG;
  if (jump - n < 6) n = n - jump + _div(jump + 4, 33) * 33;
  var leap = _mod(_mod(n + 1, 33) - 1, 4);
  if (leap == -1) leap = 4;
  return (leap: leap, gy: gy, march: march);
}

int _g2d(int gy, int gm, int gd) {
  final d = _div((gy + _div(gm - 8, 6) + 100100) * 1461, 4) +
      _div(153 * _mod(gm + 9, 12) + 2, 5) +
      gd -
      34840408;
  return d - _div(_div(gy + 100100 + _div(gm - 8, 6), 100) * 3, 4) + 752;
}

int _j2d(int jy, int jm, int jd) {
  final r = _jalCal(jy);
  return _g2d(r.gy, 3, r.march) +
      (jm - 1) * 31 -
      _div(jm, 7) * (jm - 7) +
      jd -
      1;
}

/// Gregorian epoch millis (local midnight) of a Jalali date.
int jalaliToMillis(int jy, int jm, int jd) {
  final jdn = _j2d(jy, jm, jd);
  // Day number -> Gregorian date, mirroring _d2g in paradise_format.
  var j = 4 * jdn + 139361631;
  j += _div(_div(4 * jdn + 183187720, 146097) * 3, 4) * 4 - 3908;
  final i = _div(_mod(j, 1461), 4) * 5 + 308;
  final gd = _div(_mod(i, 153), 5) + 1;
  final gm = _mod(_div(i, 153), 12) + 1;
  final gy = _div(j, 1461) - 100100 + _div(8 - gm, 6);
  return DateTime(gy, gm, gd).millisecondsSinceEpoch;
}

/// Length of a Jalali month (31 days for months 1-6, 30 for 7-11,
/// 29 or 30 for Esfand depending on the leap year).
int jalaliMonthLength(int jy, int jm) {
  if (jm <= 6) return 31;
  if (jm <= 11) return 30;
  return _jalCal(jy).leap == 0 ? 30 : 29;
}

/// Start (inclusive) and end (exclusive) epoch millis of a Jalali
/// month, for monthly reports (old R-170).
({int startMillis, int endMillis}) jalaliMonthRange(int jy, int jm) {
  final start = jalaliToMillis(jy, jm, 1);
  final int nextJy;
  final int nextJm;
  if (jm == 12) {
    nextJy = jy + 1;
    nextJm = 1;
  } else {
    nextJy = jy;
    nextJm = jm + 1;
  }
  return (startMillis: start, endMillis: jalaliToMillis(nextJy, nextJm, 1));
}

// ---------------------------------------------------------------------------
// Photo validation (old R-136): JPEG, PNG and WebP only, checked by
// magic bytes before the photo is stored. A non-image is rejected
// with a Persian error by the caller.
// ---------------------------------------------------------------------------

/// True when [bytes] start with a JPEG, PNG or WebP magic header.
bool isSupportedImageBytes(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return true; // JPEG
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return true; // PNG
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 && // R
      bytes[1] == 0x49 && // I
      bytes[2] == 0x46 && // F
      bytes[3] == 0x46 && // F
      bytes[8] == 0x57 && // W
      bytes[9] == 0x45 && // E
      bytes[10] == 0x42 && // B
      bytes[11] == 0x50) {
    return true; // WebP
  }
  return false;
}

// ---------------------------------------------------------------------------
// Properties (old R-039, R-082, R-083, R-085, R-086, R-091, R-095,
// R-120, R-176, R-037)
// ---------------------------------------------------------------------------

/// Property kinds. The form asks only the chosen type's physical
/// questions (old R-082): land asks total land area alone; an
/// apartment asks unit area, rooms, floor, total floors, units per
/// floor, year built and deed status.
const List<String> propertyTypes = [
  'apartment',
  'house',
  'land',
  'shop',
  'office',
  'garden',
  'other',
];

/// Land-kind refinements, asked only for land (old R-091).
const List<String> landKinds = [
  'residential',
  'commercial',
  'agricultural',
  'garden',
];

/// Apartment-scope refinements, asked only for apartments (old R-091).
const List<String> apartmentScopes = [
  'residential',
  'commercial',
  'office',
];

/// File purposes: sale or rent (old R-081, R-096).
const List<String> propertyPurposes = ['sale', 'rent'];

/// File statuses. A file is archived only by completing its deal
/// (old R-100, R-169); cancelling the deal returns it to available.
const List<String> propertyStatuses = [
  'available',
  'sold',
  'rented',
  'archived',
];

class PropertyFile {
  PropertyFile({
    required this.id,
    required this.code,
    required this.type,
    required this.purpose,
    this.title = '',
    this.province = 'اردبیل',
    this.city = 'سرعین',
    this.address = '',
    this.areaSqm,
    this.rooms,
    this.floor,
    this.totalFloors,
    this.unitsPerFloor,
    this.yearBuilt,
    this.deedStatus = '',
    this.landKind = '',
    this.apartmentScope = '',
    this.pricePerMetreRial,
    this.totalPriceRial,
    this.rentDepositRial,
    this.monthlyRentRial,
    this.latitude,
    this.longitude,
    this.ownerName = '',
    this.ownerPersonId = '',
    this.ownerPhone = '',
    this.description = '',
    this.status = 'available',
    this.photoPaths = const [],
    this.photoUrls = const [],
    this.createdAtMillis = 0,
    this.updatedAtMillis = 0,
  });

  final String id;

  /// Random 6-digit code, auto-generated, never typed (old R-086).
  final String code;
  final String type;
  final String purpose;
  final String title;

  /// Address defaults (old R-085): province Ardabil, city Sarein.
  /// Neighbourhood/district/street collapse into one [address]
  /// field; coordinates come only from the map/coordinate fields,
  /// never typed as an address part.
  final String province;
  final String city;
  final String address;

  /// Physical fields; only the chosen type's questions are asked
  /// (old R-082). Land uses [areaSqm] as total land area alone.
  final double? areaSqm;
  final int? rooms;
  final int? floor;
  final int? totalFloors;
  final int? unitsPerFloor;
  final int? yearBuilt;
  final String deedStatus;
  final String landKind;
  final String apartmentScope;

  /// Two-way pricing (old R-083): typing either per-metre or total
  /// recomputes the other from the area basis. Both are Rial.
  final int? pricePerMetreRial;
  final int? totalPriceRial;
  final int? rentDepositRial;
  final int? monthlyRentRial;

  /// Location by coordinates (D-023: coordinates fields, not a full
  /// map SDK — see DECISIONS.md). Null when not set.
  final double? latitude;
  final double? longitude;

  /// Main owner: name and phone only (old R-092). The owner never
  /// appears in the preview or a share payload.
  final String ownerName;

  /// Stable owner identity (audit F-28): kept across renames so
  /// the owner's history never splits. '' on legacy files.
  final String ownerPersonId;
  final String ownerPhone;
  final String description;
  final String status;

  /// Photos: local paths (offline-first) and Supabase Storage URLs
  /// once uploaded (old R-040). JPEG/PNG/WebP only (old R-136).
  final List<String> photoPaths;
  final List<String> photoUrls;
  final int createdAtMillis;
  final int updatedAtMillis;

  factory PropertyFile.fromJson(Map<String, dynamic> json) {
    return PropertyFile(
      id: json['id'] as String? ?? '',
      code: json['code'] as String? ?? '',
      type: json['type'] as String? ?? 'apartment',
      purpose: json['purpose'] as String? ?? 'sale',
      title: json['title'] as String? ?? '',
      province: json['province'] as String? ?? 'اردبیل',
      city: json['city'] as String? ?? 'سرعین',
      address: json['address'] as String? ?? '',
      areaSqm: (json['areaSqm'] as num?)?.toDouble(),
      rooms: (json['rooms'] as num?)?.toInt(),
      floor: (json['floor'] as num?)?.toInt(),
      totalFloors: (json['totalFloors'] as num?)?.toInt(),
      unitsPerFloor: (json['unitsPerFloor'] as num?)?.toInt(),
      yearBuilt: (json['yearBuilt'] as num?)?.toInt(),
      deedStatus: json['deedStatus'] as String? ?? '',
      landKind: json['landKind'] as String? ?? '',
      apartmentScope: json['apartmentScope'] as String? ?? '',
      pricePerMetreRial: (json['pricePerMetreRial'] as num?)?.toInt(),
      totalPriceRial: (json['totalPriceRial'] as num?)?.toInt(),
      rentDepositRial: (json['rentDepositRial'] as num?)?.toInt(),
      monthlyRentRial: (json['monthlyRentRial'] as num?)?.toInt(),
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      ownerName: json['ownerName'] as String? ?? '',
      ownerPersonId: json['ownerPersonId'] as String? ?? '',
      ownerPhone: json['ownerPhone'] as String? ?? '',
      description: json['description'] as String? ?? '',
      status: json['status'] as String? ?? 'available',
      photoPaths:
          (json['photoPaths'] as List?)?.map((e) => e.toString()).toList() ??
              const [],
      photoUrls:
          (json['photoUrls'] as List?)?.map((e) => e.toString()).toList() ??
              const [],
      createdAtMillis: (json['createdAtMillis'] as num?)?.toInt() ?? 0,
      updatedAtMillis: (json['updatedAtMillis'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'code': code,
      'type': type,
      'purpose': purpose,
      'title': title,
      'province': province,
      'city': city,
      'address': address,
      if (areaSqm != null) 'areaSqm': areaSqm,
      if (rooms != null) 'rooms': rooms,
      if (floor != null) 'floor': floor,
      if (totalFloors != null) 'totalFloors': totalFloors,
      if (unitsPerFloor != null) 'unitsPerFloor': unitsPerFloor,
      if (yearBuilt != null) 'yearBuilt': yearBuilt,
      'deedStatus': deedStatus,
      'landKind': landKind,
      'apartmentScope': apartmentScope,
      if (pricePerMetreRial != null) 'pricePerMetreRial': pricePerMetreRial,
      if (totalPriceRial != null) 'totalPriceRial': totalPriceRial,
      if (rentDepositRial != null) 'rentDepositRial': rentDepositRial,
      if (monthlyRentRial != null) 'monthlyRentRial': monthlyRentRial,
      if (latitude != null) 'latitude': latitude,
      if (longitude != null) 'longitude': longitude,
      'ownerName': ownerName,
      if (ownerPersonId.isNotEmpty) 'ownerPersonId': ownerPersonId,
      'ownerPhone': ownerPhone,
      'description': description,
      'status': status,
      'photoPaths': photoPaths,
      'photoUrls': photoUrls,
      'createdAtMillis': createdAtMillis,
      'updatedAtMillis': updatedAtMillis,
    };
  }

  PropertyFile copyWith({
    String? type,
    String? purpose,
    String? title,
    String? province,
    String? city,
    String? address,
    double? areaSqm,
    int? rooms,
    int? floor,
    int? totalFloors,
    int? unitsPerFloor,
    int? yearBuilt,
    String? deedStatus,
    String? landKind,
    String? apartmentScope,
    int? pricePerMetreRial,
    int? totalPriceRial,
    int? rentDepositRial,
    int? monthlyRentRial,
    double? latitude,
    double? longitude,
    String? ownerName,
    String? ownerPersonId,
    String? ownerPhone,
    String? description,
    String? status,
    List<String>? photoPaths,
    List<String>? photoUrls,
    int? updatedAtMillis,
  }) {
    return PropertyFile(
      id: id,
      code: code,
      type: type ?? this.type,
      purpose: purpose ?? this.purpose,
      title: title ?? this.title,
      province: province ?? this.province,
      city: city ?? this.city,
      address: address ?? this.address,
      areaSqm: areaSqm ?? this.areaSqm,
      rooms: rooms ?? this.rooms,
      floor: floor ?? this.floor,
      totalFloors: totalFloors ?? this.totalFloors,
      unitsPerFloor: unitsPerFloor ?? this.unitsPerFloor,
      yearBuilt: yearBuilt ?? this.yearBuilt,
      deedStatus: deedStatus ?? this.deedStatus,
      landKind: landKind ?? this.landKind,
      apartmentScope: apartmentScope ?? this.apartmentScope,
      pricePerMetreRial: pricePerMetreRial ?? this.pricePerMetreRial,
      totalPriceRial: totalPriceRial ?? this.totalPriceRial,
      rentDepositRial: rentDepositRial ?? this.rentDepositRial,
      monthlyRentRial: monthlyRentRial ?? this.monthlyRentRial,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      ownerName: ownerName ?? this.ownerName,
      ownerPersonId: ownerPersonId ?? this.ownerPersonId,
      ownerPhone: ownerPhone ?? this.ownerPhone,
      description: description ?? this.description,
      status: status ?? this.status,
      photoPaths: photoPaths ?? this.photoPaths,
      photoUrls: photoUrls ?? this.photoUrls,
      createdAtMillis: createdAtMillis,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
    );
  }

  /// Validation errors for the form. All fields are optional
  /// (old R-039): only impossible values are rejected.
  List<String> validate() {
    final errors = <String>[];
    if (!propertyTypes.contains(type)) errors.add('type');
    if (!propertyPurposes.contains(purpose)) errors.add('purpose');
    if (!propertyStatuses.contains(status)) errors.add('status');
    if (areaSqm != null && areaSqm! <= 0) errors.add('area');
    if (rooms != null && rooms! < 0) errors.add('rooms');
    if (totalFloors != null && totalFloors! <= 0) errors.add('totalFloors');
    if (unitsPerFloor != null && unitsPerFloor! <= 0) {
      errors.add('unitsPerFloor');
    }
    if (pricePerMetreRial != null && pricePerMetreRial! < 0) {
      errors.add('pricePerMetre');
    }
    if (totalPriceRial != null && totalPriceRial! < 0) errors.add('totalPrice');
    if (rentDepositRial != null && rentDepositRial! < 0) {
      errors.add('rentDeposit');
    }
    if (monthlyRentRial != null && monthlyRentRial! < 0) {
      errors.add('monthlyRent');
    }
    if (latitude != null && (latitude! < -90 || latitude! > 90)) {
      errors.add('latitude');
    }
    if (longitude != null && (longitude! < -180 || longitude! > 180)) {
      errors.add('longitude');
    }
    return errors;
  }

  /// Total price from per-metre price and area (old R-083).
  /// Null when either input is missing.
  static int? totalFromPerMetre(int? perMetreRial, double? areaSqm) {
    if (perMetreRial == null || areaSqm == null || areaSqm <= 0) {
      return null;
    }
    return (perMetreRial * areaSqm).round();
  }

  /// Per-metre price from total price and area (old R-083).
  static int? perMetreFromTotal(int? totalRial, double? areaSqm) {
    if (totalRial == null || areaSqm == null || areaSqm <= 0) {
      return null;
    }
    return (totalRial / areaSqm).round();
  }

  /// Customer preview (old R-093, R-120): the detail page opens on
  /// this face first. It NEVER contains the owner, the file code,
  /// the street address, the coordinates or the internal status.
  Map<String, dynamic> toPublicJson() {
    return {
      'type': type,
      'purpose': purpose,
      'title': title,
      'province': province,
      'city': city,
      if (areaSqm != null) 'areaSqm': areaSqm,
      if (rooms != null) 'rooms': rooms,
      if (floor != null) 'floor': floor,
      if (totalPriceRial != null) 'totalPriceRial': totalPriceRial,
      if (pricePerMetreRial != null) 'pricePerMetreRial': pricePerMetreRial,
      if (rentDepositRial != null) 'rentDepositRial': rentDepositRial,
      if (monthlyRentRial != null) 'monthlyRentRial': monthlyRentRial,
      'photoUrls': photoUrls,
      'description': description,
    };
  }
}

/// Sorts property files for the list (old R-176): newest first by
/// default; [sort] is 'newest', 'priceAsc', 'priceDesc' or 'areaDesc'.
List<PropertyFile> sortProperties(List<PropertyFile> files, String sort) {
  final sorted = List<PropertyFile>.of(files);
  int priceOf(PropertyFile f) => f.totalPriceRial ?? 0;
  switch (sort) {
    case 'priceAsc':
      sorted.sort((a, b) => priceOf(a).compareTo(priceOf(b)));
      break;
    case 'priceDesc':
      sorted.sort((a, b) => priceOf(b).compareTo(priceOf(a)));
      break;
    case 'areaDesc':
      sorted.sort(
        (a, b) => (b.areaSqm ?? 0).compareTo(a.areaSqm ?? 0),
      );
      break;
    case 'newest':
    default:
      sorted.sort((a, b) => b.createdAtMillis.compareTo(a.createdAtMillis));
  }
  return sorted;
}

/// Filters the files list (old R-176, R-080, R-081, R-096): tabs
/// all/sale/rent plus a search over title, code, city and type.
/// [type] and [status] narrow further ('all' keeps everything).
/// Persian/Arabic letter forms compare equal and the ZWNJ is
/// ignored, per docs/PERSIAN_RTL.md.
List<PropertyFile> filterProperties(
  List<PropertyFile> files,
  String purposeTab,
  String query, {
  String type = 'all',
  String status = 'all',
}) {
  final q = _searchKey(query);
  return files.where((f) {
    if (purposeTab != 'all' && f.purpose != purposeTab) return false;
    if (type != 'all' && f.type != type) return false;
    if (status != 'all' && f.status != status) return false;
    if (q.isEmpty) return true;
    final hay = _searchKey(
      '${f.title} ${f.code} ${f.city} ${f.province} ${f.type} ${f.address}',
    );
    return hay.contains(q);
  }).toList();
}

String _searchKey(String text) {
  return normalizeDigits(text)
      .replaceAll('ي', 'ی')
      .replaceAll('ك', 'ک')
      .replaceAll('‌', '')
      .trim();
}

// ---------------------------------------------------------------------------
// Deals (old R-042..R-044, R-097..R-100, R-102, R-103, R-169, R-177)
// NOTE: the separate People register (old R-097) was removed by owner
// order — deals, obligations and property files carry buyer/seller/
// owner names as PLAIN TEXT fields, so nothing depends on person
// records. Legacy person rows in trash keep their 30-day purge.
// ---------------------------------------------------------------------------

/// One commission receipt: a payment toward the deal's total
/// commission. A receipt may come from a bank transaction, a cheque
/// or an installment plan (old R-099, R-103).
class CommissionReceipt {
  CommissionReceipt({
    required this.id,
    required this.amountRial,
    required this.dateMillis,
    this.kind = 'receipt',
    this.note = '',
    this.transactionId = '',
  });

  final String id;
  final int amountRial;
  final int dateMillis;

  /// 'receipt' | 'cheque' | 'installment' | 'bank'.
  final String kind;
  final String note;

  /// The bank SMS transaction this receipt came from (old R-102),
  /// '' when the receipt was entered by hand. The server stores it
  /// with the receipt; it is never required.
  final String transactionId;

  factory CommissionReceipt.fromJson(Map<String, dynamic> json) {
    return CommissionReceipt(
      id: json['id'] as String? ?? '',
      amountRial: (json['amountRial'] as num?)?.toInt() ?? 0,
      dateMillis: (json['dateMillis'] as num?)?.toInt() ?? 0,
      kind: json['kind'] as String? ?? 'receipt',
      note: json['note'] as String? ?? '',
      transactionId: json['transactionId'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'amountRial': amountRial,
      'dateMillis': dateMillis,
      'kind': kind,
      'note': note,
      if (transactionId.isNotEmpty) 'transactionId': transactionId,
    };
  }
}

class Deal {
  Deal({
    required this.id,
    required this.propertyId,
    required this.propertyCode,
    required this.kind,
    required this.finalPriceRial,
    required this.totalCommissionRial,
    this.buyerName = '',
    this.buyerPersonId = '',
    this.sellerName = '',
    this.sellerPersonId = '',
    this.notes = '',
    this.status = 'active',
    this.receipts = const [],
    this.createdAtMillis = 0,
    this.updatedAtMillis = 0,
    this.completedAtMillis,
  });

  final String id;
  final String propertyId;
  final String propertyCode;

  /// 'buy' | 'sell' | 'rent' (old R-042).
  final String kind;
  final int finalPriceRial;

  /// Total commission; the automatic split is half/half (old R-097).
  final int totalCommissionRial;

  /// Buyer/seller are plain text names, not person records
  /// (old R-097).
  final String buyerName;

  /// Stable counterparty identities (audit F-28), kept across
  /// renames. '' on legacy deals.
  final String buyerPersonId;
  final String sellerName;
  final String sellerPersonId;
  final String notes;

  /// 'draft' | 'active' | 'completed' | 'cancelled'.
  final String status;
  final List<CommissionReceipt> receipts;
  final int createdAtMillis;
  final int updatedAtMillis;
  final int? completedAtMillis;

  factory Deal.fromJson(Map<String, dynamic> json) {
    return Deal(
      id: json['id'] as String? ?? '',
      propertyId: json['propertyId'] as String? ?? '',
      propertyCode: json['propertyCode'] as String? ?? '',
      kind: json['kind'] as String? ?? 'sell',
      finalPriceRial: (json['finalPriceRial'] as num?)?.toInt() ?? 0,
      totalCommissionRial: (json['totalCommissionRial'] as num?)?.toInt() ?? 0,
      buyerName: json['buyerName'] as String? ?? '',
      buyerPersonId: json['buyerPersonId'] as String? ?? '',
      sellerName: json['sellerName'] as String? ?? '',
      sellerPersonId: json['sellerPersonId'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
      status: json['status'] as String? ?? 'active',
      receipts: (json['receipts'] as List?)
              ?.map((e) => CommissionReceipt.fromJson(
                    Map<String, dynamic>.from(e as Map),
                  ))
              .toList() ??
          const [],
      createdAtMillis: (json['createdAtMillis'] as num?)?.toInt() ?? 0,
      updatedAtMillis: (json['updatedAtMillis'] as num?)?.toInt() ?? 0,
      completedAtMillis: (json['completedAtMillis'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'propertyId': propertyId,
      'propertyCode': propertyCode,
      'kind': kind,
      'finalPriceRial': finalPriceRial,
      'totalCommissionRial': totalCommissionRial,
      'buyerName': buyerName,
      if (buyerPersonId.isNotEmpty) 'buyerPersonId': buyerPersonId,
      'sellerName': sellerName,
      if (sellerPersonId.isNotEmpty) 'sellerPersonId': sellerPersonId,
      'notes': notes,
      'status': status,
      'receipts': receipts.map((r) => r.toJson()).toList(),
      'createdAtMillis': createdAtMillis,
      'updatedAtMillis': updatedAtMillis,
      if (completedAtMillis != null) 'completedAtMillis': completedAtMillis,
    };
  }

  /// Automatic half split of the total commission (old R-097).
  /// An odd Rial total gives the extra Rial to the second half, so
  /// the two halves always add back to the total exactly.
  (int firstHalf, int secondHalf) commissionSplit() {
    final first = totalCommissionRial ~/ 2;
    return (first, totalCommissionRial - first);
  }

  /// Commission already received, summed over receipts.
  /// Paid-out commission records (kind 'paid', audit F-28) are
  /// real payment links on the deal but are NOT receipts of
  /// money in, so they never inflate the received total.
  int get receivedCommissionRial => receipts
      .where((r) => r.kind != 'paid')
      .fold(0, (sum, r) => sum + r.amountRial);

  /// Commission paid out to a colleague/partner, summed over
  /// the 'paid' payment records (audit F-28).
  int get paidCommissionRial => receipts
      .where((r) => r.kind == 'paid')
      .fold(0, (sum, r) => sum + r.amountRial);

  /// Over-received commission (audit F-28): received beyond the
  /// deal total. The total is never silently inflated to hide
  /// it; the excess stays visible as a credit owed back / to
  /// settle, and remaining clamps at zero.
  int get overReceivedCommissionRial {
    final excess = receivedCommissionRial - totalCommissionRial;
    return excess > 0 ? excess : 0;
  }

  /// Commission still outstanding. Never negative: over-receipts
  /// clamp to zero here; validation rejects them on entry.
  int get remainingCommissionRial {
    final rest = totalCommissionRial - receivedCommissionRial;
    return rest < 0 ? 0 : rest;
  }

  /// A receipt is valid only when it is positive and does not push
  /// received commission past the total (old R-103).
  bool canAddReceipt(int amountRial) {
    return amountRial > 0 &&
        receivedCommissionRial + amountRial <= totalCommissionRial;
  }

  /// A deal completes only when the commission is fully received
  /// (old R-169). Completing archives its file; the caller applies
  /// the file status change.
  bool get canComplete => status == 'active' && remainingCommissionRial == 0;

  Deal copyWith({
    String? propertyId,
    String? propertyCode,
    String? kind,
    int? finalPriceRial,
    int? totalCommissionRial,
    String? buyerName,
    String? buyerPersonId,
    String? sellerName,
    String? sellerPersonId,
    String? notes,
    String? status,
    List<CommissionReceipt>? receipts,
    int? createdAtMillis,
    int? updatedAtMillis,
    int? completedAtMillis,
  }) {
    return Deal(
      id: id,
      propertyId: propertyId ?? this.propertyId,
      propertyCode: propertyCode ?? this.propertyCode,
      kind: kind ?? this.kind,
      finalPriceRial: finalPriceRial ?? this.finalPriceRial,
      totalCommissionRial: totalCommissionRial ?? this.totalCommissionRial,
      buyerName: buyerName ?? this.buyerName,
      buyerPersonId: buyerPersonId ?? this.buyerPersonId,
      sellerName: sellerName ?? this.sellerName,
      sellerPersonId: sellerPersonId ?? this.sellerPersonId,
      notes: notes ?? this.notes,
      status: status ?? this.status,
      receipts: receipts ?? this.receipts,
      createdAtMillis: createdAtMillis ?? this.createdAtMillis,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
      completedAtMillis: completedAtMillis ?? this.completedAtMillis,
    );
  }
}

// ---------------------------------------------------------------------------
// Obligations: cheques, installments, debts (old R-105, R-152..R-154,
// R-165, R-178, R-104)
// ---------------------------------------------------------------------------

/// Due alerts (old R-104): deal payment plans due within 7 days or
/// overdue; cheque alerts re-fire at 3 days.
const int obligationDueSoonDays = 7;
const int chequeAlertDays = 3;

/// One settlement against an obligation (old R-178): the amount
/// paid and when. The list is the settlement history — partial
/// settlements accumulate here, so the owner can see every payment
/// with its date instead of only the running total.
class SettlementRecord {
  SettlementRecord({
    required this.amountRial,
    required this.dateMillis,
    this.transactionId = '',
  });

  final int amountRial;
  final int dateMillis;

  /// Bank transaction that settled this amount (R-351), '' for a
  /// hand-recorded settlement. This is the idempotency key that
  /// stops re-saving a reason from settling an obligation twice.
  final String transactionId;

  factory SettlementRecord.fromJson(Map<String, dynamic> json) {
    return SettlementRecord(
      amountRial: (json['amountRial'] as num?)?.toInt() ?? 0,
      dateMillis: (json['dateMillis'] as num?)?.toInt() ?? 0,
      transactionId: json['transactionId'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'amountRial': amountRial,
      'dateMillis': dateMillis,
      if (transactionId.isNotEmpty) 'transactionId': transactionId,
    };
  }
}

class Obligation {
  Obligation({
    required this.id,
    required this.kind,
    required this.title,
    required this.amountRial,
    this.paidRial = 0,
    required this.dueDateMillis,
    this.personName = '',
    this.personId = '',
    this.dealId = '',
    this.propertyId = '',
    this.sourceTransactionId = '',
    this.status = 'pending',
    this.notes = '',
    this.chequeNumber = '',
    this.bankName = '',
    this.installmentCount = 0,
    this.settlements = const [],
    this.direction = 'payable',
    this.createdAtMillis = 0,
    this.updatedAtMillis = 0,
  });

  final String id;

  /// 'cheque' | 'installment' | 'debt'.
  final String kind;
  final String title;
  final int amountRial;

  /// Settled so far; partial settlement is allowed (old R-153).
  final int paidRial;
  final int dueDateMillis;
  final String personName;

  /// Stable counterparty identity (audit F-28), kept across
  /// renames. '' on legacy obligations.
  final String personId;
  final String dealId;

  /// Property file this obligation belongs to (rent schedules,
  /// audit F-28): the next-rent obligation links its file and
  /// tenant instead of floating unlinked. '' when none.
  final String propertyId;

  /// Transaction that created this obligation (rent schedule /
  /// reason-created record), '' when hand-created. The link
  /// that lets unlink/reject reverse exactly what a reason
  /// created, and re-saving never duplicate it.
  final String sourceTransactionId;

  /// 'pending' | 'partial' | 'settled' | 'bounced'. Overdue is
  /// computed from the due date, never stored.
  final String status;
  final String notes;

  /// Cheque-only fields (old R-152): the cheque number and the
  /// bank it is drawn on. Empty for other kinds.
  final String chequeNumber;
  final String bankName;

  /// Installment-only field (old R-152): how many installments
  /// the plan has in total. 0 means "not set / not an installment
  /// plan".
  final int installmentCount;

  /// Settlement history (old R-178): one record per settle call,
  /// in order. Empty for obligations created before this field
  /// existed; [paidRial] stays the source of truth for the balance.
  final List<SettlementRecord> settlements;

  /// 'payable' (the owner owes / must pay) or 'receivable'
  /// (someone owes the owner) (R-351). Legacy obligations are all
  /// payable, which is what the Obligations page always meant.
  final String direction;
  final int createdAtMillis;
  final int updatedAtMillis;

  factory Obligation.fromJson(Map<String, dynamic> json) {
    return Obligation(
      id: json['id'] as String? ?? '',
      kind: json['kind'] as String? ?? 'cheque',
      title: json['title'] as String? ?? '',
      amountRial: (json['amountRial'] as num?)?.toInt() ?? 0,
      paidRial: (json['paidRial'] as num?)?.toInt() ?? 0,
      dueDateMillis: (json['dueDateMillis'] as num?)?.toInt() ?? 0,
      personName: json['personName'] as String? ?? '',
      personId: json['personId'] as String? ?? '',
      dealId: json['dealId'] as String? ?? '',
      propertyId: json['propertyId'] as String? ?? '',
      sourceTransactionId: json['sourceTransactionId'] as String? ?? '',
      status: json['status'] as String? ?? 'pending',
      notes: json['notes'] as String? ?? '',
      chequeNumber: json['chequeNumber'] as String? ?? '',
      bankName: json['bankName'] as String? ?? '',
      installmentCount: (json['installmentCount'] as num?)?.toInt() ?? 0,
      settlements: (json['settlements'] as List?)
              ?.map((e) => SettlementRecord.fromJson(
                    Map<String, dynamic>.from(e as Map),
                  ))
              .toList() ??
          const [],
      direction: json['direction'] as String? ?? 'payable',
      createdAtMillis: (json['createdAtMillis'] as num?)?.toInt() ?? 0,
      updatedAtMillis: (json['updatedAtMillis'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'kind': kind,
      'title': title,
      'amountRial': amountRial,
      'paidRial': paidRial,
      'dueDateMillis': dueDateMillis,
      'personName': personName,
      if (personId.isNotEmpty) 'personId': personId,
      'dealId': dealId,
      if (propertyId.isNotEmpty) 'propertyId': propertyId,
      if (sourceTransactionId.isNotEmpty)
        'sourceTransactionId': sourceTransactionId,
      'status': status,
      'notes': notes,
      if (chequeNumber.isNotEmpty) 'chequeNumber': chequeNumber,
      if (bankName.isNotEmpty) 'bankName': bankName,
      if (installmentCount > 0) 'installmentCount': installmentCount,
      if (settlements.isNotEmpty)
        'settlements': settlements.map((s) => s.toJson()).toList(),
      if (direction != 'payable') 'direction': direction,
      'createdAtMillis': createdAtMillis,
      'updatedAtMillis': updatedAtMillis,
    };
  }

  /// Live remaining balance (old R-153).
  int get remainingRial {
    final rest = amountRial - paidRial;
    return rest < 0 ? 0 : rest;
  }

  /// Overpayment credit (audit F-28): settlement money beyond
  /// the obligation amount. Settlement records keep the FULL
  /// amount paid (paidRial caps at the obligation total), so
  /// the excess is derived here and never vanishes — it is a
  /// credit the owner can see and settle against the next due.
  int get overpaidRial {
    final recorded =
        settlements.fold(0, (sum, record) => sum + record.amountRial);
    final excess = recorded - amountRial;
    if (excess > 0) return excess;
    final paidExcess = paidRial - amountRial;
    return paidExcess > 0 ? paidExcess : 0;
  }

  bool get isSettled => remainingRial == 0;

  bool get isOverdue {
    if (isSettled) return false;
    return dueDateMillis < DateTime.now().millisecondsSinceEpoch &&
        dueDateMillis != 0;
  }

  /// Due within [days] from [nowMillis] (and not settled).
  bool dueWithin(int days, int nowMillis) {
    if (isSettled || dueDateMillis == 0) return false;
    final limit = nowMillis + days * 24 * 60 * 60 * 1000;
    return dueDateMillis <= limit;
  }

  /// Alert rule (old R-104): cheques alert at 3 days, everything
  /// else at 7 days; overdue always alerts.
  bool get needsAlert {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (isSettled || direction == 'receivable') return false;
    if (dueDateMillis < now) return true;
    final days = kind == 'cheque' ? chequeAlertDays : obligationDueSoonDays;
    return dueWithin(days, now);
  }

  /// Settles [amountRial] against the remaining balance. Throws
  /// [ArgumentError] on a non-positive amount or an overpayment.
  /// Each settle appends a dated [SettlementRecord] to the history
  /// (old R-178); the balance rule is unchanged.
  Obligation settle(int amountRial, int nowMillis,
      {String transactionId = ''}) {
    if (amountRial <= 0) {
      throw ArgumentError('Settlement amount must be positive.');
    }
    if (amountRial > remainingRial) {
      throw ArgumentError('Settlement exceeds the remaining balance.');
    }
    final paid = paidRial + amountRial;
    return Obligation(
      id: id,
      kind: kind,
      title: title,
      amountRial: this.amountRial,
      paidRial: paid,
      dueDateMillis: dueDateMillis,
      personName: personName,
      personId: personId,
      dealId: dealId,
      propertyId: propertyId,
      sourceTransactionId: sourceTransactionId,
      status: paid >= this.amountRial ? 'settled' : 'partial',
      notes: notes,
      chequeNumber: chequeNumber,
      bankName: bankName,
      installmentCount: installmentCount,
      settlements: [
        ...settlements,
        SettlementRecord(
          amountRial: amountRial,
          dateMillis: nowMillis,
          transactionId: transactionId,
        ),
      ],
      direction: direction,
      createdAtMillis: createdAtMillis,
      updatedAtMillis: nowMillis,
    );
  }

  Obligation copyWith({
    String? status,
    String? title,
    String? notes,
    String? chequeNumber,
    String? bankName,
    int? installmentCount,
    int? updatedAtMillis,
    String? personName,
    String? personId,
    String? dealId,
    String? propertyId,
    String? sourceTransactionId,
    int? amountRial,
    int? paidRial,
    int? dueDateMillis,
    String? direction,
    List<SettlementRecord>? settlements,
  }) {
    return Obligation(
      id: id,
      kind: kind,
      title: title ?? this.title,
      amountRial: amountRial ?? this.amountRial,
      paidRial: paidRial ?? this.paidRial,
      dueDateMillis: dueDateMillis ?? this.dueDateMillis,
      personName: personName ?? this.personName,
      personId: personId ?? this.personId,
      dealId: dealId ?? this.dealId,
      propertyId: propertyId ?? this.propertyId,
      sourceTransactionId: sourceTransactionId ?? this.sourceTransactionId,
      status: status ?? this.status,
      notes: notes ?? this.notes,
      chequeNumber: chequeNumber ?? this.chequeNumber,
      bankName: bankName ?? this.bankName,
      installmentCount: installmentCount ?? this.installmentCount,
      settlements: settlements ?? this.settlements,
      direction: direction ?? this.direction,
      createdAtMillis: createdAtMillis,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
    );
  }
}

/// Recomputes an obligation's paid/status from its stored
/// settlement history (R-357), preserving a legacy paid base
/// that has no settlement records. Used when a cross-entity
/// link is cleared on delete, so the derived settlement state
/// is re-derived from the records instead of trusting a stale
/// cached total. Pure: same input, same output.
Obligation recomputeObligationSettlement(Obligation obligation) {
  final recorded =
      obligation.settlements.fold(0, (sum, record) => sum + record.amountRial);
  var paid = obligation.paidRial > recorded ? obligation.paidRial : recorded;
  if (paid > obligation.amountRial) paid = obligation.amountRial;
  final status = paid >= obligation.amountRial && obligation.amountRial > 0
      ? 'settled'
      : paid > 0
          ? 'partial'
          : obligation.status == 'bounced'
              ? 'bounced'
              : 'pending';
  return obligation.copyWith(paidRial: paid, status: status);
}

/// Upcoming dues, soonest first, for the Obligations page overview
/// (old R-165, R-178): all unpaid dues sorted by date.
List<Obligation> upcomingDues(List<Obligation> obligations, int nowMillis) {
  final open = obligations
      .where((o) => !o.isSettled && o.direction != 'receivable')
      .toList();
  open.sort((a, b) => a.dueDateMillis.compareTo(b.dueDateMillis));
  return open;
}

/// Due-range filter bounds (old R-178): 'today', 'week' (today
/// plus the next 6 days), 'month' (the current Jalali month) or
/// 'custom' (the caller's from/to, end exclusive). 'all' covers
/// every due date. Start is inclusive, end is exclusive.
({int startMillis, int endMillis}) dueRangeBounds(
  String range,
  int nowMillis, {
  int? customStartMillis,
  int? customEndMillis,
}) {
  const dayMillis = 24 * 60 * 60 * 1000;
  final now = DateTime.fromMillisecondsSinceEpoch(nowMillis);
  final todayStart = DateTime(now.year, now.month, now.day);
  switch (range) {
    case 'today':
      return (
        startMillis: todayStart.millisecondsSinceEpoch,
        endMillis: todayStart.millisecondsSinceEpoch + dayMillis,
      );
    case 'week':
      return (
        startMillis: todayStart.millisecondsSinceEpoch,
        endMillis: todayStart.millisecondsSinceEpoch + 7 * dayMillis,
      );
    case 'month':
      final jalali = _millisToJalali(nowMillis);
      return jalaliMonthRange(jalali.jy, jalali.jm);
    case 'custom':
      return (
        startMillis: customStartMillis ?? 0,
        endMillis: customEndMillis ?? todayStart.millisecondsSinceEpoch,
      );
    case 'all':
    default:
      return (startMillis: 0, endMillis: 1 << 62);
  }
}

/// True when [obligation] falls due inside [startMillis]
/// (inclusive) to [endMillis] (exclusive).
bool obligationInDueRange(
  Obligation obligation,
  int startMillis,
  int endMillis,
) {
  return obligation.dueDateMillis >= startMillis &&
      obligation.dueDateMillis < endMillis;
}

/// Filters obligations to a due range (old R-178).
List<Obligation> filterObligationsByDueRange(
  List<Obligation> obligations,
  String range,
  int nowMillis, {
  int? customStartMillis,
  int? customEndMillis,
}) {
  final bounds = dueRangeBounds(
    range,
    nowMillis,
    customStartMillis: customStartMillis,
    customEndMillis: customEndMillis,
  );
  return obligations
      .where(
        (o) => obligationInDueRange(o, bounds.startMillis, bounds.endMillis),
      )
      .toList();
}

/// Remaining balance of open obligations due inside the current
/// Jalali month (old R-165): the monthly total in the overview.
int monthlyObligationsRemaining(
  List<Obligation> obligations,
  int nowMillis,
) {
  final jalali = _millisToJalali(nowMillis);
  final range = jalaliMonthRange(jalali.jy, jalali.jm);
  var total = 0;
  for (final o in obligations) {
    if (o.isSettled || o.direction == 'receivable') continue;
    if (obligationInDueRange(o, range.startMillis, range.endMillis)) {
      total += o.remainingRial;
    }
  }
  return total;
}

/// Gregorian epoch millis -> Jalali (year, month, day), the reverse
/// of [jalaliToMillis]. Used by the due-range and monthly helpers.
({int jy, int jm, int jd}) jalaliPartsFromMillis(int millis) =>
    _millisToJalali(millis);

/// Adds [months] Jalali calendar months to [millis], keeping the
/// local time of day and clamping the day to the target month's
/// length (31 Shahrivar + 1 month = 30 Mehr, never 1 Aban).
/// Rent schedules use this (audit F-28): a fixed +30 days drifts
/// against the Jalali month rent is actually paid by.
int addJalaliMonths(int millis, int months) {
  final j = _millisToJalali(millis);
  final total = (j.jy * 12 + (j.jm - 1)) + months;
  final jy = total ~/ 12;
  final jm = total % 12 + 1;
  final length = jalaliMonthLength(jy, jm);
  final jd = j.jd > length ? length : j.jd;
  final dayStart = jalaliToMillis(jy, jm, jd);
  final original = DateTime.fromMillisecondsSinceEpoch(millis);
  final originalDayStart = DateTime(original.year, original.month, original.day)
      .millisecondsSinceEpoch;
  return dayStart + (millis - originalDayStart);
}

({int jy, int jm, int jd}) _millisToJalali(int millis) {
  final date = DateTime.fromMillisecondsSinceEpoch(millis);
  final jdn = _g2d(date.year, date.month, date.day);
  // The Jalali year starts in March, so it is the Gregorian year
  // minus 621, or one less when the date falls before Farvardin 1.
  var jy = date.year - 621;
  var start = _j2d(jy, 1, 1);
  if (jdn < start) {
    jy -= 1;
    start = _j2d(jy, 1, 1);
  }
  var remaining = jdn - start;
  var jm = 1;
  while (jm <= 12) {
    final len = jalaliMonthLength(jy, jm);
    if (remaining < len) break;
    remaining -= len;
    jm++;
  }
  return (jy: jy, jm: jm, jd: remaining + 1);
}

// ---------------------------------------------------------------------------
// Accounting: double-entry journal (old R-010, R-048, R-016, R-170)
// ---------------------------------------------------------------------------

/// One side of a double-entry line: an account and a debit or a
/// credit amount in Rial. Exactly one of the two is non-zero.
class JournalLine {
  JournalLine({required this.account, this.debitRial = 0, this.creditRial = 0});

  final String account;
  final int debitRial;
  final int creditRial;

  factory JournalLine.fromJson(Map<String, dynamic> json) {
    return JournalLine(
      account: json['account'] as String? ?? '',
      debitRial: (json['debitRial'] as num?)?.toInt() ?? 0,
      creditRial: (json['creditRial'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'account': account,
      'debitRial': debitRial,
      'creditRial': creditRial,
    };
  }
}

class JournalEntry {
  JournalEntry({
    required this.id,
    required this.dateMillis,
    required this.description,
    required this.kind,
    required this.lines,
    this.dealId = '',
    this.transactionId = '',
    this.createdAtMillis = 0,
    int? updatedAtMillis,
  }) : updatedAtMillis = updatedAtMillis ?? createdAtMillis;

  final String id;
  final int dateMillis;
  final String description;

  /// 'income' | 'expense' | 'transfer'. A transfer between the
  /// owner's own accounts is neither income nor expense (old R-010).
  final String kind;
  final List<JournalLine> lines;
  final String dealId;

  /// Ledger transaction this journal entry books (audit F-28
  /// journal reconciliation): the link that stops the journal
  /// and the bank ledger double-counting the same money in
  /// reports. '' for a pure journal entry with no bank leg.
  final String transactionId;
  final int createdAtMillis;

  /// Last modification (deal-link clear, restore): the
  /// last-write-wins clock for sync (audit F-12). Rows written
  /// before this field existed fall back to [createdAtMillis].
  final int updatedAtMillis;

  factory JournalEntry.fromJson(Map<String, dynamic> json) {
    return JournalEntry(
      id: json['id'] as String? ?? '',
      dateMillis: (json['dateMillis'] as num?)?.toInt() ?? 0,
      description: json['description'] as String? ?? '',
      kind: json['kind'] as String? ?? 'expense',
      lines: (json['lines'] as List?)
              ?.map((e) => JournalLine.fromJson(
                    Map<String, dynamic>.from(e as Map),
                  ))
              .toList() ??
          const [],
      dealId: json['dealId'] as String? ?? '',
      transactionId: json['transactionId'] as String? ?? '',
      createdAtMillis: (json['createdAtMillis'] as num?)?.toInt() ?? 0,
      updatedAtMillis: (json['updatedAtMillis'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'dateMillis': dateMillis,
      'description': description,
      'kind': kind,
      'lines': lines.map((l) => l.toJson()).toList(),
      'dealId': dealId,
      if (transactionId.isNotEmpty) 'transactionId': transactionId,
      'createdAtMillis': createdAtMillis,
      'updatedAtMillis': updatedAtMillis,
    };
  }

  int get totalDebits => lines.fold(0, (s, l) => s + l.debitRial);
  int get totalCredits => lines.fold(0, (s, l) => s + l.creditRial);

  /// Double-entry balance: debits equal credits, both positive,
  /// at least two lines, every line one-sided.
  bool get isBalanced {
    if (lines.length < 2) return false;
    if (totalDebits <= 0 || totalCredits <= 0) return false;
    if (totalDebits != totalCredits) return false;
    for (final line in lines) {
      if (line.account.isEmpty) return false;
      final oneSided = (line.debitRial > 0 && line.creditRial == 0) ||
          (line.creditRial > 0 && line.debitRial == 0);
      if (!oneSided) return false;
    }
    return true;
  }

  JournalEntry copyWith({
    String? dealId,
    String? transactionId,
    String? description,
    int? updatedAtMillis,
  }) {
    return JournalEntry(
      id: id,
      dateMillis: dateMillis,
      description: description ?? this.description,
      kind: kind,
      lines: lines,
      dealId: dealId ?? this.dealId,
      transactionId: transactionId ?? this.transactionId,
      createdAtMillis: createdAtMillis,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
    );
  }

  /// Income: debit the bank/cash account, credit the income account.
  static JournalEntry income({
    required String id,
    required int dateMillis,
    required String description,
    required int amountRial,
    required String toAccount,
    String incomeAccount = 'income',
    String dealId = '',
    String transactionId = '',
  }) {
    return JournalEntry(
      id: id,
      dateMillis: dateMillis,
      description: description,
      kind: 'income',
      lines: [
        JournalLine(account: toAccount, debitRial: amountRial),
        JournalLine(account: incomeAccount, creditRial: amountRial),
      ],
      dealId: dealId,
      transactionId: transactionId,
      createdAtMillis: dateMillis,
    );
  }

  /// Expense: debit the expense account, credit the bank/cash account.
  static JournalEntry expense({
    required String id,
    required int dateMillis,
    required String description,
    required int amountRial,
    required String fromAccount,
    String expenseAccount = 'expense',
    String transactionId = '',
  }) {
    return JournalEntry(
      id: id,
      dateMillis: dateMillis,
      description: description,
      kind: 'expense',
      lines: [
        JournalLine(account: expenseAccount, debitRial: amountRial),
        JournalLine(account: fromAccount, creditRial: amountRial),
      ],
      transactionId: transactionId,
      createdAtMillis: dateMillis,
    );
  }

  /// Transfer between the owner's own accounts (old R-010): debit
  /// the destination, credit the source. Kind is 'transfer', never
  /// income or expense, so reports exclude it from both totals.
  static JournalEntry transfer({
    required String id,
    required int dateMillis,
    required String description,
    required int amountRial,
    required String fromAccount,
    required String toAccount,
    String transactionId = '',
  }) {
    return JournalEntry(
      id: id,
      dateMillis: dateMillis,
      description: description,
      kind: 'transfer',
      lines: [
        JournalLine(account: toAccount, debitRial: amountRial),
        JournalLine(account: fromAccount, creditRial: amountRial),
      ],
      transactionId: transactionId,
      createdAtMillis: dateMillis,
    );
  }
}

/// Monthly cash-flow totals over journal entries (old R-170):
/// transfers are excluded from both income and expense.
({int incomeRial, int expenseRial, int netRial}) cashFlowReport(
  List<JournalEntry> entries,
  int startMillis,
  int endMillis,
) {
  var income = 0;
  var expense = 0;
  for (final entry in entries) {
    if (entry.dateMillis < startMillis || entry.dateMillis >= endMillis) {
      continue;
    }
    if (entry.kind == 'income') income += entry.totalCredits;
    if (entry.kind == 'expense') expense += entry.totalDebits;
  }
  return (incomeRial: income, expenseRial: expense, netRial: income - expense);
}

/// Cash flow per bank account (old R-170): the same totals as
/// [cashFlowReport], broken down by the journal account that
/// received the income (the debit line of an income entry) or paid
/// the expense (the credit line of an expense entry). Transfers are
/// excluded from both sides, like the totals. Accounts are the
/// journal's own account names — the bank/cash account the owner
/// typed on each entry.
Map<String, ({int incomeRial, int expenseRial, int netRial})>
    cashFlowReportByAccount(
  List<JournalEntry> entries,
  int startMillis,
  int endMillis,
) {
  final byAccount = <String, ({int income, int expense})>{};
  for (final entry in entries) {
    if (entry.dateMillis < startMillis || entry.dateMillis >= endMillis) {
      continue;
    }
    if (entry.kind == 'income') {
      for (final line in entry.lines) {
        if (line.debitRial <= 0) continue;
        final current = byAccount[line.account] ?? (income: 0, expense: 0);
        byAccount[line.account] = (
          income: current.income + line.debitRial,
          expense: current.expense,
        );
      }
    } else if (entry.kind == 'expense') {
      for (final line in entry.lines) {
        if (line.creditRial <= 0) continue;
        final current = byAccount[line.account] ?? (income: 0, expense: 0);
        byAccount[line.account] = (
          income: current.income,
          expense: current.expense + line.creditRial,
        );
      }
    }
  }
  return byAccount.map(
    (account, totals) => MapEntry(
      account,
      (
        incomeRial: totals.income,
        expenseRial: totals.expense,
        netRial: totals.income - totals.expense,
      ),
    ),
  );
}

/// Commission report (old R-170): received vs remaining, per deal
/// and in total.
({
  int receivedRial,
  int remainingRial,
  int totalRial,
  int overReceivedRial,
  int paidRial
}) commissionReport(
  List<Deal> deals,
) {
  var received = 0;
  var remaining = 0;
  var total = 0;
  var overReceived = 0;
  var paid = 0;
  for (final deal in deals) {
    received += deal.receivedCommissionRial;
    remaining += deal.remainingCommissionRial;
    total += deal.totalCommissionRial;
    overReceived += deal.overReceivedCommissionRial;
    paid += deal.paidCommissionRial;
  }
  return (
    receivedRial: received,
    remainingRial: remaining,
    totalRial: total,
    overReceivedRial: overReceived,
    paidRial: paid,
  );
}

// ---------------------------------------------------------------------------
// Personal assets (old R-004, R-035, R-065..R-067, R-036, R-119, R-064,
// R-066, R-182, R-238)
// ---------------------------------------------------------------------------

/// Personal asset kinds. Cash counts in the totals like every other
/// kind (old R-182). A client property file is never a personal asset
/// (old R-037).
const List<String> personalAssetKinds = [
  'gold',
  'coin',
  'dollar',
  'cash',
  'other',
];

/// TGJU rate keys (lib/phase5/tgju_prices.dart): gold is priced per
/// gram (geram18), coins per coin, dollars per dollar.
const Map<String, String> personalAssetRateKey = {
  'gold': 'geram18',
  'coin_emami': 'sekee',
  'coin_bahar': 'sekeb',
  'coin_half': 'nim',
  'coin_quarter': 'rob',
  'dollar': 'price_dollar_rl',
};

class PersonalAsset {
  PersonalAsset({
    required this.id,
    required this.kind,
    required this.name,
    required this.amount,
    this.unit = '',
    this.purchasePriceRial,
    this.purchaseAtMillis,
    this.rateKey = '',
    this.description = '',
    this.lastQuantityChangeReason = '',
    this.estimatedSalePriceRial,
    this.propertyKind = '',
    this.createdAtMillis = 0,
    this.updatedAtMillis = 0,
  });

  final String id;
  final String kind;
  final String name;

  /// Quantity in [unit]: grams for gold, count for coins, dollars
  /// for currency, Toman for plain cash.
  final double amount;
  final String unit;

  /// Purchase price PER UNIT in Rial. Null = unknown: no profit or
  /// loss is shown, never a fake zero.
  final int? purchasePriceRial;
  final int? purchaseAtMillis;

  /// TGJU rate key that prices this asset ('' = no live price).
  final String rateKey;
  final String description;

  /// Changing the quantity of a quantity-bearing asset requires a
  /// stated reason (old R-066). Editing without a quantity change
  /// must NOT demand one (old R-238).
  final String lastQuantityChangeReason;

  /// For a personal real-estate asset: an estimated sale price in
  /// addition to the purchase price, informational only, feeding no
  /// totals (old R-119).
  final int? estimatedSalePriceRial;

  /// For a personal real-estate asset (kind 'other'): what kind of
  /// property it is ('apartment' | 'house' | 'land' | 'shop' |
  /// 'office' | 'garden' | 'other'), '' when unset (old R-119).
  final String propertyKind;
  final int createdAtMillis;
  final int updatedAtMillis;

  factory PersonalAsset.fromJson(Map<String, dynamic> json) {
    return PersonalAsset(
      id: json['id'] as String? ?? '',
      kind: json['kind'] as String? ?? 'other',
      name: json['name'] as String? ?? '',
      amount: (json['amount'] as num?)?.toDouble() ?? 0,
      unit: json['unit'] as String? ?? '',
      purchasePriceRial: (json['purchasePriceRial'] as num?)?.toInt(),
      purchaseAtMillis: (json['purchaseAtMillis'] as num?)?.toInt(),
      rateKey: json['rateKey'] as String? ?? '',
      description: json['description'] as String? ?? '',
      lastQuantityChangeReason:
          json['lastQuantityChangeReason'] as String? ?? '',
      estimatedSalePriceRial: (json['estimatedSalePriceRial'] as num?)?.toInt(),
      propertyKind: json['propertyKind'] as String? ?? '',
      createdAtMillis: (json['createdAtMillis'] as num?)?.toInt() ?? 0,
      updatedAtMillis: (json['updatedAtMillis'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'kind': kind,
      'name': name,
      'amount': amount,
      'unit': unit,
      if (purchasePriceRial != null) 'purchasePriceRial': purchasePriceRial,
      if (purchaseAtMillis != null) 'purchaseAtMillis': purchaseAtMillis,
      'rateKey': rateKey,
      'description': description,
      'lastQuantityChangeReason': lastQuantityChangeReason,
      if (estimatedSalePriceRial != null)
        'estimatedSalePriceRial': estimatedSalePriceRial,
      'propertyKind': propertyKind,
      'createdAtMillis': createdAtMillis,
      'updatedAtMillis': updatedAtMillis,
    };
  }

  /// Current value in Rial: amount x live unit price when a live
  /// price is available, otherwise amount x purchase price
  /// (best-effort live price, offline fallback — old R-036, R-067).
  /// Null when neither price exists.
  int? currentValueRial(int? liveUnitPriceRial) {
    final unitPrice = liveUnitPriceRial ?? purchasePriceRial;
    if (unitPrice == null) return null;
    return (amount * unitPrice).truncate();
  }

  /// Purchase value in Rial, null when the purchase price is unknown.
  int? purchaseValueRial() {
    if (purchasePriceRial == null) return null;
    return (amount * purchasePriceRial!).truncate();
  }

  PersonalAsset copyWith({
    String? kind,
    String? name,
    double? amount,
    String? unit,
    int? purchasePriceRial,
    int? purchaseAtMillis,
    String? rateKey,
    String? description,
    String? lastQuantityChangeReason,
    int? estimatedSalePriceRial,
    String? propertyKind,
    int? updatedAtMillis,
  }) {
    return PersonalAsset(
      id: id,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      amount: amount ?? this.amount,
      unit: unit ?? this.unit,
      purchasePriceRial: purchasePriceRial ?? this.purchasePriceRial,
      purchaseAtMillis: purchaseAtMillis ?? this.purchaseAtMillis,
      rateKey: rateKey ?? this.rateKey,
      description: description ?? this.description,
      lastQuantityChangeReason:
          lastQuantityChangeReason ?? this.lastQuantityChangeReason,
      estimatedSalePriceRial:
          estimatedSalePriceRial ?? this.estimatedSalePriceRial,
      propertyKind: propertyKind ?? this.propertyKind,
      createdAtMillis: createdAtMillis,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
    );
  }
}

// ---------------------------------------------------------------------------
// Reminders (old R-167: a "My reminders" card on the dashboard, not
// a standalone page) and trash (old R-047)
// ---------------------------------------------------------------------------

class Reminder {
  Reminder({
    required this.id,
    required this.title,
    required this.dueDateMillis,
    this.done = false,
    this.createdAtMillis = 0,
    int? updatedAtMillis,
  }) : updatedAtMillis = updatedAtMillis ?? createdAtMillis;

  final String id;
  final String title;
  final int dueDateMillis;
  final bool done;
  final int createdAtMillis;

  /// Last modification, the last-write-wins clock for sync
  /// (R-352: reminders sync like every other visible record).
  final int updatedAtMillis;

  factory Reminder.fromJson(Map<String, dynamic> json) {
    return Reminder(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      dueDateMillis: (json['dueDateMillis'] as num?)?.toInt() ?? 0,
      done: json['done'] as bool? ?? false,
      createdAtMillis: (json['createdAtMillis'] as num?)?.toInt() ?? 0,
      updatedAtMillis: (json['updatedAtMillis'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'dueDateMillis': dueDateMillis,
      'done': done,
      'createdAtMillis': createdAtMillis,
      if (updatedAtMillis != createdAtMillis)
        'updatedAtMillis': updatedAtMillis,
    };
  }

  Reminder copyWith({
    String? title,
    int? dueDateMillis,
    bool? done,
    int? updatedAtMillis,
  }) {
    return Reminder(
      id: id,
      title: title ?? this.title,
      dueDateMillis: dueDateMillis ?? this.dueDateMillis,
      done: done ?? this.done,
      createdAtMillis: createdAtMillis,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
    );
  }
}

/// One trashed record (old R-047): everything deleted goes here and
/// is permanently purged after one month. Deleting a personal asset
/// requires a reason of up to 500 characters (old R-064).
class TrashRecord {
  TrashRecord({
    required this.id,
    required this.kind,
    required this.entityId,
    required this.data,
    required this.deletedAtMillis,
    this.reason = '',
  });

  final String id;

  /// 'property' | 'person' | 'deal' | 'obligation' | 'asset' |
  /// 'journal'.
  final String kind;
  final String entityId;
  final Map<String, dynamic> data;
  final int deletedAtMillis;
  final String reason;

  factory TrashRecord.fromJson(Map<String, dynamic> json) {
    return TrashRecord(
      id: json['id'] as String? ?? '',
      kind: json['kind'] as String? ?? '',
      entityId: json['entityId'] as String? ?? '',
      data: json['data'] is Map
          ? Map<String, dynamic>.from(json['data'] as Map)
          : const {},
      deletedAtMillis: (json['deletedAtMillis'] as num?)?.toInt() ?? 0,
      reason: json['reason'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'kind': kind,
      'entityId': entityId,
      'data': data,
      'deletedAtMillis': deletedAtMillis,
      'reason': reason,
    };
  }

  bool get isPurgeable =>
      trashIsPurgeable(deletedAtMillis, DateTime.now().millisecondsSinceEpoch);
}
