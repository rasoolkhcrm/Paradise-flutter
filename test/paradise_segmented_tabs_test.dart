// Segmented-tabs pill geometry tests (R-328).
//
// The deformed-capsule bug: the pill's left offset and width were
// computed against the OUTER track width while the pill renders
// inside the track's padding AND its 1 px border — so in RTL the
// FIRST tab's pill sat past the inner area, flush against (and
// clipping into) the outer border, in LTR the first tab got a
// double inset, and the pill was always a hair wider than one
// segment. The owner saw it as a deformed capsule on the Assets
// page. These tests pin the geometry for both directions, both tab
// counts and every index: the pill must sit exactly inside the
// REAL inner area, measured from the rendered Stack — not from any
// assumed padding or border arithmetic.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_segmented_tabs.dart';

const _trackWidth = 320.0;

Widget _host(Widget child, TextDirection direction) {
  return MaterialApp(
    theme: paradiseLightTheme(),
    debugShowCheckedModeBanner: false,
    home: Directionality(
      textDirection: direction,
      child: Scaffold(
        body: Center(child: SizedBox(width: _trackWidth, child: child)),
      ),
    ),
  );
}

List<ParadiseSegmentedTab> _tabs(int count) => [
      for (var i = 0; i < count; i++)
        ParadiseSegmentedTab(label: 'تب $i', icon: Icons.account_balance),
    ];

Finder _controlStack() => find
    .descendant(
      of: find.byType(ParadiseSegmentedTabs),
      matching: find.byType(Stack),
    )
    .first;

Finder _pill() => find
    .descendant(
      of: find.byType(AnimatedPositioned),
      matching: find.byType(Container),
    )
    .first;

void main() {
  for (final direction in TextDirection.values) {
    for (final tabCount in [2, 3]) {
      for (var selected = 0; selected < tabCount; selected++) {
        testWidgets(
          'pill fits inside the track ($direction, $tabCount tabs, tab $selected selected)',
          (tester) async {
            await tester.pumpWidget(
              _host(
                ParadiseSegmentedTabs(
                  tabs: _tabs(tabCount),
                  selectedIndex: selected,
                  onChanged: (_) {},
                ),
                direction,
              ),
            );
            await tester.pumpAndSettle();

            // The REAL inner area: the rendered Stack inside the
            // track's padding and border — measured, never assumed.
            final stack = tester.getRect(_controlStack());
            final innerWidth = stack.width;
            final segmentWidth = innerWidth / tabCount;

            // 1) The animated TARGET geometry: the pill's left
            //    offset and width, exactly as the layout computes
            //    them. In RTL the first segment is the RIGHTMOST
            //    one, so tab N-1 is at offset 0 and tab 0 at the
            //    inner right edge; in LTR it is the reverse.
            final positioned = tester.widget<AnimatedPositioned>(
              find.byType(AnimatedPositioned),
            );
            final left = positioned.left!;
            final width = positioned.width!;
            final expectedLeft = direction == TextDirection.rtl
                ? innerWidth - (selected + 1) * segmentWidth
                : selected * segmentWidth;
            expect(left, closeTo(expectedLeft, 0.01));
            expect(width, closeTo(segmentWidth, 0.01));
            // R-328 regression: the pill's edges must never pass
            // the inner area (the old math pushed the first RTL
            // tab past the right edge, into the border).
            expect(left, greaterThanOrEqualTo(-0.01));
            expect(left + width, lessThanOrEqualTo(innerWidth + 0.01));

            // 2) The RENDERED geometry: the pill Container's global
            //    rect stays inside the Stack's rect, so the capsule's
            //    border is never overlapped or clipped.
            final pill = tester.getRect(_pill());
            expect(pill.left, greaterThanOrEqualTo(stack.left - 0.01));
            expect(pill.right, lessThanOrEqualTo(stack.right + 0.01));
            expect(pill.top, greaterThanOrEqualTo(stack.top - 0.01));
            expect(pill.bottom, lessThanOrEqualTo(stack.bottom + 0.01));
          },
        );
      }
    }
  }

  testWidgets('tapping a tab moves the pill and reports the change',
      (tester) async {
    var changed = -1;
    // A stateful host: the control's parent must rebuild it with
    // the new index for the pill to actually slide — the recording
    // host only proves the callback fired.
    await tester.pumpWidget(
      _StatefulTabsHost(
        direction: TextDirection.rtl,
        onChanged: (i) => changed = i,
      ),
    );
    await tester.pumpAndSettle();
    final innerWidth = tester.getRect(_controlStack()).width;
    expect(
      tester.widget<AnimatedPositioned>(find.byType(AnimatedPositioned)).left,
      closeTo(innerWidth / 2, 0.01),
    );
    // The SECOND tab sits in the LEFT half in RTL.
    await tester.tap(find.byIcon(Icons.account_balance).at(1));
    await tester.pumpAndSettle();
    expect(changed, 1);
    expect(
      tester.widget<AnimatedPositioned>(find.byType(AnimatedPositioned)).left,
      closeTo(0, 0.01),
    );
  });
}

/// Rebuilds the control with the selected index, the way a real
/// page's setState does.
class _StatefulTabsHost extends StatefulWidget {
  const _StatefulTabsHost({
    required this.direction,
    required this.onChanged,
  });

  final TextDirection direction;
  final ValueChanged<int> onChanged;

  @override
  State<_StatefulTabsHost> createState() => _StatefulTabsHostState();
}

class _StatefulTabsHostState extends State<_StatefulTabsHost> {
  var _selected = 0;

  @override
  Widget build(BuildContext context) {
    return _host(
      ParadiseSegmentedTabs(
        tabs: _tabs(2),
        selectedIndex: _selected,
        onChanged: (i) {
          widget.onChanged(i);
          setState(() => _selected = i);
        },
      ),
      widget.direction,
    );
  }
}
