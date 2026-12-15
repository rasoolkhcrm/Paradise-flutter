import 'package:flutter/material.dart';

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise card shells. Every card in the app is one of these:
// [ParadiseCard] (standard), [ParadiseGradientCard] (hero and
// bank cards), [ParadiseHeroCard] (the brand gradient).
//
// R-329: the standard card is FLAT — cream surface on the paper
// canvas, the 1 px hairline does the separating, no shadow (end
// of card-soup). Only the hero and bank cards keep a lift.

/// A Paradise card: white surface, 1 px line border, 16 px
/// radius (R-332) and the prototype's barely-there shadow. Tap
/// feedback is a press-scale. Raised elements may pass a
/// stronger [elevation].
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

/// A gradient card shell: full-card gradient, white text
/// context, hero shadow. Used by the dashboard hero
/// ([ParadiseHeroCard]) and by bank cards ([ParadiseBankCard]).
/// The gradient is physical top-right to bottom-left so the
/// lighter stop sits at the reading start in RTL.
class ParadiseGradientCard extends StatelessWidget {
  const ParadiseGradientCard({
    super.key,
    required this.child,
    this.colors,
    this.gradient,
    this.radius = ParadiseRadii.card,
    this.padding = const EdgeInsets.all(ParadiseSpacing.lg),
    this.onTap,
  });

  final Widget child;

  /// Two-stop gradient (start/end). Optional when [gradient] is
  /// given; exactly one of the two must be provided.
  final (Color, Color)? colors;

  /// A full gradient that overrides [colors] (R-329: the hero's
  /// pine-600 -> pine-700 -> pine-950 ramp).
  final LinearGradient? gradient;

  /// Corner radius of the card (R-332: hero 16, bank 24).
  final double radius;

  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.all(Radius.circular(radius));
    final twoStop = colors;
    final card = Container(
      padding: padding,
      // Clip decorative layers (the R-329 hero texture's gold glow)
      // to the rounded bounds.
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: gradient ??
            LinearGradient(
              colors: [
                twoStop?.$1 ?? ParadiseColors.heroFrom,
                twoStop?.$2 ?? ParadiseColors.heroTo,
              ],
              // 145deg bank-card angle (R-332).
              begin: const Alignment(0.57, -1),
              end: const Alignment(-0.57, 1),
            ),
        borderRadius: borderRadius,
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
          borderRadius: borderRadius,
          child: card,
        ),
      ),
    );
  }
}

/// The brand hero card: the fixed hero gradient (R-329:
/// pine-600 -> pine-700 -> pine-950, [ParadiseColors.heroFrom]
/// through [heroMid] to [heroTo]) with white text and the 28 px
/// hero radius. One hero per screen at most.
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
      gradient: ParadiseColors.paradiseHeroGradient,
      radius: ParadiseRadii.hero,
      padding: padding,
      onTap: onTap,
      child: child,
    );
  }
}

/// One bank account card, as shown in the Assets bank-tab
/// carousel and the Bank Accounts page pager (R-332 stage 4,
/// approved prototype .bank-card).
///
/// The card takes its OWN bank's brand colour as a deep 145deg
/// gradient with a soft glow, a diagonal sheen and faint
/// concentric arcs in the far corner — decoration only. It is
/// deliberately minimal, because it is not a physical card: NO
/// chip icon, NO contactless-payment icon, NO Latin bank name
/// (the Persian name only, «بانک بلو» — never "Blu"), NO holder
/// name and NO refresh button (balances update on their own;
/// the holder name lives behind «مشخصات کارت»).
/// What remains: the Persian bank name, the «مشخصات کارت» pill
/// (eye icon) opening the existing account-details flow, the
/// complete number with its label, and the live balance in Toman
/// (Rial stored, truncated toward zero — the money rule).
///
/// The number is shown complete on the card (R-353, owner:
/// «حتی روی کارت هم کامل نشان داده شود», «مخفی نباشد»): grouped
/// in fours with Persian digits, LTR inside the RTL card. Only a
/// genuinely unknown tail stays a tail — digits are never
/// invented.
///
/// Live marker (R-336): the card carries NO online pill and no
/// «به‌روزرسانی لحظه‌ای» text — one real connection light on the
/// page (ParadiseConnectivityDot) is the app's single statement.
///
/// Contrast note (docs/UI_AUDIT.md): secondary text on the card
/// is white at 72–80% only for the small labels the prototype
/// specifies; the bank name, number and balance are pure white,
/// which measures 4.99:1 even on the lightest gradient stop
/// (Saman).
class ParadiseBankCard extends StatelessWidget {
  const ParadiseBankCard({
    super.key,
    required this.account,
    required this.locale,
    this.onTap,
    this.onDetails,
    this.selected = true,
  });

  final BankAccount account;
  final String locale;

  /// Tapping the card body. On Assets this opens the account's
  /// full history (R-336: the deck is for browsing, the tap is the
  /// deep dive); on the Bank Accounts page it opens the account
  /// history too. The transactions under the Assets deck are the
  /// merged recent ones and no longer follow the pager.
  final VoidCallback? onTap;

  /// The «مشخصات کارت» pill: the existing card-details/account
  /// flow. Falls back to [onTap] when null.
  final VoidCallback? onDetails;

