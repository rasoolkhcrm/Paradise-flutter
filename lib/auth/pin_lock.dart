// PIN lock screen — the gate between the permission gate and the
// app (R-014, D-022, R-252).
//
// Placement in the flow (lib/main.dart):
//   PermissionGate -> PinLock -> SupabaseBootstrap -> BankAccountsPage
//
// First launch asks the owner to set a 4-8 digit PIN (entered
// twice to confirm). Afterwards the app opens only with the correct
// PIN. No SMS scanning, sync or background work starts before the
// PIN is entered: [SupabaseBootstrap] is the child of this widget,
// so it only mounts after an unlock, and the foreground service is
// started here, after the first unlock of the launch — not in the
// permission gate (R-021, R-020).
//
// Re-lock: when the app comes back from the background and more
// than [lockTimeout] (default 5 minutes) has passed since the last
// unlock, the PIN screen shows again. A short switch away (checking
// a message and coming back) does not re-lock.
//
// Auto-submit (R-252): there is no confirm button. The moment the
// last digit is typed the PIN is checked: the expected length is
// stored with the PIN record (see PinAuth.expectedPinLength), so a
// complete entry submits at once. Records written before the
// length was stored fall back to submitting one second after the
// last keystroke, and a successful unlock migrates the record.
// The setup screen auto-submits the same way, when the
// confirmation matches the first entry in length.
//
// Keypad (R-252): the on-screen keypad is a telephone dialer and
// is NEVER mirrored: its rows always read 1-2-3, 4-5-6, 7-8-9,
// 0 left-to-right, like the phone's own lock screen, even though
// the rest of the app is RTL. The keys are 76 dp with 28 dp
// digits. The digits are still shown as Persian digits.
//
// Fingerprint (R-252): when the device has biometrics enrolled,
// a fingerprint button sits under the keypad. A successful
// biometric unlock opens the app exactly like a correct PIN —
// including starting the background service — but only when a
// device sync key is already stored from an earlier PIN unlock,
// so biometrics can never skip device registration. Without a
// stored key the owner must enter the PIN once first. The PIN
// keypad is always the fallback; a failed biometric just shows
// an error and leaves the keypad usable.
//
// The PIN itself is never shown on screen: the fields obscure it,
// and the widget never logs it. A wrong PIN shows how many tries
// are left; the 5th wrong attempt locks the screen and a countdown
// shows when to try again (see lib/auth/pin_auth.dart).
//
// Corrupt record (F-02): when the stored PIN record cannot be
// read at all (bad JSON, bad structure, unknown version, storage
// read error), the lock screen shows a recovery screen instead of
// the setup form or the app: retry the read, or an explicit
// owner-confirmed reset that wipes local data first (the old PIN
// is unrecoverable, so only deleting it would hand the old ledger
// to anyone holding the phone). The server copy is not touched by
// that reset.
//
// Background gate (F-03): every successful unlock also sets the
// durable background-processing flag (see
// lib/background/background_gate.dart). The receivers and the
// background engine refuse to start without it, so no SMS, sync
// or background work ever starts before the first PIN unlock.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/auth/biometric_auth.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:paradise/background/background_gate.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// How long after an unlock the app may come back from the
/// background without asking for the PIN again.
const Duration defaultPinLockTimeout = Duration(minutes: 5);

enum _PinPhase {
  /// Still reading whether a PIN is set.
  checking,

  /// No PIN yet: the setup screen.
  setup,

  /// A PIN is set and the app is locked.
  locked,

  /// The stored PIN record is unreadable (F-02): the app stays
  /// fail-closed on a recovery screen. Never the setup form, never
  /// the app content.
  corrupt,

  /// Unlocked: the app itself.
  unlocked,
}

/// Shows [child] only after the owner enters the correct PIN (or
/// sets one for the first time).
class PinLock extends StatefulWidget {
  const PinLock({
    super.key,
    required this.child,
    this.auth,
    this.biometrics,
    this.lockTimeout = defaultPinLockTimeout,
    this.now,
    this.onUnlocked,
  });

  /// The app, shown after unlock.
  final Widget child;

  /// PIN logic. Defaults to the secure-storage-backed store.
  /// Injectable so tests can use a fast in-memory store.
  final PinAuth? auth;

  /// Biometric authentication. Defaults to the real
  /// [LocalAuthBiometricAuth]; injectable so tests can fake the
  /// sensor. Null means "use the real one".
  final BiometricAuth? biometrics;

  /// Idle time after which a resume from the background re-locks.
  final Duration lockTimeout;

  /// Clock, injectable so tests can fast-forward the timeout.
  final DateTime Function()? now;

  /// Called once per unlock (setup and unlock alike).
  final VoidCallback? onUnlocked;

  @override
  State<PinLock> createState() => _PinLockState();
}

class _PinLockState extends State<PinLock> with WidgetsBindingObserver {
  late final PinAuth _auth = widget.auth ?? PinAuth(store: SecurePinStore());
  DateTime Function() get _now => widget.now ?? DateTime.now;

