// PIN lock screen — the gate between the permission gate and the
// app (R-014, D-022, R-252).
//
// Placement in the flow (lib/main.dart):
//   PermissionGate -> PinLock -> SupabaseBootstrap -> BankAccountsPage
//
// First install on a device asks for the owner's one code word
// first (R-369): a correct code registers the device on the
// server, then the owner sets a 4-8 digit PIN (entered twice to
// confirm) and is offered fingerprint. Afterwards the app opens
// only with the correct PIN or fingerprint — the code word is
// never asked again on a registered device, so an upgrading
// install sees no code-word prompt. A PIN-set but
// never-registered install is asked once after its PIN unlock.
// Offline first run explains that this one registration needs a
// connection; offline-first is preserved after registration.
// No SMS scanning, sync or background work starts before the
// PIN is entered: [SupabaseBootstrap] is the child of this widget,
// so it only mounts after an unlock, and the foreground service is
// started here, after every unlock (and re-asserted on a resume
// that stays unlocked, R-338) — not in the permission gate
// (R-021, R-020).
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
// Keypad (R-252, R-332 stage 2): the on-screen keypad is a
// telephone dialer and is NEVER mirrored: its rows always read
// 1-2-3, 4-5-6, 7-8-9, 0 left-to-right, like the phone's own
// lock screen, even though the rest of the app is RTL. The keys
// are borderless 68 dp circles with 24 dp Persian digits and a
// soft brand tint on press; entry shows as outline PIN dots that
// fill, never as a text field (a hardware keyboard still types).
//
// Fingerprint (R-252, R-332 stage 2): when the device has
// biometrics enrolled, a fingerprint button in a soft brand
// circle sits at the bottom-left of the keypad, backspace at the
// bottom-right, with no repeated text label under the keypad. A successful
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
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/auth/biometric_auth.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:paradise/background/background_gate.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/supabase/clock_skew.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_scheduler.dart';
import 'package:paradise/sms/foreground_sms_listener.dart';
import 'package:paradise/storage/paradise_paths.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// How long after an unlock the app may come back from the
/// background without asking for the PIN again.
const Duration defaultPinLockTimeout = Duration(minutes: 5);

enum _PinPhase {
  /// Still reading whether a PIN is set.
  checking,

  /// This device is not registered yet: the owner code-word
  /// screen (R-369), before PIN setup on a first install, or
  /// once after a PIN unlock on a never-registered install.
  codeWord,

  /// No PIN yet: the setup screen.
  setup,

  /// PIN just set and biometrics are available: the one-time
  /// fingerprint offer before the app opens (R-369).
  fingerprintOffer,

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
    this.startSmsListener,
    this.registerWithCodeWord,
    this.codeWordRequired,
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

  /// Starts the app-wide foreground SMS listener after an
  /// unlock (audit Batch 1, item 3). Defaults to
  /// [ForegroundSmsListener.instance.start]; injectable so
  /// tests can prove the unlock wiring without a native SMS
  /// channel. The permission gate is this widget's parent, so
  /// by the time this runs every permission has passed — and
  /// it never runs before the first unlock.
  final Future<void> Function()? startSmsListener;

  /// Registers this device with the owner code word (R-369).
  /// Defaults to [SupabaseService.registerDeviceWithCodeWord];
  /// injectable so widget tests never touch the network.
  final Future<CodeWordRegistrationResult> Function(String codeWord)?
      registerWithCodeWord;

  /// Whether this install must ask for the code word (R-369).
  /// Defaults to [DeviceAuth.codeWordRequired]; injectable so
  /// tests can pin the fresh-install and upgrade paths.
  final Future<bool> Function()? codeWordRequired;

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

  final _pinController = TextEditingController();
  final _confirmController = TextEditingController();
  final _codeController = TextEditingController();

  /// After a correct code word: true on a first install (PIN
  /// setup comes next), false when the PIN already exists and
  /// the app opens straight away.
  bool _codeWordThenSetup = true;

  /// Code-word field visibility toggle (the code is obscured by
  /// default, like a password).
  bool _codeVisible = false;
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