  /// The carousel's selected card is fully opaque; a peeking
  /// neighbour sits at the prototype's 55% so the selected card
  /// reads first (R-332). Single-card pages leave this true.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    // Persian name only (R-332): the stored English name maps
    // through the detector registry («Blu» -> «بانک بلو»); a
    // hand-edited name with no registry entry shows unchanged.
    final name = account.bankName.trim().isEmpty
        ? 'بانک ثبت نشده'
        : bankDisplayName(account.bankName, locale);
    final isCard = account.cardNumber.isNotEmpty;
    final number = isCard ? account.cardNumber : account.accountNumber;
    final gradient = bankCardGradient(account.bankName);
    final animated = paradiseAnimationsEnabled(context);
    return AnimatedOpacity(
      duration: animated ? ParadiseMotion.standard : Duration.zero,
      curve: ParadiseMotion.easeOut,
      opacity: selected ? 1 : 0.55,
      child: ParadiseGradientCard(
        colors: gradient,
        radius: ParadiseRadii.bank,
        padding: EdgeInsets.zero,
        onTap: onTap,
        child: ConstrainedBox(
          // Prototype .bank-card min-height: the deck cards keep
          // one height whatever the balance length.
          constraints: const BoxConstraints(minHeight: 206),
          child: Stack(
            children: [
              // Soft glow at the reading-start corner and the
              // diagonal sheen (prototype layered backgrounds).
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const AlignmentDirectional(-1.1, -1.2),
                      radius: 1.15,
                      colors: [
                        Colors.white.withValues(alpha: 0.16),
                        Colors.white.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
              const Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topRight,
                      end: Alignment.bottomLeft,
                      colors: [
                        Color(0x24FFFFFF),
                        Color(0x00FFFFFF),
                        Color(0x24000000),
                      ],
                      stops: [0, 0.34, 1],
                    ),
                  ),
                ),
              ),
              // Faint concentric arcs in the far corner —
              // decoration only, no card hardware.
              PositionedDirectional(
                end: -118,
                bottom: -168,
                child: _arc(270, 0.15),
              ),
              PositionedDirectional(
                end: -72,
                bottom: -122,
                child: _arc(196, 0.10),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(24, 22, 24, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            name,
                            style: ParadiseTypography.title(palette).copyWith(
                              color: Colors.white,
                              fontSize: 17.5,
                              fontWeight: FontWeight.w800,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: ParadiseSpacing.md),
                        _detailsPill(context),
                      ],
                    ),
                    const SizedBox(height: ParadiseSpacing.md),
                    Container(
                      padding: const EdgeInsets.only(top: 14),
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(
                            color: Colors.white.withValues(alpha: 0.16),
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Text(
                            isCard ? 'شمارهٔ کارت' : 'شمارهٔ حساب',
                            style: ParadiseTypography.caption(palette).copyWith(
                              color: Colors.white.withValues(alpha: 0.92),
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                          ),
                          const SizedBox(width: ParadiseSpacing.md),
                          Expanded(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                number.isEmpty
                                    ? 'ثبت نشده'
                                    : formatBankIdentifier(number, locale),
                                style:
                                    ParadiseTypography.body(palette).copyWith(
                                  color: Colors.white.withValues(alpha: 0.95),
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                ),
                                maxLines: 1,
                                textAlign: TextAlign.left,
                                textDirection: TextDirection.ltr,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: ParadiseSpacing.md),
                    // The balance label only (R-336): no green dot
                    // and no «به‌روزرسانی لحظه‌ای» text — the page's
                    // ONE connection light (ParadiseConnectivityDot)
                    // says online/offline, and it says it honestly.
                    Text(
                      'موجودی فعلی',
                      style: ParadiseTypography.caption(palette).copyWith(
                        color: Colors.white.withValues(alpha: 0.92),
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                    ),
                    const SizedBox(height: ParadiseSpacing.xs),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: formatToman(account.balanceRial),
                              style: ParadiseTypography.moneyLarge(palette)
                                  .copyWith(
                                color: Colors.white,
                                fontSize: 27.5,
                              ),
                            ),
                            TextSpan(
                              text: ' تومان',
                              style: ParadiseTypography.body(palette).copyWith(
                                color: Colors.white.withValues(alpha: 0.92),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        maxLines: 1,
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

  /// One faint concentric arc ring (prototype ::before/::after).
  Widget _arc(double size, double alpha) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: Colors.white.withValues(alpha: alpha),
        ),
      ),
    );
  }

  /// The «مشخصات کارت» pill (prototype .bc-info): translucent
  /// white fill, hairline white border, eye icon. The touch
  /// target is 44 dp (the binding minimum), a touch taller than
  /// the prototype's 38 px.
  Widget _detailsPill(BuildContext context) {
    final palette = context.paradisePalette;
    final action = onDetails ?? onTap;
    return Semantics(
      button: true,
      label: 'مشخصات کارت',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: action,
          borderRadius: BorderRadius.circular(ParadiseRadii.full),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.24),
              ),
              borderRadius: BorderRadius.circular(ParadiseRadii.full),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.visibility_outlined,
                  color: Colors.white,
                  size: 15,
                ),
                const SizedBox(width: 6),
                Text(
                  'مشخصات کارت',
                  style: ParadiseTypography.label(palette).copyWith(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
