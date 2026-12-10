// TEMPORARY diagnostic test: pumps DataWipePage with empty data
// and no interaction, to find whether the first pump hangs.
// DELETE AFTER DIAGNOSIS.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/pages/data_wipe_page.dart';
import 'package:paradise/sync/data_wipe.dart';
import 'package:paradise/ui/paradise_theme.dart';

class MemoryPinStore implements PinStore {
  String? record;

  @override
  Future<String?> readRecord() async => record;

  @override
  Future<bool> writeRecord(String json) async {
    record = json;
    return true;
  }

  @override
  Future<bool> deleteRecord() async {
    record = null;
    return true;
  }
}

void main() {
  testWidgets('minimal DataWipePage pump settles', (tester) async {
    print('WIPE-MIN start');
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    print('WIPE-MIN prefs ready');
    final dataDir = Directory.systemTemp.createTempSync(
      'paradise-wipe-min',
    );
    addTearDown(() {
      if (dataDir.existsSync()) {
        dataDir.deleteSync(recursive: true);
      }
    });
    final wipe = DataWipe(
      pinAuth: PinAuth(store: MemoryPinStore(), iterations: 100),
      prefs: prefs,
      stopBackgroundService: () async {},
      dataDirectory: () async => dataDir,
    );
    print('WIPE-MIN wipe built');
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        theme: paradiseLightTheme(),
        home: DataWipePage(wipe: wipe),
      ),
    );
    print('WIPE-MIN pumped');
    await tester.pumpAndSettle();
    print('WIPE-MIN settled');
    expect(find.text('چه چیزی پاک می‌شود'), findsOneWidget);
    print('WIPE-MIN done');
  });
}
