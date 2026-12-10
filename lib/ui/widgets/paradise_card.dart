import 'package:flutter/material.dart';

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise card shells. Every card in the app is one of these:
// [ParadiseCard] (standard), [ParadiseGradientCard] (hero and
// bank cards), [ParadiseHeroCard] (the brand gradient). Cards
// keep the hairline border (R-207) and gain the soft
// emerald-tinted shadow from [ParadiseElevation] so they stop
// looking flat on the warm-stone background.

/// A Paradise card: warm surface, hairline border, 14 px radius,
/// soft emerald-tinted shadow, optional tap with press-scale
/// feedback. The shadow is subtle by design — the border still
/// does the separating.
class ParadiseCard extends StatelessWidget {
  const ParadiseCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(ParadiseSpacing.lg),
    this.onTap,
    this.elevation = ParadiseElevation.soft,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final List<BoxShadow> elevation;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final card = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        border: Border.fromBorderSide(
          BorderSide(color: palette.border),
        ),
        boxShadow: elevation,
      ),
      child: child,
    );
    if (onTap == null) {
      return card;
    }
    return ParadisePressScale(
      onTap: onTap,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.card),
          ),
          child: card,
        ),
      ),
    );
  }
}

/// A gradient card shell: full-card gradient, white text context,
/// 14 px radius, hero shadow. Used by the dashboard hero
/// ([ParadiseHeroCard]) and by bank cards ([ParadiseBankCard]).
/// The gradient is diagonal top-start to bottom-end so it reads
/// the same in RTL and LTR.
class ParadiseGradientCard extends StatelessWidget {
  const ParadiseGradientCard({
    super.key,
    required this.child,
    required this.colors,
    this.padding = const EdgeInsets.all(ParadiseSpacing.lg),
    this.onTap,
  });

  final Widget child;
  final (Color, Color) colors;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final card = Container(
      padding: padding,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [colors.$1, colors.$2],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        boxShadow: ParadiseElevation.hero,
      ),
      child: DefaultTextStyle(
        style: ParadiseTypography.body(
          context.paradisePalette,
        ).copyWith(color: Colors.white),
        child: IconTheme(
          data: const IconThemeData(color: Colors.white),
          child: child,
        ),
      ),
    );
    if (onTap == null) {
      return card;
    }
    return ParadisePressScale(
      onTap: onTap,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.card),
          ),
          child: card,
        ),
      ),
    );
  }
}

/// The brand hero card: the fixed hero gradient
/// ([ParadiseColors.heroFrom] to [ParadiseColors.heroTo]) with
/// white text. One hero per screen at most.
class ParadiseHeroCard extends StatelessWidget {
  const ParadiseHeroCard({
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
    return ParadiseGradientCard(
      colors: (ParadiseColors.heroFrom, ParadiseColors.heroTo),
      padding: padding,
      onTap: onTap,
      child: child,
    );
  }
}

/// One bank account card, as shown in the top pager of the Bank
/// Accounts page. The card takes its OWN bank's brand colour as a
/// full-card gradient (old R-206, exact pairs from index.css);
/// banks without a pair take the hero gradient. White text on top.
///
/// Contrast note (docs/UI_AUDIT.md): secondary text on the card
/// is pure white, not white 70% — white 70% measured 3.26–3.96:1
/// on the gradient stops (fails WCAG AA normal text), while pure
/// white measures 4.99:1 even on the lightest stop (Saman).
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

  /// Last update for the card (old R-175): the newer of the newest
  /// applied SMS date and the last account edit; 0 when neither
  /// exists.
  int get _lastUpdateMillis {
    final sms = widget.account.lastSmsDateMillis ?? 0;
    final edited = widget.account.updatedAtMillis;
    return sms > edited ? sms : edited;
  }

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
    return ParadiseGradientCard(
      colors: gradient,
      onTap: widget.onTap,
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
                  style: ParadiseTypography.title(
                    context.paradisePalette,
                  ).copyWith(color: ParadiseColors.brandDeep),
                ),
              ),
              const SizedBox(width: ParadiseSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: ParadiseTypography.cardTitle(
                        context.paradisePalette,
                      ).copyWith(color: Colors.white),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (account.holderName.isNotEmpty)
                      Text(
                        account.holderName,
                        style: ParadiseTypography.caption(
                          context.paradisePalette,
                        ).copyWith(color: Colors.white),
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
                  color: Colors.white,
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
                    color: Colors.white,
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
            style: ParadiseTypography.body(
              context.paradisePalette,
            ).copyWith(color: Colors.white),
            textDirection: TextDirection.ltr,
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          const Text(
            'موجودی فعلی',
            style: TextStyle(
              fontFamily: ParadiseTypography.fontFamily,
              fontSize: 12,
              color: Colors.white,
            ),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              formatTomanWithUnit(account.balanceRial),
              style: ParadiseTypography.moneyLarge(
                context.paradisePalette,
              ).copyWith(color: Colors.white),
              maxLines: 1,
            ),
          ),
          // Last update (old R-175): the newest applied SMS date,
          // else the last account edit. Hidden when neither exists.
          if (_lastUpdateMillis > 0) ...[
            const SizedBox(height: ParadiseSpacing.xs),
            Text(
              'آخرین به‌روزرسانی: ${formatDateTimeMillis(_lastUpdateMillis, locale)}',
              style: ParadiseTypography.caption(
                context.paradisePalette,
              ).copyWith(color: Colors.white),
            ),
          ],
        ],
      ),
    );
  }
}
