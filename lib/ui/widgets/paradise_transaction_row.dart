import 'package:flutter/material.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/transaction_titles.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';
import 'package:paradise/ui/widgets/paradise_money_text.dart';

// Paradise transaction row: direction icon, title, Jalali date
// subtitle, detail lines (bank + account, reason / waiting-for
// reason), and the signed amount trailing. Direction and kind are
// told apart by icon and text, never by colour alone.

/// One transaction row.
class ParadiseTransactionRow extends StatelessWidget {
  const ParadiseTransactionRow({
    super.key,
    required this.doc,
    required this.accountLabel,
    required this.locale,
    this.onTap,
    this.bankGradient,
    this.isNew = false,
  });

  final LedgerDocument doc;
  final String accountLabel;
  final String locale;
  final VoidCallback? onTap;

  /// The account's per-bank brand gradient (R-247): when given,
  /// the leading circle carries the bank's own colours, so the
  /// bank is obvious at a glance. Null keeps the plain
  /// primary-coloured circle (the Dashboard and Bank Accounts
  /// rows).
  final (Color, Color)? bankGradient;

  /// A NEW transaction (R-247): still waiting for a reason, so it
  /// gets a "جدید" mark next to its title. False by default.
  final bool isNew;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final incoming = doc.amountRial >= 0;
    // R-270: the stored description may be a legacy English key
    // ('Bank SMS', 'Adjustment to stated bank balance', ...); it
    // is mapped to Persian at display time, never rewritten in
    // storage. The title is explicitly RTL so a long Persian
    // title ellipsizes at the correct (left) end.
    final title = displayTransactionTitle(doc.description, kind: doc.kind);
    final detailLines = <String>[];
    if (accountLabel.isNotEmpty) {
      detailLines.add(accountLabel);
    }
    final reason = doc.reason.trim();
    if (reason.isNotEmpty) {
      detailLines.add('دلیل: $reason');
    } else if (!doc.isOwnTransfer && !doc.rejected) {
      // M-3 (screenshot review V2): a rejected transaction is no
      // longer waiting for a reason — showing both "در انتظار دلیل"
      // and "رد شده" contradicts itself. Only the rejected state
      // shows below.
      detailLines.add('در انتظار دلیل');
    }
    // Classification links (old R-128, R-154) and rejection
    // (old R-179) are visible on the row.
    if (doc.dealId.isNotEmpty) {
      detailLines.add('متصل به معامله');
    }
    if (doc.dueId.isNotEmpty) {
      detailLines.add('متصل به تعهد');
    }
    if (doc.rejected) {
      detailLines.add('رد شده');
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final amountMaxWidth = constraints.maxWidth < 340 ? 92.0 : 110.0;
        return Padding(
          padding: const EdgeInsets.only(bottom: ParadiseSpacing.cardGap),
          child: ParadiseCard(
            padding: EdgeInsets.zero,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(ParadiseSpacing.md),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: bankGradient == null ? palette.primarySoft : null,
                      gradient: bankGradient == null
                          ? null
                          : LinearGradient(
                              colors: [bankGradient!.$1, bankGradient!.$2],
                              begin: Alignment.topRight,
                              end: Alignment.bottomLeft,
                            ),
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      incoming ? Icons.arrow_downward : Icons.arrow_upward,
                      color:
                          bankGradient == null ? palette.primary : Colors.white,
                      size: ParadiseIconSizes.md,
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                title,
                                style: ParadiseTypography.cardTitle(palette),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textDirection: TextDirection.rtl,
                              ),
                            ),
                            if (isNew) ...[
                              const SizedBox(width: ParadiseSpacing.sm),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: ParadiseSpacing.sm,
                                  vertical: ParadiseSpacing.xs,
                                ),
                                decoration: BoxDecoration(
                                  color: palette.primarySoft,
                                  borderRadius: BorderRadius.circular(
                                    ParadiseRadii.full,
                                  ),
                                ),
                                child: Text(
                                  'جدید',
                                  style: ParadiseTypography.label(
                                    palette,
                                  ).copyWith(color: palette.primary),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: ParadiseSpacing.hairline),
                        Text(
                          formatDateTimeMillis(
                            doc.smsDateMillis ?? doc.createdAtMillis,
                            locale,
                          ),
                          style: ParadiseTypography.caption(palette),
                        ),
                        if (detailLines.isNotEmpty) ...[
                          const SizedBox(height: ParadiseSpacing.hairline),
                          Text(
                            detailLines.join('\n'),
                            style: ParadiseTypography.caption(palette),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.sm),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: amountMaxWidth),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerEnd,
                          child: ParadiseMoneyText(
                            amountRial: doc.amountRial,
                          ),
                        ),
                        // P-4 (screenshot review V2): the amount
                        // carries its unit — a bare number in a row
                        // reads as unit-less. The unit sits under
                        // the amount as a caption so the figure
                        // itself keeps its full size.
                        Text(
                          'تومان',
                          style: ParadiseTypography.caption(palette),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (doc.source == 'manual') ...[
                          const SizedBox(height: ParadiseSpacing.hairline),
                          Text(
                            'دستی',
                            style: ParadiseTypography.caption(palette),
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
  }
}
