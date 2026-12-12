import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';

// Paradise app bar: centred Vazirmatn title, no elevation, palette
// background. The leading back button is the framework default,
// which auto-mirrors in RTL. Actions should be [ParadiseIconButton]
// (48 dp, labelled) — see lib/ui/widgets/paradise_button.dart.

/// A Paradise app bar.
class ParadiseAppBar extends StatelessWidget implements PreferredSizeWidget {
  const ParadiseAppBar({
    super.key,
    required this.title,
    this.actions,
    this.leading,
    this.centerTitle = true,
    this.bottom,
  });

  final String title;
  final List<Widget>? actions;
  final Widget? leading;
  final bool centerTitle;
  final PreferredSizeWidget? bottom;

  @override
  Size get preferredSize => Size.fromHeight(
        kToolbarHeight + (bottom?.preferredSize.height ?? 0),
      );

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return AppBar(
      title: Text(title, style: ParadiseTypography.title(palette)),
      actions: actions,
      leading: leading,
      centerTitle: centerTitle,
      backgroundColor: palette.background,
      foregroundColor: palette.textHeading,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      bottom: bottom,
    );
  }
}
