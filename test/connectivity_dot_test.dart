// The ONE connection light (R-336): green circle while online,
// amber rounded square while offline, hollow ring while unknown
// — never colour-only, and fail-closed (audit F-41): it never
// claims online before the first check resolves.
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_connectivity_dot.dart';

Color _dotColor(WidgetTester tester) {
  final container = tester.widget<AnimatedContainer>(
    find.descendant(
      of: find.byType(ParadiseConnectivityDot),
      matching: find.byType(AnimatedContainer),
    ),
  );
  return (container.decoration as BoxDecoration).color!;
}

Future<void> _pump(
  WidgetTester tester, {
  Future<bool> Function()? checkOnline,
  Stream<List<ConnectivityResult>>? stream,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: paradiseLightTheme(),
      home: Scaffold(
        body: Center(
          child: ParadiseConnectivityDot(
            checkOnline: checkOnline,
            onConnectivityChanged: stream,
          ),
        ),
      ),
    ),
  );
  // Let the initial check settle and the colour transition finish.
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('renders green once the check confirms online', (tester) async {
    await _pump(tester, checkOnline: () async => true);
    expect(_dotColor(tester), paradiseLightPalette.success);
  });

  testWidgets('turns amber when the real check says offline', (tester) async {
    await _pump(tester, checkOnline: () async => false);
    expect(_dotColor(tester), paradiseLightPalette.warning);
  });

  testWidgets(
      'a `none` report re-runs the check; an appearing interface is '
      'green at once without a recheck', (tester) async {
    var checkCalls = 0;
    final controller = StreamController<List<ConnectivityResult>>();
    await _pump(
      tester,
      checkOnline: () async {
        checkCalls++;
        return false;
      },
      stream: controller.stream,
    );
    // Only the initial check has run so far.
    expect(checkCalls, 1);

    // The OS reports no interface: the full check runs again
    // (the VPN rule — a `none` report is only a hint).
    controller.add([ConnectivityResult.none]);
    await tester.pump(const Duration(milliseconds: 500));
    expect(checkCalls, 2);
    expect(_dotColor(tester), paradiseLightPalette.warning);

    // An interface appears: green at once, no third check.
    controller.add([ConnectivityResult.wifi]);
    await tester.pump(const Duration(milliseconds: 500));
    expect(checkCalls, 2);
    expect(_dotColor(tester), paradiseLightPalette.success);

    await controller.close();
  });
}
