// The ONE connection light (R-336): a single small dot with no
// text, green while the device is online and amber while it is
// offline. It replaces the text-carrying «به‌روزرسانی لحظه‌ای»
// pills and the bank card's «موجودی فعلی · به‌روزرسانی لحظه‌ای»
// line, which said "online" three times on one screen without
// ever looking at the real network state.
//
// The state is REAL, not decorative: it starts fail-open (green,
// like every other offline decision in the app — an undetermined
// connection must never look broken), then one shared check runs
// and the connectivity stream keeps it honest. `none` reports are
// verified the same way lib/sync/online_check.dart verifies them
// everywhere else: a VPN tunnel (routine in Iran) can hide the
// active network from connectivity_plus, so only a real probe may
// turn the light amber.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

import 'package:paradise/sync/online_check.dart';
import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

/// True under `flutter test` (the runner exports FLUTTER_TEST=true;
/// widget tests have no platform channels). Listening to the REAL
/// connectivity EventChannel there fails the test through
/// EventChannel's own FlutterError.reportError — the missing-plugin
/// error never reaches the stream's onError — so the dot listens to
/// the real stream only on a real device. The initial one-shot check
/// still runs and fails open (green), exactly like every other
/// offline decision in the app.
final bool _listeningSupported = Platform.environment['FLUTTER_TEST'] != 'true';

/// A small round online indicator: green while online, amber while
/// offline, no text. The colour change animates over
/// [ParadiseMotion.fast]; screen readers get a label, sighted
/// users get only the light.
class ParadiseConnectivityDot extends StatefulWidget {
  const ParadiseConnectivityDot({
    super.key,
    this.diameter = 9,
    this.checkOnline,
    this.onConnectivityChanged,
  });

  /// The light's diameter. 9 dp beside a page title, matching the
  /// dots the old pills carried.
  final double diameter;

  /// Injectable online check for tests; defaults to the shared
  /// [isDeviceOnline] (which already fails open).
  final Future<bool> Function()? checkOnline;

  /// Injectable connectivity stream for tests; defaults to the
  /// connectivity_plus stream.
  final Stream<List<ConnectivityResult>>? onConnectivityChanged;

  @override
  State<ParadiseConnectivityDot> createState() =>
      _ParadiseConnectivityDotState();
}

class _ParadiseConnectivityDotState extends State<ParadiseConnectivityDot> {
  /// Fail-closed (audit F-41): unknown (null) until the first
  /// real check resolves — the dot never claims «برخط» before
  /// anything verified it. isDeviceOnline itself still fails
  /// open for sync decisions (D-111); only the indicator waits.
  bool? _online;
  StreamSubscription<List<ConnectivityResult>>? _subscription;

  Future<bool> Function() get _checkOnline =>
      widget.checkOnline ?? isDeviceOnline;

  @override
  void initState() {
    super.initState();
    _recheck();
    final stream = widget.onConnectivityChanged ??
        (_listeningSupported ? Connectivity().onConnectivityChanged : null);
    if (stream != null) {
      try {
        _subscription = stream.listen(
          _onConnectivityEvent,
          // A stream error (a plugin hiccup) never turns the light
          // off by itself.
          onError: (_) {},
        );
      } catch (_) {
        // Listening itself must never break the page.
      }
    }
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  Future<void> _recheck() async {
    final online = await _checkOnline();
    if (mounted && online != _online) {
      setState(() => _online = online);
    }
  }

  /// One connectivity event: any reported interface means online;
  /// a `none` report is only a hint, so the full shared check (with
  /// its real HTTP probe) decides — the VPN hole (R-328) applies
  /// here too.
  Future<void> _onConnectivityEvent(List<ConnectivityResult> results) async {
    if (results.any((r) => r != ConnectivityResult.none)) {
      if (mounted && _online != true) {
        setState(() => _online = true);
      }
      return;
    }
    await _recheck();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final animated = paradiseAnimationsEnabled(context);
    // Not colour-only (audit F-41): online is a filled circle,
    // offline a rounded square, unknown a hollow ring; the
    // semantic label states it in words too.
    return Semantics(
      label: switch (_online) {
        true => 'برخط',
        false => 'آفلاین',
        null => 'وضعیت اتصال نامشخص',
      },
      child: ExcludeSemantics(
        child: AnimatedContainer(
          duration: animated ? ParadiseMotion.fast : Duration.zero,
          curve: ParadiseMotion.easeOut,
          width: widget.diameter,
          height: widget.diameter,
          decoration: BoxDecoration(
            shape: BoxShape.rectangle,
            borderRadius: BorderRadius.circular(
              _online == false ? 2 : widget.diameter / 2,
            ),
            color: switch (_online) {
              true => palette.success,
              false => palette.warning,
              null => Colors.transparent,
            },
            border: _online == null
                ? Border.all(color: palette.textSecondary, width: 2)
                : null,
          ),
        ),
      ),
    );
  }
}
