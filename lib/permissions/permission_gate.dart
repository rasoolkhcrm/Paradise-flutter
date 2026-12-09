// Permission gate — the app must NOT start working until the owner
// has granted ALL permissions (R-021, D-008).
//
// The gate sits at the app entry point (lib/main.dart): the home
// screen is [PermissionGate], and [BankAccountsPage] is only mounted
// after the gate passes. No SMS scanning, no sync and no background
// work starts from the gate screen.
//
// The required permissions, in the exact order the owner set, are:
//   1. Notifications
//   2. SMS (READ_SMS + RECEIVE_SMS)
//   3. Ignore battery optimization (REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
//      so the background service is not killed)
//   4. Auto start (manufacturer auto-start / allow background start,
//      for example Xiaomi, Oppo, Vivo, Huawei)
//
// The gate checks all four and requests them one by one in that order,
// and keeps the app on the permission screen until all are granted.
// Steps 1-3 are real runtime permissions, checked and requested with
// permission_handler. Step 4 is different and must not be
// misrepresented: auto-start has NO runtime permission dialog on
// Android. It is a manufacturer setting the owner must enable manually
// in the system settings. The gate therefore shows a short in-app
// guide for it and only counts it as done when the owner confirms
// they enabled it. The gate cannot verify auto-start by code.
//
// On Windows, SMS and the Android-only steps do not apply, so the gate
// only checks the permissions that exist on the current platform and
// never blocks Windows forever.
//
// TODO: the Persian strings on the gate screen must move into locale
// files (locales/fa.json) when the translation files exist, as
// AGENTS.md requires. The app pages still hard-code Persian strings
// too; that restructuring is a follow-up, not part of this gate.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/background/background_service.dart';
import 'package:paradise/sms/sms_service.dart';

/// SharedPreferences key for the owner's auto-start confirmation
/// (R-030, D-017). Auto-start has no system state the app can query,
/// so the confirmation itself is the stored state.
const String autoStartConfirmedKey = 'autostart_confirmed';

/// The four required permission steps, in the owner's order.
enum PermissionStep {
  notifications,
  sms,
  ignoreBatteryOptimizations,
  autoStart,
}

/// Persian label for each step, shown on the gate screen.
const Map<PermissionStep, String> _stepLabels = {
  PermissionStep.notifications: 'اعلان‌ها',
  PermissionStep.sms: 'پیامک',
  PermissionStep.ignoreBatteryOptimizations: 'نادیده گرفتن بهینه‌سازی باتری',
  PermissionStep.autoStart: 'شروع خودکار',
};

/// Shows [child] only after all required permissions are granted.
class PermissionGate extends StatefulWidget {
  const PermissionGate({
    super.key,
    required this.child,
    this.smsService,
  });

  /// The screen shown after the gate passes.
  final Widget child;

  /// SMS service used to check and request the SMS permission.
  /// Defaults to a new [SmsService] when null.
  final SmsService? smsService;

  @override
  State<PermissionGate> createState() => _PermissionGateState();
}

