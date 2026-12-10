import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise motion helpers. Every helper in this file respects
// `MediaQuery.disableAnimations`: when the user (or the test
// environment) disables animations, motion renders its final
// state immediately with no animation and no haptic feedback.
// Durations and curves come from [ParadiseMotion]; nothing here
// invents its own timing.

/// True when animations are allowed in this build context.
bool paradiseAnimationsEnabled(BuildContext context) =>
    !MediaQuery.of(context).disableAnimations;

/// A standard page transition: fade + slide, RTL-aware. In a
/// right-to-left layout the new page enters from the left (the
/// forward direction in RTL); in left-to-right it enters from the
/// right. Duration is [ParadiseMotion.standard] (250 ms).
PageRoute<T> paradisePageRoute<T>(WidgetBuilder builder) {
  return PageRouteBuilder<T>(
    transitionDuration: ParadiseMotion.standard,
    reverseTransitionDuration: ParadiseMotion.standard,
    pageBuilder: (context, animation, secondaryAnimation) => builder(context),
    transitionsBuilder: (context, animation, _, child) {
      final isRtl =
          Directionality.of(context) == TextDirection.rtl;
      final begin = Offset(isRtl ? -1 : 1, 0);
      final slide = Tween<Offset>(begin: begin, end: Offset.zero)
          .animate(
            CurvedAnimation(
              parent: animation,
              curve: ParadiseMotion.easeOut,
            ),
          );
      final fade = Tween<double>(begin: 0, end: 1).animate(
        CurvedAnimation(parent: animation, curve: Curves.easeOut),
      );
      return SlideTransition(
        position: slide,
        child: FadeTransition(opacity: fade, child: child),
      );
    },
  );
}

/// Staggered list entrance: the child fades in and rises slightly,
/// starting after `index * ParadiseMotion.staggerStep`. The slide
/// is vertical, so it is the same in RTL and LTR. With animations
/// disabled the child renders immediately.
class ParadiseStaggeredEntrance extends StatefulWidget {
  const ParadiseStaggeredEntrance({
    super.key,
    required this.index,
    required this.child,
  });

  /// Position in the list; drives the stagger delay.
  final int index;
  final Widget child;

  @override
  State<ParadiseStaggeredEntrance> createState() =>
      _ParadiseStaggeredEntranceState();
}

class _ParadiseStaggeredEntranceState
    extends State<ParadiseStaggeredEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _offset;

  /// The stagger delay timer, cancelled on dispose: without this,
  /// a widget tree disposed before the delay fires (for example a
  /// widget test that only pumps briefly) leaves a pending timer
  /// behind and the test framework fails the test.
  Timer? _delayTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: ParadiseMotion.standard,
    );
    _opacity = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOut),
    );
    _offset =
        Tween<Offset>(begin: const Offset(0, 0.15), end: Offset.zero)
            .animate(
              CurvedAnimation(
                parent: _controller,
                curve: ParadiseMotion.easeOut,
              ),
            );
    final delay = ParadiseMotion.staggerStep * widget.index;
    if (delay == Duration.zero) {
      _controller.forward();
    } else {
      _delayTimer = Timer(delay, () {
        if (mounted) {
          _controller.forward();
        }
      });
    }
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!paradiseAnimationsEnabled(context)) {
      return widget.child;
    }
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(position: _offset, child: widget.child),
    );
  }
}

/// Press-scale feedback: the child shrinks to 97% while pressed
/// and springs back on release. On Android it also fires a light
/// haptic tap (guarded: any platform-channel failure is ignored).
/// With animations disabled there is no scale and no haptic.
class ParadisePressScale extends StatefulWidget {
  const ParadisePressScale({
    super.key,
    required this.child,
    this.onTap,
    this.scale = 0.97,
  });

  final Widget child;
  final VoidCallback? onTap;

  /// Pressed scale factor (default 0.97).
  final double scale;

  @override
  State<ParadisePressScale> createState() => _ParadisePressScaleState();
}

class _ParadisePressScaleState extends State<ParadisePressScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed != value) {
      setState(() => _pressed = value);
    }
  }

  Future<void> _haptic() async {
    if (!Platform.isAndroid) {
      return;
    }
    try {
      await HapticFeedback.lightImpact();
    } catch (_) {
      // Haptics are best-effort; a failure never blocks the tap.
    }
  }

  @override
  Widget build(BuildContext context) {
    final animated = paradiseAnimationsEnabled(context);
    final scale = animated && _pressed ? widget.scale : 1.0;
    return GestureDetector(
      onTapDown: (_) {
        _setPressed(true);
        if (animated) {
          unawaited(_haptic());
        }
      },
      onTapUp: (_) => _setPressed(false),
      onTapCancel: () => _setPressed(false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: scale,
        duration: ParadiseMotion.instant,
        curve: ParadiseMotion.press,
        child: widget.child,
      ),
    );
  }
}

/// Animated money: counts the displayed Toman value from the
/// previous amount to [amountRial] over [ParadiseMotion.slow]
/// (400 ms). The display rule never changes: Rial in, Toman out,
/// truncated toward zero via [formatToman]. While [loading] is
/// true the widget shows nothing animated — it renders the final
/// value statically (never animate while loading) — and with
/// animations disabled it jumps straight to the final value.
class ParadiseCountUpMoney extends StatelessWidget {
  const ParadiseCountUpMoney({
    super.key,
    required this.amountRial,
    this.style,
    this.loading = false,
    this.withUnit = false,
  });

