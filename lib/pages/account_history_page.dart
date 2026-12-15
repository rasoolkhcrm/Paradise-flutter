// Account History page — Paradise UI rewrite of Locket SMS Engine
// v0.15.0 `account_history_page.dart`.
//
// SOURCE: Locket SMS Engine v0.15.0, `dart/accounting/account_history_page.dart`.
// LOGIC KEPT: history of one bank account, read only from its ledger
// documents (R-039), newest first (LedgerStore.documentsForAccount);
// each row shows the document kind, the signed amount, the stated
// bank balance when the document has one, the reason when one was
// recorded (R-088, shown verbatim, never reformatted), and the date.
// Opening, transaction and adjustment documents are told apart by
// icon, label and tone — never by colour alone. The row title is the
// transaction's own description when one exists; the kind label moves
// to the detail lines when they would otherwise be empty. A manual
// entry (R-089) carries a small "دستی" marker under its amount.
//
// WHAT CHANGED:
// - UI rewrite: ONLY Paradise widgets/theme (ParadiseCard,
//   ParadiseMoneyText, ParadiseEmptyState, ParadiseBanner,
//   paradiseLightTheme palette R-207). No LocketCard, LocketListRow
//   or any Locket design-system widget. Persian RTL, Vazirmatn font
//   via the theme, no blue anywhere; money in = green, money out =
//   red, pending = amber.
// - MONEY RULE (binding): the app STORES Rial and DISPLAYS Toman.
//   Every money value shown — the current balance, each row's signed
//   amount, each stated balance — goes through formatTomanWithUnit /
//   ParadiseMoneyText, which convert Rial to whole Toman truncating
//   toward zero with Persian digits. No raw Rial number is ever
//   displayed as money and no division happens in this file. Sanity
//   check: a Mellat balance of 20,221,016,250 Rial displays as
//   2,022,101,625 Toman; a withdrawal of 3,000,000,700 Rial displays
//   as 300,000,070 Toman.
// - Ledger symbols use the Rial rename map: amountRial, balanceRial,
//   statedBalanceRial. Method names are unchanged
//   (documentsForAccount, ...).
// - Phase 7 (old R-068, R-071, R-072, R-074): the account details
//   are editable here (holder name, bank name, card number, account
//   number, Sheba) through an edit sheet; the detail card shows
//   card, account and Sheba grouped in fours at one size, each with
//   a copy button. The balance is never editable — it is the ledger
//   sum and only bank SMS move it (old R-069).
//
// GAPS — pieces Locket's page referenced that are NOT in this bundle:
// - SessionNotice / AppStrings: replaced by Persian literals in this
//   file and a ParadiseBanner on load failure. No string catalogue
//   exists in this bundle yet.
// - BankAccountCard / CvvStore: not used here; the header is a
//   ParadiseCard built from the account's own fields.
// - Reason editing from history: Locket's history page was read-only
//   and this page stays read-only; reasons are edited from the Bank
//   Accounts page's unified list (tap a row) or the Dashboard banner.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/accounting/transaction_titles.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_scheduler.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// History of one bank account, read only from its ledger documents
/// (R-039). Newest first; each row shows the document kind, the signed
/// amount, the stated bank balance when the document has one, and the
/// date.
class AccountHistoryPage extends StatefulWidget {
  const AccountHistoryPage({
    super.key,
    required this.account,
    this.locale = 'fa',
    this.ledgerStore,
  });

  final BankAccount account;
  final String locale;

  /// Injectable for tests; defaults to the real store.
  final LedgerStore? ledgerStore;

  @override
  State<AccountHistoryPage> createState() => _AccountHistoryPageState();
}

class _AccountHistoryPageState extends State<AccountHistoryPage> {
  List<LedgerDocument> _documents = [];
  String? _loadError;
  bool _loading = true;

  /// Gradual reveal (R-336, the owner's «همه رو یکجا لود نکنه، کم‌کم
  /// بکنه با اسکرول کردن به پایین»): the page never puts the
  /// whole history on screen at once. It starts with the newest
  /// [_visibleStep] rows and appends another step while the
  /// owner scrolls towards the bottom, so an account with years
  /// of bank SMS builds and lays out at most a screenful of extra
  /// rows at a time. The documents themselves are device-local
  /// (one offline read); only the reveal is paged.
  static const int _visibleStep = 30;
  int _visibleCount = _visibleStep;

