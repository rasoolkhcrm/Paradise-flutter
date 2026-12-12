import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';

// Paradise app bar (R-332 stage 8): the sub-page header in the
// same language as the tab page heads — the 20 px extrabold
// title at the reading START (right in RTL, like «تعهدات» /
// «بیشتر»), never centred, no elevation, palette background, an
// optional one-line subtitle under the title (the live count /
// context line the tab heads carry). The leading back button is
// the framework default, which auto-mirrors in RTL. Actions
// should be [ParadiseIconButton] (48 dp, labelled) — see
// lib/ui/widgets/paradise_button.dart.

/// A Paradise app bar.
class ParadiseAppBar extends StatelessWidget implements PreferredSizeWidget {
  const ParadiseAppBar({
    super.key,
    required this.title,
    this.subtitle,
    this.actions,
    this.leading,
    this.centerTitle = false,
    this.bottom,
  });

  final String title;

  /// Optional context line under the title (count, date, …).
  final String? subtitle;
  final List<Widget>? actions;
  final Widget? leading;
  final bool centerTitle;
  final PreferredSizeWidget? bottom;

  @override
  Size get preferredSize => Size.fromHeight(
        kToolbarHeight +
            (subtitle == null ? 0 : 18) +
            (bottom?.preferredSize.height ?? 0),
      );

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return AppBar(
      toolbarHeight: kToolbarHeight + (subtitle == null ? 0 : 18),
      titleSpacing: ParadiseSpacing.pagePadding,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: ParadiseTypography.title(palette),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (subtitle != null)
            Text(
              subtitle!,
              style: ParadiseTypography.caption(palette),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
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
