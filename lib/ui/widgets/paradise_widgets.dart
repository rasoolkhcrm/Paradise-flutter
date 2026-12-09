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
      decoration: const BoxDecoration(
        color: ParadiseColors.surface,
        borderRadius: BorderRadius.all(Radius.circular(ParadiseRadii.card)),
        border: Border.fromBorderSide(BorderSide(color: ParadiseColors.border)),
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
    return Text(title, style: ParadiseTypography.title);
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
        ? ParadiseColors.warningSoft
        : ParadiseColors.primarySoft;
    final foreground = isWarning
        ? ParadiseColors.warning
        : ParadiseColors.primary;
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
              style: ParadiseTypography.body.copyWith(color: foreground),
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
        Icon(icon, size: 48, color: ParadiseColors.textTertiary),
        const SizedBox(height: ParadiseSpacing.md),
        Text(
          title,
          style: ParadiseTypography.cardTitle,
          textAlign: TextAlign.center,
        ),
        if (message != null) ...[
          const SizedBox(height: ParadiseSpacing.sm),
          Text(
            message!,
            style: ParadiseTypography.body,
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
        ? ParadiseColors.danger
        : ParadiseColors.success;
    final sign = amountRial < 0 ? '−' : '+';
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        '$sign${formatToman(amountRial.abs())}',
        style: (style ?? ParadiseTypography.balanceSmall).copyWith(
          color: color,
        ),
        maxLines: 1,
      ),
    );
  }
}

/// One bank account card, as shown in the top pager of the Bank
/// Accounts page. Fixed deep-emerald brand gradient in both themes
/// (R-207 hero card), white text, avatar initial from the
/// distinctive word of the bank name ("بانک تجارت" -> "ت").
class ParadiseBankCard extends StatelessWidget {
  const ParadiseBankCard({
    super.key,
    required this.account,
    required this.locale,
    this.onTap,
  });

  final BankAccount account;
  final String locale;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final name = account.bankName.isEmpty ? '··· ثبت نشده' : account.bankName;
    final number = account.cardNumber.isNotEmpty
        ? account.cardNumber
        : account.accountNumber;
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [ParadiseColors.heroFrom, ParadiseColors.heroTo],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.all(Radius.circular(ParadiseRadii.card)),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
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
                      decoration: const BoxDecoration(
                        color: ParadiseColors.brandGold,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        bankAvatarInitial(name),
                        style: ParadiseTypography.title.copyWith(
                          color: ParadiseColors.brandDeep,
                        ),
                      ),
                    ),
                    const SizedBox(width: ParadiseSpacing.md),
                    Expanded(
                      child: Text(
                        name,
                        style: ParadiseTypography.cardTitle.copyWith(
                          color: Colors.white,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: ParadiseSpacing.md),
                Text(
                  number.isEmpty ? '··· ثبت نشده' : maskNumber(number, locale),
                  style: ParadiseTypography.body.copyWith(
                    color: Colors.white70,
                  ),
                  textDirection: TextDirection.ltr,
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                const Text(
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
                    style: ParadiseTypography.balanceLarge.copyWith(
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
                    decoration: const BoxDecoration(
                      color: ParadiseColors.primarySoft,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      incoming ? Icons.arrow_downward : Icons.arrow_upward,
                      color: ParadiseColors.primary,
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
                          style: ParadiseTypography.cardTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: ParadiseSpacing.hairline),
                        Text(
                          formatDateTimeMillis(
                            doc.smsDateMillis ?? doc.createdAtMillis,
                            locale,
                          ),
                          style: ParadiseTypography.caption,
                        ),
                        if (detailLines.isNotEmpty) ...[
                          const SizedBox(height: ParadiseSpacing.hairline),
                          Text(
                            detailLines.join('\n'),
                            style: ParadiseTypography.caption,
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
        (_) => const Padding(
          padding: EdgeInsets.only(bottom: ParadiseSpacing.cardGap),
          child: ParadiseCard(
            child: SizedBox(height: 64, width: double.infinity),
          ),
        ),
      ),
    );
  }
}
