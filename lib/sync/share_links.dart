// Public sharing (R-017, old R-046, old R-241, D-031).
//
// A property file can be shared as a public link: the customer
// opens it without an account and sees only public information and
// chosen photos — never the owner, the file code, the street
// address or the coordinates (unless the manager allows the
// location). A link can be disabled, expires, and can be revoked.
//
// Design (D-031): two Edge Functions. `share-links` (verify_jwt
// true, called from the app with the anon key) creates, lists and
// revokes links; it stores them in the `share_links` table and
// returns the public URL, built with the real Supabase origin
// (old R-241). `public-share` (verify_jwt false, opened in any
// browser) checks the token — enabled, not expired — and renders a
// small Persian page from the public allowlist only. The location
// is included only when the link allows it. The link token is a
// random 32-character secret; knowing the property id is not
// enough to open a share.
//
// The public allowlist lives in [publicSharePayload]: the same
// fields as PropertyFile.toPublicJson (old R-120) plus the chosen
// photo references and, only when allowed, the coordinates. Tests
// prove the forbidden fields never appear.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/sync_payloads.dart';

/// One share link for a property file.
class ShareLink {
  const ShareLink({
    required this.id,
    required this.propertyId,
    required this.token,
    required this.url,
    required this.enabled,
    this.expiresAt,
    required this.allowLocation,
    required this.photoRefs,
    required this.createdAtMillis,
  });

  final String id;

  /// The property's server uuid (not its local id).
  final String propertyId;
  final String token;
  final String url;
  final bool enabled;
  final DateTime? expiresAt;
  final bool allowLocation;

  /// Chosen photos, as storage references
  /// (`property-photos/<property uuid>/<file>`).
  final List<String> photoRefs;
  final int createdAtMillis;

