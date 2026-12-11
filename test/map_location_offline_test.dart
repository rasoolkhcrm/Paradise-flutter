// Manual coordinate removal + ask-to-go-online (R-085, owner
// decision 2026-12-10): coordinates come only from tapping the
// map. There is no manual latitude/longitude input anywhere in
// the property form or the map picker. When offline — the map
// tiles need the internet — both places ask the owner to go
// online and retry, instead of offering manual entry. The picked
// point still fills the model (latitude/longitude on PropertyFile
// are untouched); only the text inputs are gone.
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/map_picker_page.dart';
import 'package:paradise/pages/properties_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('map picker offline (R-085)', () {
    testWidgets(
        'offline asks to go online, shows no map and no '
        'manual coordinate input', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MapPickerPage(checkOnline: () async => false),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('برای نمایش نقشه به اینترنت نیاز است'),
        findsOneWidget,
      );
      expect(find.textContaining('به اینترنت وصل شوید'), findsOneWidget);
      expect(find.text('تلاش دوباره'), findsOneWidget);
      expect(find.byType(FlutterMap), findsNothing);
      // No manual coordinate input anywhere on this page.
      expect(find.textContaining('عرض جغرافیایی'), findsNothing);
      expect(find.textContaining('طول جغرافیایی'), findsNothing);
      expect(find.textContaining('مختصات را در فرم وارد کنید'), findsNothing);
    });

    testWidgets('retry after going online shows the map', (tester) async {
      var online = false;
      await tester.pumpWidget(
        MaterialApp(
          home: MapPickerPage(checkOnline: () async => online),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FlutterMap), findsNothing);

      online = true;
      await tester.tap(find.text('تلاش دوباره'));
      await tester.pumpAndSettle();

      expect(find.byType(FlutterMap), findsOneWidget);
      expect(
        find.text('برای نمایش نقشه به اینترنت نیاز است'),
        findsNothing,
      );
    });

    testWidgets('online shows the map with the new hint text', (tester) async {
      // No initial point: the banner shows the hint, not the
      // picked-location line.
      await tester.pumpWidget(
        const MaterialApp(
          home: MapPickerPage(checkOnline: _alwaysOnline),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(FlutterMap), findsOneWidget);
      expect(find.textContaining('اگر آفلاین هستید'), findsOneWidget);
      expect(find.textContaining('مختصات را در فرم وارد کنید'), findsNothing);
    });
  });

  group('property form location (R-085)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    // The form is a lazy ListView: with a tall test viewport every
    // section is built at once, so assertions see the whole form.
    Future<void> pumpForm(
      WidgetTester tester,
      Widget form,
    ) async {
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(home: form));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'no manual coordinate inputs; offline shows the '
        'ask-to-go-online banner', (tester) async {
      final store = Phase5Store(JsonStore());
      await pumpForm(
        tester,
        PropertyFormPage(store: store, checkOnline: () async => false),
      );

      // The map button and the single address field stay.
      expect(find.text('آدرس'), findsOneWidget);
      // Ardabil / Sarein defaults stay.
      expect(find.text('اردبیل'), findsOneWidget);
      expect(find.text('سرعین'), findsOneWidget);
      // No manual coordinate input anywhere in the form.
      expect(find.textContaining('عرض جغرافیایی'), findsNothing);
      expect(find.textContaining('طول جغرافیایی'), findsNothing);
      expect(find.textContaining('مختصات را دستی'), findsNothing);
      // The offline banner asks the owner to go online, with retry.
      expect(
        find.textContaining('برای انتخاب موقعیت روی نقشه به اینترنت نیاز است'),
        findsOneWidget,
      );
      expect(find.text('تلاش دوباره'), findsOneWidget);
      expect(find.text('انتخاب روی نقشه'), findsOneWidget);
    });

    testWidgets(
        'online form has no offline banner and no manual '
        'coordinate inputs', (tester) async {
      final store = Phase5Store(JsonStore());
      await pumpForm(
        tester,
        PropertyFormPage(store: store, checkOnline: _alwaysOnline),
      );

      expect(find.textContaining('عرض جغرافیایی'), findsNothing);
      expect(find.textContaining('طول جغرافیایی'), findsNothing);
      expect(
        find.textContaining('برای انتخاب موقعیت روی نقشه به اینترنت نیاز است'),
        findsNothing,
      );
      expect(find.text('انتخاب روی نقشه'), findsOneWidget);
    });

    testWidgets(
        'an existing property keeps its picked location '
        'shown, with no manual inputs', (tester) async {
      final store = Phase5Store(JsonStore());
      final existing = PropertyFile(
        id: 'prop-1',
        code: '123456',
        type: 'apartment',
        purpose: 'sale',
        title: 'آپارتمان سرعین',
        latitude: 38.1556,
        longitude: 48.0714,
      );
      await pumpForm(
        tester,
        PropertyFormPage(
          store: store,
          existing: existing,
          checkOnline: _alwaysOnline,
        ),
      );

      expect(find.textContaining('موقعیت انتخاب‌شده:'), findsOneWidget);
      expect(find.textContaining('عرض جغرافیایی'), findsNothing);
      expect(find.textContaining('طول جغرافیایی'), findsNothing);
    });
  });
}

Future<bool> _alwaysOnline() async => true;
