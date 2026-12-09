// Settings page — one page for app settings (old R-168: settings
// is one page; this is its first group).
//
// Phase 4 (R-014, D-022) adds the only group so far: PIN change.
// Changing the PIN requires the old PIN; a wrong old PIN counts
// toward the same 5-failure lockout as a wrong unlock, and a locked
// PIN screen cannot change the PIN either.

import 'package:flutter/material.dart';

import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';

/// Settings. The PIN change group is the first group; later phases
/// add the other groups (old R-168, R-181) on this same page.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.auth});

  /// PIN logic. Defaults to the SharedPreferences-backed store.
  /// Injectable so tests can use a fast in-memory store.
  final PinAuth? auth;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final PinAuth _auth =
      widget.auth ?? PinAuth(store: SharedPreferencesPinStore());

  final _oldPinController = TextEditingController();
  final _newPinController = TextEditingController();
  final _confirmController = TextEditingController();
  String? _message;
  bool _isError = false;
  bool _busy = false;

  @override
  void dispose() {
    _oldPinController.dispose();
    _newPinController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _changePin() async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    final result = await _auth.changePin(
      _oldPinController.text,
      _newPinController.text,
      _confirmController.text,
    );
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    switch (result) {
      case PinChangeResult.ok:
        _oldPinController.clear();
        _newPinController.clear();
        _confirmController.clear();
        setState(() {
          _message = 'رمز عبور با موفقیت تغییر کرد.';
          _isError = false;
        });
      case PinChangeResult.wrongOldPin:
        setState(() {
          _message = 'رمز قبلی اشتباه است.';
          _isError = true;
        });
      case PinChangeResult.locked:
        setState(() {
          _message =
              'به دلیل تلاش‌های ناموفق، تغییر رمز قفل شده است؛ کمی صبر کنید و دوباره تلاش کنید.';
          _isError = true;
        });
      case PinChangeResult.invalidFormat:
        setState(() {
          _message = 'رمز جدید باید ۴ تا ۸ رقم باشد.';
          _isError = true;
        });
      case PinChangeResult.mismatch:
        setState(() {
          _message = 'دو رمز جدید یکی نیست؛ دوباره وارد کنید.';
          _isError = true;
        });
      case PinChangeResult.notSet:
        setState(() {
          _message = 'هنوز رمزی تعیین نشده است.';
          _isError = true;
        });
      case PinChangeResult.storageFailed:
        setState(() {
          _message = 'ذخیره رمز جدید روی گوشی ناموفق بود؛ دوباره تلاش کنید.';
          _isError = true;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('تنظیمات'), centerTitle: true),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'تغییر رمز عبور',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'برای تغییر رمز، اول رمز قبلی را وارد کنید. رمز جدید باید ۴ تا ۸ رقم باشد.',
            ),
            const SizedBox(height: 24),
            _pinField(
              controller: _oldPinController,
              label: 'رمز قبلی',
            ),
            const SizedBox(height: 16),
            _pinField(
              controller: _newPinController,
              label: 'رمز جدید',
            ),
            const SizedBox(height: 16),
            _pinField(
              controller: _confirmController,
              label: 'تکرار رمز جدید',
              onSubmitted: (_) => _changePin(),
            ),
            if (_message != null) ...[
              const SizedBox(height: 16),
              Text(
                _message!,
                style: TextStyle(
                  color: _isError ? Colors.red : Colors.green,
                ),
              ),
            ],
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _busy ? null : _changePin,
                child: _busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('تغییر رمز عبور'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pinField({
    required TextEditingController controller,
    required String label,
    void Function(String)? onSubmitted,
  }) {
    return TextField(
      controller: controller,
      obscureText: true,
      keyboardType: TextInputType.number,
      maxLength: pinMaxLength,
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 20, letterSpacing: 8),
      decoration: InputDecoration(
        labelText: label,
        hintText: '۴ تا ۸ رقم',
        border: const OutlineInputBorder(),
        counterText: '',
      ),
      onSubmitted: onSubmitted,
    );
  }
}