  /// Signed Rial amount to display.
  final int amountRial;
  final TextStyle? style;

  /// While true, no animation runs; the final value is shown.
  final bool loading;
  final bool withUnit;

  @override
  Widget build(BuildContext context) {
    final style =
        this.style ?? ParadiseTypography.money(context.paradisePalette);
    final text = withUnit
        ? formatTomanWithUnit(amountRial)
        : formatToman(amountRial);
    if (loading || !paradiseAnimationsEnabled(context)) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Text(
          text,
          style: style,
          maxLines: 1,
          // Same rule as ParadiseMoneyText: a constrained width
          // shows an ellipsis, never a silent mid-digit clip.
          overflow: TextOverflow.ellipsis,
        ),
      );
    }
    return Directionality(
      textDirection: TextDirection.ltr,
      child: TweenAnimationBuilder<int>(
        tween: IntTween(begin: 0, end: amountRial),
        duration: ParadiseMotion.slow,
        curve: ParadiseMotion.easeOut,
        builder: (context, value, _) {
          final shown = withUnit
              ? formatTomanWithUnit(value)
              : formatToman(value);
          return Text(
            shown,
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
        },
      ),
    );
  }
}

/// Shimmer overlay: paints a slow, soft light sweep across [child]
/// (used by skeleton placeholders). The sweep is a light surface
/// gradient, never a colour outside the palette. With animations
/// disabled the child renders statically with no sweep.
class ParadiseShimmer extends StatefulWidget {
  const ParadiseShimmer({super.key, required this.child});

  final Widget child;

  @override
  State<ParadiseShimmer> createState() => _ParadiseShimmerState();
}

class _ParadiseShimmerState extends State<ParadiseShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!paradiseAnimationsEnabled(context)) {
      return widget.child;
    }
    final palette = context.paradisePalette;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        // The sweep travels from -1 to 2 so it crosses the whole
        // child once per cycle.
        final position = _controller.value * 3 - 1;
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) {
            return LinearGradient(
              begin: Alignment(-1 + position, 0),
              end: Alignment(position, 0),
              colors: [
                palette.surface2,
                palette.surfaceRaised,
                palette.surface2,
              ],
              stops: const [0.0, 0.5, 1.0],
            ).createShader(bounds);
          },
          child: child,
        );
      },
      child: widget.child,
    );
  }
}

/// Pop-in feedback (Trigen "pulse to confirm"): the child scales
/// from 0.6 to 1.0 with a slight overshoot and fades in, over
/// [ParadiseMotion.fast]. Use for icons that announce a state
/// change — a success check on a snackbar, a badge appearing — so
/// the eye registers the confirmation instead of a silent swap.
/// With animations disabled the child renders immediately.
class ParadisePopIn extends StatefulWidget {
  const ParadisePopIn({super.key, required this.child});

  final Widget child;

  @override
  State<ParadisePopIn> createState() => _ParadisePopInState();
}

class _ParadisePopInState extends State<ParadisePopIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scale;
  late final Animation<double> _opacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: ParadiseMotion.fast,
    );
    // A small overshoot (1.08 on the way to 1.0) reads as a soft
    // pulse, not a bounce toy.
    _scale = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.6, end: 1.08)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 70,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.08, end: 1.0),
        weight: 30,
      ),
    ]).animate(_controller);
    _opacity = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOut),
    );
    // MediaQuery is not readable in initState; build() renders the
    // final state directly when animations are disabled, so the
    // controller simply never runs in that case.
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!paradiseAnimationsEnabled(context)) {
      return widget.child;
    }
    return ScaleTransition(
      scale: _scale,
      child: FadeTransition(opacity: _opacity, child: widget.child),
    );
  }
}

/// A theme-aware container whose colour, border and shadow animate
/// when the theme changes (or when the caller changes them): the
/// container re-renders through [AnimatedContainer], so a light/dark
/// switch cross-fades instead of snapping.
class ParadiseAnimatedContainer extends StatelessWidget {
  const ParadiseAnimatedContainer({
    super.key,
    required this.child,
    this.color,
    this.borderColor,
    this.borderRadius = ParadiseRadii.card,
    this.padding = const EdgeInsets.all(ParadiseSpacing.lg),
    this.shadows = ParadiseElevation.soft,
    this.duration = ParadiseMotion.fast,
    this.onTap,
  });

  final Widget child;
  final Color? color;
  final Color? borderColor;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final List<BoxShadow> shadows;
  final Duration duration;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final container = AnimatedContainer(
      duration: paradiseAnimationsEnabled(context)
          ? duration
          : Duration.zero,
      curve: ParadiseMotion.easeInOut,
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? palette.surface,
        borderRadius: BorderRadius.all(Radius.circular(borderRadius)),
        border: Border.fromBorderSide(
          BorderSide(color: borderColor ?? palette.border),
        ),
        boxShadow: shadows,
      ),
      child: child,
    );
    if (onTap == null) {
      return container;
    }
    return ParadisePressScale(
      onTap: onTap,
      child: container,
    );
  }
}
