// Shared test configuration: real fonts for golden tests.
//
// `flutter test` renders every glyph with the Ahem test font unless
// a font is loaded explicitly (see the `matchesGoldenFile` docs):
// Persian text and Material icons would both render as tofu boxes
// in the goldens, which makes a visual review impossible. Loading
// the bundled Vazirmatn (Regular + Bold, the app font) and
// MaterialIcons here, once per test file, makes every widget test
// — golden or not — render with the same fonts the real app uses.
// The load is engine-global, so it also applies to tests that do
// not capture goldens; it changes no behaviour, only glyphs.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> testExecutable(
  FutureOr<void> Function() testMain,
) async {
  setUpAll(() async {
    // Pure-Dart test files never initialize the Flutter binding
    // themselves, and `rootBundle.load` needs `ServicesBinding`
    // — without this, every non-widget test file fails in
    // `setUpAll` with "Binding has not yet been initialized".
    // Idempotent: widget tests initialize it anyway.
    TestWidgetsFlutterBinding.ensureInitialized();
    final vazirmatn = FontLoader('Vazirmatn')
      ..addFont(rootBundle.load('assets/fonts/Vazirmatn-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Vazirmatn-Bold.ttf'));
    await vazirmatn.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  await testMain();
}