  /// Setup is two steps on the same dots + keypad: first the new
  /// PIN, then its confirmation (which auto-submits when it
  /// reaches the first entry's length). False = first entry.
  bool _setupConfirm = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // The dots render the entered length, so entry changes
    // rebuild the screen (there is no text field anymore).
    _pinController.addListener(_onEntryChanged);
    _confirmController.addListener(_onEntryChanged);
    _init();
  }

  void _onEntryChanged() {
    if (mounted) {
      setState(() {});
    }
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
    // R-369: a first install (no PIN, never registered) asks
    // for the code word before PIN setup. A registered device
    // with no PIN (registered, then killed before setup) goes
    // straight to setup — no second code-word prompt.
    var needsCode = false;
    if (!isSet) {
      needsCode = await _needsCodeWord();
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _phase = isSet
          ? _PinPhase.locked
          : needsCode
              ? _PinPhase.codeWord
              : _PinPhase.setup;
      _codeWordThenSetup = true;
      _retryAfterSeconds = retryAfter;
      _expectedPinLength = expectedLength;
    });
    if (retryAfter > 0) {
      _startLockoutCountdown();
    }
    // Locked: the fingerprint key. Setup: the fingerprint offer
    // after the PIN is set. Both need the availability answer.
    if (isSet || !needsCode) {
      _checkBiometrics();
    }
  }

  /// Whether this install must ask for the code word (R-369).
  /// Never throws: a failed read answers false, so a registered
  /// device can never be trapped on the code-word screen by a
  /// storage hiccup (see DeviceAuth.codeWordRequired).
  Future<bool> _needsCodeWord() async {
    try {
      return await (widget.codeWordRequired ??
          () => DeviceAuth().codeWordRequired)();
    } catch (_) {
      return false;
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
    _pinController.removeListener(_onEntryChanged);
    _confirmController.removeListener(_onEntryChanged);
    _pinController.dispose();
    _confirmController.dispose();
    _codeController.dispose();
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
        } else {
          // Still unlocked and back in the foreground (R-338):
          // re-assert the foreground service — but only when
          // the permission gate still passes (audit F-33
          // resume race: the gate's async re-check and this
          // restart raced, and a revoked permission could see
          // the service restarted before the gate unmounted).
          // Unknown (no gate verdict yet, tests) keeps the old
          // behaviour; a known revocation never restarts.
          if (PermissionGate.grantedState.value != false) {
            unawaited(BackgroundService.start());
          }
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
    _setupConfirm = false;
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

  /// Unlock gate (R-369): a PIN-set but never-registered
  /// install (set up offline on the old version, or after a
  /// wipe) is asked for the code word once here, instead of
  /// opening into a sync that can only fail. A registered
  /// device — every normal upgrade — passes straight through.
  Future<void> _unlock() async {
    if (await _needsCodeWord()) {
      if (!mounted) {
        return;
      }
      setState(() {
        _phase = _PinPhase.codeWord;
        _codeWordThenSetup = false;
        _error = null;
      });
      return;
    }
    await _finishUnlock();
  }

  /// Marks this launch unlocked: records the time, enables
  /// background processing, starts the background service once,
  /// and shows the app.
  Future<void> _finishUnlock() async {
    _lastUnlockedAt = _now();
    await _enableBackgroundProcessing();
    await _startBackground();
    // App-wide SMS listening starts here, after the unlock
    // (audit Batch 1, item 3): the manifest receiver exits
    // while the UI is alive, so without this registration a
    // bank SMS arriving on any non-bank page was ignored until
    // the bank page next opened. Fire-and-forget: the start
    // registers the listener, then sweeps anything received
    // while locked, and the unlock must never wait on that
    // sweep. Idempotent across unlocks and re-locks.
    unawaited(
      (widget.startSmsListener ?? ForegroundSmsListener.instance.start)()
          .catchError((Object _) {}),
    );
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

  /// Ensures the device sync key is stored (D-033, F-08): the key
  /// is a random per-device key in secure storage — the PIN only
  /// unlocks locally and no longer decides the key. Only a legacy
  /// install that has not migrated yet still derives its key from
  /// the entered PIN here. Pure local work, so it runs before the
  /// app opens and never blocks the unlock; the server
  /// registration itself happens later, at the first sync upload
  /// attempt. Never throws.
  Future<void> _storeDeviceKey(String pin) async {
    try {
      await DeviceAuth().storeDerivedKey(pin);
    } catch (_) {
      // The app still opens; sync proofs stay unsigned until the
      // next unlock stores the key.
    }
  }

  /// Starts the foreground service after the PIN (R-020, D-021).
  /// Called on EVERY unlock, not once per launch (R-338): if the
  /// system stopped the service at a foreground-service time
  /// limit while the app was backgrounded, the next unlock must
  /// restart it — the old once-per-launch guard would have left
  /// SMS monitoring stopped until a full process restart. The
  /// native start is idempotent, so calling it again while the
  /// service runs is harmless. Best-effort: a failed start only
  /// loses the background service, never the app itself.
  Future<void> _startBackground() async {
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
        // locked out). The device is already registered (code
        // word, R-369) or was registered before; the key store
        // here only keeps the legacy path whole.
        _storeDeviceKey(pin);
        // R-369: offer fingerprint once, right after PIN setup,
        // when this device has it. No biometrics (most Windows
        // PCs) goes straight into the app.
        if (_biometricsAvailable == true) {
          setState(() {
            _phase = _PinPhase.fingerprintOffer;
            _error = null;
          });
          return;
        }
        await _unlock();
      case PinSetupResult.invalidFormat:
        setState(() {
          _error = 'رمز باید ۴ تا ۸ رقم باشد.';
        });
      case PinSetupResult.mismatch:
        // A fresh attempt: clear both entries and go back to the
        // first step so the owner starts clean.
        _pinController.clear();
        _confirmController.clear();
        setState(() {
          _setupConfirm = false;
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
      final needsCode = await _needsCodeWord();
      if (!mounted) {
        return;
      }
      setState(() {
        _phase = needsCode ? _PinPhase.codeWord : _PinPhase.setup;
        _codeWordThenSetup = true;
      });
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
        final needsCode = await _needsCodeWord();
        if (!mounted) {
          return;
        }
        setState(() {
          _phase = needsCode ? _PinPhase.codeWord : _PinPhase.setup;
          _codeWordThenSetup = true;
          _error =
              needsCode ? null : 'رمز تعیین نشده است؛ اول یک رمز تعیین کنید.';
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
    if (_phase == _PinPhase.setup && _setupConfirm) {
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

  /// The on-screen keypad types into the current entry: the
  /// confirmation on setup step two, the PIN everywhere else.
  TextEditingController get _keypadController =>
      _phase == _PinPhase.setup && _setupConfirm
          ? _confirmController
          : _pinController;

  /// Setup step one -> step two. The first entry must already be
  /// a valid length; the confirmation then auto-submits.
  void _continueSetup() {
    if (_busy || _pinController.text.length < pinMinLength) {
      return;
    }
    setState(() {
      _setupConfirm = true;
      _error = null;
    });
  }

  /// Setup step two -> step one, clearing only the confirmation.
  void _backToSetupFirst() {
    if (_busy) {
      return;
    }
    _confirmController.clear();
    setState(() {
      _setupConfirm = false;
      _error = null;
    });
  }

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
        // The login mark on the login background while the stored
        // record is read — no bare spinner on a blank screen.
        return _loginBackground(
          context,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _logoMark(),
              ],
            ),
          ),
        );
      case _PinPhase.codeWord:
        return _buildCodeWordScaffold();
      case _PinPhase.setup:
        return _buildSetupScaffold();
      case _PinPhase.fingerprintOffer:
        return _buildFingerprintOfferScaffold();
      case _PinPhase.locked:
        return _buildLockedScaffold();
      case _PinPhase.corrupt:
        return _buildCorruptScaffold();
      case _PinPhase.unlocked:
        return widget.child;
    }
  }

  /// The locked screen (R-332 stage 2, the approved prototype):
  /// leaf logo, «ورود به پارادایس», a truthful digit-count
  /// subtitle, outline dots that fill, and the borderless keypad
  /// with fingerprint bottom-left and backspace bottom-right.
  Widget _buildLockedScaffold() {
    final expected = _expectedPinLength;
    const words = {
      4: 'چهار',
      5: 'پنج',
      6: 'شش',
      7: 'هفت',
      8: 'هشت',
    };
    final subtitle = expected == 4
        ? 'رمز چهاررقمی خود را وارد کنید'
        : expected != null && words.containsKey(expected)
            ? 'رمز ${words[expected]}‌رقمی خود را وارد کنید'
            : 'رمز خود را وارد کنید';
    final entered = _pinController.text.length;
    final dotCount =
        expected ?? (entered > pinMinLength ? entered : pinMinLength);
    return _buildPinScaffold(
      title: 'ورود به پارادایس',
      subtitle: subtitle,
      dotCount: dotCount,
      filledDots: entered,
      showFingerprint: _biometricsAvailable == true,
    );
  }

  /// First-run setup in the same design: step one chooses the
  /// PIN (dots grow past four up to eight), «ادامه» moves to the
  /// confirmation, which auto-submits at the first entry's
  /// length. No fingerprint here — there is no PIN yet.
  Widget _buildSetupScaffold() {
    final firstLength = _pinController.text.length;
    final confirmLength = _confirmController.text.length;
    return _buildPinScaffold(
      title: 'تعیین رمز عبور',
      subtitle: _setupConfirm
          ? 'رمز را دوباره وارد کنید'
          : 'رمز ۴ تا ۸ رقمی تعیین کنید؛ فقط روی همین گوشی '
              'ذخیره می‌شود و راهی برای بازیابی آن نیست.',
      dotCount: _setupConfirm
          ? firstLength
          : (firstLength > pinMinLength ? firstLength : pinMinLength),
      filledDots: _setupConfirm ? confirmLength : firstLength,
      showFingerprint: false,
      footer: _setupConfirm
          ? ParadiseTextButton(
              label: 'بازگشت',
              onPressed: _busy ? null : _backToSetupFirst,
            )
          : ParadiseButton(
              label: 'ادامه',
              onPressed: (!_busy && firstLength >= pinMinLength)
                  ? _continueSetup
                  : null,
            ),
    );
  }

  /// Shared login layout (prototype .pin): soft gradient
  /// background, 30 dp side padding, the column centred
  /// vertically so the keypad fills the lower half evenly with
  /// no large gap under the dots. Scrolls only when the screen
  /// is too short to hold it.
  Widget _buildPinScaffold({
    required String title,
    required String subtitle,
    required int dotCount,
    required int filledDots,
    required bool showFingerprint,
    Widget? footer,
  }) {
    final palette = context.paradisePalette;
    final lockedOut = _phase == _PinPhase.locked && _retryAfterSeconds > 0;
    final message = lockedOut
        ? 'ورود قفل است؛ ${toFaDigits('$_retryAfterSeconds')} ثانیه '
            'دیگر دوباره تلاش کنید.'
        : _error;
    return _loginBackground(
      context,
      child: Focus(
        autofocus: true,
        onKeyEvent: _onHardwareKey,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 430),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 30,
                          vertical: 22,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ParadiseStaggeredEntrance(
                              index: 0,
                              child: _logoMark(),
                            ),
                            const SizedBox(height: 20),
                            ParadiseStaggeredEntrance(
                              index: 1,
                              child: Text(
                                title,
                                style: TextStyle(
                                  fontFamily: ParadiseTypography.fontFamily,
                                  fontSize: 21,
                                  height: 1.4,
                                  fontWeight: FontWeight.w800,
                                  color: palette.textHeading,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                            const SizedBox(height: 6),
                            ParadiseStaggeredEntrance(
                              index: 2,
                              child: Text(
                                subtitle,
                                style: TextStyle(
                                  fontFamily: ParadiseTypography.fontFamily,
                                  fontSize: 13.5,
                                  height: 1.8,
                                  fontWeight: FontWeight.w400,
                                  color: palette.textSecondary,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                            const SizedBox(height: 26),
                            ParadiseStaggeredEntrance(
                              index: 3,
                              child: _ErrorShake(
                                trigger: message,
                                child: _pinDots(
                                  count: dotCount,
                                  filled: filledDots,
                                  error: message != null,
                                ),
                              ),
                            ),
                            // Reserved message line: an error or the
                            // lockout countdown appears here without
                            // pushing the keypad down.
                            SizedBox(
                              height: 30,
                              child: Center(
                                child: _busy
                                    ? Text(
                                        'در حال بررسی…',
                                        style: TextStyle(
                                          fontFamily:
                                              ParadiseTypography.fontFamily,
                                          fontSize: 12.5,
                                          height: 1.5,
                                          fontWeight: FontWeight.w600,
                                          color: palette.textSecondary,
                                        ),
                                        textAlign: TextAlign.center,
                                      )
                                    : message == null
                                        ? const SizedBox.shrink()
                                        : Text(
                                            message,
                                            style: TextStyle(
                                              fontFamily:
                                                  ParadiseTypography.fontFamily,
                                              fontSize: 12.5,
                                              height: 1.5,
                                              fontWeight: FontWeight.w600,
                                              color: palette.danger,
                                            ),
                                            textAlign: TextAlign.center,
                                          ),
                              ),
                            ),
                            ParadiseStaggeredEntrance(
                              index: 4,
                              child: Opacity(
                                opacity: lockedOut ? 0.45 : 1,
                                child: _keypad(
                                  showFingerprint:
                                      showFingerprint && !lockedOut,
                                  enabled: !lockedOut && !_busy,
                                ),
                              ),
                            ),
                            if (footer != null) ...[
                              const SizedBox(height: 14),
                              footer,
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  /// Hardware keyboard (Windows): digits and backspace type into
  /// the same entry as the on-screen keypad, Enter continues the
  /// setup. There is no visible text field.
  KeyEventResult _onHardwareKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.delete) {
      _backspaceKeypad();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (_phase == _PinPhase.setup && !_setupConfirm) {
        _continueSetup();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    const faDigits = '۰۱۲۳۴۵۶۷۸۹';
    final character = event.character ?? '';
    if (character.length == 1) {
      if ('0123456789'.contains(character)) {
        _appendKeypadDigit(character);
        return KeyEventResult.handled;
      }
      final faIndex = faDigits.indexOf(character);
      if (faIndex >= 0) {
        _appendKeypadDigit('$faIndex');
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// The login background (prototype .pin): the soft vertical
  /// gradient plus two faint brand glows, top-centre and
  /// bottom-right. Dark is the same family derived.
  Widget _loginBackground(BuildContext context, {required Widget child}) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: dark
              ? const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xFF102019),
                    ParadiseColors.darkBackground,
                  ],
                )
              : ParadiseColors.loginBackgroundGradient,
        ),
        child: Stack(
          children: [
            Positioned(
              top: -180,
              left: 0,
              right: 0,
              child: Center(
                child: _glow(
                  size: 520,
                  color: ParadiseColors.brand
                      .withValues(alpha: dark ? 0.20 : 0.13),
                ),
              ),
            ),
            Positioned(
              bottom: -160,
              right: -120,
              child: _glow(
                size: 420,
                color: ParadiseColors.chartIncome
                    .withValues(alpha: dark ? 0.08 : 0.07),
              ),
            ),
            Positioned.fill(child: child),
          ],
        ),
      ),
    );
  }

  Widget _glow({required double size, required Color color}) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [color, color.withValues(alpha: 0)],
          ),
        ),
      ),
    );
  }

  /// The login mark (prototype .pin .logo-mark): a 58 dp
  /// dark-green rounded square (radius 18) with the white leaf,
  /// soft deep shadow.
  Widget _logoMark() {
    return Container(
      width: 58,
      height: 58,
      decoration: const BoxDecoration(
        gradient: ParadiseColors.loginLogoGradient,
        borderRadius: BorderRadius.all(Radius.circular(18)),
        boxShadow: [
          BoxShadow(
            color: Color(0x8008452F),
            blurRadius: 28,
            spreadRadius: -12,
            offset: Offset(0, 14),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: const CustomPaint(
        size: Size(30, 30),
        painter: _LeafPainter(),
      ),
    );
  }

  /// Outline PIN dots (prototype .pin-dots): 13 dp circles,
  /// 14 dp apart, filling with the brand colour (and scaling a
  /// touch) as digits are entered; danger while an error or the
  /// lockout message shows.
  Widget _pinDots({
    required int count,
    required int filled,
    required bool error,
  }) {
    final palette = context.paradisePalette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final outline = error
        ? palette.danger
        : dark
            ? palette.borderStrong
            : const Color(0xFFB9C6BE);
    return Semantics(
      label: 'رمز: ${toFaDigits('$filled')} رقم وارد شده است',
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < count; i++) ...[
              if (i > 0) const SizedBox(width: 14),
              AnimatedScale(
                scale: i < filled ? 1.12 : 1,
                duration: const Duration(milliseconds: 180),
                curve: ParadiseMotion.easeOut,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: ParadiseMotion.easeOut,
                  width: 13,
                  height: 13,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < filled
                        ? (error ? palette.danger : palette.primary)
                        : Colors.transparent,
                    border: Border.all(
                      color: i < filled
                          ? (error ? palette.danger : palette.primary)
                          : outline,
                      width: 1.6,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// On-screen numeric keypad (prototype .keypad): borderless
  /// Persian digits in a three-column grid, dialer order, never
  /// mirrored. Bottom row: fingerprint (soft brand circle,
  /// bottom-left) or an empty slot, 0, backspace bottom-right.
  Widget _keypad({required bool showFingerprint, required bool enabled}) {
    Widget digitKey(String digit) {
      return _PinKey(
        enabled: enabled,
        semanticLabel: toFaDigits(digit),
        onTap: () => _appendKeypadDigit(digit),
        child: Text(
          toFaDigits(digit),
          style: TextStyle(
            fontFamily: ParadiseTypography.fontFamily,
            fontSize: 24,
            height: 1.2,
            fontWeight: FontWeight.w600,
            color: context.paradisePalette.text,
          ),
          textAlign: TextAlign.center,
        ),
      );
    }

    Widget row(List<Widget> keys) {
      return Row(
        children: [
          for (final key in keys) Expanded(child: Center(child: key)),
        ],
      );
    }

    final palette = context.paradisePalette;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: [
          row([digitKey('1'), digitKey('2'), digitKey('3')]),
          const SizedBox(height: ParadiseKeypad.keyGap),
          row([digitKey('4'), digitKey('5'), digitKey('6')]),
          const SizedBox(height: ParadiseKeypad.keyGap),
          row([digitKey('7'), digitKey('8'), digitKey('9')]),
          const SizedBox(height: ParadiseKeypad.keyGap),
          row([
            if (showFingerprint)
              _PinKey(
                enabled: enabled && !_biometricBusy,
                semanticLabel: 'ورود با اثر انگشت',
                filled: true,
                onTap: _tryBiometric,
                child: Icon(
                  Icons.fingerprint,
                  size: 31,
                  color: palette.primary,
                ),
              )
            else
              const SizedBox(
                width: ParadiseKeypad.keySize,
                height: ParadiseKeypad.keySize,
              ),
            digitKey('0'),
            _PinKey(
              enabled: enabled,
              semanticLabel: 'حذف رقم',
              onTap: _backspaceKeypad,
              child: Icon(
                Icons.backspace_outlined,
                size: 26,
                color: palette.primary,
              ),
            ),
          ]),
        ],
      ),
    );
  }

  /// The corrupt-PIN recovery screen (F-02): the stored PIN
  /// record cannot be read, so the app stays fail-closed — no
  /// setup form, no app content. Exactly two owner-only options:
  /// retry the read, or an explicit reset that wipes local data
  /// (see [_confirmCorruptReset]). Nothing here can open the app.
  /// Submits the code word (R-369): the server registers this
  /// device, then PIN setup (first install) or the app itself
  /// (PIN already set). A wrong code shows one generic error;
  /// no connection explains that this one registration needs
  /// the internet. The typed code is sent exactly as typed —
  /// never trimmed or normalized, never stored.
  Future<void> _submitCodeWord() async {
    if (_busy) {
      return;
    }
    if (_codeController.text.trim().isEmpty) {
      setState(() => _error = 'کد را وارد کنید.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    CodeWordRegistrationResult result;
    try {
      result = await (widget.registerWithCodeWord ??
          SupabaseService.instance.registerDeviceWithCodeWord)(
        _codeController.text,
      );
    } catch (_) {
      result = CodeWordRegistrationResult.unavailable;
    }
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    switch (result) {
      case CodeWordRegistrationResult.registered:
        _codeController.clear();
        if (_codeWordThenSetup) {
          setState(() {
            _phase = _PinPhase.setup;
            _error = null;
          });
          _checkBiometrics();
        } else {
          await _finishUnlock();
        }
      case CodeWordRegistrationResult.wrongCode:
        setState(() {
          _error = 'کد درست نیست؛ دوباره بررسی کنید. '
              'اگر چند بار اشتباه وارد کرده‌اید، مدتی صبر کنید و بعد تلاش کنید.';
        });
      case CodeWordRegistrationResult.unavailable:
        setState(() {
          _error = 'برای ثبت این دستگاه اتصال اینترنت لازم است؛ '
              'اتصال را بررسی کنید و دوباره تلاش کنید.';
        });
    }
  }

  /// The code-word screen (R-369), in the login design: logo,
  /// plain explanation, one obscured field, one primary action.
  /// Same flow on Android and Windows.
  Widget _buildCodeWordScaffold() {
    final palette = context.paradisePalette;
    return _loginBackground(
      context,
      child: SafeArea(
        child: SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 30,
                  vertical: 22,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: ParadiseSpacing.xxl),
                    Center(child: _logoMark()),
                    const SizedBox(height: 20),
                    Text(
                      'ثبت این دستگاه',
                      style: TextStyle(
                        fontFamily: ParadiseTypography.fontFamily,
                        fontSize: 21,
                        height: 1.4,
                        fontWeight: FontWeight.w800,
                        color: palette.textHeading,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'برای اولین بار روی این دستگاه، کد مخصوص خودتان را '
                      'وارد کنید. بعد از ثبت، فقط با رمز عبور یا اثر انگشت '
                      'وارد می‌شوید و این کد دیگر پرسیده نمی‌شود.',
                      style: TextStyle(
                        fontFamily: ParadiseTypography.fontFamily,
                        fontSize: 13.5,
                        height: 1.8,
                        fontWeight: FontWeight.w400,
                        color: palette.textSecondary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: ParadiseSpacing.xl),
                    ParadiseTextField(
                      controller: _codeController,
                      label: 'کد',
                      obscureText: !_codeVisible,
                      enabled: !_busy,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _submitCodeWord(),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _codeVisible
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                        tooltip: _codeVisible ? 'پنهان‌کردن کد' : 'نمایش کد',
                        onPressed: () =>
                            setState(() => _codeVisible = !_codeVisible),
                      ),
                    ),
                    const SizedBox(height: ParadiseSpacing.sm),
                    Text(
                      'ثبت دستگاه یک بار به اینترنت نیاز دارد؛ بعد از آن '
                      'برنامه مثل همیشه بدون اینترنت هم کار می‌کند.',
                      style: TextStyle(
                        fontFamily: ParadiseTypography.fontFamily,
                        fontSize: 12.5,
                        height: 1.7,
                        color: palette.textSecondary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: ParadiseSpacing.md),
                      Text(
                        _error!,
                        style: TextStyle(
                          fontFamily: ParadiseTypography.fontFamily,
                          fontSize: 12.5,
                          height: 1.6,
                          fontWeight: FontWeight.w600,
                          color: palette.danger,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                    const SizedBox(height: ParadiseSpacing.lg),
                    ParadiseButton(
                      label: 'ثبت دستگاه',
                      icon: Icons.lock_outline,
                      fullWidth: true,
                      loading: _busy,
                      onPressed: _busy ? null : _submitCodeWord,
                    ),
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

  /// The one-time fingerprint offer after PIN setup (R-369).
  /// Accepting runs one biometric prompt to prove it works;
  /// either way the app opens and the PIN stays the fallback.
  Widget _buildFingerprintOfferScaffold() {
    final palette = context.paradisePalette;
    return _loginBackground(
      context,
      child: SafeArea(
        child: SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 30,
                  vertical: 22,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: ParadiseSpacing.xxl),
                    Center(child: _logoMark()),
                    const SizedBox(height: 20),
                    Text(
                      'ورود با اثر انگشت',
                      style: TextStyle(
                        fontFamily: ParadiseTypography.fontFamily,
                        fontSize: 21,
                        height: 1.4,
                        fontWeight: FontWeight.w800,
                        color: palette.textHeading,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'از این به بعد می‌توانید به جای رمز عبور، با اثر '
                      'انگشت وارد شوید. رمز عبور همیشه راه دوم ورود است.',
                      style: TextStyle(
                        fontFamily: ParadiseTypography.fontFamily,
                        fontSize: 13.5,
                        height: 1.8,
                        fontWeight: FontWeight.w400,
                        color: palette.textSecondary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: ParadiseSpacing.xl),
                    ParadiseButton(
                      label: 'فعال‌کردن اثر انگشت',
                      icon: Icons.fingerprint,
                      fullWidth: true,
                      loading: _biometricBusy,
                      onPressed: _biometricBusy ? null : _acceptFingerprint,
                    ),
                    const SizedBox(height: ParadiseSpacing.md),
                    ParadiseButton(
                      label: 'فعلاً نه',
                      variant: ParadiseButtonVariant.secondary,
                      fullWidth: true,
                      onPressed: _biometricBusy ? null : _unlock,
                    ),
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

  /// Fingerprint offer accepted: one prompt proves the sensor;
  /// success or failure alike, the app opens (the PIN keypad is
  /// always there next launch).
  Future<void> _acceptFingerprint() async {
    if (_biometricBusy) {
      return;
    }
    setState(() => _biometricBusy = true);
    try {
      await _biometrics.authenticate();
    } catch (_) {
      // The PIN remains the way in; nothing is lost.
    }
    if (!mounted) {
      return;
    }
    setState(() => _biometricBusy = false);
    await _unlock();
  }

  Widget _buildCorruptScaffold() {
    final palette = context.paradisePalette;
    return _loginBackground(
      context,
      child: SafeArea(
        child: SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 30,
                  vertical: 22,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: ParadiseSpacing.xxl),
                    Center(child: _logoMark()),
                    const SizedBox(height: 20),
                    Text(
                      'خطا در خواندن رمز عبور',
                      style: TextStyle(
                        fontFamily: ParadiseTypography.fontFamily,
                        fontSize: 21,
                        height: 1.4,
                        fontWeight: FontWeight.w800,
                        color: palette.textHeading,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'رکورد رمز عبور روی این گوشی خراب شده و خوانده نمی‌شود. '
                      'برای امنیت، داده‌های محلی قفل می‌مانند و برنامه باز نمی‌شود. '
                      'رمز قبلی قابل بازیابی نیست.',
                      style: TextStyle(
                        fontFamily: ParadiseTypography.fontFamily,
                        fontSize: 13.5,
                        height: 1.8,
                        fontWeight: FontWeight.w400,
                        color: palette.textSecondary,
                      ),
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
                        style: TextStyle(
                          fontFamily: ParadiseTypography.fontFamily,
                          fontSize: 12.5,
                          height: 1.5,
                          fontWeight: FontWeight.w600,
                          color: palette.danger,
                        ),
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
    final confirmed = await showParadiseDialog<bool>(
      context: context,
      builder: (context) => ParadiseDialog(
        title: 'بازنشانی رمز عبور؟',
        icon: Icons.warning_amber_outlined,
        content: Text(
          'رمز قبلی قابل بازیابی نیست. با بازنشانی، رمز عبور و همهٔ '
          'داده‌های محلی این گوشی — حساب‌ها، تراکنش‌ها، فایل‌ها و '
          'عکس‌ها — پاک می‌شود و باید یک رمز جدید تعیین کنید.\n\n'
          'نسخهٔ سرور پاک نمی‌شود. این کار قابل بازگشت نیست.',
          style: ParadiseTypography.body(context.paradisePalette),
        ),
        actions: [
          ParadiseButton(
            label: 'انصراف',
            variant: ParadiseButtonVariant.secondary,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          ParadiseButton(
            label: 'پاک‌کردن داده‌ها و بازنشانی',
            variant: ParadiseButtonVariant.danger,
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
  /// is NOT done here — there is no verified PIN, so the device
  /// key cannot be trusted to sign a server wipe).
  Future<void> _resetAfterCorruptPin() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    var failed = false;
    // F-14/F-31: same quiesce + state sweep as the full wipe.
    // Bump the epoch and wait for sync to go idle first, so an
    // in-flight upload/pull/photo drain cannot resurrect the
    // reset records (locally or, after re-registration, on the
    // server — the server copy itself is NOT wiped here, see
    // the header comment).
    DataEpoch.beginQuiesce();
    ForegroundSmsListener.instance.stopForWipe();
    try {
      await SyncCoordinator.instanceOrNull?.waitForIdle();
      await SyncUploadScheduler.instanceOrNull?.waitForIdle();
    } catch (_) {
      // The epoch checks still guard stale completions.
    }
    try {
      // Empty the in-memory sync/photo queues first (waiting out
      // any write in flight): prefs.clear() alone left the
      // in-memory entries alive, and after the fresh setup
      // re-registered they would re-upload the reset records —
      // the same resurrection the full wipe had.
      await PersistentOutbox.clearInstanceForWipe();
      await PhotoUploadQueue.clearInstanceForWipe();
      PhotoService.instance.clearSignedUrlCache();
      SyncCoordinator.instanceOrNull?.clearPhotoCacheForWipe();
      await DueAlertService.clearInstanceForWipe();
      ClockSkew.reset();
      SupabaseService.resetConnectionStateForWipe();
      await BackgroundService.stop();
      await BackgroundService.clearNotificationsForWipe();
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
      // The secure-storage device sync key must go too (audit
      // Low, batch 11): prefs.clear() removed only the legacy
      // prefs copy, leaving the active/pending/previous secure
      // keys orphaned — a fresh setup would silently reuse the
      // old device identity the reset was meant to destroy.
      try {
        await DeviceAuth().clearAllKeyMaterial();
      } catch (_) {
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
    // Fresh setup may sync its own new-generation data; every
    // pre-reset capture stays stale. On failure the data may
    // partly survive, but sync resuming is still correct: the
    // owner retries the reset from the same screen.
    DataEpoch.endQuiesce();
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
    // R-369: the reset destroyed the device identity, so this
    // is a fresh device again — code word first, then PIN setup.
    setState(() {
      _phase = _PinPhase.codeWord;
      _codeWordThenSetup = true;
      _setupConfirm = false;
      _error = null;
    });
  }

  /// Deletes the on-disk local files after a corrupt-PIN reset:
  /// BOTH property-photo folders — the canonical one under the
  /// app-data directory and the legacy documents-based one older
  /// builds actually wrote photos to (deleting only the support
  /// folder left the real photo files behind) — plus the planned
  /// local database file. Best-effort: a failure here never
  /// blocks the reset (the data is already gone from
  /// SharedPreferences, and the files are orphaned without it).
  Future<void> _deleteLocalFilesAfterCorruptReset() async {
    try {
      for (final photos in await paradiseAllPhotoDirectories()) {
        try {
          if (photos.existsSync()) {
            photos.deleteSync(recursive: true);
          }
        } catch (_) {
          // One folder failing must not spare the other.
        }
      }
      final dir = await paradiseDataDirectory();
      final localDb = File('${dir.path}/paradise_local.json');
      if (localDb.existsSync()) {
        localDb.deleteSync();
      }
    } catch (_) {
      // Best-effort only; the reset already succeeded.
    }
  }
}

/// One borderless keypad key (prototype .key): a 68 dp circle,
/// transparent at rest, a soft brand tint and a 0.92 press scale
/// while pressed (120 ms), a faint white wash on hover. The
/// fingerprint key ([filled]) rests on the brand-soft disc with
/// its soft shadow and deepens on press. Presentation only.
class _PinKey extends StatefulWidget {
  const _PinKey({
    required this.child,
    required this.onTap,
    required this.semanticLabel,
    this.enabled = true,
    this.filled = false,
  });

  final Widget child;
  final VoidCallback onTap;
  final String semanticLabel;
  final bool enabled;

  /// The fingerprint disc: brand-soft fill at rest.
  final bool filled;

  @override
  State<_PinKey> createState() => _PinKeyState();
}

class _PinKeyState extends State<_PinKey> {
  bool _pressed = false;
  bool _hovered = false;

  void _setPressed(bool value) {
    if (_pressed != value) {
      setState(() => _pressed = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final animated = paradiseAnimationsEnabled(context);
    final Color background;
    if (_pressed && widget.enabled) {
      background = widget.filled
          ? (dark ? palette.surface3 : const Color(0xFFCFE6DA))
          : palette.primarySoft;
    } else if (widget.filled) {
      background = palette.primarySoft;
    } else if (_hovered && widget.enabled) {
      background = dark
          ? palette.surface2.withValues(alpha: 0.65)
          : Colors.white.withValues(alpha: 0.65);
    } else {
      background = Colors.transparent;
    }
    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: widget.semanticLabel,
      child: MouseRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: widget.enabled
              ? (_) {
                  _setPressed(true);
                  HapticFeedback.selectionClick();
                }
              : null,
          onTapUp: widget.enabled ? (_) => _setPressed(false) : null,
          onTapCancel: widget.enabled ? () => _setPressed(false) : null,
          onTap: widget.enabled ? widget.onTap : null,
          child: AnimatedScale(
            scale: animated && _pressed && widget.enabled ? 0.92 : 1,
            duration: ParadiseMotion.instant,
            curve: ParadiseMotion.press,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              curve: ParadiseMotion.easeOut,
              width: ParadiseKeypad.keySize,
              height: ParadiseKeypad.keySize,
              decoration: BoxDecoration(
                color: background,
                shape: BoxShape.circle,
                boxShadow: widget.filled
                    ? const [
                        BoxShadow(
                          color: Color(0x7308452F),
                          blurRadius: 18,
                          spreadRadius: -10,
                          offset: Offset(0, 8),
                        ),
                      ]
                    : null,
              ),
              alignment: Alignment.center,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// The white leaf mark of the login logo (prototype leaf icon,
/// 24-unit viewBox): the leaf outline and its stem, stroked.
class _LeafPainter extends CustomPainter {
  const _LeafPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24;
    canvas.scale(scale);
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.9
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final leaf = Path()
      ..moveTo(11, 20)
      ..arcToPoint(
        const Offset(4, 13),
        radius: const Radius.circular(7),
        clockwise: false,
      )
      ..cubicTo(4, 8, 8, 4, 20, 4)
      ..cubicTo(20, 16, 16, 20, 11, 20)
      ..close();
    canvas.drawPath(leaf, paint);
    final stem = Path()
      ..moveTo(4, 21)
      ..cubicTo(8, 15, 12, 11, 16, 9);
    canvas.drawPath(stem, paint);
  }

  @override
  bool shouldRepaint(_LeafPainter oldDelegate) => false;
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
