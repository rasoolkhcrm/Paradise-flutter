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
//   or any Locket design-system widget. Persian RTL, Dastkhat font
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

import '../accounting/accounting_models.dart';
import '../accounting/ledger_store.dart';
import '../accounting/shared_preferences_store.dart';
import '../sms/bank_detector.dart' hide isFaLocale;
import '../ui/paradise_format.dart';
import '../ui/paradise_theme.dart';
import '../ui/widgets/paradise_widgets.dart';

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

  @override
  void initState() {
    super.initState();
    _load();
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
        });
      }
    } catch (_) {
      // Corrupt stored data throws; an empty history would hide
      // real transactions.
      if (mounted) {
        setState(() {
          _loadError = 'خطا در خواندن اطلاعات ذخیره‌شده';
        });
      }
    }
  }

  String _formatDate(int millis) {
    return formatDateTimeMillis(millis, widget.locale);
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

  IconData _kindIcon(String kind) {
    switch (kind) {
      case 'opening':
        return Icons.flag_outlined;
      case 'adjustment':
        return Icons.tune;
      case 'transaction':
      default:
        return Icons.receipt_long_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final locale = widget.locale;
    final isFa = isFaLocale(locale);
    return Directionality(
      textDirection: isFa ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(title: const Text('سابقه حساب'), centerTitle: true),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: _documents.isEmpty
                ? SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_loadError != null) ...[
                          Padding(
                            padding: const EdgeInsets.all(
                              ParadiseSpacing.pagePadding,
                            ),
                            child: ParadiseBanner(message: _loadError!),
                          ),
                        ],
                        const ParadiseEmptyState(
                          icon: Icons.receipt_long,
                          title: 'هنوز سابقه‌ای برای این حساب ثبت نشده است',
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
                    itemCount: _documents.length + 1,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        // Account identity header: which account this
                        // history belongs to, and its current balance.
                        // A flat Paradise card with an accent icon
                        // tile, and a heavy 24 px balance. The
                        // balance is stored in Rial and displayed in
                        // Toman via formatTomanWithUnit.
                        return Padding(
                          padding: const EdgeInsets.only(
                            bottom: ParadiseSpacing.cardGap,
                          ),
                          child: ParadiseCard(
                            child: Row(
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: const BoxDecoration(
                                    color: ParadiseColors.primarySoft,
                                    shape: BoxShape.circle,
                                  ),
                                  alignment: Alignment.center,
                                  child: const Icon(
                                    Icons.account_balance,
                                    color: ParadiseColors.primary,
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(width: ParadiseSpacing.md),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        widget.account.bankName.isEmpty
                                            ? '··· ثبت نشده'
                                            : bankDisplayName(
                                                widget.account.bankName,
                                                locale,
                                              ),
                                        style: ParadiseTypography.cardTitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      const SizedBox(
                                        height: ParadiseSpacing.hairline,
                                      ),
                                      Text(
                                        widget.account.cardNumber.isEmpty
                                            ? '··· ثبت نشده'
                                            : maskNumber(
                                                widget.account.cardNumber,
                                                locale,
                                              ),
                                        style: ParadiseTypography.caption,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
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
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      const Text(
                                        'موجودی فعلی',
                                        style: ParadiseTypography.caption,
                                      ),
                                      const SizedBox(
                                        height: ParadiseSpacing.hairline,
                                      ),
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        alignment:
                                            AlignmentDirectional.centerEnd,
                                        child: Text(
                                          formatTomanWithUnit(
                                            widget.account.balanceRial,
                                          ),
                                          style:
                                              ParadiseTypography.balanceLarge,
                                          maxLines: 1,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }
                      final doc = _documents[index - 1];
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
                      final description = doc.description.trim();
                      final kind = _kindLabel(doc.kind);
                      final title = description.isEmpty ? kind : description;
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
                          'موجودی اعلامی بانک: '
                          '${formatTomanWithUnit(doc.statedBalanceRial!)}',
                        );
                      }
                      if (doc.reason.isNotEmpty) {
                        detailLines.add('دلیل: ${doc.reason}');
                      }
                      if (description.isNotEmpty && detailLines.isEmpty) {
                        detailLines.add(kind);
                      }
                      final subtitleDetail = detailLines.isEmpty
                          ? null
                          : detailLines.join('\n');
                      return LayoutBuilder(
                        builder: (context, constraints) {
                          // At 320 px the 110 px amount slot left
                          // only 82 px for the text column, so the
                          // title ellipsized and the date wrapped
                          // to two lines. On a narrow card the slot
                          // drops to 92 px (the amount scales down
                          // inside it through its FittedBox and
                          // stays fully visible).
                          final amountMaxWidth = constraints.maxWidth < 340
                              ? 92.0
                              : 110.0;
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
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      width: 40,
                                      height: 40,
                                      decoration: const BoxDecoration(
                                        color: ParadiseColors.primarySoft,
                                        shape: BoxShape.circle,
                                      ),
                                      alignment: Alignment.center,
                                      child: Icon(
                                        _kindIcon(doc.kind),
                                        color: ParadiseColors.primary,
                                        size: 20,
                                      ),
                                    ),
                                    const SizedBox(width: ParadiseSpacing.md),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            title,
                                            style: ParadiseTypography.cardTitle,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          const SizedBox(
                                            height: ParadiseSpacing.hairline,
                                          ),
                                          Text(
                                            subtitle,
                                            style: ParadiseTypography.caption,
                                          ),
                                          if (subtitleDetail != null) ...[
                                            const SizedBox(
                                              height: ParadiseSpacing.hairline,
                                            ),
                                            Text(
                                              subtitleDetail,
                                              style: ParadiseTypography.caption,
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: ParadiseSpacing.sm),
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
                                                AlignmentDirectional.centerEnd,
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
                                              height: ParadiseSpacing.hairline,
                                            ),
                                            const Text(
                                              'دستی',
                                              style: ParadiseTypography.caption,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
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
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}