  /// Notices scrolls that get close to the revealed end and
  /// appends the next step before the owner reaches it.
  final _scroll = ScrollController();

  /// The account as edited on this page (old R-068): the header and
  /// the detail card read from here, not from widget.account, so an
  /// edit shows at once.
  late BankAccount _account = widget.account;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  /// One scroll: near the revealed end, the next step of rows
  /// appears. The 400 px lead keeps the next rows ready before the
  /// owner can scroll past the last one.
  void _onScroll() {
    if (_loading || !_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.maxScrollExtent - position.pixels <= 400) {
      _revealMoreRows();
    }
  }

  /// Appends one step of rows, if any remain.
  void _revealMoreRows() {
    if (_visibleCount >= _documents.length) return;
    setState(() => _visibleCount += _visibleStep);
  }

  Future<void> _load() async {
    // Skeleton wiring (2026-12-10): same fix as bank_accounts_page —
    // the SMS port called LedgerStore() with no backend, but the
    // constructor requires one. Production wiring: JsonStore.
    final store = widget.ledgerStore ?? LedgerStore(backend: JsonStore());
    try {
      final docs = await store.documentsForAccount(widget.account.id);
      if (mounted) {
        setState(() {
          _documents = docs;
          _loadError = null;
          _loading = false;
          // A fresh load starts from the newest page again (R-336).
          _visibleCount = _visibleStep;
        });
      }
    } catch (_) {
      // Corrupt stored data throws; an empty history would hide
      // real transactions.
      if (mounted) {
        setState(() {
          _loadError = 'خطا در خواندن اطلاعات ذخیره‌شده';
          _loading = false;
        });
      }
    }
  }

  String _formatDate(int millis) {
    return formatDateTimeMillis(millis, widget.locale);
  }

  /// Copies a value to the clipboard (old R-071) and confirms.
  /// Numbers copy in canonical Latin-digit form without spaces;
  /// names copy as typed.
  Future<void> _copyValue(String label, String value,
      {bool isNumber = true}) async {
    final text = isNumber ? normalizeBankIdentifier(value) : value.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    showParadiseSnackBar(context, '$label کپی شد.');
  }

