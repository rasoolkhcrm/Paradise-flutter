// Batch 9 (F-36/F-37/F-43): Windows autostart OS-truth,
// device-key lifecycle, upgrade/downgrade preservation.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/background/windows_autostart.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/storage/local_schema.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/share_links.dart';

import 'memory_secure_store.dart';

class _FakeBackend implements AutostartBackend {
  _FakeBackend(this.enabled);
  bool enabled;
  bool fail = false;
  int enableCalls = 0;

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  Future<bool> enable() async {
    enableCalls++;
    if (fail) return false;
    enabled = true;
    return true;
  }

  @override
  Future<bool> disable() async {
    if (fail) return false;
    enabled = false;
    return true;
  }
}

void main() {
  group('F-36 autostart OS truth', () {
    test('Windows Startup disable is respected, not undone', () async {
      SharedPreferences.setMockInitialValues({windowsAutostartKey: true});
      final prefs = await SharedPreferences.getInstance();
      final backend = _FakeBackend(false); // owner disabled in Windows
      final autostart = WindowsAutostart(
        backend: backend,
        prefs: prefs,
        isWindows: true,
      );
      await autostart.applyOnStart();
      expect(backend.enableCalls, 0);
      expect(await autostart.enabled, isFalse);
      expect(prefs.getBool(windowsAutostartKey), isFalse);
    });

    test('leftover Run entry with stored-off shows on', () async {
      SharedPreferences.setMockInitialValues({windowsAutostartKey: false});
      final prefs = await SharedPreferences.getInstance();
      final backend = _FakeBackend(true);
      final autostart = WindowsAutostart(
        backend: backend,
        prefs: prefs,
        isWindows: true,
      );
      expect(await autostart.enabled, isTrue);
      expect(prefs.getBool(windowsAutostartKey), isTrue);
    });

    test('OS failure is reported with the real state', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final backend = _FakeBackend(false)..fail = true;
      final autostart = WindowsAutostart(
        backend: backend,
        prefs: prefs,
        isWindows: true,
      );
      final result = await autostart.setEnabled(true);
      expect(result.ok, isFalse);
      expect(result.enabled, isFalse);
      expect(prefs.getBool(windowsAutostartKey), isFalse);
    });
  });

  group('F-37 device key lifecycle', () {
    test('new device: secure random first, nothing PIN-derived stored',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final secure = MemorySecureKeyStore();
      final auth = DeviceAuth(prefs: prefs, secureStore: secure);
      final key = await auth.storeDerivedKey('1234');
      expect(key, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(key, isNot(await deriveSyncKeyHex('1234')));
      expect(prefs.getString(syncKeyHexKey), isNull);
      expect(secure.values[secureActiveKeyKey], key);
      expect(await auth.needsKeyMigration, isFalse);
    });

    test('secure-storage failure leaves no PIN-derived key live', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth =
          DeviceAuth(prefs: prefs, secureStore: ThrowingSecureKeyStore());
      await expectLater(auth.storeDerivedKey('1234'), throwsA(anything));
      expect(prefs.getString(syncKeyHexKey), isNull);
      expect(await auth.loadKeyHex(), isNull);
    });

    test('legacy PIN change stages random rotation, old key signs', () async {
      final legacy = await deriveSyncKeyHex('1234');
      SharedPreferences.setMockInitialValues({syncKeyHexKey: legacy});
      final prefs = await SharedPreferences.getInstance();
      final auth =
          DeviceAuth(prefs: prefs, secureStore: MemorySecureKeyStore());
      final current = await auth.storeDerivedKey('5678');
      expect(current, legacy);
      expect(prefs.getString(syncKeyHexKey), legacy);
      expect(await auth.loadPrevKeyHex(), legacy);
      final pending = await auth.loadPendingKeyHex();
      expect(pending, isNotNull);
      expect(pending, isNot(await deriveSyncKeyHex('5678')));
    });

    test('key age rotation due after 180 days', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth =
          DeviceAuth(prefs: prefs, secureStore: MemorySecureKeyStore());
      await auth.storeDerivedKey('1234');
      expect(await auth.keyRotationDue, isFalse);
      await prefs.setInt(
        syncKeyCreatedMillisKey,
        DateTime.now()
            .subtract(const Duration(days: 181))
            .millisecondsSinceEpoch,
      );
      expect(await auth.keyRotationDue, isTrue);
    });
  });

  group('F-43 preservation', () {
    setUp(RowQuarantine.clearForTest);

    test('unknown fields survive a whole-list save (downgrade)', () async {
      final backend = MemoryLedgerBackend();
      await backend.saveList('k', [
        {'id': 'a', 'name': 'x', 'futureField': 42},
      ]);
      // Older build saves the row without the future field.
      await backend.saveList('k', [
        {'id': 'a', 'name': 'y'},
      ]);
      final rows = await backend.loadList('k');
      expect(rows.single['name'], 'y');
      expect(rows.single['futureField'], 42);
    });

    test('one bad row is quarantined, list still loads and save keeps it',
        () async {
      final backend = MemoryLedgerBackend();
      await backend.saveList(LedgerStore.accountsKey, [
        {'id': 'good', 'bankName': 'x'},
        {'id': '', 'bankName': 'bad'},
      ]);
      final ledger = LedgerStore(backend: backend);
      final accounts = await ledger.loadAccounts();
      expect(accounts.map((a) => a.id), ['good']);
      await ledger.saveAccounts(accounts);
      final stored = await backend.loadList(LedgerStore.accountsKey);
      expect(stored.length, 2, reason: 'bad row preserved verbatim');
    });

    test('phase5 bad row does not kill the entity list', () async {
      final backend = MemoryLedgerBackend();
      await backend.saveList(Phase5Store.propertiesKey, [
        {'id': 'p1'},
        {'id': 123, 'totalPriceRial': 'not-a-number'},
      ]);
      final store = Phase5Store(backend);
      final files = await store.loadProperties();
      expect(files.map((f) => f.id), contains('p1'));
    });

    test('schema stamp: newer stamp refuses, older migrates', () {
      int? written;
      expect(stampLocalSchemaVersion(99, (v) => written = v), isFalse);
      expect(written, isNull);
      expect(stampLocalSchemaVersion(0, (v) => written = v), isTrue);
      expect(written, currentLocalSchemaVersion);
    });

    test('JsonStore refuses to overwrite newer-schema data', () async {
      SharedPreferences.setMockInitialValues({
        localSchemaVersionKey: currentLocalSchemaVersion + 1,
        'k': jsonEncode([
          {'id': 'a'},
        ]),
      });
      final prefs = await SharedPreferences.getInstance();
      final store = JsonStore(prefs: prefs);
      expect(
        await store.saveList('k', [
          {'id': 'b'},
        ]),
        isFalse,
      );
      expect((await store.loadList('k')).single['id'], 'a');
    });

    test('unknown queue version is quarantined, not dropped/overwritten',
        () async {
      final raw = jsonEncode({
        'version': 99,
        'entries': [
          {'id': 'e1'},
        ],
      });
      SharedPreferences.setMockInitialValues({
        PersistentOutbox.storageKey: raw,
      });
      final prefs = await SharedPreferences.getInstance();
      final outbox = PersistentOutbox(prefs: prefs);
      expect(outbox.unknownStoredVersion, isTrue);
      expect(
        prefs.getString('${PersistentOutbox.storageKey}_quarantine'),
        raw,
      );
      await outbox.flush();
      expect(prefs.getString(PersistentOutbox.storageKey), raw);
    });
  });

  group('F-37 share token cache', () {
    test('list merges the locally cached token; server row has none', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var call = 0;
      final service = ShareLinkService(
        prefs: prefs,
        invoke: (name, body) async {
          call++;
          if (body['action'] == 'create') {
            return {
              'ok': true,
              'link': {
                'id': 'link-1',
                'property_id': 'p',
                'token': 'a' * 32,
                'url': 'https://example.com/?token=${'a' * 32}',
                'enabled': true,
                'expires_at': null,
                'allow_location': false,
                'photo_paths': <String>[],
                'created_at': '2026-12-15T00:00:00Z',
              },
            };
          }
          return {
            'ok': true,
            'links': [
              {
                'id': 'link-1',
                'property_id': 'p',
                'token': null,
                'url': null,
                'enabled': true,
                'expires_at': null,
                'allow_location': false,
                'photo_paths': <String>[],
                'created_at': '2026-12-15T00:00:00Z',
              },
            ],
          };
        },
      );
      final created = await service.createLink(
        propertyId: 'p',
        allowLocation: false,
        photoRefs: const [],
      );
      expect(created.token, 'a' * 32);
      final listed = await service.listLinks('p');
      expect(listed.single.token, 'a' * 32);
      expect(listed.single.url, contains('token='));
      expect(call, 2);
    });
  });
}
