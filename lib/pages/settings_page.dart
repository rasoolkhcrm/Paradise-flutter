// Settings page — one page for app settings (old R-168: settings
// is one page; old R-129/R-181: grouped sections).
//
// Groups: Appearance (theme: system / light / dark, old R-053),
// Bank SMS (discovered senders and SMS counts, old R-166), Data
// & security (PIN change, app version, old R-014/R-122, and the
// opt-in screenshot-blocking switch, R-339, default off) and Sync
// (pending outbox entries, old R-019). Changing the PIN requires
// the old PIN; a wrong old PIN counts toward the same 5-failure
// lockout as a wrong unlock, and a locked PIN screen cannot change
// the PIN either.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/background/windows_autostart.dart';
import 'package:paradise/pages/photo_cleanup_page.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sync/device_list.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// Settings. Groups (old R-129, R-168, R-181): appearance, Bank
/// SMS, data & security (PIN change), sync.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    this.auth,
    this.store,
    this.ledger,
    this.screenSecurity,
    this.showScreenshotBlock,
  });

  /// PIN logic. Defaults to the SharedPreferences-backed store.
  /// Injectable so tests can use a fast in-memory store.
  final PinAuth? auth;

  /// Phase 5 store, when the caller has one: the photo-cleanup
  /// entry needs it. Without a store the entry is hidden.
  final Phase5Store? store;

  /// Ledger for the counters (senders, accounts, SMS rows).
  /// Defaults to a fresh store — which reads empty, so the
  /// counters show ۰. Callers with a seeded store pass it so the
  /// counters show the real numbers (P-3: the screenshot goldens
  /// showed all-zero counters only because the page built its own
  /// fresh ledger).
  final LedgerStore? ledger;

  /// Screenshot-blocking setting (R-339). Defaults to the shared
  /// [ScreenSecurityController.instance]; injectable for tests.
  final ScreenSecurityController? screenSecurity;

  /// Whether the screenshot-blocking row shows. Defaults to
  /// Android only (FLAG_SECURE is an Android window flag; a
  /// Windows toggle would do nothing). Injectable so widget
  /// tests and the golden harness, which run on the host, can
  /// show the row the owner sees on his phone.
  final bool? showScreenshotBlock;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final PinAuth _auth = widget.auth ?? PinAuth(store: SecurePinStore());

  final _oldPinController = TextEditingController();
  final _newPinController = TextEditingController();
  final _confirmController = TextEditingController();
  String? _message;
  bool _isError = false;
  bool _busy = false;

  /// True while a manual reconnect attempt is running (R-286):
  /// the retry button shows its spinner and ignores taps until
  /// the attempt records its result in the diagnostics.
  bool _retrying = false;

  /// App version line (old R-122): "1.0.0 (8)" from the package
  /// info; empty until loaded.
  String _versionLine = '';
  bool _autostartEnabled = false;
  bool _hideNotificationOnLockScreen = false;
  int _senderCount = 0;
  bool _deviceRegistered = false;
  int _accountCount = 0;
  int _smsTransactionCount = 0;
  int _pendingSmsCount = 0;
  int _pendingSyncCount = 0;

  /// Pending entries the server rejected repeatedly and the
  /// uploader is skipping until their quarantine expires
  /// (owner report 2026-12-16: a bare «۱ در انتظار ارسال»
  /// while connected, with no error and no explanation). Shown
  /// with the reason and the retry time so the count is never
  /// a mystery; the data stays on the phone, never dropped.
  int _quarantinedSyncCount = 0;
  int? _nextSyncRetryMillis;

  /// Connection diagnostics (R-268): read from
  /// [SupabaseService] on every load. Honest by construction —
  /// connected is true only after a real successful initialize,
  /// the last success is the real time of that connect (Jalali +
  /// time), and the last error is the real failure kind in plain
  /// Persian. No amounts, no account numbers anywhere here.
  bool _connected = false;
  int? _lastSuccessMillis;
  String? _lastErrorKind;

  @override
  void initState() {
    super.initState();
    // Live diagnostics (R-268): whenever the connection state
    // flips or a connect attempt records a new result, reload
    // the rows so the view is never stale. Removed in dispose().
    SupabaseService.isConnected.addListener(_loadInfo);
    SupabaseService.diagnosticsChanged.addListener(_loadInfo);
    _loadInfo();
  }

  Future<void> _loadInfo() async {
    // Platform info is best-effort and independent of the ledger
    // counts: a failing PackageInfo / autostart / device read must
    // not blank the counters below. (Screenshot review V2, P-3:
    // the unmocked package_info channel in the golden harness
    // threw here, the single catch swallowed the whole load, and
    // the settings counters stayed 0 even with the seeded ledger
    // injected — the app code was right, the load was all-or-nothing.)
    String versionLine = '';
    bool autostartEnabled = false;
    bool deviceRegistered = false;
    try {
      final info = await PackageInfo.fromPlatform();
      autostartEnabled = await WindowsAutostart().enabled;
      deviceRegistered = await DeviceAuth().isRegistered;
      versionLine = toFaDigits(
        '${info.version.replaceAll('.', '٫')} (${info.buildNumber})',
      );
    } catch (_) {
      // Best-effort: the counters below still load.
    }
    int senderCount = 0;
    int accountCount = 0;
    int smsTransactionCount = 0;
    int pendingSmsCount = 0;
    try {
      final ledger = widget.ledger ?? LedgerStore(backend: JsonStore());
      final senders = await ledger.loadMonitoredSenders();
      final accounts = await ledger.loadAccounts();
      final documents = await ledger.loadDocuments();
      // Ingestion health (old R-129): SMS already processed versus
      // SMS still waiting for the owner — the pending-reason
      // documents plus the pending balance checks, both ledger
      // counts that already exist. No new storage, no new setting.
      final pendingDocs = await ledger.pendingReasonDocuments();
      final pendingChecks = await ledger.loadPendingBalanceChecks();
      senderCount = senders.length;
      accountCount = accounts.length;
      smsTransactionCount = documents
          .where((d) => d.kind == 'transaction' && d.source == 'sms')
          .length;
      pendingSmsCount = pendingDocs.length + pendingChecks.length;
    } catch (_) {
      // Best-effort: a failing ledger read leaves the counts
      // blank instead of breaking the settings page.
    }
    var hideOnLockScreen = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      hideOnLockScreen =
          prefs.getBool(notificationHideOnLockScreenKey) ?? false;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _hideNotificationOnLockScreen = hideOnLockScreen;
      _deviceRegistered = deviceRegistered;
      _autostartEnabled = autostartEnabled;
      _versionLine = versionLine;
      _senderCount = senderCount;
      _accountCount = accountCount;
      _smsTransactionCount = smsTransactionCount;
      _pendingSmsCount = pendingSmsCount;
      _pendingSyncCount = PersistentOutbox.instance.pendingCount;
      final nowMillis = DateTime.now().millisecondsSinceEpoch;
      _quarantinedSyncCount =
          PersistentOutbox.instance.quarantinedCountAt(nowMillis);
      _nextSyncRetryMillis =
          PersistentOutbox.instance.nextQuarantineRetryMillisAt(nowMillis);
      _connected = SupabaseService.isConnected.value;
      _lastSuccessMillis =
          SupabaseService.lastSuccessfulConnectAt?.millisecondsSinceEpoch;
      _lastErrorKind = SupabaseService.lastErrorKind;
    });
  }

  @override
  void dispose() {
    SupabaseService.isConnected.removeListener(_loadInfo);
    SupabaseService.diagnosticsChanged.removeListener(_loadInfo);
    _oldPinController.dispose();
    _newPinController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  /// Forces one reconnect attempt right now (R-286): the
  /// background retry loop also keeps trying, but the owner
  /// should not have to wait up to two minutes to learn whether
  /// a fix (or a VPN change) worked. The attempt records itself
  /// in the diagnostics, so the rows below update live through
  /// the listeners; on success the bootstrap's own listener also
  /// refreshes the notification. Never throws.
  Future<void> _retryConnection() async {
    if (_retrying) {
      return;
    }
    setState(() => _retrying = true);
    try {
      await SupabaseService.instance.initialize();
      if (SupabaseService.isConnected.value) {
        // A reconnect also retries the device registration
        // (rotation completion; a never-registered device waits
        // for the code-word screen, R-369), so one tap covers
        // both the connection and the registration. Best-effort: a
        // failed registration leaves the diagnostics rows to
        // explain it.
        await SupabaseService.instance.ensureDeviceRegistered();
      }
    } catch (_) {
      // initialize() already records the failure kind.
    }
    if (!mounted) {
      return;
    }
    setState(() => _retrying = false);
    await _loadInfo();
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
        // A PIN change no longer changes the device sync key
        // (F-08): the key is random and lives in secure storage,
        // independent of the PIN. This call only matters for a
        // legacy install that has not migrated yet — there the
        // PIN-derived key is re-stored and re-registered with the
        // old-key proof, best-effort, and the next upload attempt
        // retries a failed re-registration.
        try {
          // F-37: a PIN change rotates the device key (staged
          // random key, old key proves the rotation online).
          await DeviceAuth().rotateKeyForPinChange();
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
    final palette = context.paradisePalette;
    // R-332 stage 7: same design system as the More page —
    // section headers, ONE list-group card per group with
    // hairline dividers, radius-16 cards, one green accent.
    // Every existing setting stays in its group.
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'تنظیمات'),
      body: SingleChildScrollView(
        padding: ParadiseSafeZone.pageInsets(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Appearance (old R-053, R-207).
            const ParadiseSectionHeader(title: 'ظاهر'),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseCard(
              child: ValueListenableBuilder<ThemeMode>(
                valueListenable: ThemeModeController.instance.mode,
                builder: (context, mode, _) {
                  return Wrap(
                    spacing: ParadiseSpacing.sm,
                    runSpacing: ParadiseSpacing.sm,
                    children: [
                      ParadiseChip(
                        label: 'هماهنگ با سیستم',
                        selected: mode == ThemeMode.system,
                        onSelected: (_) => ThemeModeController.instance
                            .setMode(ThemeMode.system),
                      ),
                      ParadiseChip(
                        label: 'روشن',
                        selected: mode == ThemeMode.light,
                        onSelected: (_) => ThemeModeController.instance
                            .setMode(ThemeMode.light),
                      ),
                      ParadiseChip(
                        label: 'تیره',
                        selected: mode == ThemeMode.dark,
                        onSelected: (_) => ThemeModeController.instance
                            .setMode(ThemeMode.dark),
                      ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: ParadiseSpacing.xl),
            // Bank SMS (old R-166).
            const ParadiseSectionHeader(title: 'پیامک‌های بانکی'),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseListGroup(
              children: [
                _infoRow(
                  'فرستنده‌های شناسایی‌شده',
                  toFaDigits('$_senderCount'),
                ),
                _infoRow('حساب‌های بانکی', toFaDigits('$_accountCount')),
              ],
            ),
            const SizedBox(height: ParadiseSpacing.xl),
            // Bank SMS health (old R-129): processed vs waiting.
            // Read-only counters; no auto-accept setting here.
            const ParadiseSectionHeader(title: 'سلامت پیامک‌های بانکی'),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseListGroup(
              children: [
                _infoRow(
                  'پیامک‌های پردازش‌شده',
                  toFaDigits('$_smsTransactionCount'),
                ),
                _infoRow(
                  'در انتظار بررسی',
                  toFaDigits('$_pendingSmsCount'),
                ),
              ],
            ),
            const SizedBox(height: ParadiseSpacing.xl),
            // Data & security (old R-014, R-122): version and the
            // photo-cleanup entry (with its retention policy) in
            // one list group.
            const ParadiseSectionHeader(title: 'داده و امنیت'),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseListGroup(
              children: [
                _infoRow('نسخهٔ برنامه', _versionLine),
                // Screenshot blocking (R-339): opt-in, default
                // OFF — the owner takes his own screenshots, so
                // this only ever turns on by his own toggle.
                // Android only: FLAG_SECURE has no Windows twin.
                if (widget.showScreenshotBlock ?? Platform.isAndroid)
                  ValueListenableBuilder<bool>(
                    valueListenable: (widget.screenSecurity ??
                            ScreenSecurityController.instance)
                        .enabled,
                    builder: (context, enabled, _) {
                      // Own transparent Material, like the
                      // photo-cleanup row below: a ListTile inside
                      // the list group's DecoratedBox otherwise
                      // hides its ink splash (framework assertion).
                      return Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: const EdgeInsetsDirectional.symmetric(
                            horizontal: ParadiseSpacing.lg,
                            vertical: ParadiseSpacing.xs,
                          ),
                          title: Text(
                            'جلوگیری از اسکرین‌شات',
                            style: ParadiseTypography.cardTitle(palette)
                                .copyWith(fontSize: 14.5),
                          ),
                          subtitle: Text(
                            'با روشن‌کردن این گزینه، اسکرین‌شات و ضبط صفحه از برنامه ممکن نیست و در فهرست برنامه‌های اخیر هم محتوای برنامه دیده نمی‌شود.',
                            style: ParadiseTypography.caption(palette).copyWith(
                              fontSize: 12,
                              color: palette.textSecondary,
                            ),
                          ),
                          value: enabled,
                          onChanged: (value) async {
                            await (widget.screenSecurity ??
                                    ScreenSecurityController.instance)
                                .setEnabled(value);
                          },
                        ),
                      );
                    },
                  ),
                // Lock-screen notification visibility (audit
                // Low, batch 11): explicit owner setting, read
                // natively at notification-build time.
                if (widget.showScreenshotBlock ?? Platform.isAndroid)
                  Material(
                    color: Colors.transparent,
                    child: SwitchListTile(
                      contentPadding: const EdgeInsetsDirectional.symmetric(
                        horizontal: ParadiseSpacing.lg,
                        vertical: ParadiseSpacing.xs,
                      ),
                      title: Text(
                        'پنهان‌کردن اعلان در صفحهٔ قفل',
                        style: ParadiseTypography.cardTitle(palette)
                            .copyWith(fontSize: 14.5),
                      ),
                      subtitle: Text(
                        'با روشن‌کردن این گزینه، اعلان‌های پارادایس روی صفحهٔ قفل گوشی دیده نمی‌شوند.',
                        style: ParadiseTypography.caption(palette).copyWith(
                          fontSize: 12,
                          color: palette.textSecondary,
                        ),
                      ),
                      value: _hideNotificationOnLockScreen,
                      onChanged: (value) async {
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setBool(
                          notificationHideOnLockScreenKey,
                          value,
                        );
                        if (mounted) {
                          setState(
                            () => _hideNotificationOnLockScreen = value,
                          );
                        }
                      },
                    ),
                  ),
                // Auto-start un-confirm / re-check (audit Low,
                // batch 11): clears the stored confirmation so
                // the permission gate asks again next launch.
                if (widget.showScreenshotBlock ?? Platform.isAndroid)
                  Material(
                    color: Colors.transparent,
                    child: ListTile(
                      contentPadding: const EdgeInsetsDirectional.symmetric(
                        horizontal: ParadiseSpacing.lg,
                        vertical: ParadiseSpacing.xs,
                      ),
                      title: Text(
                        'بررسی دوبارهٔ شروع خودکار',
                        style: ParadiseTypography.cardTitle(palette)
                            .copyWith(fontSize: 14.5),
                      ),
                      subtitle: Text(
                        'تأیید شروع خودکار پاک می‌شود و دفعهٔ بعد که برنامه باز شود، دوباره از شما پرسیده می‌شود.',
                        style: ParadiseTypography.caption(palette).copyWith(
                          fontSize: 12,
                          color: palette.textSecondary,
                        ),
                      ),
                      trailing: const Icon(Icons.restart_alt_outlined),
                      onTap: () async {
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.remove(autoStartConfirmedKey);
                        await prefs.remove(autoStartConfirmedAtKey);
                        if (!context.mounted) return;
                        showParadiseSnackBar(
                          context,
                          'دفعهٔ بعد شروع خودکار دوباره بررسی می‌شود.',
                        );
                      },
                    ),
                  ),
                if (widget.store != null)
                  Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () {
                        Navigator.of(context).push(
                          paradisePageRoute(
                            (_) => PhotoCleanupPage(store: widget.store!),
                          ),
                        );
                      },
                      child: Padding(
                        padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: ParadiseSpacing.lg,
                          vertical: 13,
                        ),
                        child: Row(
                          children: [
                            const ParadiseIconTile(
                              icon: Icons.cleaning_services_outlined,
                            ),
                            const SizedBox(width: 13),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'پاک‌سازی عکس‌های اضافی',
                                    style: ParadiseTypography.cardTitle(
                                      palette,
                                    ).copyWith(fontSize: 14.5),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'عکس‌هایی که به هیچ فایلی وصل نیستند را نشان می‌دهد و با تأیید شما حذف می‌کند.',
                                    style: ParadiseTypography.caption(
                                      palette,
                                    ).copyWith(
                                      fontSize: 12,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: ParadiseSpacing.xl),
            // PIN change (old R-014) in its own card. Fingerprint
            // unlock lives on the lock screen (no toggle exists);
            // nothing is invented here.
            const ParadiseSectionHeader(title: 'تغییر رمز عبور'),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'برای تغییر رمز، اول رمز قبلی را وارد کنید. رمز جدید باید ۴ تا ۸ رقم باشد.',
                    style: ParadiseTypography.body(palette),
                  ),
                  const SizedBox(height: ParadiseSpacing.lg),
                  _pinField(controller: _oldPinController, label: 'رمز قبلی'),
                  const SizedBox(height: ParadiseSpacing.md),
                  _pinField(controller: _newPinController, label: 'رمز جدید'),
                  const SizedBox(height: ParadiseSpacing.md),
                  _pinField(
                    controller: _confirmController,
                    label: 'تکرار رمز جدید',
                    onSubmitted: (_) => _changePin(),
                  ),
                  if (_message != null) ...[
                    const SizedBox(height: ParadiseSpacing.md),
                    Text(
                      _message!,
                      style: ParadiseTypography.body(palette).copyWith(
                        color: _isError ? palette.danger : palette.success,
                      ),
                    ),
                  ],
                  const SizedBox(height: ParadiseSpacing.lg),
                  ParadiseButton(
                    label: 'تغییر رمز عبور',
                    fullWidth: true,
                    loading: _busy,
                    onPressed: _busy ? null : _changePin,
                  ),
                ],
              ),
            ),
            const SizedBox(height: ParadiseSpacing.xl),
            // Windows autostart (Phase 7): only on Windows.
            if (Platform.isWindows) ...[
              const ParadiseSectionHeader(title: 'ویندوز'),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseCard(
                padding: const EdgeInsetsDirectional.all(ParadiseSpacing.sm),
                child: SwitchListTile(
                  title: Text(
                    'اجرای خودکار با شروع ویندوز',
                    style: ParadiseTypography.cardTitle(palette),
                  ),
                  subtitle: Text(
                    'با روشن‌شدن ویندوز، پنجرهٔ برنامه باز می‌شود و رمز می‌خواهد؛ در پس‌زمینه اجرا نمی‌شود.',
                    style: ParadiseTypography.caption(palette),
                  ),
                  value: _autostartEnabled,
                  onChanged: (value) async {
                    final result = await WindowsAutostart().setEnabled(value);
                    if (!mounted) return;
                    setState(() {
                      _autostartEnabled = result.enabled;
                      if (!result.ok) {
                        _message =
                            'تغییر اجرای خودکار در ویندوز ناموفق بود؛ وضعیت فعلی همان است که می‌بینید.';
                        _isError = true;
                      }
                    });
                  },
                ),
              ),
              const SizedBox(height: ParadiseSpacing.xl),
            ],
            // Sync (old R-019) + connection diagnostics (R-268,
            // R-286): live status, last success, last error in
            // plain Persian, registration state, pending count.
            // The server host row is a diagnostic value (the host
            // is public, the key never is) so the owner can see
            // exactly which server the app tries to reach; no
            // technical service name is used as UI wording. The
            // retry button forces one connect attempt now; sync
            // itself stays automatic (no manual sync button).
            const ParadiseSectionHeader(title: 'همگام‌سازی'),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseListGroup(
              children: [
                _infoRow('وضعیت اتصال', _connected ? 'متصل' : 'آفلاین'),
                _infoRow('نشانی سرور همگام‌سازی (برای عیب‌یابی)',
                    Uri.parse(paradiseSupabaseUrl).host),
                _infoRow(
                  'آخرین اتصال موفق',
                  _lastSuccessMillis == null
                      ? 'هرگز'
                      : formatDateTimeMillis(_lastSuccessMillis!, 'fa'),
                ),
                _infoRow('آخرین خطا', _connectionErrorFa(_lastErrorKind)),
                _infoRow(
                  'موارد در انتظار ارسال',
                  toFaDigits('$_pendingSyncCount'),
                ),
                // A server-rejected entry waiting out its
                // quarantine explains itself here (reason + next
                // automatic retry), instead of sitting as a
                // permanent unexplained count while everything
                // else says «متصل» with no error.
                if (_quarantinedSyncCount > 0)
                  _infoRow(
                    'دلیل انتظار',
                    'سرور قبول نکرد؛ روی گوشی محفوظ است و '
                        '${_nextSyncRetryMillis == null ? 'خودش دوباره تلاش می‌کند' : '${formatDateTimeMillis(_nextSyncRetryMillis!, 'fa')} دوباره تلاش می‌کند'}',
                  ),
                _infoRow(
                  'دستگاه در سرور ثبت شده',
                  _deviceRegistered ? 'بله' : 'خیر',
                ),
              ],
            ),
            const SizedBox(height: ParadiseSpacing.cardGap),
            ParadiseCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'همگام‌سازی خودکار است؛ با وصل‌شدن اینترنت، موارد در صف خودشان ارسال می‌شوند.',
                    style: ParadiseTypography.body(palette),
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  ParadiseButton(
                    label: 'تلاش دوباره برای اتصال',
                    variant: ParadiseButtonVariant.secondary,
                    fullWidth: true,
                    loading: _retrying,
                    onPressed: _retrying ? null : _retryConnection,
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  ParadiseButton(
                    label: 'دستگاه‌های ثبت‌شده',
                    variant: ParadiseButtonVariant.secondary,
                    fullWidth: true,
                    onPressed: _showDevices,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Registered devices (F-37): list + revoke a lost device.
  /// Registration stays open (owner's accepted decision); this
  /// is how a lost phone/Windows key is killed.
  Future<void> _showDevices() async {
    List<RegisteredDevice> devices;
    try {
      devices = await DeviceListService().listDevices();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _message = 'فهرست دستگاه‌ها گرفته نشد؛ اتصال را بررسی کنید.';
        _isError = true;
      });
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('دستگاه‌های ثبت‌شده'),
        content: SizedBox(
          width: double.maxFinite,
          child: devices.isEmpty
              ? const Text('دستگاهی ثبت نشده است.')
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final device in devices)
                      ListTile(
                        title: Text(
                          device.label.isEmpty
                              ? 'دستگاه بدون نام'
                              : device.label,
                        ),
                        subtitle: Text(
                          device.revoked
                              ? 'دسترسی قطع شده است'
                              : device.current
                                  ? 'همین دستگاه'
                                  : 'فعال',
                        ),
                        trailing: device.current || device.revoked
                            ? null
                            : TextButton(
                                onPressed: () async {
                                  try {
                                    await DeviceListService()
                                        .revokeDevice(device.id);
                                  } catch (_) {
                                    // Dialog closes; settings shows
                                    // the failure below.
                                    if (dialogContext.mounted) {
                                      Navigator.of(dialogContext).pop();
                                    }
                                    if (mounted) {
                                      setState(() {
                                        _message =
                                            'قطع دسترسی دستگاه ناموفق بود.';
                                        _isError = true;
                                      });
                                    }
                                    return;
                                  }
                                  if (dialogContext.mounted) {
                                    Navigator.of(dialogContext).pop();
                                  }
                                  if (mounted) {
                                    setState(() {
                                      _message = 'دسترسی آن دستگاه قطع شد.';
                                      _isError = false;
                                    });
                                  }
                                },
                                child: const Text('قطع دسترسی'),
                              ),
                      ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('بستن'),
          ),
        ],
      ),
    );
  }

  /// The last connection failure kind, in plain Persian
  /// (R-268, R-286). '—' when there is no recorded failure (the last
  /// attempt succeeded, or none has run yet). 'permission' is the
  /// missing-INTERNET-permission case (R-285): the system refused
  /// the socket itself. 'dns' is a failed host lookup.
  /// 'clock_skew' (P-11) is a phone clock far from the server
  /// clock: the proof falls outside its 300-second window, so
  /// every signed call is refused until the clock is fixed.
  String _connectionErrorFa(String? kind) => switch (kind) {
        'timeout' =>
          'اتصال به‌موقع برقرار نشد؛ شبکه کند است یا سرور دیر جواب می‌دهد',
        'unreachable' =>
          'سرور در دسترس نیست؛ اینترنت یا فیلترشکن را بررسی کنید',
        'permission' => 'برنامه اجازهٔ دسترسی به اینترنت را ندارد',
        'dns' => 'نام سرور پیدا نشد؛ اینترنت یا فیلترشکن را بررسی کنید',
        'no_key' => 'کلید اتصال تنظیم نشده است',
        'clock_skew' =>
          'ساعت گوشی با سرور هماهنگ نیست؛ ساعت را روی خودکار بگذارید و دوباره تلاش کنید',
        'failed' => 'اتصال به سرور ناموفق بود',
        _ => '—',
      };

  /// One label/value row. The value wraps instead of overflowing
  /// (R-287): the old Row let a long error text run off the card
  /// and clip the label itself ("آخرین خطا" rendered as "خرین
  /// خطا" on the owner's phone). The label stays fixed on the
  /// right; the value takes the rest and wraps to as many lines
  /// as it needs.
  Widget _infoRow(String label, String value) {
    final palette = context.paradisePalette;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: ParadiseSpacing.lg,
        vertical: ParadiseSpacing.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: ParadiseTypography.body(palette)),
          const SizedBox(width: ParadiseSpacing.md),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              softWrap: true,
              style: ParadiseTypography.label(palette).copyWith(
                color: palette.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// A PIN field: centred Latin digits with wide letter spacing
  /// (the one place letter spacing is used — PINs are Latin
  /// digits only, see docs/UI_AUDIT.md). [ParadiseTextField]
  /// cannot centre its text, so this keeps a plain TextField
  /// styled with the design-system typography and radius.
  Widget _pinField({
    required TextEditingController controller,
    required String label,
    void Function(String)? onSubmitted,
  }) {
    final palette = context.paradisePalette;
    return TextField(
      controller: controller,
      obscureText: true,
      keyboardType: TextInputType.number,
      inputFormatters: [
        const ParadiseDigitInputFormatter(),
        LengthLimitingTextInputFormatter(pinMaxLength),
      ],
      textAlign: TextAlign.center,
      style: ParadiseTypography.moneyLarge(
        palette,
      ).copyWith(letterSpacing: 8),
      decoration: InputDecoration(
        labelText: label,
        hintText: '۴ تا ۸ رقم',
        counterText: '',
        filled: true,
        fillColor: palette.surface,
        border: OutlineInputBorder(
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.control),
          ),
          borderSide: BorderSide(color: palette.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.control),
          ),
          borderSide: BorderSide(color: palette.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.control),
          ),
          borderSide: BorderSide(color: palette.primary, width: 2),
        ),
      ),
      onSubmitted: onSubmitted,
    );
  }
}