  _PinPhase _phase = _PinPhase.checking;

  /// When the current unlock happened. A resume more than
  /// [lockTimeout] after this moment re-locks the app.
  DateTime? _lastUnlockedAt;

  /// The foreground service was started once for this launch, after
  /// the first unlock. No background work starts before the PIN
  /// (R-014): the permission gate alone is not enough.
  bool _backgroundStarted = false;

  final _pinController = TextEditingController();
  final _confirmController = TextEditingController();
  String? _error;
  int _retryAfterSeconds = 0;
  Timer? _lockoutTimer;
  bool _busy = false;

  /// Expected PIN length, from the stored record. Null when no PIN
  /// is set yet, or when the record predates the length field —
  /// then auto-submit falls back to a short pause after the last
  /// keystroke (see _maybeAutoSubmit).
  int? _expectedPinLength;

  /// Debounce for the legacy auto-submit fallback (unknown PIN
  /// length): fires one second after the last keystroke.
  Timer? _autoSubmitTimer;

  /// Whether this device offers biometric unlock. Null while the
  /// check is still running; false on devices without biometrics.
  bool? _biometricsAvailable;

  /// A biometric prompt is showing right now.
  bool _biometricBusy = false;

  BiometricAuth get _biometrics =>
      widget.biometrics ?? LocalAuthBiometricAuth();