  factory ShareLink.fromJson(Map<String, dynamic> json) {
    final expires = json['expires_at'];
    return ShareLink(
      id: json['id'] as String? ?? '',
      propertyId: json['property_id'] as String? ?? '',
      token: json['token'] as String? ?? '',
      url: json['url'] as String? ?? '',
      enabled: json['enabled'] as bool? ?? true,
      expiresAt: expires is String ? DateTime.tryParse(expires) : null,
      allowLocation: json['allow_location'] as bool? ?? false,
      photoRefs: ((json['photo_paths'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      createdAtMillis: DateTime.tryParse(json['created_at'] as String? ?? '')
              ?.millisecondsSinceEpoch ??
          0,
    );
  }

  /// True when the link can still be opened: enabled and not past
  /// its expiry (null expiry means no expiry).
  bool get isUsable {
    if (!enabled) return false;
    final expiry = expiresAt;
    if (expiry == null) return true;
    return DateTime.now().isBefore(expiry);
  }
}

/// The public payload for one shared property: exactly what the
/// public page shows. Built from the same allowlist as
/// PropertyFile.toPublicJson (old R-120) — never the owner, the
/// file code, the street address, or the internal status — plus the
/// chosen photos and, ONLY when [allowLocation] is true, the
/// coordinates. Pure, so tests can prove the visibility rules
/// without a server.
Map<String, dynamic> publicSharePayload(
  PropertyFile file, {
  required List<String> photoRefs,
  required bool allowLocation,
}) {
  final payload = file.toPublicJson();
  // The preview's photoUrls are replaced by the manager's chosen
  // photos for this link: only chosen photos are public.
  payload['photoRefs'] = photoRefs;
  payload.remove('photoUrls');
  if (allowLocation && file.latitude != null && file.longitude != null) {
    payload['latitude'] = file.latitude;
    payload['longitude'] = file.longitude;
  }
  return payload;
}

/// Creates, lists and revokes share links through the `share-links`
/// Edge Function.
class ShareLinkService {
  ShareLinkService({EdgeFunctionInvoker? invoke, SharedPreferences? prefs})
      : _invoke = invoke ?? invokeEdgeFunction,
        _prefs = prefs;

  final EdgeFunctionInvoker _invoke;
  final SharedPreferences? _prefs;

  /// Local cache of tokens this device created (F-37): the
  /// server stores only the token hash, so the plaintext URL
  /// can be shown again only on the creating device. Other
  /// devices list the link (and can revoke it) without the URL.
  static const String tokenCacheKey = 'share_link_tokens_v1';

  Future<Map<String, dynamic>> _cache() async {
    try {
      final prefs = _prefs ?? await SharedPreferences.getInstance();
      final raw = prefs.getString(tokenCacheKey);
      if (raw == null) return {};
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> _cacheLink(ShareLink link) async {
    if (link.token.isEmpty) return;
    try {
      final prefs = _prefs ?? await SharedPreferences.getInstance();
      final cache = await _cache();
      cache[link.id] = {'token': link.token, 'url': link.url};
      await prefs.setString(tokenCacheKey, jsonEncode(cache));
    } catch (_) {}
  }

  ShareLink _withCache(ShareLink link, Map<String, dynamic> cache) {
    if (link.token.isNotEmpty) return link;
    final entry = cache[link.id];
    if (entry is! Map) return link;
    return ShareLink(
      id: link.id,
      propertyId: link.propertyId,
      token: entry['token'] as String? ?? '',
      url: entry['url'] as String? ?? '',
      enabled: link.enabled,
      expiresAt: link.expiresAt,
      allowLocation: link.allowLocation,
      photoRefs: link.photoRefs,
      createdAtMillis: link.createdAtMillis,
    );
  }

  /// The public page URL for a token, built with the real project
  /// origin (old R-241). The token is hex, so it needs no encoding.
  static String publicUrlForToken(String token) {
    return '$paradiseSupabaseUrl/functions/v1/public-share?token=$token';
  }

  /// Default share-link lifetime in days (R-357): links expire
  /// by default; never-expiring is only an explicit choice.
  static const int defaultExpiryDays = 7;

  /// Creates a share link for a property. [expiresInDays]
  /// defaults to [defaultExpiryDays]; an explicit null means no
  /// expiry (the owner's deliberate choice in the UI). Returns
  /// the created link, including its public URL.
  Future<ShareLink> createLink({
    required String propertyId,
    int? expiresInDays = defaultExpiryDays,
    required bool allowLocation,
    required List<String> photoRefs,
  }) async {
    final expiresAt = expiresInDays == null
        ? null
        : DateTime.now()
            .toUtc()
            .add(Duration(days: expiresInDays))
            .toIso8601String();
    final result = await _invoke('share-links', {
      'action': 'create',
      'property_id': syncUuidForLocalId(propertyId),
      'expires_at': expiresAt,
      'allow_location': allowLocation,
      'photo_paths': photoRefs,
    });
    final link = result['link'];
    if (link is! Map<String, dynamic>) {
      throw Exception('share-links returned no link');
    }
    final created = ShareLink.fromJson(link);
    await _cacheLink(created);
    return created;
  }

  /// Lists the links of a property, newest first.
  Future<List<ShareLink>> listLinks(String propertyId) async {
    final result = await _invoke('share-links', {
      'action': 'list',
      'property_id': syncUuidForLocalId(propertyId),
    });
    final links = result['links'];
    if (links is! List) return const [];
    final cache = await _cache();
    return links
        .whereType<Map<String, dynamic>>()
        .map(ShareLink.fromJson)
        .map((link) => _withCache(link, cache))
        .toList();
  }

  /// Revokes a link: it stops opening at once (the row stays, so
  /// the revoke itself is visible in the list).
  /// Revokes by link [id] (preferred; list rows carry no
  /// token anymore) or by plaintext [token] for older callers.
  Future<void> revokeLink(String token, {String? id}) async {
    final result = await _invoke('share-links', {
      'action': 'revoke',
      if (id != null && id.isNotEmpty) 'id': id,
      if (token.isNotEmpty) 'token': token,
    });
    if (result['ok'] != true) {
      throw Exception('share-links did not confirm the revoke');
    }
  }
}
