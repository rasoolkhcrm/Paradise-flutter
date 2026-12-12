// Wipe-all-data confirmation page.
//
// Three steps, in order, and no shortcuts: the owner must see
// exactly what will be deleted (step 1), explicitly confirm with
// a checkbox (step 2), and enter the PIN (step 3). The wipe itself
// runs only through [DataWipe.wipeAll], which re-checks the PIN,
// the online state and the server confirmation before deleting
// anything — so a failure at any step deletes nothing and the
// owner can retry or go back.
//
// After a successful wipe the page shows a success screen with a
// "close the app" button: the next launch is a fresh setup that
// asks for a new PIN. The PIN is entered here only, in an
// obscured numeric field, and is never stored or shown in plain
// text. Counts are counts only — no account or card number ever
// appears on this page.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:paradise/supabase/bootstrap_code_dialog.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/sync/data_wipe.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// The three confirmation steps, in order.
enum _WipeStep { warning, confirm, pin }

class DataWipePage extends StatefulWidget {
  const DataWipePage({super.key, this.wipe});

  /// Injectable for tests. Defaults to the real wipe: the owner's
  /// PIN store, the real Edge Function invoker, the real online
  /// check and the real SharedPreferences.
  final DataWipe? wipe;

  @override
  State<DataWipePage> createState() => _DataWipePageState();
}

class _DataWipePageState extends State<DataWipePage> {
  late final DataWipe _wipe = widget.wipe ??
      DataWipe(
        pinAuth: PinAuth(store: SecurePinStore()),
        invoke: invokeEdgeFunction,
      );

  _WipeStep _step = _WipeStep.warning;
  LocalDataCounts? _counts;
  bool _countsLoading = true;
  bool _confirmed = false;
  final _pinController = TextEditingController();
  int? _expectedPinLength;
  bool _busy = false;
  bool _succeeded = false;
  ServerDeletedCounts? _serverDeleted;
  String? _error;

  /// A partial server wipe (F-05): the server deleted some data
  /// and returned the operation id and resume token. The page
  /// shows the real counts and a resume button instead of
  /// claiming nothing was deleted.
  WipeResult? _partial;

  /// True when the wipe failed as not-registered, so the page
  /// offers the bootstrap-code dialog (F-04).
  bool _needsBootstrap = false;

