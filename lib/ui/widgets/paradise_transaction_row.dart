import 'package:flutter/material.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/transaction_titles.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';
import 'package:paradise/ui/widgets/paradise_money_text.dart';

// Paradise transaction row (R-332, approved prototype .tx):
// compact row — direction icon in a soft tinted rounded square
// (pink/red tint + up arrow for money out, green tint + down
// arrow for money in; a bank brand gradient square when given),
// title with a small «در انتظار دلیل» badge while pending, a
// bank + Jalali date/time secondary line, and the coloured
// signed amount with its unit below it. Direction is told by
// icon, sign and colour together, never colour alone.
//
// [framed] (default) keeps the standalone look — its own white
// card — for pages not yet migrated. Inside a [ParadiseListGroup]
// pass framed: false: the GROUP is the surface, the row is just a
// padded line between the group's line-soft dividers.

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
    this.framed = true,
    this.shortDate = false,
  });

  final LedgerDocument doc;
  final String accountLabel;
  final String locale;
  final VoidCallback? onTap;

  /// The account's per-bank brand gradient (R-247): when given,
  /// the leading rounded square carries the bank's own colours,
  /// so the bank is obvious at a glance. Null keeps the soft
  /// direction tint (the Dashboard and Bank Accounts rows).
  final (Color, Color)? bankGradient;

  /// A transaction in the canonical pending-reason set
  /// (LedgerStore.pendingReasonDocuments, audit F-19): shows
  /// the «در انتظار دلیل» badge. Callers pass membership of
  /// that derived set; the row never recomputes its own
  /// definition. False by default.
  final bool isNew;

  /// Wrap the row in its own card (the standalone look). Default
  /// true. Pass false inside a [ParadiseListGroup]: the group is
  /// the surface and its hairlines separate the rows.
  final bool framed;

  /// Short secondary date (R-332 Assets): «۱۹ آذر، ۲۰:۵۸» — day,
  /// month and time, no year, so a long bank label can never
  /// push the date off the row. Default keeps the full Jalali
  /// date with year.
  final bool shortDate;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final incoming = doc.amountRial >= 0;
    // R-332 direction mark: money OUT leaves with an up arrow on
    // the danger-soft tint, money IN arrives with a down arrow on
    // the brand-soft tint (prototype .tx .dir).
    final directionIcon =
        incoming ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded;
    // R-270: the stored description may be a legacy English key
    // ('Bank SMS', 'Adjustment to stated bank balance', ...); it
    // is mapped to Persian at display time, never rewritten in
    // storage. The title is explicitly RTL so a long Persian
    // title ellipsizes at the correct (left) end.
    final title = displayTransactionTitle(doc.description, kind: doc.kind);
    final reason = doc.reason.trim();
    // Canonical needs-reason only (audit F-19): the badge shows
    // exactly when the caller marks the row from the derived
    // pending set (LedgerStore.pendingReasonDocuments). The row
    // used to recompute a broader definition — manual,
    // historical and already-linked transactions badged here
    // while no count included them. A rejected transaction
    // never badges either (M-3): only «رد شده» shows below.
    final pending = isNew && !doc.rejected;
    final detailLines = <String>[];
    if (reason.isNotEmpty) {
      detailLines.add('دلیل: $reason');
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
    if (doc.source == 'manual') {
      detailLines.add('دستی');
    }
    // Secondary line: bank + Jalali date/time (prototype
    // "بانک بلو · ۱۹ آذر، ۲۰:۵۸").
    final millis = doc.smsDateMillis ?? doc.createdAtMillis;
    final dateTime = shortDate
        ? _shortDateTime(millis, locale)
        : formatDateTimeMillis(millis, locale);
    final secondary =
        accountLabel.isEmpty ? dateTime : '$accountLabel · $dateTime';
    return LayoutBuilder(
      builder: (context, constraints) {
        final amountMaxWidth = constraints.maxWidth < 340 ? 92.0 : 110.0;
        final content = Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: ParadiseSpacing.md,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: bankGradient == null
                      ? (incoming ? palette.primarySoft : palette.dangerSoft)
                      : null,
                  gradient: bankGradient == null
                      ? null
                      : LinearGradient(
                          colors: [bankGradient!.$1, bankGradient!.$2],
                          begin: Alignment.topRight,
                          end: Alignment.bottomLeft,
                        ),
                  borderRadius: const BorderRadius.all(
                    Radius.circular(ParadiseRadii.control),
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(
                  directionIcon,
                  color: bankGradient == null
                      ? (incoming ? palette.success : palette.danger)
                      : Colors.white,
                  size: 18,
                ),
              ),
              const SizedBox(width: ParadiseSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            style: ParadiseTypography.cardTitle(palette),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textDirection: TextDirection.rtl,
                          ),
                        ),
                        if (pending) ...[
                          const SizedBox(width: 7),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: ParadiseSpacing.sm,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: palette.warningSoft,
                              borderRadius: BorderRadius.circular(
                                ParadiseRadii.full,
                              ),
                            ),
                            child: Text(
                              'در انتظار دلیل',
                              style: ParadiseTypography.label(
                                palette,
                              ).copyWith(
                                color: palette.warning,
                                fontWeight: FontWeight.w700,
                                fontSize: 10.5,
                                height: 1.7,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: ParadiseSpacing.hairline),
                    // Two lines only when the label carries a
                    // complete bank number (R-353): it must never
                    // ellipsize into a partial number. Plain
                    // bank-name labels keep the one-line row.
                    Text(
                      secondary,
                      style: ParadiseTypography.secondary(palette)
                          .copyWith(fontSize: 12),
                      maxLines:
                          RegExp(r'[0-9۰-۹]').hasMatch(accountLabel) ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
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
              const SizedBox(width: ParadiseSpacing.md),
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
                    // The unit sits under the amount (prototype
                    // .tx .amt .u) so the figure keeps its size.
                    Text(
                      'تومان',
                      style: ParadiseTypography.caption(palette)
                          .copyWith(fontSize: 11),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
        // framed (default): the standalone look — its own white card
        // with the list gap. Unframed: a bare padded row for inside
        // a ParadiseListGroup; the group is the surface.
        if (!framed) {
          return ParadisePressScale(
            onTap: onTap,
            child: Material(
              color: Colors.transparent,
              child: InkWell(onTap: onTap, child: content),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: ParadiseSpacing.cardGap),
          child: ParadiseCard(
            padding: EdgeInsets.zero,
            onTap: onTap,
            child: content,
          ),
        );
      },
    );
  }
}

/// «۱۹ آذر، ۲۰:۵۸»: Jalali day + month + local time, Persian
/// digits in fa mode — the prototype row's secondary date.
String _shortDateTime(int millis, String locale) {
  final j = jalaliFromMillis(millis);
  final d = DateTime.fromMillisecondsSinceEpoch(millis);
  final hh = d.hour.toString().padLeft(2, '0');
  final mm = d.minute.toString().padLeft(2, '0');
  final text = '${j.jd} ${jalaliMonthNamesFa[j.jm - 1]}، $hh:$mm';
  return isFaLocale(locale) ? toFaDigits(text) : text;
}
