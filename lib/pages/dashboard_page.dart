// Dashboard (old R-030, R-174, R-196, R-203, R-204, R-167).
//
// One summary screen: estimated total wealth in Toman (hero card,
// the ONLY brand-gradient card on the page — old R-204), per-account
// bank balances and their total, the latest deposit and withdrawal,
// an assets summary, recent activity, a "needs action" card and a
// "My reminders" card (old R-167). No asset-value trend chart
// (old R-203: removed entirely).
//
// Data comes from the local ledger (bank accounts + SMS documents)
// and the Phase 5 store (properties, deals, obligations, assets,
// reminders). Everything is local-first; the page works offline.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/phase5_helpers.dart';

/// Dashboard tab of the home shell. [onOpenTab] switches the shell's
/// bottom-navigation tab (for example the needs-action card opens
/// Obligations); [onOpenBankAccounts] opens the bank accounts page.
class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    required this.store,
    required this.onOpenTab,
    required this.onOpenBankAccounts,
  });

  final Phase5Store store;
  final void Function(int tabIndex) onOpenTab;
  final VoidCallback onOpenBankAccounts;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  final _ledger = LedgerStore(backend: JsonStore());
  List<BankAccount> _accounts = [];
  List<LedgerDocument> _documents = [];
  List<PropertyFile> _properties = [];
  List<Deal> _deals = [];
  List<Obligation> _obligations = [];
  List<PersonalAsset> _assets = [];
  List<Reminder> _reminders = [];
  int _pendingReasons = 0;
  TgjuPrices? _prices;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final accounts = await _ledger.loadAccounts();
    final documents = await _ledger.loadDocuments();
    final properties = await widget.store.loadProperties();
    final deals = await widget.store.loadDeals();
    final obligations = await widget.store.loadObligations();
    final assets = await widget.store.loadAssets();
    final reminders = await widget.store.loadReminders();
    final pending = await _ledger.pendingReasonDocuments();
    if (!mounted) return;
    setState(() {
      _accounts = accounts;
      _documents = documents;
      _properties = properties;
      _deals = deals;
      _obligations = obligations;
      _assets = assets;
      _reminders = reminders;
      _pendingReasons = pending.length;
      _loading = false;
    });
    // Due-date bell (old R-104, D-032): dues coming up notify once
    // per obligation per day, and the bell below shows the count.
    // Fire-and-forget on purpose: a notification problem must never
    // block the dashboard.
    unawaited(DueAlertService.instance.checkAndNotify(obligations));
    // Live TGJU prices are best-effort (old R-036, R-067): when the
    // fetch fails the dashboard keeps the purchase-price values.
    final prices = await fetchTgjuPrices();
    if (prices != null) {
      await recordPriceHistory(prices);
    }
    if (mounted && prices != null) {
      setState(() => _prices = prices);
    }
  }

  int get _bankTotalRial =>
      _accounts.fold(0, (sum, a) => sum + a.balanceRial);

  int get _assetsTotalRial {
    var total = 0;
    for (final asset in _assets) {
      total += asset.currentValueRial(_prices?.priceRialFor(asset.rateKey)) ??
          asset.purchaseValueRial() ??
          0;
    }
    return total;
  }

  int get _totalWealthRial => _bankTotalRial + _assetsTotalRial;

  List<LedgerDocument> get _transactions {
    final docs = _documents.where((d) => d.kind == 'transaction').toList();
    docs.sort((a, b) => (b.smsDateMillis ?? b.createdAtMillis)
        .compareTo(a.smsDateMillis ?? a.createdAtMillis));
    return docs;
  }

  List<String> get _needsAction {
    final items = <String>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_pendingReasons > 0) {
      items.add(
        '${toFaDigits('$_pendingReasons')} تراکنش بانکی در انتظار ثبت دلیل است.',
      );
    }
    final overdue =
        _obligations.where((o) => !o.isSettled && o.dueDateMillis < now).length;
    if (overdue > 0) {
      items.add('${toFaDigits('$overdue')} تعهد سررسیدگذشته دارید.');
    }
    final dueSoon = _obligations
        .where((o) => !o.isSettled && o.dueWithin(7, now) && o.dueDateMillis >= now)
        .length;
    if (dueSoon > 0) {
      items.add('${toFaDigits('$dueSoon')} تعهد در ۷ روز آینده سررسید می‌شود.');
    }
    final dueReminders = _reminders
        .where((r) => !r.done && r.dueDateMillis <= now)
        .length;
    if (dueReminders > 0) {
      items.add('${toFaDigits('$dueReminders')} یادآوری سررسیده دارید.');
    }
    final incompleteDeals =
        _deals.where((d) => d.status == 'active').length;
    if (incompleteDeals > 0) {
      items.add(
        '${toFaDigits('$incompleteDeals')} معاملهٔ ناتمام دارید.',
      );
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: ParadiseSkeletonList());
    }
    final txs = _transactions;
    final latestIn = txs.where((d) => d.amountRial > 0).firstOrNull;
    final latestOut = txs.where((d) => d.amountRial < 0).firstOrNull;
    final needsAction = _needsAction;
    final dueCount = dueAlertCandidates(
      _obligations,
      DateTime.now().millisecondsSinceEpoch,
    ).length;
    final upcomingReminders =
        _reminders.where((r) => !r.done).toList()
          ..sort((a, b) => a.dueDateMillis.compareTo(b.dueDateMillis));
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        children: [
          // Bell (old R-104, old R-154, D-032): dues coming up.
          // The badge counts obligations needing an alert (cheques
          // 3 days, others 7 days, overdue always). Tapping opens
          // the Obligations tab.
          Row(
            children: [
              Text(
                'داشبورد',
                style: ParadiseTypography.title(context.paradisePalette),
              ),
              const Spacer(),
              Stack(
                clipBehavior: Clip.none,
                children: [
                  IconButton(
                    icon: Icon(
                      dueCount > 0
                          ? Icons.notifications
                          : Icons.notifications_outlined,
                    ),
                    tooltip: 'سررسیدها',
                    onPressed: () => widget.onOpenTab(3),
                  ),
                  if (dueCount > 0)
                    Positioned(
                      top: 2,
                      left: 2,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: Colors.red,
                          shape: BoxShape.circle,
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 18,
                          minHeight: 18,
                        ),
                        child: Text(
                          toFaDigits('$dueCount'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          // Hero: estimated total wealth (old R-196, R-204). The only
          // brand-gradient card on the page.
          Container(
            padding: const EdgeInsets.all(ParadiseSpacing.lg),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [ParadiseColors.heroFrom, ParadiseColors.heroTo],
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
              ),
              borderRadius: BorderRadius.all(
                Radius.circular(ParadiseRadii.card),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'مجموع دارایی (تخمینی)',
                  style: TextStyle(color: Colors.white70, fontSize: 14),
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                Text(
                  formatTomanWithUnit(_totalWealthRial),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: ParadiseSpacing.md),
                Row(
                  children: [
                    _heroChip(
                      'بانک‌ها',
                      formatTomanWithUnit(_bankTotalRial),
                    ),
                    const SizedBox(width: ParadiseSpacing.sm),
                    _heroChip(
                      'دارایی‌های شخصی',
                      formatTomanWithUnit(_assetsTotalRial),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: ParadiseSpacing.cardGap),
          // Quick-access actions (old R-174): new deal, new file,
          // scan SMS. New deal opens the Deals page; new file opens
          // the Properties tab; scanning SMS opens the Bank Accounts
          // page, which re-scans the inbox on open.
          const ParadiseSectionHeader(title: 'دسترسی سریع'),
          const SizedBox(height: ParadiseSpacing.sm),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.handshake_outlined),
                  label: const Text('معامله جدید'),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => DealsPage(store: widget.store),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: ParadiseSpacing.sm),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.folder_outlined),
                  label: const Text('فایل جدید'),
                  onPressed: () => widget.onOpenTab(2),
                ),
              ),
              const SizedBox(width: ParadiseSpacing.sm),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.sms_outlined),
                  label: const Text('اسکن پیامک'),
                  onPressed: widget.onOpenBankAccounts,
                ),
              ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.cardGap),
          if (needsAction.isNotEmpty) ...[
            const ParadiseSectionHeader(title: 'نیاز به اقدام'),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final item in needsAction)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.warning_amber_outlined,
                            color: context.paradisePalette.warning,
                            size: 18,
                          ),
                          const SizedBox(width: ParadiseSpacing.sm),
                          Expanded(child: Text(item)),
                        ],
                      ),
                    ),
                  const SizedBox(height: ParadiseSpacing.sm),
                  TextButton(
                    onPressed: () => widget.onOpenTab(3),
                    child: Text('مشاهدهٔ تعهدات'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: ParadiseSpacing.cardGap),
          ],
          const ParadiseSectionHeader(title: 'حساب‌های بانکی'),
          const SizedBox(height: ParadiseSpacing.sm),
          if (_accounts.isEmpty)
            const ParadiseCard(
              child: Text('هنوز حسابی از پیامک بانکی ساخته نشده است.'),
            )
          else
            for (final account in _accounts)
              Padding(
                padding: const EdgeInsets.only(bottom: ParadiseSpacing.sm),
                child: ParadiseCard(
                  onTap: widget.onOpenBankAccounts,
                  child: Row(
                    children: [
                      CircleAvatar(
                        backgroundColor: context.paradisePalette.primarySoft,
                        child: Text(bankAvatarInitial(account.bankName)),
                      ),
                      const SizedBox(width: ParadiseSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              account.bankName,
                              style: ParadiseTypography.cardTitle(context.paradisePalette),
                            ),
                            Text(
                              maskNumber(
                                account.cardNumber.isNotEmpty
                                    ? account.cardNumber
                                    : account.accountNumber,
                                'fa',
                              ),
                              style: ParadiseTypography.caption(context.paradisePalette),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        formatTomanWithUnit(account.balanceRial),
                        style: ParadiseTypography.balanceSmall(context.paradisePalette),
                      ),
                    ],
                  ),
                ),
              ),
          const SizedBox(height: ParadiseSpacing.cardGap),
          const ParadiseSectionHeader(title: 'آخرین تراکنش‌ها'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (latestIn != null)
                  phase5InfoRow(
                    'آخرین واریز',
                    '${formatTomanWithUnit(latestIn.amountRial)} — ${phase5Date(latestIn.smsDateMillis ?? latestIn.createdAtMillis)}',
                  ),
                if (latestOut != null)
                  phase5InfoRow(
                    'آخرین برداشت',
                    '${formatTomanWithUnit(latestOut.amountRial.abs())} — ${phase5Date(latestOut.smsDateMillis ?? latestOut.createdAtMillis)}',
                  ),
                if (latestIn == null && latestOut == null)
                  Text('هنوز تراکنشی ثبت نشده است.'),
              ],
            ),
          ),
          const SizedBox(height: ParadiseSpacing.cardGap),
          const ParadiseSectionHeader(title: 'خلاصهٔ دارایی‌ها'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                phase5InfoRow(
                  'ملک شخصی',
                  toFaDigits('${_assets.where((a) => a.kind == 'other').length} مورد'),
                ),
                phase5InfoRow(
                  'طلا و سکه و ارز',
                  formatTomanWithUnit(_assetsTotalRial),
                ),
                phase5InfoRow(
                  'فایل‌های ملکی',
                  '${toFaDigits('${_properties.length}')} فایل (${toFaDigits('${_properties.where((p) => p.status == 'available').length}')} فعال)',
                ),
                phase5InfoRow(
                  'معامله‌ها',
                  '${toFaDigits('${_deals.length}')} معامله (${toFaDigits('${_deals.where((d) => d.status == 'active').length}')} فعال)',
                ),
                if (_prices != null)
                  Padding(
                    padding: const EdgeInsets.only(top: ParadiseSpacing.sm),
                    child: Text(
                      'قیمت‌های زنده: TGJU — ${phase5Date(_prices!.fetchedAtMillis)}',
                      style: ParadiseTypography.caption(context.paradisePalette),
                    ),
                  )
                else
                  Padding(
                    padding: EdgeInsets.only(top: ParadiseSpacing.sm),
                    child: Text(
                      'قیمت زنده در دسترس نیست؛ ارزش‌ها با قیمت خرید محاسبه شده‌اند.',
                      style: ParadiseTypography.caption(context.paradisePalette),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: ParadiseSpacing.cardGap),
          const ParadiseSectionHeader(title: 'فعالیت‌های اخیر'),
          const SizedBox(height: ParadiseSpacing.sm),
          if (txs.isEmpty)
            const ParadiseCard(child: Text('فعالیت اخیری نیست.'))
          else
            for (final doc in txs.take(5))
              Padding(
                padding: const EdgeInsets.only(bottom: ParadiseSpacing.sm),
                child: ParadiseCard(
                  child: Row(
                    children: [
                      Icon(
                        doc.amountRial > 0
                            ? Icons.arrow_downward
                            : Icons.arrow_upward,
                        color: doc.amountRial > 0
                            ? context.paradisePalette.success
                            : context.paradisePalette.danger,
                      ),
                      const SizedBox(width: ParadiseSpacing.sm),
                      Expanded(
                        child: Text(
                          doc.reason.isNotEmpty
                              ? doc.reason
                              : doc.description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      ParadiseMoneyText(amountRial: doc.amountRial),
                    ],
                  ),
                ),
              ),
          const SizedBox(height: ParadiseSpacing.cardGap),
          // My reminders card (old R-167): create + upcoming list.
          const ParadiseSectionHeader(title: 'یادآوری‌های من'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (upcomingReminders.isEmpty)
                  Text('یادآوری فعالی نیست.')
                else
                  for (final reminder in upcomingReminders.take(5))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Checkbox(
                            value: reminder.done,
                            onChanged: (value) async {
                              await widget.store.upsertReminder(
                                Reminder(
                                  id: reminder.id,
                                  title: reminder.title,
                                  dueDateMillis: reminder.dueDateMillis,
                                  done: value ?? false,
                                  createdAtMillis: reminder.createdAtMillis,
                                ),
                              );
                              await _load();
                            },
                          ),
                          Expanded(child: Text(reminder.title)),
                          Text(
                            phase5Date(reminder.dueDateMillis),
                            style: ParadiseTypography.caption(context.paradisePalette),
                          ),
                        ],
                      ),
                    ),
                const SizedBox(height: ParadiseSpacing.sm),
                TextButton.icon(
                  onPressed: () => _addReminder(context),
                  icon: Icon(Icons.add),
                  label: Text('یادآوری جدید'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _heroChip(String label, String value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(ParadiseSpacing.sm),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.12),
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.small),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
            Text(
              value,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addReminder(BuildContext context) async {
    final titleController = TextEditingController();
    DateTime due = DateTime.now().add(const Duration(days: 1));
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('یادآوری جدید'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              phase5Field(label: 'عنوان', controller: titleController),
              Row(
                children: [
                  Text('سررسید: ${phase5Date(due.millisecondsSinceEpoch)}'),
                  TextButton(
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: due,
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(
                          const Duration(days: 3650),
                        ),
                      );
                      if (picked != null) {
                        setDialogState(() => due = picked);
                      }
                    },
                    child: Text('تغییر'),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text('انصراف'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text('ذخیره'),
            ),
          ],
        ),
      ),
    );
    if (saved == true && titleController.text.trim().isNotEmpty) {
      await widget.store.upsertReminder(
        Reminder(
          id: newPhase5Id('rem'),
          title: titleController.text.trim(),
          dueDateMillis: due.millisecondsSinceEpoch,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await _load();
    }
  }
}