  /// One detail row: label, value, copy button beside it. Numbers
  /// (card, account, Sheba) are grouped in fours (old R-071,
  /// R-074); names are shown as-is. Empty values read as "not
  /// registered" with no copy button.
  Widget _detailRow(String label, String value, {bool isNumber = true}) {
    final shown =
        isNumber ? formatBankIdentifier(value, widget.locale) : value.trim();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: ParadiseTypography.label(context.paradisePalette),
            ),
          ),
          Expanded(
            // A complete Sheba is long: scale it down to one
            // line instead of wrapping mid-number.
            child: isNumber && shown.isNotEmpty
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      shown,
                      style: ParadiseTypography.body(context.paradisePalette),
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.left,
                      maxLines: 1,
                      softWrap: false,
                    ),
                  )
                : Text(
                    shown.isEmpty ? '··· ثبت نشده' : shown,
                    style: ParadiseTypography.body(context.paradisePalette),
                    textAlign: TextAlign.left,
                  ),
          ),
          if (shown.isNotEmpty)
            ParadiseIconButton(
              icon: Icons.copy_outlined,
              tooltip: 'کپی $label',
              onPressed: () => _copyValue(label, value, isNumber: isNumber),
            ),
        ],
      ),
    );
  }

  /// Edit sheet for the account details (old R-068, R-072): holder
  /// name, bank name, card number, account number and Sheba. The
  /// balance is never editable — only bank SMS move it (old R-069).
  /// Saving writes through LedgerStore.updateAccount and enqueues
  /// the account for sync (holder name and, since R-353, the full
  /// numbers sync to the owner's other device).
  Future<void> _editAccount() async {
    final holderController = TextEditingController(text: _account.holderName);
    final bankController = TextEditingController(text: _account.bankName);
    final cardController = TextEditingController(text: _account.cardNumber);
    final accountController =
        TextEditingController(text: _account.accountNumber);
    final ibanController = TextEditingController(text: _account.iban);
    String? error;
    bool dirty() =>
        holderController.text != _account.holderName ||
        bankController.text != _account.bankName ||
        cardController.text != _account.cardNumber ||
        accountController.text != _account.accountNumber ||
        ibanController.text != _account.iban;
    final saved = await showParadiseSheet<bool>(
      context: context,
      title: 'ویرایش مشخصات حساب',
      isDismissible: false,
      enableDrag: false,
      child: StatefulBuilder(
        builder: (context, setSheetState) => ParadiseDirtyGuard(
          controllers: [
            holderController,
            bankController,
            cardController,
            accountController,
            ibanController,
          ],
          resultOnDiscard: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ParadiseTextField(
                controller: holderController,
                label: 'نام صاحب حساب',
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseTextField(
                controller: bankController,
                label: 'نام بانک',
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseTextField(
                controller: cardController,
                label: 'شماره کارت',
                hint: '۱۶ رقم',
                keyboardType: TextInputType.number,
                normalizeDigits: true,
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseTextField(
                controller: accountController,
                label: 'شماره حساب',
                keyboardType: TextInputType.number,
                normalizeDigits: true,
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              // Sheba is Latin letters + digits, so the field itself
              // is LTR even though its label is Persian.
              Directionality(
                textDirection: TextDirection.ltr,
                child: ParadiseTextField(
                  controller: ibanController,
                  label: 'شبا (IBAN)',
                  hint: 'IR...',
                ),
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              Text(
                'موجودی فقط از راه پیامک بانکی تغییر می‌کند و اینجا قابل ویرایش نیست.',
                style: ParadiseTypography.caption(context.paradisePalette),
              ),
              if (error != null) ...[
                const SizedBox(height: ParadiseSpacing.sm),
                Text(
                  error!,
                  style: ParadiseTypography.caption(context.paradisePalette)
                      .copyWith(color: context.paradisePalette.danger),
                ),
              ],
              const SizedBox(height: ParadiseSpacing.lg),
              ParadiseButton(
                label: 'ذخیره',
                icon: Icons.check,
                fullWidth: true,
                onPressed: () {
                  // Validate inside the sheet (audit F-20).
                  final card =
                      cardController.text.replaceAll(RegExp(r'\D'), '');
                  final iban =
                      ibanController.text.replaceAll(RegExp(r'\s'), '');
                  if (bankController.text.trim().isEmpty) {
                    setSheetState(() => error = 'نام بانک را وارد کنید.');
                    return;
                  }
                  if (card.isNotEmpty && card.length != 16) {
                    setSheetState(() => error = 'شماره کارت باید ۱۶ رقم باشد.');
                    return;
                  }
                  if (iban.isNotEmpty &&
                      !RegExp(r'^IR\d{24}$', caseSensitive: false)
                          .hasMatch(iban)) {
                    setSheetState(() => error =
                        'شماره شبا معتبر نیست؛ باید با IR و ۲۴ رقم باشد.');
                    return;
                  }
                  Navigator.of(context).pop(true);
                },
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseTextButton(
                label: 'انصراف',
                onPressed: () => popGuardedForm<bool>(
                  context,
                  dirty: dirty(),
                  result: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (saved != true || !mounted) return;
    final store = widget.ledgerStore ?? LedgerStore(backend: JsonStore());
    final updated = _account.copyWith(
      holderName: holderController.text.trim(),
      bankName: bankController.text.trim(),
      cardNumber: cardController.text.replaceAll(RegExp(r'\D'), ''),
      accountNumber: accountController.text.replaceAll(RegExp(r'\D'), ''),
      iban: ibanController.text.replaceAll(RegExp(r'\s'), ''),
      updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    final ok = await store.updateAccount(updated);
    if (!ok && mounted) {
      showParadiseSnackBar(
        context,
        'ذخیرهٔ مشخصات ناموفق بود.',
        isError: true,
      );
      return;
    }
    // Enqueue for sync (old R-068/R-072, R-353): the holder name
    // and the full card/account/Sheba numbers reach the owner's
    // other device.
    try {
      PersistentOutbox.instance.upsert(bankAccountOutboxEntry(updated));
      SyncUploadScheduler.instanceOrNull?.notifyLocalChange();
    } catch (_) {
      // The edit is saved locally; the next re-scan re-enqueues it.
    }
    if (!mounted) return;
    setState(() => _account = updated);
  }

  String _kindLabel(String kind) {
    switch (kind) {
      case 'opening':
        return 'موجودی اولیه';
      case 'adjustment':
        return 'اصلاحیه';
      case 'transaction':
      default:
        return 'تراکنش';
    }
  }

  (IconData, ParadiseTileTone) _kindIcon(String kind) {
    switch (kind) {
      case 'opening':
        return (Icons.flag_outlined, ParadiseTileTone.gold);
      case 'adjustment':
        return (Icons.tune, ParadiseTileTone.info);
      case 'transaction':
      default:
        return (Icons.receipt_long_outlined, ParadiseTileTone.primary);
    }
  }

  @override
  Widget build(BuildContext context) {
    final locale = widget.locale;
    final isFa = isFaLocale(locale);
    return Directionality(
      textDirection: isFa ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        appBar: ParadiseAppBar(
          title: 'سابقه حساب',
          subtitle: _account.bankName.isEmpty
              ? null
              : bankDisplayName(_account.bankName, locale),
          actions: [
            // Edit the account details (old R-068).
            ParadiseIconButton(
              icon: Icons.edit_outlined,
              tooltip: 'ویرایش مشخصات',
              onPressed: _editAccount,
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: _loading
                // Skeleton mirroring the real layout (header card
                // + rows) instead of flashing the empty state
                // while the history loads.
                ? ListView(
                    padding: const EdgeInsets.all(
                      ParadiseSpacing.pagePadding,
                    ),
                    children: const [
                      ParadiseSkeletonHero(),
                      SizedBox(height: ParadiseSpacing.cardGap),
                      ParadiseSkeletonList(itemCount: 4),
                    ],
                  )
                : _loadError != null && _documents.isEmpty
                    ? SingleChildScrollView(
                        child: Padding(
                          padding: const EdgeInsets.all(
                            ParadiseSpacing.pagePadding,
                          ),
                          child: ParadiseErrorState(
                            message: _loadError!,
                            onRetry: _load,
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scroll,
                        padding:
                            const EdgeInsets.all(ParadiseSpacing.pagePadding),
                        // 3 fixed rows (identity header, details
                        // card, section header) + the revealed
                        // documents + a loading-more row while more
                        // steps remain (R-336 gradual reveal).
                        itemCount: 3 +
                            _visibleCount.clamp(0, _documents.length) +
                            (_visibleCount < _documents.length ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            // Account identity header: which account this
                            // history belongs to, and its current balance.
                            // A flat Paradise card with an accent icon
                            // tile, and a heavy 24 px balance. The
                            // balance is stored in Rial and displayed in
                            // Toman via formatTomanWithUnit.
                            return ParadiseStaggeredEntrance(
                              index: 0,
                              child: Padding(
                                padding: const EdgeInsets.only(
                                  bottom: ParadiseSpacing.cardGap,
                                ),
                                child: ParadiseCard(
                                  child: Row(
                                    children: [
                                      // The shared tile motif
                                      // (rounded square, not a
                                      // circle) opens the header.
                                      const ParadiseIconTile(
                                        icon: Icons.account_balance,
                                        size: 44,
                                      ),
                                      const SizedBox(width: ParadiseSpacing.md),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              _account.bankName.isEmpty
                                                  ? '··· ثبت نشده'
                                                  : bankDisplayName(
                                                      _account.bankName,
                                                      locale,
                                                    ),
                                              style:
                                                  ParadiseTypography.cardTitle(
                                                      context.paradisePalette),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            const SizedBox(
                                              height: ParadiseSpacing.hairline,
                                            ),
                                            Text(
                                              (_account.cardNumber.isNotEmpty
                                                          ? _account.cardNumber
                                                          : _account
                                                              .accountNumber)
                                                      .isEmpty
                                                  ? '··· ثبت نشده'
                                                  : formatBankIdentifier(
                                                      _account.cardNumber
                                                              .isNotEmpty
                                                          ? _account.cardNumber
                                                          : _account
                                                              .accountNumber,
                                                      locale,
                                                    ),
                                              style: ParadiseTypography.caption(
                                                  context.paradisePalette),
                                              maxLines: 2,
                                              textDirection: TextDirection.ltr,
                                              textAlign: TextAlign.left,
                                            ),
                                          ],
                                        ),
                                      ),
                                      // Flexible + FittedBox: a large
                                      // balance scales down instead of
                                      // squeezing the account identity out
                                      // of the row.
                                      Flexible(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.end,
                                          children: [
                                            Text(
                                              'موجودی فعلی',
                                              style: ParadiseTypography.caption(
                                                  context.paradisePalette),
                                            ),
                                            const SizedBox(
                                              height: ParadiseSpacing.hairline,
                                            ),
                                            FittedBox(
                                              fit: BoxFit.scaleDown,
                                              alignment: AlignmentDirectional
                                                  .centerEnd,
                                              child: ParadiseBalanceText(
                                                amountRial:
                                                    _account.balanceRial,
                                                style: ParadiseTypography
                                                    .balanceLarge(
                                                  context.paradisePalette,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }
                          if (index == 1) {
                            // Account details (old R-071, R-072, R-074):
                            // holder name, card, account and Sheba,
                            // grouped in fours at one size, each with a
                            // copy button. The balance is never shown
                            // here as editable — it lives in the header.
                            return ParadiseStaggeredEntrance(
                              index: 1,
                              child: Padding(
                                padding: const EdgeInsets.only(
                                  bottom: ParadiseSpacing.cardGap,
                                ),
                                child: ParadiseCard(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'مشخصات حساب',
                                        style: ParadiseTypography.cardTitle(
                                          context.paradisePalette,
                                        ),
                                      ),
                                      const SizedBox(
                                          height: ParadiseSpacing.sm),
                                      _detailRow(
                                        'نام صاحب حساب',
                                        _account.holderName,
                                        isNumber: false,
                                      ),
                                      const Divider(height: 1),
                                      _detailRow(
                                        'شماره کارت',
                                        _account.cardNumber,
                                      ),
                                      const Divider(height: 1),
                                      _detailRow(
                                        'شماره حساب',
                                        _account.accountNumber,
                                      ),
                                      const Divider(height: 1),
                                      _detailRow('شبا', _account.iban),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }
                          if (index == 2) {
                            return _documents.isEmpty
                                ? const Padding(
                                    padding: EdgeInsets.symmetric(
                                      vertical: ParadiseSpacing.lg,
                                    ),
                                    child: ParadiseEmptyState(
                                      icon: Icons.receipt_long,
                                      title:
                                          'هنوز سابقه‌ای برای این حساب ثبت نشده است',
                                      message:
                                          'با رسیدن پیامک بانکی، تراکنش‌ها همین‌جا نمایش داده می‌شوند.',
                                    ),
                                  )
                                : const Padding(
                                    padding: EdgeInsets.only(
                                      bottom: ParadiseSpacing.sm,
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: ParadiseSectionHeader(
                                            title: 'تراکنش‌ها',
                                          ),
                                        ),
                                        // The ONE connection light (R-336):
                                        // no text — the same dot the
                                        // Assets page carries.
                                        ParadiseConnectivityDot(),
                                      ],
                                    ),
                                  );
                          }
                          // The gradual-reveal footer (R-336): a
                          // quiet "more is coming" mark that the
                          // scroll trigger has already extended the
                          // list below — it disappears when the
                          // last step is revealed.
                          if (index ==
                              3 + _visibleCount.clamp(0, _documents.length)) {
                            return const Padding(
                              padding: EdgeInsets.symmetric(
                                vertical: ParadiseSpacing.lg,
                              ),
                              child: Center(
                                child: SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.4,
                                  ),
                                ),
                              ),
                            );
                          }
                          final doc = _documents[index - 3];
                          // One document row: a Paradise card with a
                          // neutral icon tile. Opening, transaction and
                          // adjustment documents are told apart by icon,
                          // label and the signed amount — never by a
                          // coloured avatar, so the kind never depends
                          // on colour. The row title is the
                          // transaction's own description when one
                          // exists; the date keeps the subtitle line,
                          // and the kind label moves to the detail
                          // lines when they would otherwise be empty.
                          // R-270: the stored description may be
                          // a legacy English key; it is mapped to
                          // Persian at display time, never rewritten
                          // in storage. The kind label is the
                          // fallback when there is no description.
                          final kind = _kindLabel(doc.kind);
                          final title = displayTransactionTitle(
                            doc.description,
                            kind: doc.kind,
                          );
                          final subtitle = _formatDate(doc.createdAtMillis);
                          // R-088: the stated balance and the reason
                          // share the detail lines (two lines at most):
                          // the reason is stored exactly as typed, so
                          // it is shown verbatim, never reformatted.
                          // The stated balance is stored in Rial and
                          // displayed in Toman via formatTomanWithUnit.
                          final detailLines = <String>[];
                          if (doc.statedBalanceRial != null) {
                            detailLines.add(
                              // P-6: a non-breaking space glues
                              // "تومان" to its number, so the
                              // unit never strands alone on the
                              // next line.
                              'موجودی اعلامی بانک: '
                              '${formatToman(doc.statedBalanceRial!)} تومان',
                            );
                          }
                          if (doc.reason.isNotEmpty) {
                            detailLines.add('دلیل: ${doc.reason}');
                          }
                          if (doc.description.trim().isNotEmpty &&
                              detailLines.isEmpty) {
                            detailLines.add(kind);
                          }
                          final subtitleDetail = detailLines.isEmpty
                              ? null
                              : detailLines.join('\n');
                          return ParadiseStaggeredEntrance(
                            // Capped so a long list never waits
                            // seconds for a row scrolled into
                            // view to appear.
                            index: index % 8,
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                // At 320 px the 110 px amount slot left
                                // only 82 px for the text column, so the
                                // title ellipsized and the date wrapped
                                // to two lines. On a narrow card the slot
                                // drops to 92 px (the amount scales down
                                // inside it through its FittedBox and
                                // stays fully visible).
                                final amountMaxWidth =
                                    constraints.maxWidth < 340 ? 92.0 : 110.0;
                                return Padding(
                                  padding: const EdgeInsets.only(
                                    bottom: ParadiseSpacing.cardGap,
                                  ),
                                  child: ParadiseCard(
                                    padding: EdgeInsets.zero,
                                    child: Padding(
                                      padding: const EdgeInsets.all(
                                        ParadiseSpacing.md,
                                      ),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          // Kind tile: rounded square
                                          // in the kind's tone — same
                                          // motif as every list row.
                                          ParadiseIconTile(
                                            icon: _kindIcon(doc.kind).$1,
                                            tone: _kindIcon(doc.kind).$2,
                                          ),
                                          const SizedBox(
                                              width: ParadiseSpacing.md),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  title,
                                                  style: ParadiseTypography
                                                      .cardTitle(context
                                                          .paradisePalette),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  textDirection:
                                                      TextDirection.rtl,
                                                ),
                                                const SizedBox(
                                                  height:
                                                      ParadiseSpacing.hairline,
                                                ),
                                                Text(
                                                  subtitle,
                                                  style: ParadiseTypography
                                                      .caption(context
                                                          .paradisePalette),
                                                ),
                                                if (subtitleDetail != null) ...[
                                                  const SizedBox(
                                                    height: ParadiseSpacing
                                                        .hairline,
                                                  ),
                                                  Text(
                                                    subtitleDetail,
                                                    style: ParadiseTypography
                                                        .caption(context
                                                            .paradisePalette),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                          const SizedBox(
                                              width: ParadiseSpacing.sm),
                                          ConstrainedBox(
                                            constraints: BoxConstraints(
                                              maxWidth: amountMaxWidth,
                                            ),
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.end,
                                              children: [
                                                FittedBox(
                                                  fit: BoxFit.scaleDown,
                                                  alignment:
                                                      AlignmentDirectional
                                                          .centerEnd,
                                                  // Signed Toman amount
                                                  // (ParadiseMoneyText
                                                  // converts Rial to
                                                  // Toman internally):
                                                  // explicit +/- sign, so
                                                  // direction never depends
                                                  // on colour alone; green
                                                  // for money in, red for
                                                  // money out.
                                                  child: ParadiseMoneyText(
                                                    amountRial: doc.amountRial,
                                                  ),
                                                ),
                                                if (doc.source == 'manual') ...[
                                                  const SizedBox(
                                                    height: ParadiseSpacing
                                                        .hairline,
                                                  ),
                                                  Text(
                                                    'دستی',
                                                    style: ParadiseTypography
                                                        .caption(context
                                                            .paradisePalette),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          );
                        },
                      ),
          ),
        ),
      ),
    );
  }
}
