import 'package:flutter/material.dart';

import 'package:paradise/accounting/ledger_store.dart';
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
  });

  final LedgerDocument doc;
  final String accountLabel;
  final String locale;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final incoming = doc.amountRial >= 0;
    final description = doc.description.trim();
    final title = description.isEmpty ? 'تراکنش' : description;
    final detailLines = <String>[];
    if (accountLabel.isNotEmpty) {
      detailLines.add(accountLabel);
    }
    final reason = doc.reason.trim();
    if (reason.isNotEmpty) {
      detailLines.add('دلیل: $reason');
    } else if (!doc.isOwnTransfer) {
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
                      color: palette.primarySoft,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      incoming ? Icons.arrow_downward : Icons.arrow_upward,
                      color: palette.primary,
                      size: ParadiseIconSizes.md,
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: ParadiseTypography.cardTitle(palette),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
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