  /// Which field the on-screen keypad types into during setup:
  /// the last field the owner edited. The lock screen has one
  /// field, so the keypad always targets it there.
  bool _keypadTargetsConfirm = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    // F-02: three-state status, never a boolean. A corrupt record
    // (or a read error) is fail-closed: the recovery screen, not
    // the setup form and never the app.
    PinStatus status;
    try {
      status = await _auth.status;
    } catch (_) {
      status = PinStatus.corrupt;
    }
    if (status == PinStatus.corrupt) {
      if (!mounted) {
        return;
      }
      setState(() => _phase = _PinPhase.corrupt);
      return;
    }
    final isSet = status == PinStatus.valid;
    int retryAfter = 0;
    int? expectedLength;
    if (isSet) {
      try {
        retryAfter = await _auth.remainingLockoutSeconds();
      } catch (_) {
        retryAfter = 0;
      }
      try {
        expectedLength = await _auth.expectedPinLength;
      } catch (_) {
        expectedLength = null;
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _phase = isSet ? _PinPhase.locked : _PinPhase.setup;
      _retryAfterSeconds = retryAfter;
      _expectedPinLength = expectedLength;
    });
    if (retryAfter > 0) {
      _startLockoutCountdown();
    }
    if (isSet) {
      _checkBiometrics();
    }
  }

  /// Reads the three-state PIN status, never throwing: any
  /// failure to read is corrupt (fail closed), never absent.
  Future<PinStatus> _safeStatus() async {
    try {
      return await _auth.status;
    } catch (_) {
      return PinStatus.corrupt;
    }
  }

  /// Asks the OS whether biometric unlock is available. Never
  /// throws and never blocks the PIN screen: on any failure the
  /// answer is simply "no biometrics", and the keypad stays.
  Future<void> _checkBiometrics() async {
    bool available = false;
    try {
      available = await _biometrics.isAvailable;
    } catch (_) {
      available = false;
    }
    if (!mounted) {
      return;
    }
    setState(() => _biometricsAvailable = available);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lockoutTimer?.cancel();
    _autoSubmitTimer?.cancel();
    _pinController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Back from the background: re-lock when the unlock is older
      // than the timeout. A short switch away does not re-lock.
      final lastUnlocked = _lastUnlockedAt;
      if (_phase == _PinPhase.unlocked && lastUnlocked != null) {
        if (_now().difference(lastUnlocked) > widget.lockTimeout) {
          _relock();
        }
      }
    }
  }

  /// Locks the app again: clears the fields and shows the PIN
  /// screen. The background service keeps running — it was started
  /// after a PIN unlock this launch, and stopping it would lose
  /// the SMS listener the owner already unlocked for.
  Future<void> _relock() async {
    _autoSubmitTimer?.cancel();
    _pinController.clear();
    _confirmController.clear();
    int retryAfter = 0;
    try {
      retryAfter = await _auth.remainingLockoutSeconds();
    } catch (_) {
      retryAfter = 0;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _phase = _PinPhase.locked;
      _error = null;
      _retryAfterSeconds = retryAfter;
    });
    if (retryAfter > 0) {
      _startLockoutCountdown();
    }
  }

  /// Ticks the lockout countdown once a second until it ends, then
  /// re-enables the PIN field.
  void _startLockoutCountdown() {
    _lockoutTimer?.cancel();
    _lockoutTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      int remaining = 0;
      try {
        remaining = await _auth.remainingLockoutSeconds();
      } catch (_) {
        remaining = 0;
      }
      if (!mounted) {
        return;
      }
      setState(() => _retryAfterSeconds = remaining);
      if (remaining <= 0) {
        _lockoutTimer?.cancel();
        _lockoutTimer = null;
      }
    });
  }

  /// Marks this launch unlocked: records the time, enables
  /// background processing, starts the background service once,
  /// and shows the app.
  Future<void> _unlock() async {
    _lastUnlockedAt = _now();
    await _enableBackgroundProcessing();
    await _startBackgroundOnce();
    if (!mounted) {
      return;
    }
    setState(() {
      _phase = _PinPhase.unlocked;
      _error = null;
    });
    widget.onUnlocked?.call();
  }

  /// Enables background SMS processing (F-03): the durable flag
  /// the receivers and the background engine check before any
  /// background work starts. Set only here, after a successful
  /// unlock — the permission gate is this widget's parent, so it
  /// has already passed. Best-effort: a failed write only means
  /// background SMS stays gated until the next unlock retries it;
  /// the app still opens.
  Future<void> _enableBackgroundProcessing() async {
    try {
      await BackgroundProcessingGate.enable();
    } catch (_) {
      // The app still opens; the gate stays off until next unlock.
    }
  }

  /// Stores the device sync key derived from the entered PIN
  /// (D-033): the key is what the server checks on every sync
  /// call. Pure local work (PBKDF2 + SharedPreferences), so it
  /// runs before the app opens and never blocks the unlock; the
  /// server registration itself happens later, at the first sync
  /// upload attempt. Never throws.
  Future<void> _storeDeviceKey(String pin) async {
    try {
      await DeviceAuth().storeDerivedKey(pin);
    } catch (_) {
      // The app still opens; sync proofs stay unsigned until the
      // next unlock stores the key.
    }
  }

  /// Starts the foreground service once per launch, after the PIN
  /// (R-020, D-021). Best-effort: a failed start only loses the
  /// background service, never the app itself.
  Future<void> _startBackgroundOnce() async {
    if (_backgroundStarted) {
      return;
    }
    _backgroundStarted = true;
    try {
      await BackgroundService.start();
    } catch (_) {
      // The app keeps working in the foreground without it.
    }
  }

  Future<void> _submitSetup() async {
    if (_busy) {
      return;
    }
    _autoSubmitTimer?.cancel();
    // F-02: the record may have become unreadable since the
    // screen was built (storage failure, external write). A
    // corrupt record never takes the setup path — fail closed to
    // the recovery screen instead of overwriting it.
    final status = await _safeStatus();
    if (status == PinStatus.corrupt) {
      if (!mounted) {
        return;
      }
      setState(() => _phase = _PinPhase.corrupt);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await _auth.setPin(
      _pinController.text,
      _confirmController.text,
    );
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    switch (result) {
      case PinSetupResult.ok:
        final pin = _pinController.text;
        _pinController.clear();
        _confirmController.clear();
        // Fire-and-forget: the unlock must never wait on key
        // storage (a slow or hung store must not keep the owner
        // locked out). The server registration happens later, at
        // the first sync upload, and retries there.
        _storeDeviceKey(pin);
        await _unlock();
      case PinSetupResult.invalidFormat:
        setState(() {
          _error = 'رمز باید ۴ تا ۸ رقم باشد.';
        });
      case PinSetupResult.mismatch:
        // A fresh attempt: clear both fields so the owner starts
        // clean instead of editing a wrong confirmation.
        _pinController.clear();
        _confirmController.clear();
        setState(() {
          _error = 'دو رمز واردشده یکی نیست؛ دوباره وارد کنید.';
        });
      case PinSetupResult.alreadySet:
        setState(() {
          _phase = _PinPhase.locked;
          _error = 'رمز قبلاً تعیین شده است؛ رمز را وارد کنید.';
        });
      case PinSetupResult.storageFailed:
        setState(() {
          _error = 'ذخیره رمز روی گوشی ناموفق بود؛ دوباره تلاش کنید.';
        });
    }
  }

  Future<void> _submitUnlock() async {
    if (_busy || _retryAfterSeconds > 0) {
      return;
    }
    _autoSubmitTimer?.cancel();
    // F-02: same fail-closed re-check as the setup path — a
    // record that became unreadable after the screen was built
    // goes to the recovery screen, never to verify-then-setup.
    final status = await _safeStatus();
    if (status == PinStatus.corrupt) {
      if (!mounted) {
        return;
      }
      setState(() => _phase = _PinPhase.corrupt);
      return;
    }
    if (status == PinStatus.absent) {
      if (!mounted) {
        return;
      }
      setState(() => _phase = _PinPhase.setup);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final check = await _auth.verify(_pinController.text);
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    switch (check.result) {
      case PinVerifyResult.ok:
        final pin = _pinController.text;
        _pinController.clear();
        // A successful unlock migrates a legacy record: the
        // length is now known, so the next unlock auto-submits
        // on the last digit.
        _expectedPinLength = await _auth.expectedPinLength;
        // Fire-and-forget, as above: unlock never waits on it.
        _storeDeviceKey(pin);
        await _unlock();
      case PinVerifyResult.wrong:
        // Clear the field: with auto-submit, a wrong entry is a
        // finished attempt, and the owner starts the next one
        // clean instead of appending to a wrong PIN.
        _pinController.clear();
        setState(() {
          _error =
              'رمز اشتباه است. ${toFaDigits('${check.remainingAttempts}')} تلاش باقی مانده است.';
        });
      case PinVerifyResult.locked:
        _pinController.clear();
        setState(() {
          _retryAfterSeconds = check.retryAfterSeconds;
          _error =
              'به دلیل تلاش‌های ناموفق، ورود قفل شد. ${toFaDigits('${check.retryAfterSeconds}')} ثانیه دیگر دوباره تلاش کنید.';
        });
        _startLockoutCountdown();
      case PinVerifyResult.notSet:
        setState(() {
          _phase = _PinPhase.setup;
          _error = 'رمز تعیین نشده است؛ اول یک رمز تعیین کنید.';
        });
      case PinVerifyResult.invalidFormat:
        setState(() {
          _error = 'رمز باید ۴ تا ۸ رقم باشد.';
        });
    }
  }

  /// Auto-submit: called after every keystroke (keypad or system
  /// keyboard). There is no confirm button anymore — the PIN is
  /// checked the moment the entry is complete.
  ///
  /// Locked screen: when the expected length is known, the check
  /// fires the moment the typed PIN reaches it. When it is
  /// unknown (a record written before the length was stored), the
  /// check fires one second after the last keystroke, once at
  /// least 4 digits are typed — a pause that long means the owner
  /// stopped typing. A successful unlock migrates the record, so
  /// the fallback only ever applies once.
  ///
  /// Setup screen: the check fires when the confirmation reaches
  /// the same length as the first entry (and at least 4 digits).
  void _maybeAutoSubmit() {
    if (_busy || _retryAfterSeconds > 0) {
      return;
    }
    if (_phase == _PinPhase.locked) {
      final text = _pinController.text;
      if (text.isEmpty) {
        return;
      }
      final expected = _expectedPinLength;
      if (expected != null) {
        if (text.length == expected) {
          _submitUnlock();
        }
        return;
      }
      if (text.length < pinMinLength) {
        return;
      }
      _autoSubmitTimer?.cancel();
      _autoSubmitTimer = Timer(
        const Duration(seconds: 1),
        () {
          if (mounted && _phase == _PinPhase.locked) {
            _submitUnlock();
          }
        },
      );
      return;
    }
    if (_phase == _PinPhase.setup) {
      if (_pinController.text.length >= pinMinLength &&
          _confirmController.text.length == _pinController.text.length) {
        _submitSetup();
      }
    }
  }

  /// Fingerprint unlock (locked screen only). A success opens the
  /// app exactly like a correct PIN — but only when a device sync
  /// key is already stored from an earlier PIN unlock. The key is
  /// what the server registration uses, so without one the owner
  /// must enter the PIN once first; biometrics can never skip
  /// device registration. A failure just shows an error and leaves
  /// the PIN keypad usable.
  Future<void> _tryBiometric() async {
    if (_busy || _biometricBusy || _retryAfterSeconds > 0) {
      return;
    }
    setState(() => _biometricBusy = true);
    bool ok = false;
    try {
      ok = await _biometrics.authenticate();
    } catch (_) {
      ok = false;
    }
    if (!mounted) {
      return;
    }
    setState(() => _biometricBusy = false);
    if (!ok) {
      setState(() {
        _error = 'اثر انگشت شناسایی نشد؛ رمز را وارد کنید.';
      });
      return;
    }
    String? storedKey;
    try {
      storedKey = await DeviceAuth().loadKeyHex();
    } catch (_) {
      storedKey = null;
    }
    if (storedKey == null) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = 'برای فعال‌سازی اثر انگشت، اول یک بار با رمز وارد شوید.';
      });
      return;
    }
    await _unlock();
  }

  /// The on-screen keypad types into the field the owner last
  /// edited (setup has two fields; the lock screen has one).
  TextEditingController get _keypadController =>
      _phase == _PinPhase.setup && _keypadTargetsConfirm
          ? _confirmController
          : _pinController;

  void _appendKeypadDigit(String digit) {
    if (_busy || _retryAfterSeconds > 0) {
      return;
    }
    final controller = _keypadController;
    if (controller.text.length >= pinMaxLength) {
      return;
    }
    controller.text = '${controller.text}$digit';
    controller.selection = TextSelection.collapsed(
      offset: controller.text.length,
    );
    // A fresh keystroke clears the previous error at once, and a
    // complete entry submits by itself — there is no confirm
    // button anymore.
    if (_error != null) {
      setState(() => _error = null);
    }
    _maybeAutoSubmit();
  }

  void _backspaceKeypad() {
    final controller = _keypadController;
    if (controller.text.isEmpty) {
      return;
    }
    _autoSubmitTimer?.cancel();
    controller.text = controller.text.substring(
      0,
      controller.text.length - 1,
    );
    controller.selection = TextSelection.collapsed(
      offset: controller.text.length,
    );
  }

  @override
  Widget build(BuildContext context) {
    switch (_phase) {
      case _PinPhase.checking:
        // Skeleton mirroring the PIN layout (brand mark, title
        // line, two field lines, keypad) instead of a bare
        // spinner on a blank screen.
        return Scaffold(
          body: ParadiseSafePage(
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: const Padding(
                    padding: EdgeInsets.all(ParadiseSpacing.pagePadding),
                    child: Column(
                      children: [
                        SizedBox(height: ParadiseSpacing.xxl),
                        ParadiseSkeletonBox(
                          width: ParadiseSpacing.xxl * 2,
                          height: ParadiseSpacing.xxl * 2,
                          borderRadius: ParadiseRadii.full,
                        ),
                        SizedBox(height: ParadiseSpacing.lg),
                        ParadiseSkeletonBox(width: 160, height: 20),
                        SizedBox(height: ParadiseSpacing.lg),
                        ParadiseSkeletonBox(width: 260, height: 14),
                        SizedBox(height: ParadiseSpacing.xxl),
                        ParadiseSkeletonCard(),
                        SizedBox(height: ParadiseSpacing.cardGap),
                        ParadiseSkeletonCard(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      case _PinPhase.setup:
        return _buildPinScaffold(
          title: 'تعیین رمز عبور',
          intro:
              'برای باز شدن پارادایس یک رمز ۴ تا ۸ رقمی تعیین کنید. این رمز فقط روی همین گوشی ذخیره می‌شود؛ آن را فراموش نکنید، چون راهی برای بازیابی آن نیست.',
          fields: [
            _pinField(
              controller: _pinController,
              label: 'رمز عبور',
              isConfirm: false,
              onSubmitted: (_) => _submitSetup(),
            ),
            const SizedBox(height: ParadiseSpacing.md),
            _pinField(
              controller: _confirmController,
              label: 'تکرار رمز عبور',
              isConfirm: true,
              errorText: _error,
              onSubmitted: (_) => _submitSetup(),
            ),
          ],
        );
      case _PinPhase.locked:
        return _buildPinScaffold(
          title: 'ورود با رمز عبور',
          intro: 'برای باز شدن پارادایس، رمز عبور را وارد کنید.',
          fields: [
            _pinField(
              controller: _pinController,
              label: 'رمز عبور',
              isConfirm: false,
              enabled: _retryAfterSeconds <= 0,
              errorText: _error,
              onSubmitted: (_) => _submitUnlock(),
            ),
          ],
        );
      case _PinPhase.corrupt:
        return _buildCorruptScaffold();
      case _PinPhase.unlocked:
        return widget.child;
    }
  }

  /// The corrupt-PIN recovery screen (F-02): the stored PIN
  /// record cannot be read, so the app stays fail-closed — no
  /// setup form, no app content. Exactly two owner-only options:
  /// retry the read, or an explicit reset that wipes local data
  /// (see [_confirmCorruptReset]). Nothing here can open the app.
  Widget _buildCorruptScaffold() {
    final palette = context.paradisePalette;
    return Scaffold(
      body: ParadiseSafePage(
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
                    Center(
                      child: Container(
                        width: ParadiseSpacing.xxl * 2,
                        height: ParadiseSpacing.xxl * 2,
                        decoration: const BoxDecoration(
                          color: ParadiseColors.brandGold,
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: const Icon(
                          Icons.lock_outline,
                          size: ParadiseIconSizes.xl,
                          color: ParadiseColors.brandDeep,
                        ),
                      ),
                    ),
                    const SizedBox(height: ParadiseSpacing.lg),
                    Text(
                      'خطا در خواندن رمز عبور',
                      style: ParadiseTypography.title(palette),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: ParadiseSpacing.sm),
                    Text(
                      'رکورد رمز عبور روی این گوشی خراب شده و خوانده نمی‌شود. '
                      'برای امنیت، داده‌های محلی قفل می‌مانند و برنامه باز نمی‌شود. '
                      'رمز قبلی قابل بازیابی نیست.',
                      style: ParadiseTypography.body(palette),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: ParadiseSpacing.xl),
                    ParadiseButton(
                      label: 'تلاش دوباره برای خواندن',
                      icon: Icons.refresh_outlined,
                      fullWidth: true,
                      onPressed: _busy ? null : _retryCorruptRead,
                    ),
                    const SizedBox(height: ParadiseSpacing.md),
                    ParadiseButton(
                      label: 'بازنشانی رمز و پاک‌کردن داده‌های محلی',
                      icon: Icons.delete_forever_outlined,
                      variant: ParadiseButtonVariant.danger,
                      fullWidth: true,
                      onPressed: _busy ? null : _confirmCorruptReset,
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: ParadiseSpacing.lg),
                      Text(
                        _error!,
                        style: ParadiseTypography.body(
                          palette,
                        ).copyWith(color: palette.danger),
                        textAlign: TextAlign.center,
                      ),
                    ],
                    const SizedBox(height: ParadiseSpacing.lg),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Re-reads the PIN record: a transient storage failure may
  /// have cleared by now. Goes back through [_init], so a
  /// recovered record shows the lock screen and a still-corrupt
  /// one stays on this screen.
  Future<void> _retryCorruptRead() async {
    if (_busy) {
      return;
    }
    setState(() {
      _phase = _PinPhase.checking;
      _error = null;
    });
    await _init();
  }

  /// The reset confirmation (F-02): two explicit steps, because
  /// the reset destroys local data. The dialog states plainly
  /// what happens — the old PIN is unrecoverable, and resetting
  /// deletes the PIN and ALL local data on this phone (accounts,
  /// transactions, files and photos). The server copy is NOT
  /// deleted by this reset: it stays on Supabase, and the owner
  /// can wipe it separately from inside the app after setting a
  /// new PIN, if he wants it gone.
  Future<void> _confirmCorruptReset() async {
    if (_busy) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('بازنشانی رمز عبور؟'),
        content: const Text(
          'رمز قبلی قابل بازیابی نیست. با بازنشانی، رمز عبور و همهٔ '
          'داده‌های محلی این گوشی — حساب‌ها، تراکنش‌ها، فایل‌ها و '
          'عکس‌ها — پاک می‌شود و باید یک رمز جدید تعیین کنید.\n\n'
          'نسخهٔ سرور پاک نمی‌شود. این کار قابل بازگشت نیست.',
        ),
        actions: [
          ParadiseTextButton(
            label: 'انصراف',
            onPressed: () => Navigator.of(context).pop(false),
          ),
          ParadiseTextButton(
            label: 'پاک‌کردن داده‌ها و بازنشانی',
            danger: true,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await _resetAfterCorruptPin();
  }

  /// The corrupt-PIN reset (F-02): wipes local data, then shows
  /// the fresh setup screen. The safe option, chosen deliberately:
  /// only deleting the PIN record would hand the old ledger to
  /// anyone holding the phone (set a new PIN, read everything),
  /// so the reset must destroy the data the old PIN protected.
  /// SharedPreferences holds the ledger, the queues, the device
  /// key and the background flag — clearing it removes all of
  /// them at once — and the PIN record itself lives in secure
  /// storage, so it is deleted explicitly through [_auth] (a
  /// prefs.clear() alone would leave the old PIN in place and
  /// the setup screen would refuse to open). The on-disk photo
  /// folder and the planned local database file go too (mirroring
  /// the local half of lib/sync/data_wipe.dart; the server half
  /// is NOT done here — there is no verified PIN to derive the
  /// device key from, so no server wipe can be signed).
  Future<void> _resetAfterCorruptPin() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    var failed = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();
      // The PIN record is not in SharedPreferences anymore
      // (R-313): delete it from secure storage too, or the old
      // PIN would survive the reset. A failed delete fails the
      // reset instead of silently leaving the old PIN behind.
      final pinCleared = await _auth.clear().catchError((_) => false);
      if (!pinCleared) {
        failed = true;
      }
    } catch (_) {
      failed = true;
    }
    if (!failed) {
      // Best-effort and NOT awaited: deleting the photo folder
      // must never block the reset — the data is already gone
      // from SharedPreferences, and a slow or unresolving file
      // call (in widget tests the path_provider channel has no
      // implementation and never resolves) must not hold the
      // reset hostage. The deletion still runs on a real device.
      unawaited(_deleteLocalFilesAfterCorruptReset());
    }
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    if (failed) {
      setState(() {
        _error = 'پاک‌کردن داده‌های محلی ناموفق بود؛ دوباره تلاش کنید.';
      });
      return;
    }
    _pinController.clear();
    _confirmController.clear();
    setState(() {
      _phase = _PinPhase.setup;
      _error = null;
    });
  }

  /// Deletes the on-disk local files after a corrupt-PIN reset:
  /// the property photos folder and the planned local database
  /// file under the app-data directory. Best-effort: a failure
  /// here never blocks the reset (the data is already gone from
  /// SharedPreferences, and the files are orphaned without it).
  Future<void> _deleteLocalFilesAfterCorruptReset() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final photos = Directory('${dir.path}/paradise_photos');
      if (photos.existsSync()) {
        photos.deleteSync(recursive: true);
      }
      final localDb = File('${dir.path}/paradise_local.json');
      if (localDb.existsSync()) {
        localDb.deleteSync();
      }
    } catch (_) {
      // Best-effort only; the reset already succeeded.
    }
  }

  Widget _pinField({
    required TextEditingController controller,
    required String label,
    required bool isConfirm,
    required void Function(String) onSubmitted,
    bool enabled = true,
    String? errorText,
  }) {
    return ParadiseTextField(
      controller: controller,
      label: label,
      hint: '۴ تا ۸ رقم',
      errorText: errorText,
      enabled: enabled,
      obscureText: true,
      keyboardType: TextInputType.number,
      normalizeDigits: true,
      inputFormatters: [
        LengthLimitingTextInputFormatter(pinMaxLength),
      ],
      onChanged: (_) {
        // Typing into a field makes it the keypad target, and a
        // fresh attempt clears the previous error at once.
        _keypadTargetsConfirm = isConfirm;
        if (_error != null) {
          setState(() => _error = null);
        }
        // A complete entry submits by itself — there is no
        // confirm button anymore.
        _maybeAutoSubmit();
      },
      onSubmitted: onSubmitted,
      semanticLabel: label,
    );
  }

  Widget _buildPinScaffold({
    required String title,
    required String intro,
    required List<Widget> fields,
  }) {
    final palette = context.paradisePalette;
    // There is no confirm button anymore (R-252): a complete PIN
    // submits by itself. The header, fields, keypad and the
    // fingerprint button scroll together, so nothing clips on a
    // short phone.
    final lockedOut = _phase == _PinPhase.locked && _retryAfterSeconds > 0;
    final showFingerprint = _phase == _PinPhase.locked &&
        !lockedOut &&
        _biometricsAvailable == true;
    return Scaffold(
      body: ParadiseSafePage(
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
                    ParadiseStaggeredEntrance(
                      index: 0,
                      child: Center(
                        child: Container(
                          width: ParadiseSpacing.xxl * 2,
                          height: ParadiseSpacing.xxl * 2,
                          decoration: const BoxDecoration(
                            // R-329: the pine gradient tile with the
                            // gold lock — the reference lock-screen
                            // brand mark (visual only, no logic).
                            gradient: LinearGradient(
                              begin: Alignment.topRight,
                              end: Alignment.bottomLeft,
                              colors: [
                                ParadiseColors.heroFrom,
                                ParadiseColors.heroTo,
                              ],
                            ),
                            borderRadius: BorderRadius.all(
                              Radius.circular(ParadiseRadii.hero),
                            ),
                          ),
                          alignment: Alignment.center,
                          child: const Icon(
                            Icons.lock_outline,
                            size: ParadiseIconSizes.xl,
                            color: ParadiseColors.gold400,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: ParadiseSpacing.lg),
                    ParadiseStaggeredEntrance(
                      index: 1,
                      child: Text(
                        title,
                        style: ParadiseTypography.title(palette),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: ParadiseSpacing.sm),
                    ParadiseStaggeredEntrance(
                      index: 2,
                      child: Text(
                        intro,
                        style: ParadiseTypography.body(palette),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: ParadiseSpacing.xl),
                    ParadiseStaggeredEntrance(
                      index: 3,
                      child: _ErrorShake(
                        // R-329: the fields shake once when a wrong
                        // PIN shows its error (visual only).
                        trigger: _error,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: fields,
                        ),
                      ),
                    ),
                    if (lockedOut) ...[
                      const SizedBox(height: ParadiseSpacing.lg),
                      Center(
                        child: ParadiseTag(
                          label:
                              'قفل تا ${toFaDigits('$_retryAfterSeconds')} ثانیه دیگر',
                          role: ParadiseTagRole.warning,
                          icon: Icons.lock_clock_outlined,
                        ),
                      ),
                    ] else ...[
                      const SizedBox(height: ParadiseSpacing.lg),
                      ParadiseStaggeredEntrance(
                        index: 4,
                        child: _keypad(),
                      ),
                      if (showFingerprint) ...[
                        const SizedBox(height: ParadiseSpacing.xl),
                        ParadiseStaggeredEntrance(
                          index: 5,
                          child: _fingerprintButton(),
                        ),
                      ],
                    ],
                    const SizedBox(height: ParadiseSpacing.lg),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Fingerprint unlock button, shown under the keypad when the
  /// device has biometrics enrolled. A failed attempt just shows
  /// an error; the PIN keypad stays usable.
  Widget _fingerprintButton() {
    final palette = context.paradisePalette;
    return Column(
      children: [
        ParadisePressScale(
          onTap: _biometricBusy ? null : _tryBiometric,
          child: Container(
            width: ParadiseKeypad.keySize,
            height: ParadiseKeypad.keySize,
            decoration: BoxDecoration(
              // R-329: the gold-100 disc with the gold icon and a
              // soft gold ring — the reference's biometric button.
              color: palette.goldSoft,
              shape: BoxShape.circle,
              border: Border.fromBorderSide(
                BorderSide(
                  color: ParadiseColors.gold500.withValues(alpha: 0.4),
                ),
              ),
            ),
            alignment: Alignment.center,
            child: _biometricBusy
                ? const SizedBox(
                    width: ParadiseIconSizes.lg,
                    height: ParadiseIconSizes.lg,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: ParadiseColors.gold600,
                    ),
                  )
                : Semantics(
                    button: true,
                    label: 'ورود با اثر انگشت',
                    child: const Icon(
                      Icons.fingerprint,
                      size: ParadiseIconSizes.xl,
                      color: ParadiseColors.gold600,
                    ),
                  ),
          ),
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        Text(
          'ورود با اثر انگشت',
          style: ParadiseTypography.label(palette),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  /// On-screen numeric keypad: large thumb-sized keys with press
  /// feedback, so the PIN can be entered without the system
  /// keyboard. It types into the same controllers as the fields,
  /// so typing and tapping stay in sync.
  ///
  /// The rows are wrapped in a left-to-right [Directionality]:
  /// a telephone dialer is never mirrored. In the RTL app a plain
  /// [Row] would lay the keys out right-to-left (3-2-1 on the top
  /// row, which is exactly what the owner reported as reversed);
  /// the dialer always reads 1-2-3, 4-5-6, 7-8-9, 0, like the
  /// phone's own lock screen. The digits themselves are still
  /// shown as Persian digits.
  Widget _keypad() {
    final palette = context.paradisePalette;
    BoxDecoration keyDecoration() => BoxDecoration(
          // R-329: cream key with a hairline ring — the reference
          // keypad — instead of the flat surface2 disc.
          color: palette.surface,
          shape: BoxShape.circle,
          border: Border.fromBorderSide(
            BorderSide(color: palette.border),
          ),
        );
    Widget key(String digit) {
      return ParadisePressScale(
        onTap: () => _appendKeypadDigit(digit),
        child: Container(
          width: ParadiseKeypad.keySize,
          height: ParadiseKeypad.keySize,
          decoration: keyDecoration(),
          alignment: Alignment.center,
          child: Text(
            toFaDigits(digit),
            style: ParadiseTypography.display(palette),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    Widget backspaceKey() {
      return ParadisePressScale(
        onTap: _backspaceKeypad,
        child: Container(
          width: ParadiseKeypad.keySize,
          height: ParadiseKeypad.keySize,
          decoration: keyDecoration(),
          alignment: Alignment.center,
          child: Semantics(
            button: true,
            label: 'حذف رقم',
            child: Icon(
              Icons.backspace_outlined,
              size: ParadiseIconSizes.lg,
              color: palette.textSecondary,
            ),
          ),
        ),
      );
    }

    Widget spacerKey() {
      return const SizedBox(
        width: ParadiseKeypad.keySize,
        height: ParadiseKeypad.keySize,
      );
    }

    Widget row(List<Widget> keys) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          keys[0],
          const SizedBox(width: ParadiseKeypad.keyGap),
          keys[1],
          const SizedBox(width: ParadiseKeypad.keyGap),
          keys[2],
        ],
      );
    }

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: [
          row([key('1'), key('2'), key('3')]),
          const SizedBox(height: ParadiseKeypad.keyGap),
          row([key('4'), key('5'), key('6')]),
          const SizedBox(height: ParadiseKeypad.keyGap),
          row([key('7'), key('8'), key('9')]),
          const SizedBox(height: ParadiseKeypad.keyGap),
          row([spacerKey(), key('0'), backspaceKey()]),
        ],
      ),
    );
  }
}

/// R-329 (visual only): a one-shot horizontal shake of its child
/// whenever [trigger] changes to a non-empty string — the wrong-PIN
/// feedback of the reference lock screen. Presentation only: it
/// owns no logic, reads no PIN state beyond the error text, and
/// renders its child unshaken while animations are disabled.
class _ErrorShake extends StatefulWidget {
  const _ErrorShake({required this.trigger, required this.child});

  final String? trigger;
  final Widget child;

  @override
  State<_ErrorShake> createState() => _ErrorShakeState();
}

class _ErrorShakeState extends State<_ErrorShake>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  );

  @override
  void initState() {
    super.initState();
    if ((widget.trigger ?? '').isNotEmpty) {
      _controller.forward(from: 0);
    }
  }

  @override
  void didUpdateWidget(_ErrorShake oldWidget) {
    super.didUpdateWidget(oldWidget);
    final now = (widget.trigger ?? '').isNotEmpty;
    final before = (oldWidget.trigger ?? '').isNotEmpty;
    if (now && !before) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  static const List<double> _offsets = [0, -7, 7, -5, 5, 0];

  @override
  Widget build(BuildContext context) {
    if (!paradiseAnimationsEnabled(context)) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final t = _controller.value * (_offsets.length - 1);
        final index = t.floor().clamp(0, _offsets.length - 2);
        final frac = t - index;
        final dx = _offsets[index] * (1 - frac) + _offsets[index + 1] * frac;
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
      child: widget.child,
    );
  }
}
