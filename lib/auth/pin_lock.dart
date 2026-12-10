// PIN lock screen — the gate between the permission gate and the
// app (R-014, D-022).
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
// The PIN itself is never shown on screen: the fields obscure it,
// and the widget never logs it. A wrong PIN shows how many tries
// are left; the 5th wrong attempt locks the screen and a countdown
// shows when to try again (see lib/auth/pin_auth.dart).

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/ui/paradise_format.dart';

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
    this.lockTimeout = defaultPinLockTimeout,
    this.now,
    this.onUnlocked,
  });

  /// The app, shown after unlock.
  final Widget child;

  /// PIN logic. Defaults to the SharedPreferences-backed store.
  /// Injectable so tests can use a fast in-memory store.
  final PinAuth? auth;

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
  late final PinAuth _auth =
      widget.auth ?? PinAuth(store: SharedPreferencesPinStore());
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    bool isSet;
    try {
      isSet = await _auth.isSet;
    } catch (_) {
      isSet = false;
    }
    int retryAfter = 0;
    if (isSet) {
      try {
        retryAfter = await _auth.remainingLockoutSeconds();
      } catch (_) {
        retryAfter = 0;
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _phase = isSet ? _PinPhase.locked : _PinPhase.setup;
      _retryAfterSeconds = retryAfter;
    });
    if (retryAfter > 0) {
      _startLockoutCountdown();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lockoutTimer?.cancel();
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

  /// Marks this launch unlocked: records the time, starts the
  /// background service once, and shows the app.
  Future<void> _unlock() async {
    _lastUnlockedAt = _now();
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
        // Fire-and-forget, as above: unlock never waits on it.
        _storeDeviceKey(pin);
        await _unlock();
      case PinVerifyResult.wrong:
        setState(() {
          _error =
              'رمز اشتباه است. ${toFaDigits('${check.remainingAttempts}')} تلاش باقی مانده است.';
        });
      case PinVerifyResult.locked:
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

  @override
  Widget build(BuildContext context) {
    switch (_phase) {
      case _PinPhase.checking:
        return const Scaffold(
          body: Center(child: CircularProgressIndicator()),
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
              onSubmitted: (_) => _submitSetup(),
            ),
            const SizedBox(height: 16),
            _pinField(
              controller: _confirmController,
              label: 'تکرار رمز عبور',
              onSubmitted: (_) => _submitSetup(),
            ),
          ],
          buttonLabel: 'ذخیره رمز',
          onPressed: _submitSetup,
        );
      case _PinPhase.locked:
        return _buildPinScaffold(
          title: 'ورود با رمز عبور',
          intro: 'برای باز شدن پارادایس، رمز عبور را وارد کنید.',
          fields: [
            _pinField(
              controller: _pinController,
              label: 'رمز عبور',
              enabled: _retryAfterSeconds <= 0,
              onSubmitted: (_) => _submitUnlock(),
            ),
          ],
          buttonLabel: 'باز کردن',
          onPressed: _submitUnlock,
        );
      case _PinPhase.unlocked:
        return widget.child;
    }
  }

  Widget _pinField({
    required TextEditingController controller,
    required String label,
    required void Function(String) onSubmitted,
    bool enabled = true,
  }) {
    return TextField(
      controller: controller,
      enabled: enabled,
      obscureText: true,
      keyboardType: TextInputType.number,
      maxLength: pinMaxLength,
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 24, letterSpacing: 8),
      decoration: InputDecoration(
        labelText: label,
        hintText: '۴ تا ۸ رقم',
        border: const OutlineInputBorder(),
        counterText: '',
      ),
      onSubmitted: onSubmitted,
    );
  }

  Widget _buildPinScaffold({
    required String title,
    required String intro,
    required List<Widget> fields,
    required String buttonLabel,
    required VoidCallback onPressed,
  }) {
    return Scaffold(
      body: SingleChildScrollView(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 48),
                const Icon(Icons.lock_outline, size: 48),
                const SizedBox(height: 16),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 16),
                Text(intro, textAlign: TextAlign.center),
                const SizedBox(height: 24),
                ...fields,
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.red),
                  ),
                ],
                if (_retryAfterSeconds > 0) ...[
                  const SizedBox(height: 16),
                  Text(
                    'قفل تا ${toFaDigits('$_retryAfterSeconds')} ثانیه دیگر',
                    textAlign: TextAlign.center,
                  ),
                ],
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    // While locked, the button stays disabled until
                    // the countdown ends; while busy it never fires
                    // twice.
                    onPressed: _busy ||
                            (_phase == _PinPhase.locked &&
                                _retryAfterSeconds > 0)
                        ? null
                        : onPressed,
                    child: _busy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(buttonLabel),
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