  /// A short notice (not an error): e.g. the bootstrap code was
  /// saved and the owner should re-enter the PIN to retry.
  String? _notice;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final counts = await _wipe.countLocalData();
    final expectedLength = await _wipe.expectedPinLength();
    if (!mounted) return;
    setState(() {
      _counts = counts;
      _expectedPinLength = expectedLength;
      _countsLoading = false;
    });
  }

  /// Auto-submit the moment the typed PIN reaches the set PIN
  /// length, like the lock screen does. With no length known
  /// (legacy record) the owner submits with the keyboard action.
  void _onPinChanged(String value) {
    final expected = _expectedPinLength;
    if (expected != null && value.length >= expected && !_busy) {
      _submitPin();
    }
  }

  Future<void> _submitPin() async {
    if (_busy) return;
    final pin = _pinController.text;
    if (pin.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
      _partial = null;
      _needsBootstrap = false;
    });
    final result = await _wipe.wipeAll(pin: pin);
    if (!mounted) return;
    if (result.succeeded) {
      setState(() {
        _busy = false;
        _succeeded = true;
        _serverDeleted = result.serverDeleted;
      });
      return;
    }
    _pinController.clear();
    if (result.isPartial) {
      setState(() {
        _busy = false;
        _partial = result;
      });
      return;
    }
    setState(() {
      _busy = false;
      _needsBootstrap = result.outcome == WipeOutcome.notRegistered;
      _error = switch (result.outcome) {
        WipeOutcome.wrongPin => result.remainingAttempts > 0
            ? 'رمز اشتباه است. ${toFaDigits('${result.remainingAttempts}')} تلاش باقی مانده است.'
            : 'رمز اشتباه است.',
        WipeOutcome.locked =>
          'رمز قفل شده است؛ ${toFaDigits('${result.retryAfterSeconds}')} ثانیه دیگر دوباره تلاش کنید.',
        WipeOutcome.offline =>
          'دستگاه آفلاین است. برای پاک کردن اطلاعات باید به اینترنت وصل باشید؛ هیچ اطلاعاتی پاک نشده است.',
        WipeOutcome.notRegistered =>
          'دستگاه در سرور ثبت نشده است؛ اول با رمز وارد شوید تا دستگاه ثبت شود، بعد دوباره تلاش کنید. هیچ اطلاعاتی پاک نشده است.',
        WipeOutcome.serverFailed =>
          'پاک کردن اطلاعات از سرور ممکن نشد${result.serverStatus != null ? ' (خطای ${toFaDigits('${result.serverStatus}')})' : ''}؛ ${result.serverDeleted.total > 0 ? '${toFaDigits('${result.serverDeleted.total}')} مورد از سرور پاک شد، ولی پاک کردن کامل نشد. ' : 'هیچ اطلاعاتی پاک نشده است. '}دوباره تلاش کنید.',
        WipeOutcome.invalidPin => 'رمز باید ۴ تا ۸ رقم باشد.',
        WipeOutcome.pinNotSet =>
          'روی این دستگاه رمزی تنظیم نشده است؛ چیزی برای پاک کردن نیست.',
        WipeOutcome.success => null,
        WipeOutcome.partial => null,
      };
    });
  }

  /// Resumes a partial wipe (F-05) with the operation id and
  /// resume token the server returned. No PIN is asked again:
  /// the token is the authentication.
  Future<void> _resumeWipe() async {
    final partial = _partial;
    if (_busy || partial == null) return;
    final operationId = partial.operationId;
    final resumeToken = partial.resumeToken;
    if (operationId == null || resumeToken == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await _wipe.resumeWipe(
      operationId: operationId,
      resumeToken: resumeToken,
    );
    if (!mounted) return;
    if (result.succeeded) {
      setState(() {
        _busy = false;
        _partial = null;
        _succeeded = true;
        _serverDeleted = result.serverDeleted;
      });
      return;
    }
    setState(() {
      _busy = false;
      if (result.isPartial) {
        _partial = result;
        _error = null;
      } else {
        _partial = null;
        _error = 'ادامهٔ پاک کردن ممکن نشد؛ دوباره تلاش کنید.';
      }
    });
  }

  /// Asks for the one-time bootstrap code (F-04) and stores it
  /// for the next registration attempt. The owner creates the
  /// code in the Supabase Dashboard SQL editor first.
  Future<void> _enterBootstrapCode() async {
    final code = await showBootstrapCodeDialog(context);
    if (code == null || !mounted) return;
    await DeviceAuth().storeBootstrapCode(code);
    setState(() {
      _needsBootstrap = false;
      _notice =
          'کد ذخیره شد. حالا دوباره رمز را وارد کنید تا دستگاه ثبت شود و پاک کردن انجام شود.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    if (_succeeded) {
      return Scaffold(
        appBar: const ParadiseAppBar(title: 'پاک کردن همهٔ اطلاعات'),
        body: ListView(
          padding: ParadiseSafeZone.pageInsets(context),
          children: [
            ParadiseCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const ParadiseIconTile(
                    icon: Icons.check_circle_outlined,
                    tone: ParadiseTileTone.success,
                    size: 56,
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  Text(
                    'همهٔ اطلاعات پاک شد',
                    style: ParadiseTypography.title(palette),
                  ),
                  const SizedBox(height: ParadiseSpacing.sm),
                  Text(
                    'همهٔ اطلاعات هم از این دستگاه و هم از فضای ابری پاک شد.',
                    style: ParadiseTypography.body(palette),
                  ),
                  if (_serverDeleted != null && _serverDeleted!.total > 0)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(
                        top: ParadiseSpacing.sm,
                      ),
                      child: Text(
                        '${toFaDigits('${_serverDeleted!.total}')} مورد از سرور پاک شد.',
                        style: ParadiseTypography.caption(palette),
                      ),
                    ),
                  const SizedBox(height: ParadiseSpacing.sm),
                  Text(
                    'با بستن برنامه، دفعهٔ بعد راه‌اندازی تازه شروع می‌شود و باید رمز جدید تعیین کنید.',
                    style: ParadiseTypography.caption(palette),
                  ),
                ],
              ),
            ),
            const SizedBox(height: ParadiseSpacing.lg),
            ParadiseButton(
              label: 'بستن برنامه',
              icon: Icons.close_outlined,
              fullWidth: true,
              onPressed: () => SystemNavigator.pop(),
            ),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'پاک کردن همهٔ اطلاعات'),
      body: ListView(
        padding: ParadiseSafeZone.pageInsets(context),
        children: [
          _stepHeader(palette),
          const SizedBox(height: ParadiseSpacing.lg),
          switch (_step) {
            _WipeStep.warning => _warningStep(palette),
            _WipeStep.confirm => _confirmStep(palette),
            _WipeStep.pin => _pinStep(palette),
          },
        ],
      ),
    );
  }

  Widget _stepHeader(ParadisePalette palette) {
    final stepNumber = switch (_step) {
      _WipeStep.warning => 1,
      _WipeStep.confirm => 2,
      _WipeStep.pin => 3,
    };
    final stepTitle = switch (_step) {
      _WipeStep.warning => 'چه چیزی پاک می‌شود',
      _WipeStep.confirm => 'تأیید نهایی',
      _WipeStep.pin => 'وارد کردن رمز',
    };
    return Row(
      children: [
        Container(
          width: ParadiseIconSizes.xl,
          height: ParadiseIconSizes.xl,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: palette.dangerSoft,
            shape: BoxShape.circle,
          ),
          child: Text(
            toFaDigits('$stepNumber'),
            style: ParadiseTypography.cardTitle(
              palette,
            ).copyWith(color: palette.danger),
          ),
        ),
        const SizedBox(width: ParadiseSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'مرحله ${toFaDigits('$stepNumber')} از ۳',
                style: ParadiseTypography.caption(palette),
              ),
              Text(
                stepTitle,
                style: ParadiseTypography.cardTitle(palette),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _warningStep(ParadisePalette palette) {
    final counts = _counts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const ParadiseIconTile(
                    icon: Icons.warning_amber_outlined,
                    tone: ParadiseTileTone.danger,
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: Text(
                      'این کار غیرقابل بازگشت است',
                      style: ParadiseTypography.cardTitle(
                        palette,
                      ).copyWith(color: palette.danger),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              Text(
                'همهٔ اطلاعات زیر هم از این دستگاه و هم از فضای ابری پاک می‌شود و دیگر قابل بازیابی نیست.',
                style: ParadiseTypography.body(palette),
              ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.lg),
        if (_countsLoading)
          const ParadiseSkeletonList()
        else if (counts != null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ParadiseSectionHeader(title: 'مواردی که پاک می‌شود'),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseListGroup(
                children: [
                  for (final row in _countRows(counts))
                    if (row.$2 > 0) _countRow(palette, row.$1, row.$2),
                  if (counts.isEmpty)
                    Padding(
                      padding: const EdgeInsetsDirectional.all(
                        ParadiseSpacing.lg,
                      ),
                      child: Text(
                        'در حال حاضر هیچ اطلاعات کاری روی این دستگاه نیست.',
                        style: ParadiseTypography.body(palette),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              Text(
                'همچنین عکس‌های فایل‌های ملکی، صف همگام‌سازی، رمز دستگاه و خود رمز (PIN) پاک می‌شود. تنظیمات شما — حالت نمایش، تأیید شروع خودکار و مدت نگهداری عکس‌ها — باقی می‌ماند.',
                style: ParadiseTypography.caption(palette),
              ),
            ],
          ),
        const SizedBox(height: ParadiseSpacing.lg),
        ParadiseButton(
          label: 'ادامه',
          fullWidth: true,
          onPressed: _countsLoading
              ? null
              : () => setState(() => _step = _WipeStep.confirm),
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseTextButton(
          label: 'انصراف',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  /// (label, count) rows for the warning sheet. Counts only —
  /// never a card number, account number or name.
  List<(String, int)> _countRows(LocalDataCounts counts) {
    return [
      ('حساب بانکی', counts.bankAccounts),
      ('تراکنش', counts.transactions),
      ('فایل ملکی', counts.properties),
      ('معامله', counts.deals),
      ('تعهد', counts.obligations),
      ('دارایی شخصی', counts.personalAssets),
      ('تراکنش دفتر', counts.journalEntries),
      ('یادآور', counts.reminders),
      ('مورد در سطل زباله', counts.trashRecords),
      ('مورد در صف همگام‌سازی', counts.queuedOutboxEntries),
      ('حساب بانکی کشف‌شده', counts.discoveredAccounts),
      ('عکس در صف بارگذاری', counts.pendingPhotoUploads),
      ('فایل عکس', counts.photoFiles),
      ('رکورد سابقهٔ قیمت', counts.priceHistoryEntries),
      ('پیامک پردازش‌شده', counts.processedSms),
      ('تراکنش بدون دلیل', counts.pendingReasons),
      ('بررسی ماندهٔ در انتظار', counts.pendingBalanceChecks),
      ('هشدار سررسید ثبت‌شده', counts.dueAlerts),
    ];
  }

  Widget _countRow(ParadisePalette palette, String label, int count) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: ParadiseSpacing.lg,
        vertical: ParadiseSpacing.md,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: ParadiseTypography.body(palette)),
          ),
          Text(
            toFaDigits('$count'),
            style: ParadiseTypography.label(
              palette,
            ).copyWith(color: palette.danger),
          ),
        ],
      ),
    );
  }

  Widget _confirmStep(ParadisePalette palette) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'آخرین تأیید',
                style: ParadiseTypography.cardTitle(palette),
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              Text(
                'با ادامه، همهٔ اطلاعات از دستگاه و فضای ابری پاک می‌شود و این کار قابل بازگشت نیست.',
                style: ParadiseTypography.body(palette),
              ),
              const SizedBox(height: ParadiseSpacing.md),
              InkWell(
                onTap: () => setState(() => _confirmed = !_confirmed),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Row(
                    children: [
                      Checkbox(
                        value: _confirmed,
                        activeColor: palette.danger,
                        onChanged: (value) => setState(
                          () => _confirmed = value ?? false,
                        ),
                      ),
                      const SizedBox(width: ParadiseSpacing.sm),
                      Expanded(
                        child: Text(
                          'می‌دانم همهٔ اطلاعات پاک می‌شود',
                          style: ParadiseTypography.body(palette),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.lg),
        ParadiseButton(
          label: 'پاک کردن',
          icon: Icons.delete_outline,
          variant: ParadiseButtonVariant.danger,
          fullWidth: true,
          onPressed:
              _confirmed ? () => setState(() => _step = _WipeStep.pin) : null,
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseTextButton(
          label: 'بازگشت',
          onPressed: () => setState(() => _step = _WipeStep.warning),
        ),
      ],
    );
  }

  Widget _pinStep(ParadisePalette palette) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'رمز خود را وارد کنید',
                style: ParadiseTypography.cardTitle(palette),
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              Text(
                'برای پاک کردن همهٔ اطلاعات، رمز (PIN) خود را وارد کنید.',
                style: ParadiseTypography.body(palette),
              ),
              const SizedBox(height: ParadiseSpacing.md),
              ParadiseTextField(
                controller: _pinController,
                label: 'رمز (PIN)',
                keyboardType: TextInputType.number,
                obscureText: true,
                normalizeDigits: true,
                textInputAction: TextInputAction.done,
                enabled: !_busy,
                errorText: _error,
                onChanged: _onPinChanged,
                onSubmitted: (_) => _submitPin(),
              ),
              if (_busy) ...[
                const SizedBox(height: ParadiseSpacing.md),
                const LinearProgressIndicator(),
              ],
            ],
          ),
        ),
        if (_notice != null) ...[
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseCard(
            child: Text(
              _notice!,
              style: ParadiseTypography.body(palette),
            ),
          ),
        ],
        if (_needsBootstrap) ...[
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseButton(
            label: 'وارد کردن کد راه‌اندازی دستگاه',
            icon: Icons.key_outlined,
            fullWidth: true,
            onPressed: _busy ? null : _enterBootstrapCode,
          ),
        ],
        if (_partial != null) ...[
          const SizedBox(height: ParadiseSpacing.lg),
          ParadiseCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'پاک کردن سرور نیمه‌کاره ماند',
                  style: ParadiseTypography.cardTitle(
                    palette,
                  ).copyWith(color: palette.danger),
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                Text(
                  '${toFaDigits('${_partial!.serverDeleted.total}')} مورد از سرور پاک شد، ولی پاک کردن کامل نشد. اطلاعات این دستگاه هنوز پاک نشده است.',
                  style: ParadiseTypography.body(palette),
                ),
                const SizedBox(height: ParadiseSpacing.md),
                ParadiseButton(
                  label: 'ادامهٔ پاک کردن',
                  icon: Icons.play_arrow_outlined,
                  variant: ParadiseButtonVariant.danger,
                  fullWidth: true,
                  onPressed: _busy ? null : _resumeWipe,
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: ParadiseSpacing.lg),
        ParadiseTextButton(
          label: 'بازگشت',
          onPressed:
              _busy ? null : () => setState(() => _step = _WipeStep.confirm),
        ),
      ],
    );
  }
}
