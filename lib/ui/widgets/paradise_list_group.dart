import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise list group (R-329): ONE rounded cream surface with a
// hairline border and 1 px hairline dividers BETWEEN the rows —
// the direct replacement for "one giant card per item". Repetitive
// lists (bank accounts, transactions, menu rows) are rows inside a
// group, never a stack of separate cards. Only the page hero keeps
// an elevated card.

/// A grouped list: one cream surface (card radius, hairline
/// border) whose children are separated by 1 px hairline dividers
/// — no divider after the last row. Rows bring their own inner
/// padding and must NOT draw a card, border or shadow of their
/// own; the group is the surface. An empty [children] list
/// collapses to nothing.
class ParadiseListGroup extends StatelessWidget {
  const ParadiseListGroup({super.key, required this.children});

  /// The rows of the group, in reading order (top to bottom under
  /// the theme's text direction).
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    if (children.isEmpty) return const SizedBox.shrink();
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        border: Border.fromBorderSide(BorderSide(color: palette.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: ParadiseBorders.hairline,
                color: palette.borderSoft,
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}
