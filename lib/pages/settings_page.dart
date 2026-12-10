// Settings page — one page for app settings (old R-168: settings
// is one page; old R-129/R-181: grouped sections).
//
// Groups: Appearance (theme: system / light / dark, old R-053),
// Bank SMS (discovered senders and SMS counts, old R-166), Data
// & security (PIN change, app version, old R-014/R-122) and Sync
// (pending outbox entries, old R-019). Changing the PIN requires
// the old PIN; a wrong old PIN counts toward the same 5-failure
// lockout as a wrong unlock, and a locked PIN screen cannot change
// the PIN either.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/background/windows_autostart.dart';
import 'package:paradise/pages/photo_cleanup_page.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';
import 'package:paradise/ui/theme_mode_store.dart';

/// Settings. Groups (old R-129, R-168, R-181): appearance, Bank
/// SMS, data & security (PIN change), sync.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.auth, this.store});

  /// PIN logic. Defaults to the SharedPreferences-backed store.
  /// Injectable so tests can use a fast in-memory store.
  final PinAuth? auth;

  /// Phase 5 store, when the caller has one: the photo-cleanup
  /// entry needs it. Without a store the entry is hidden.
  final Phase5Store? store;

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

  /// App version line (old R-122): "1.0.0 (8)" from the package
  /// info; empty until loaded.
  String _versionLine = '';
  bool _autostartEnabled = false;
  int _senderCount = 0;
  bool _deviceRegistered = false;
  int _accountCount = 0;
  int _smsTransactionCount = 0;
  int _pendingSyncCount = 0;

  @override
  void initState() {
    super.initState();
    _loadInfo();
  }

  Future<void> _loadInfo() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final autostart = await WindowsAutostart().enabled;
      final deviceRegistered = await DeviceAuth().isRegistered;
      final ledger = LedgerStore(backend: JsonStore());
      final senders = await ledger.loadMonitoredSenders();
      final accounts = await ledger.loadAccounts();
      final documents = await ledger.loadDocuments();
      if (!mounted) return;
      setState(() {
        _deviceRegistered = deviceRegistered;
        _autostartEnabled = autostart;
        _versionLine = '${info.version} (${info.buildNumber})';
        _senderCount = senders.length;
        _accountCount = accounts.length;
        _smsTransactionCount = documents
            .where((d) => d.kind == 'transaction' && d.source == 'sms')
            .length;
        _pendingSyncCount = PersistentOutbox.instance.pendingCount;
      });
    } catch (_) {
      // Info rows are best-effort: a failing read (no package
      // info, no storage) leaves the counts blank instead of
      // breaking the settings page.
    }
  }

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
        final newPin = _newPinController.text;
        _oldPinController.clear();
        _newPinController.clear();
        _confirmController.clear();
        // A PIN change rotates the device sync key (D-033): the
        // new key is stored and re-registered with the old-key
        // proof, best-effort. Sync proofs use the new key from
        // here on; if the re-registration fails now, the next
        // upload attempt retries it.
        try {
          await DeviceAuth().storeDerivedKey(newPin);
          await SupabaseService.instance.ensureDeviceRegistered();
        } catch (_) {
          // The PIN itself already changed; sync re-registers
          // on the next upload attempt.
        }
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
            // Appearance (old R-053, R-207).
            const ParadiseSectionHeader(title: 'ظاهر'),
            ValueListenableBuilder<ThemeMode>(
              valueListenable: ThemeModeController.instance.mode,
              builder: (context, mode, _) {
                return Column(
                  children: [
                    RadioListTile<ThemeMode>(
                      title: const Text('هماهنگ با سیستم'),
                      value: ThemeMode.system,
                      groupValue: mode,
                      onChanged: (value) {
                        if (value != null) {
                          ThemeModeController.instance.setMode(value);
                        }
                      },
                    ),
                    RadioListTile<ThemeMode>(
                      title: const Text('روشن'),
                      value: ThemeMode.light,
                      groupValue: mode,
                      onChanged: (value) {
                        if (value != null) {
                          ThemeModeController.instance.setMode(value);
                        }
                      },
                    ),
                    RadioListTile<ThemeMode>(
                      title: const Text('تیره'),
                      value: ThemeMode.dark,
                      groupValue: mode,
                      onChanged: (value) {
                        if (value != null) {
                          ThemeModeController.instance.setMode(value);
                        }
                      },
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 24),
            // Bank SMS (old R-166).
            const ParadiseSectionHeader(title: 'پیامک‌های بانکی'),
            const SizedBox(height: 8),
            _infoRow('فرستنده‌های شناسایی‌شده', '$_senderCount'),
            _infoRow('حساب‌های بانکی', '$_accountCount'),
            _infoRow(
              'تراکنش‌های پیامکی',
              '$_smsTransactionCount',
            ),
            const SizedBox(height: 24),
            // Data & security (old R-014, R-122).
            const ParadiseSectionHeader(title: 'داده و امنیت'),
            const SizedBox(height: 8),
            _infoRow('نسخهٔ برنامه', _versionLine),
            if (widget.store != null) ...[
              const SizedBox(height: 8),
              ListTile(
                leading: const Icon(Icons.cleaning_services_outlined),
                title: const Text('پاک‌سازی عکس‌های اضافی'),
                subtitle: const Text(
                  'عکس‌هایی که به هیچ فایلی وصل نیستند را نشان می‌دهد و با تأیید شما حذف می‌کند.',
                ),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          PhotoCleanupPage(store: widget.store!),
                    ),
                  );
                },
              ),
            ],
            const SizedBox(height: 16),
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
                  color: _isError
                      ? context.paradisePalette.danger
                      : context.paradisePalette.success,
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
            const SizedBox(height: 24),
            // Windows autostart (Phase 7): only on Windows.
            if (Platform.isWindows) ...[
              const ParadiseSectionHeader(title: 'ویندوز'),
              SwitchListTile(
                title: const Text('اجرای خودکار با شروع ویندوز'),
                subtitle: const Text(
                  'برنامه با روشن‌شدن ویندوز در پس‌زمینه اجرا می‌شود.',
                ),
                value: _autostartEnabled,
                onChanged: (value) async {
                  await WindowsAutostart().setEnabled(value);
                  if (!mounted) return;
                  setState(() => _autostartEnabled = value);
                },
              ),
              const SizedBox(height: 24),
            ],
            // Sync (old R-019): the queue uploads by itself when
            // the internet connects; there is no manual button.
            const ParadiseSectionHeader(title: 'همگام‌سازی'),
            const SizedBox(height: 8),
            _infoRow('موارد در انتظار ارسال', '$_pendingSyncCount'),
            _infoRow(
              'دستگاه در سرور ثبت شده',
              _deviceRegistered ? 'بله' : 'خیر',
            ),
            const Text(
              'همگام‌سازی خودکار است؛ با وصل‌شدن اینترنت، موارد در صف خودشان ارسال می‌شوند.',
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label),
          Text(
            value,
            style: TextStyle(
              color: context.paradisePalette.textSecondary,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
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
