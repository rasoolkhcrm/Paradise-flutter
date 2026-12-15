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
// NOTE (D-051, owner decision 2026-12-10): the Persian strings on the
// gate screen — like all Persian UI strings in this app — stay hardcoded
// in code on purpose. The app is Persian-only, so a locale-file refactor
// (locales/fa.json) has no benefit and only adds risk; it will not be
// done. See DECISIONS.md D-051.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/background/background_gate.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/sms/foreground_sms_listener.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/sync/sync_scheduler.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// SharedPreferences key for the owner's auto-start confirmation
/// (R-030, D-017). Auto-start has no system state the app can query,
/// so the confirmation itself is the stored state.
const String autoStartConfirmedKey = 'autostart_confirmed';

/// When the owner last confirmed auto-start (epoch millis).
/// The confirmation is re-asked after [autoStartReaskAfter]
/// (audit Low, batch 11): a manufacturer update or a settings
/// reset can silently turn auto-start off, and a confirmation
/// from years ago proves nothing. Settings can also clear the
/// confirmation on demand (un-confirm), which re-asks at the
/// next launch.
const String autoStartConfirmedAtKey = 'autostart_confirmed_at';
const Duration autoStartReaskAfter = Duration(days: 180);

/// Whether a stored confirmation still counts at [nowMillis].
/// A legacy confirmation with no timestamp counts (it is
/// stamped on first load, so the re-ask clock starts then —
/// never an instant re-ask on upgrade).
bool autoStartConfirmationValid({
  required bool confirmed,
  required int? confirmedAtMillis,
  required int nowMillis,
}) {
  if (!confirmed) return false;
  if (confirmedAtMillis == null) return true;
  return nowMillis - confirmedAtMillis < autoStartReaskAfter.inMilliseconds;
}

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

/// One-line reason for each step, under its label (stage 8).
const Map<PermissionStep, String> _stepDescriptions = {
  PermissionStep.notifications: 'برای خبر شدن از تراکنش‌های جدید',
  PermissionStep.sms: 'برای خواندن پیامک‌های بانکی',
  PermissionStep.ignoreBatteryOptimizations: 'تا برنامه در پس‌زمینه بسته نشود',
  PermissionStep.autoStart: 'تا بعد از روشن‌شدن گوشی خودکار شروع شود',
};

const Map<PermissionStep, IconData> _stepIcons = {
  PermissionStep.notifications: Icons.notifications_outlined,
  PermissionStep.sms: Icons.sms_outlined,
  PermissionStep.ignoreBatteryOptimizations: Icons.battery_saver_outlined,
  PermissionStep.autoStart: Icons.restart_alt_outlined,
};

/// Shows [child] only after all required permissions are granted.
class PermissionGate extends StatefulWidget {
  const PermissionGate({
    super.key,
    required this.child,
    this.smsService,
    this.onRevoked,
  });

  /// The screen shown after the gate passes.
  final Widget child;

  /// SMS service used to check and request the SMS permission.
  /// Defaults to a new [SmsService] when null.
  final SmsService? smsService;

  /// Called when a previously-granted gate stops passing
  /// (audit F-33). Defaults to stopping the foreground
  /// service, SMS listener, sync scheduler and due-alert
  /// timer, and closing the background-processing gate.
  /// Injectable for tests.
  final Future<void> Function()? onRevoked;

  /// Last known gate verdict for the whole process (F-33):
  /// true/false once a check completed, null before the
  /// first. PinLock's resume restart consults this so the
  /// service never restarts ahead of the async re-check
  /// after a revocation.
  static final ValueNotifier<bool?> grantedState = ValueNotifier(null);

  /// The default revocation stop (F-33): everything the gate
  /// allowed to start actually stops.
  static Future<void> stopBackgroundWork() async {
    DueAlertScheduler.instance.stop();
    ForegroundSmsListener.instance.stop();
    await SyncUploadScheduler.instanceOrNull?.stop();
    await BackgroundService.stop();
    await BackgroundProcessingGate.disable();
  }

  @override
  State<PermissionGate> createState() => _PermissionGateState();
}