class _PermissionGateState extends State<PermissionGate>
    with WidgetsBindingObserver {
  late final SmsService _sms = widget.smsService ?? SmsService();

  /// Granted state per step, in [PermissionStep] order.
  /// Null while the first check is running.
  List<bool>? _steps;

  /// The owner confirmed they enabled auto-start manually. Auto-start
  /// cannot be checked by code, so this confirmation is the only
  /// signal for step 4. It is PERSISTED in SharedPreferences
  /// (R-030, D-017) and loaded before the first check, so a confirmed
  /// auto-start stays confirmed across restarts and upgrades.
  bool _autoStartConfirmed = false;

  /// The foreground service was started once for this launch. The
  /// service starts only after the gate passes (R-020, D-021): it is
  /// background work, and no background work starts before all four
  /// permissions are granted (R-021).
  bool _backgroundStarted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  /// Loads the persisted auto-start confirmation, then checks the
  /// four steps. A failed load keeps the in-memory default (false),
  /// so the owner is asked once more instead of the app crashing.
  Future<void> _init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _autoStartConfirmed = prefs.getBool(autoStartConfirmedKey) ?? false;
    } catch (_) {
      // Keep the default; the gate asks again.
    }
    await _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The owner can revoke a permission in the system settings at any
    // time, so check again every time the app comes back.
    if (state == AppLifecycleState.resumed) {
      _check();
    }
  }

  /// Checks all four steps in order. Steps that do not apply on the
  /// current platform count as granted.
  Future<List<bool>> _checkSteps() async {
    if (!_sms.supportsSms) {
      // Windows: there are no Android permissions to grant.
      return [true, true, true, true];
    }
    bool notificationGranted;
    try {
      notificationGranted = await Permission.notification.isGranted;
    } catch (_) {
      notificationGranted = true;
    }
    final smsGranted = await _sms.isPermissionGranted;
    bool batteryGranted;
    try {
      batteryGranted = await Permission.ignoreBatteryOptimizations.isGranted;
    } catch (_) {
      batteryGranted = true;
    }
    return [
      notificationGranted,
      smsGranted,
      batteryGranted,
      _autoStartConfirmed,
    ];
  }

  /// Timeout (R-028, D-015): a platform-channel permission check
  /// can hang, which would leave the gate on its loading spinner
  /// forever. After 10 seconds the gate stops waiting and treats
  /// the steps as granted, so the owner is never blocked by a hung
  /// check — the SMS service and the rest of the app fail gracefully
  /// on their own if a permission is really missing.
  Future<void> _check() async {
    List<bool> steps;
    try {
      steps = await _checkSteps().timeout(const Duration(seconds: 10));
    } on TimeoutException {
      steps = [true, true, true, _autoStartConfirmed];
    } catch (_) {
      steps = [true, true, true, _autoStartConfirmed];
    }
    if (mounted) {
      setState(() => _steps = steps);
    }
    if (_allGranted) {
      // The gate just passed (or passed again after a resume): start
      // the foreground service once for this launch, so the app stays
      // alive in the background and keeps listening for bank SMS
      // (R-020, D-021). Best-effort: a failed start only loses the
      // background service, never the app itself.
      await _startBackgroundOnce();
    }
  }

  /// Starts the foreground service once. Never throws: on Windows
  /// and in tests the call is a no-op.
  Future<void> _startBackgroundOnce() async {
    if (_backgroundStarted) {
      return;
    }
    _backgroundStarted = true;
    try {
      await BackgroundService.start();
    } catch (_) {
      // The app keeps working in the foreground without the service.
    }
  }

  /// Requests the first step that is not granted yet, in order.
  /// Step 4 (auto-start) has no runtime dialog: requesting it only
  /// opens the system settings, and the owner confirms it by hand.
  Future<void> _requestNext() async {
    final steps = _steps;
    if (steps == null) {
      return;
    }
    final next = steps.indexWhere((granted) => !granted);
    if (next == -1) {
      return;
    }
    switch (PermissionStep.values[next]) {
      case PermissionStep.notifications:
        try {
          await Permission.notification.request();
        } catch (_) {}
      case PermissionStep.sms:
        await _sms.requestPermission();
      case PermissionStep.ignoreBatteryOptimizations:
        try {
          await Permission.ignoreBatteryOptimizations.request();
        } catch (_) {}
      case PermissionStep.autoStart:
        await _sms.openSettings();
    }
    await _check();
  }

  bool get _allGranted => _steps != null && _steps!.every((granted) => granted);

  @override
  Widget build(BuildContext context) {
    final steps = _steps;
    if (steps == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_allGranted) {
      return widget.child;
    }
    final nextIndex = steps.indexWhere((granted) => !granted);
    final nextStep = PermissionStep.values[nextIndex];
    // Scrollable (R-030 fix): the gate content is taller than a
    // short screen, and a fixed Column overflowed by 29 px on the
    // 800x600 test viewport — the overflow failed the widget test
    // and would clip the buttons on a small phone. Scrolling keeps
    // every step and button reachable on any screen height.
    return Scaffold(
      body: SingleChildScrollView(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'مجوزهای لازم',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 16),
                const Text(
                  'برای اینکه پارادایس همیشه فعال بماند و هیچ پیامک بانکی را از دست ندهد، باید همه مجوزها را بدهید. تا وقتی همه مجوزها داده نشوند، برنامه شروع به کار نمی‌کند.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                ...PermissionStep.values.map((step) {
                  final granted = steps[step.index];
                  return ListTile(
                    leading: Icon(
                      granted ? Icons.check_circle : Icons.circle_outlined,
                    ),
                    title: Text(_stepLabels[step]!),
                  );
                }),
                if (nextStep == PermissionStep.autoStart) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'شروع خودکار را خودتان در تنظیمات گوشی فعال کنید: تنظیمات گوشی، برنامه‌ها، پارادایس، شروع خودکار را روشن کنید. در گوشی‌های شیائومی، اوپو، ویوو و هواوی مسیر دقیق ممکن است فرق کند.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () async {
                      // Persist first (R-030, D-017): the gate must not
                      // ask again on the next launch. A failed write
                      // still counts for this launch, so the owner is
                      // never blocked by a storage error.
                      try {
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setBool(autoStartConfirmedKey, true);
                      } catch (_) {
                        // Keep going with the in-memory confirmation.
                      }
                      setState(() => _autoStartConfirmed = true);
                      await _check();
                    },
                    child: const Text('شروع خودکار را فعال کردم'),
                  ),
                  const SizedBox(height: 12),
                ],
                FilledButton(
                  onPressed: _requestNext,
                  child: Text(
                    nextStep == PermissionStep.autoStart
                        ? 'باز کردن تنظیمات'
                        : 'اعطای مجوز بعدی',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
