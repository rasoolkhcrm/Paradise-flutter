import 'package:flutter/material.dart';

import '../../accounting/accounting_models.dart';
import '../../accounting/ledger_store.dart';
import '../paradise_format.dart';
import '../paradise_theme.dart';

// Paradise-style widgets for the SMS / bank-account pages.
//
// These replace LocketCard, LocketListRow, LocketSectionHeader,
// LocketPrimaryButton, LocketBanner, LocketEmptyState and
// LocketSkeletonList from the Locket design system. No Locket
// widget or token is used here: every colour, radius and type
// style comes from paradise_theme.dart (R-207).
//
// NOTE: Locket's BankAccountCard file was NOT part of the SMS
// engine bundle, so [ParadiseBankCard] is a new widget written
// from the page's usage of it (identity + cached ledger balance),
// not a copy.

/// A flat Paradise card: warm-white surface, hairline border,
/// 14 px radius, NO shadow (R-207: cards cast no shadow).
class ParadiseCard extends StatelessWidget {
  const ParadiseCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(ParadiseSpacing.lg),
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final card = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: context.paradisePalette.surface,
        borderRadius: BorderRadius.all(Radius.circular(ParadiseRadii.card)),
        border: Border.fromBorderSide(BorderSide(color: context.paradisePalette.border)),
      ),
      child: child,
    );
    if (onTap == null) {
      return card;
    }
    return InkWell(
      onTap: onTap,
      borderRadius: const BorderRadius.all(Radius.circular(ParadiseRadii.card)),
      child: card,
    );
  }
}

/// Section title, as used above the transaction list.
class ParadiseSectionHeader extends StatelessWidget {
  const ParadiseSectionHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Text(title, style: ParadiseTypography.title(context.paradisePalette));
  }
}

/// Filled emerald pill button (primary action).
class ParadisePrimaryButton extends StatelessWidget {
  const ParadisePrimaryButton({
    super.key,
    required this.label,
    this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData? icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: onPressed,
        icon: icon == null ? const SizedBox.shrink() : Icon(icon, size: 20),
        label: Text(label),
      ),
    );
  }
}

/// Warning / info banner strip.
class ParadiseBanner extends StatelessWidget {
  const ParadiseBanner({
    super.key,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.isWarning = true,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool isWarning;

  @override
  Widget build(BuildContext context) {
    final background = isWarning
        ? context.paradisePalette.warningSoft
        : context.paradisePalette.primarySoft;
    final foreground = isWarning
        ? context.paradisePalette.warning
        : context.paradisePalette.primary;
    return Container(
      padding: const EdgeInsets.all(ParadiseSpacing.md),
      decoration: BoxDecoration(
        color: background,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
      ),
      child: Row(
        children: [
          Icon(
            isWarning ? Icons.warning_amber_outlined : Icons.info_outline,
            color: foreground,
          ),
          const SizedBox(width: ParadiseSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: ParadiseTypography.body(context.paradisePalette).copyWith(color: foreground),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(width: ParadiseSpacing.sm),
            TextButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    );
  }
}

/// Empty state: centred icon + title (+ optional message).
class ParadiseEmptyState extends StatelessWidget {
  const ParadiseEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
  });

  final IconData icon;
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 48, color: context.paradisePalette.textTertiary),
        const SizedBox(height: ParadiseSpacing.md),
        Text(
          title,
          style: ParadiseTypography.cardTitle(context.paradisePalette),
          textAlign: TextAlign.center,
        ),
        if (message != null) ...[
          const SizedBox(height: ParadiseSpacing.sm),
          Text(
            message!,
            style: ParadiseTypography.body(context.paradisePalette),
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }
}

/// Signed money text: an explicit +/- sign plus the Toman display,
/// so direction never depends on colour alone. Green for money in,
/// red for money out (financial direction is fixed in Paradise).
class ParadiseMoneyText extends StatelessWidget {
  const ParadiseMoneyText({super.key, required this.amountRial, this.style});

  /// Signed Rial amount.
  final int amountRial;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final color = amountRial < 0
        ? context.paradisePalette.danger
        : context.paradisePalette.success;
    final sign = amountRial < 0 ? '−' : '+';
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        '$sign${formatToman(amountRial.abs())}',
        style: (style ?? ParadiseTypography.balanceSmall(context.paradisePalette)).copyWith(
          color: color,
        ),
        maxLines: 1,
      ),
    );
  }
}

/// One bank account card, as shown in the top pager of the Bank
/// Accounts page. The card takes its OWN bank's brand colour as a
/// full-card gradient (old R-206, exact pairs from index.css);
/// banks without a pair take the hero gradient. White text on top.
/// The avatar initial comes from the distinctive word of the bank
/// name ("بانک تجارت" -> "ت").
class ParadiseBankCard extends StatefulWidget {
  const ParadiseBankCard({
    super.key,
    required this.account,
    required this.locale,
    this.onTap,
    this.onRefresh,
  });