class _PermissionGateState extends State<PermissionGate>
    with WidgetsBindingObserver {
  late final SmsService _sms = widget.smsService ?? SmsService();

  /// Granted state per step, in [PermissionStep] order.
  /// Null while the first check is running.
  List<bool>? _steps;

  /// True when the last check failed (timeout or error) instead of
  /// returning real step states (R-021 fail-closed): the gate stays
  /// blocked and offers a retry, so a hung platform channel can
  /// never silently pass the gate.
  bool _checkFailed = false;

  /// The owner confirmed they enabled auto-start manually. Auto-start
  /// cannot be checked by code, so this confirmation is the only
  /// signal for step 4. It is PERSISTED in SharedPreferences
  /// (R-030, D-017) and loaded before the first check, so a confirmed
  /// auto-start stays confirmed across restarts and upgrades.
  bool _autoStartConfirmed = false;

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
      final confirmed = prefs.getBool(autoStartConfirmedKey) ?? false;
      final confirmedAt = prefs.getInt(autoStartConfirmedAtKey);
      final now = DateTime.now().millisecondsSinceEpoch;
      _autoStartConfirmed = autoStartConfirmationValid(
        confirmed: confirmed,
        confirmedAtMillis: confirmedAt,
        nowMillis: now,
      );
      if (confirmed && confirmedAt == null) {
        // Legacy confirmation: stamp it now so the 180-day
        // re-ask clock starts at this upgrade, not in 1970.
        await prefs.setInt(autoStartConfirmedAtKey, now);
      }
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
  /// current platform count as granted. A check that throws is
  /// reported as [failed] (and its step as ungranted), so the gate
  /// can offer a retry instead of silently treating a broken check
  /// like a plain denial (R-021).
  Future<({List<bool> steps, bool failed})> _checkSteps() async {
    if (!_sms.supportsSms) {
      // Windows: there are no Android permissions to grant.
      return (steps: [true, true, true, true], failed: false);
    }
    var failed = false;
    bool notificationGranted;
    try {
      notificationGranted = await Permission.notification.isGranted;
    } catch (_) {
      // Fail CLOSED (R-021): an unreadable permission is not a
      // granted one. Treating an error as granted let a broken
      // platform channel bypass the gate.
      notificationGranted = false;
      failed = true;
    }
    final smsGranted = await _sms.isPermissionGranted;
    bool batteryGranted;
    try {
      batteryGranted = await Permission.ignoreBatteryOptimizations.isGranted;
    } catch (_) {
      // Fail CLOSED (R-021): see above.
      batteryGranted = false;
      failed = true;
    }
    return (
      steps: [
        notificationGranted,
        smsGranted,
        batteryGranted,
        _autoStartConfirmed,
      ],
      failed: failed,
    );
  }

  /// Timeout (R-028, D-015): a platform-channel permission check
  /// can hang, which would leave the gate on its loading spinner
  /// forever. After 10 seconds the gate stops waiting — and FAILS
  /// CLOSED (R-021): the steps stay ungranted and the gate shows a
  /// "try again" button, so a hung check can never bypass the gate
  /// and start the app without all permissions granted. The same
  /// applies to any other check error.
  int _checkSeq = 0;

  Future<void> _check() async {
    final seq = ++_checkSeq;
    List<bool> steps;
    var failed = false;
    try {
      final result = await _checkSteps().timeout(const Duration(seconds: 10));
      steps = result.steps;
      failed = result.failed;
    } on TimeoutException {
      steps = [false, false, false, _autoStartConfirmed];
      failed = true;
    } catch (_) {
      steps = [false, false, false, _autoStartConfirmed];
      failed = true;
    }
    // Resume race (F-33): only the newest check may apply;
    // a slow older check must not resurrect a revoked gate.
    if (seq != _checkSeq) return;
    final wasGranted = PermissionGate.grantedState.value == true;
    final nowGranted = steps.every((granted) => granted) && !failed;
    PermissionGate.grantedState.value = nowGranted;
    if (wasGranted && !nowGranted) {
      // Revocation (F-33): unmounting the child is not
      // enough — the running service, listener and scheduler
      // stop now.
      unawaited(
        (widget.onRevoked ?? PermissionGate.stopBackgroundWork)()
            .catchError((Object _) {}),
      );
    }
    if (mounted) {
      setState(() {
        _steps = steps;
        _checkFailed = failed;
      });
    }
    // No background work starts here (R-014, D-022): the foreground
    // service starts in PinLock, after the owner unlocks with the
    // PIN. The gate passing alone is not enough.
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
        await _sms.openAutoStartSettings();
    }
    await _check();
  }

  bool get _allGranted => _steps != null && _steps!.every((granted) => granted);

  @override
  Widget build(BuildContext context) {
    final steps = _steps;
    if (steps == null) {
      // Skeleton mirroring the gate layout (header card + four step
      // rows) instead of a bare spinner on a blank screen.
      return const Scaffold(
        body: ParadiseSafePage(
          child: SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.all(ParadiseSpacing.pagePadding),
              child: Column(
                children: [
                  SizedBox(height: ParadiseSpacing.xxl),
                  ParadiseSkeletonCard(),
                  SizedBox(height: ParadiseSpacing.cardGap),
                  ParadiseSkeletonList(itemCount: 4),
                ],
              ),
            ),
          ),
        ),
      );
    }
    if (_allGranted) {
      return widget.child;
    }
    final nextIndex = steps.indexWhere((granted) => !granted);
    final nextStep = PermissionStep.values[nextIndex];
    final grantedCount = steps.where((granted) => granted).length;
    final palette = context.paradisePalette;
    // Scrollable (R-030 fix): the gate content is taller than a
    // short screen, and a fixed Column overflowed by 29 px on the
    // 800x600 test viewport — the overflow failed the widget test
    // and would clip the buttons on a small phone. The steps scroll
    // while the primary button stays pinned at the bottom, always
    // visible and thumb-reachable. The content is centred in a
    // 560 dp column so it also reads well on a wide Windows
    // window, while the phone layout wins.
    return Scaffold(
      body: ParadiseSafePage(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Padding(
                      padding: const EdgeInsets.all(
                        ParadiseSpacing.pagePadding,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(height: ParadiseSpacing.lg),
                          // Brand mark: the shield in the dark-green
                          // gradient square (the login logo language)
                          // sees, so the gate reads as Paradise asking —
                          // not the system nagging.
                          Center(
                            child: Container(
                              width: 72,
                              height: 72,
                              decoration: const BoxDecoration(
                                gradient: ParadiseColors.fabGradient,
                                borderRadius: BorderRadius.all(
                                  Radius.circular(ParadiseRadii.fileCard),
                                ),
                                boxShadow: ParadiseElevation.hero,
                              ),
                              alignment: Alignment.center,
                              child: const Icon(
                                Icons.shield_outlined,
                                size: 36,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          const SizedBox(height: ParadiseSpacing.lg),
                          Text(
                            'مجوزهای لازم',
                            style: ParadiseTypography.title(palette),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: ParadiseSpacing.sm),
                          Text(
                            'برای اینکه پارادایس همیشه فعال بماند و هیچ پیامک بانکی را از دست ندهد، باید همه مجوزها را بدهید. تا وقتی همه مجوزها داده نشوند، برنامه شروع به کار نمی‌کند.',
                            style: ParadiseTypography.body(palette),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: ParadiseSpacing.lg),
                          // Fail-closed retry (R-021): when the last
                          // check timed out or errored, the gate stays
                          // blocked and the owner can re-run the check
                          // instead of being stuck on ungranted steps
                          // with no way forward.
                          if (_checkFailed) ...[
                            ParadiseCard(
                              child: Text(
                                'بررسی مجوزها کامل نشد؛ لطفاً دوباره تلاش کنید.',
                                style: ParadiseTypography.body(palette),
                                textAlign: TextAlign.center,
                              ),
                            ),
                            const SizedBox(height: ParadiseSpacing.cardGap),
                            ParadiseButton(
                              label: 'تلاش دوباره',
                              icon: Icons.refresh,
                              variant: ParadiseButtonVariant.secondary,
                              fullWidth: true,
                              onPressed: () {
                                setState(() => _checkFailed = false);
                                _check();
                              },
                            ),
                            const SizedBox(height: ParadiseSpacing.lg),
                          ],
                          // Progress: a thin emerald bar plus the four
                          // steps below it, one step at a time — the
                          // current step is highlighted, granted steps
                          // show a green check, later steps stay muted.
                          ClipRRect(
                            borderRadius: const BorderRadius.all(
                              Radius.circular(ParadiseRadii.full),
                            ),
                            child: LinearProgressIndicator(
                              value:
                                  grantedCount / PermissionStep.values.length,
                              color: palette.primary,
                              backgroundColor: palette.surface2,
                              minHeight: ParadiseSpacing.sm,
                            ),
                          ),
                          const SizedBox(height: ParadiseSpacing.lg),
                          ParadiseListGroup(
                            children: [
                              for (final entry in PermissionStep.values.indexed)
                                _stepRow(
                                  entry.$2,
                                  steps[entry.$2.index],
                                  entry.$1 == nextIndex,
                                ),
                            ],
                          ),
                          if (nextStep == PermissionStep.autoStart) ...[
                            const SizedBox(height: ParadiseSpacing.sm),
                            ParadiseCard(
                              child: Text(
                                'شروع خودکار را خودتان در تنظیمات گوشی فعال کنید: تنظیمات گوشی، برنامه‌ها، پارادایس، شروع خودکار را روشن کنید. در گوشی‌های شیائومی، اوپو، ویوو و هواوی مسیر دقیق ممکن است فرق کند.',
                                style: ParadiseTypography.body(palette),
                                textAlign: TextAlign.center,
                              ),
                            ),
                            const SizedBox(height: ParadiseSpacing.cardGap),
                            ParadiseButton(
                              label: 'شروع خودکار را فعال کردم',
                              icon: Icons.check,
                              variant: ParadiseButtonVariant.secondary,
                              fullWidth: true,
                              onPressed: () async {
                                // Persist first (R-030, D-017): the gate must not
                                // ask again on the next launch. A failed write
                                // still counts for this launch, so the owner is
                                // never blocked by a storage error.
                                try {
                                  final prefs =
                                      await SharedPreferences.getInstance();
                                  await prefs.setBool(
                                      autoStartConfirmedKey, true);
                                  await prefs.setInt(
                                    autoStartConfirmedAtKey,
                                    DateTime.now().millisecondsSinceEpoch,
                                  );
                                } catch (_) {
                                  // Keep going with the in-memory confirmation.
                                }
                                setState(() => _autoStartConfirmed = true);
                                await _check();
                              },
                            ),
                            const SizedBox(height: ParadiseSpacing.lg),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(
                start: ParadiseSpacing.pagePadding,
                end: ParadiseSpacing.pagePadding,
                bottom: ParadiseSpacing.lg,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: ParadiseButton(
                    label: nextStep == PermissionStep.autoStart
                        ? 'باز کردن تنظیمات'
                        : 'اعطای مجوز بعدی',
                    icon: nextStep == PermissionStep.autoStart
                        ? Icons.settings_outlined
                        : Icons.verified_outlined,
                    fullWidth: true,
                    onPressed: _requestNext,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One permission step row inside the list group: icon tile,
  /// label + reason, and the state mark at the far side —
  /// granted is a filled green tick disc, the current step a
  /// numbered brand disc on a soft wash, later steps a muted
  /// number. Order and gating are untouched.
  Widget _stepRow(PermissionStep step, bool granted, bool isCurrent) {
    final palette = context.paradisePalette;
    final active = granted || isCurrent;
    return Container(
      color: isCurrent ? palette.brandTint : Colors.transparent,
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: ParadiseSpacing.lg,
        vertical: ParadiseSpacing.md,
      ),
      child: Row(
        children: [
          ParadiseIconTile(
            icon: _stepIcons[step]!,
            tone: active ? ParadiseTileTone.primary : ParadiseTileTone.neutral,
          ),
          const SizedBox(width: ParadiseSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _stepLabels[step]!,
                  style: ParadiseTypography.cardTitle(palette).copyWith(
                    color: active ? palette.text : palette.textTertiary,
                  ),
                ),
                Text(
                  _stepDescriptions[step]!,
                  style: ParadiseTypography.caption(palette).copyWith(
                    color:
                        active ? palette.textSecondary : palette.textTertiary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: ParadiseSpacing.sm),
          if (granted)
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: palette.success,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.check,
                size: 17,
                color: palette.onPrimary,
              ),
            )
          else
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: isCurrent ? palette.primary : Colors.transparent,
                shape: BoxShape.circle,
                border: isCurrent
                    ? null
                    : Border.fromBorderSide(
                        BorderSide(color: palette.borderStrong, width: 1.5),
                      ),
              ),
              child: Text(
                toFaDigits('${step.index + 1}'),
                style: ParadiseTypography.label(palette).copyWith(
                  color: isCurrent ? palette.onPrimary : palette.textTertiary,
                ),
                textAlign: TextAlign.center,
              ),
            ),
        ],
      ),
    );
  }
}
