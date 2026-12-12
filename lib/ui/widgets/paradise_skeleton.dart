import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';

// Paradise skeletons: shimmer placeholders that mirror the
// layout they stand in for, so a loading screen never shows a
// bare spinner and the content does not jump when it arrives.
// Every skeleton is wrapped in [ParadiseShimmer]; with animations
// disabled the shapes render statically.

/// One shimmering placeholder box. Width/height mirror the real
/// content; the radius matches the card radius by default.
class ParadiseSkeletonBox extends StatelessWidget {
  const ParadiseSkeletonBox({
    super.key,
    this.width,
    this.height = 16,
    this.borderRadius = ParadiseRadii.inner,
  });

  final double? width;
  final double height;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    return ParadiseShimmer(
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: context.paradisePalette.surface2,
          borderRadius: BorderRadius.all(Radius.circular(borderRadius)),
        ),
      ),
    );
  }
}

/// Skeleton rows shown while a list loads: four cards mirroring
/// the transaction-row layout (leading circle, two text lines,
/// trailing amount). The rows live in a non-scrollable scroll view
/// so the skeleton can never overflow a short screen: on a small
/// phone the last row is simply cut off (which is also the honest
/// "more below" look) instead of throwing a RenderFlex overflow
/// while loading — a 6-row skeleton overflowed by 4 px on a
/// 360x800 phone (see docs/SCREENSHOT_REVIEW.md).
class ParadiseSkeletonList extends StatelessWidget {
  const ParadiseSkeletonList({super.key, this.itemCount = 4});

  final int itemCount;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      child: Column(
        children: List.generate(
          itemCount,
          (_) => Padding(
            padding: const EdgeInsets.only(bottom: ParadiseSpacing.cardGap),
            child: ParadiseCard(
              elevation: ParadiseElevation.none,
              child: Row(
                children: [
                  ParadiseShimmer(
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: context.paradisePalette.surface2,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(ParadiseRadii.control),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ParadiseSkeletonBox(width: 140, height: 14),
                        SizedBox(height: ParadiseSpacing.sm),
                        ParadiseSkeletonBox(width: 90, height: 12),
                      ],
                    ),
                  ),
                  const ParadiseSkeletonBox(width: 72, height: 16),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Skeleton for one standard card: a title line and two body
/// lines inside a card shell.
class ParadiseSkeletonCard extends StatelessWidget {
  const ParadiseSkeletonCard({super.key});

  @override
  Widget build(BuildContext context) {
    return const ParadiseCard(
      elevation: ParadiseElevation.none,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ParadiseSkeletonBox(width: 120, height: 16),
          SizedBox(height: ParadiseSpacing.md),
          ParadiseSkeletonBox(width: double.infinity, height: 12),
          SizedBox(height: ParadiseSpacing.sm),
          ParadiseSkeletonBox(width: 180, height: 12),
        ],
      ),
    );
  }
}

/// Skeleton for a hero/gradient card: title, number and balance
/// lines on the hero gradient, mirroring [ParadiseHeroCard].
class ParadiseSkeletonHero extends StatelessWidget {
  const ParadiseSkeletonHero({super.key});

  @override
  Widget build(BuildContext context) {
    return ParadiseGradientCard(
      colors: (ParadiseColors.heroFrom, ParadiseColors.heroTo),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ParadiseShimmer(
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: const BoxDecoration(
                    color: Colors.white24,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              const SizedBox(width: ParadiseSpacing.md),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ParadiseSkeletonBox(width: 120, height: 14),
                    SizedBox(height: ParadiseSpacing.sm),
                    ParadiseSkeletonBox(width: 80, height: 12),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSkeletonBox(width: 180, height: 14),
          const SizedBox(height: ParadiseSpacing.sm),
          const ParadiseSkeletonBox(width: 140, height: 24),
        ],
      ),
    );
  }
}