  final BankAccount account;
  final String locale;
  final VoidCallback? onTap;

  /// Re-scans the inbox (old R-070: the card's refresh action).
  final VoidCallback? onRefresh;

  @override
  State<ParadiseBankCard> createState() => _ParadiseBankCardState();
}

class _ParadiseBankCardState extends State<ParadiseBankCard> {
  /// Numbers are masked by default (old R-070); the eye toggle
  /// reveals them grouped in fours (old R-071, R-074).
  bool _showNumbers = false;

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    final locale = widget.locale;
    final name = account.bankName.isEmpty ? '··· ثبت نشده' : account.bankName;
    final number = account.cardNumber.isNotEmpty
        ? account.cardNumber
        : account.accountNumber;
    // The bank's own brand gradient (old R-206); digital brands
    // resolve to their parent bank (old R-076: Blu takes Saman's
    // blue while still showing the Blu name).
    final gradient = bankCardGradient(account.bankName);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [gradient.$1, gradient.$2],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.all(Radius.circular(ParadiseRadii.card)),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.card),
          ),
          child: Padding(
            padding: const EdgeInsets.all(ParadiseSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: ParadiseColors.brandGold,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        bankAvatarInitial(name),
                        style: ParadiseTypography.title(context.paradisePalette).copyWith(
                          color: ParadiseColors.brandDeep,
                        ),
                      ),
                    ),
                    const SizedBox(width: ParadiseSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            style: ParadiseTypography.cardTitle(context.paradisePalette).copyWith(
                              color: Colors.white,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (account.holderName.isNotEmpty)
                            Text(
                              account.holderName,
                              style: ParadiseTypography.caption(context.paradisePalette).copyWith(
                                color: Colors.white70,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    // Eye toggle (old R-070) and refresh (old R-070).
                    IconButton(
                      icon: Icon(
                        _showNumbers
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        color: Colors.white70,
                      ),
                      tooltip: _showNumbers ? 'پنهان کردن' : 'نمایش شماره',
                      onPressed: () {
                        setState(() => _showNumbers = !_showNumbers);
                      },
                    ),
                    if (widget.onRefresh != null)
                      IconButton(
                        icon: const Icon(
                          Icons.refresh_outlined,
                          color: Colors.white70,
                        ),
                        tooltip: 'به‌روزرسانی',
                        onPressed: widget.onRefresh,
                      ),
                  ],
                ),
                const SizedBox(height: ParadiseSpacing.md),
                Text(
                  number.isEmpty
                      ? '··· ثبت نشده'
                      : _showNumbers
                          ? groupInFours(number)
                          : maskNumber(number, locale),
                  style: ParadiseTypography.body(context.paradisePalette).copyWith(
                    color: Colors.white70,
                  ),
                  textDirection: TextDirection.ltr,
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                Text(
                  'موجودی فعلی',
                  style: TextStyle(
                    fontFamily: ParadiseTypography.fontFamily,
                    fontSize: 12,
                    color: Colors.white70,
                  ),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    formatTomanWithUnit(account.balanceRial),
                    style: ParadiseTypography.balanceLarge(context.paradisePalette).copyWith(
                      color: Colors.white,
                    ),
                    maxLines: 1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One transaction row: direction icon, title, Jalali date subtitle,
/// detail lines (bank + account, reason / waiting-for-reason), and
/// the signed amount trailing. Direction and kind are told apart by
/// icon and text, never by colour alone.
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
                      color: context.paradisePalette.primarySoft,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      incoming ? Icons.arrow_downward : Icons.arrow_upward,
                      color: context.paradisePalette.primary,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: ParadiseTypography.cardTitle(context.paradisePalette),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: ParadiseSpacing.hairline),
                        Text(
                          formatDateTimeMillis(
                            doc.smsDateMillis ?? doc.createdAtMillis,
                            locale,
                          ),
                          style: ParadiseTypography.caption(context.paradisePalette),
                        ),
                        if (detailLines.isNotEmpty) ...[
                          const SizedBox(height: ParadiseSpacing.hairline),
                          Text(
                            detailLines.join('\n'),
                            style: ParadiseTypography.caption(context.paradisePalette),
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
                          child: ParadiseMoneyText(amountRial: doc.amountRial),
                        ),
                        if (doc.source == 'manual') ...[
                          const SizedBox(height: ParadiseSpacing.hairline),
                          Text(
                            'دستی',
                            style: ParadiseTypography.caption(context.paradisePalette),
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

/// Skeleton rows shown while the page loads (instead of a bare
/// spinner).
class ParadiseSkeletonList extends StatelessWidget {
  const ParadiseSkeletonList({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: List.generate(
        4,
        (_) => Padding(
          padding: EdgeInsets.only(bottom: ParadiseSpacing.cardGap),
          child: ParadiseCard(
            child: SizedBox(height: 64, width: double.infinity),
          ),
        ),
      ),
    );
  }
}
