// Permission gate — the app must NOT start working until the owner
// has granted ALL permissions (R-021, D-008).
//
// The gate sits at the app entry point (lib/main.dart): the home
// screen is [PermissionGate], and [BankAccountsPage] is only mounted
// after the gate passes. No SMS scanning, no sync and no background
// work starts from the gate screen.
//
// Required permissions on Android: SMS (Permission.sms, which covers
// both READ_SMS and RECEIVE_SMS) and notifications
// (Permission.notification, Android 13 and later). On Windows, SMS
// does not apply, so the gate only checks the permissions that exist
// on the current platform and never blocks Windows forever.
//
// TODO: the Persian strings on the gate screen must move into locale
// files (locales/fa.json) when the translation files exist, as
// AGENTS.md requires. The app pages still hard-code Persian strings
// too; that restructuring is a follow-up, not part of this gate.

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../sms/sms_service.dart';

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

  /// Null while the first check is running.
  bool? _allGranted;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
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

  /// True when every permission that applies on this platform is granted.
  Future<bool> _areAllGranted() async {
    if (!_sms.supportsSms) {
      // Windows: there is no SMS permission to grant.
      return true;
    }
    final smsGranted = await _sms.isPermissionGranted;
    if (!smsGranted) {
      return false;
    }
    try {
      return await Permission.notification.isGranted;
    } catch (_) {
      // Platforms without a notification permission count as granted.
      return true;
    }
  }

  Future<void> _check() async {
    final granted = await _areAllGranted();
    if (mounted) {
      setState(() => _allGranted = granted);
    }
  }

  Future<void> _requestAll() async {
    await _sms.requestPermission();
    try {
      await Permission.notification.request();
    } catch (_) {
      // Best effort only; the re-check below decides the outcome.
    }
    await _check();
  }

  @override
  Widget build(BuildContext context) {
    final granted = _allGranted;
    if (granted == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (granted) {
      return widget.child;
    }
    return Scaffold(
      body: Center(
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
              FilledButton(
                onPressed: _requestAll,
                child: const Text('اعطای مجوزها'),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () async {
                  await _sms.openSettings();
                },
                child: const Text('باز کردن تنظیمات'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
