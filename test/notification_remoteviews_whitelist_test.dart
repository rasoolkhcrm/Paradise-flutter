// The persistent-notification card layouts must only use view
// classes from the RemoteViews widget whitelist (R-345 crash
// fix, v1.9.5).
//
// Root cause of the v1.9.4 crash on the owner's phone: the
// expanded card layout used a plain <View> as a flexible
// spacer. android.view.View is NOT in the RemoteViews
// whitelist, so SystemUI could not inflate the custom
// notification and Android killed the app with
// RemoteServiceException$BadForegroundServiceNotificationException
// ("Couldn't inflate contentViews ... Error inflating class
// android.view.View"). A foreground service whose notification
// cannot inflate crashes the whole app, on every device.
//
// This test reads the real layout files and asserts every
// element tag is whitelisted, so this class of crash can never
// ship again. Allowed classes are the ones documented for
// RemoteViews (android.widget.RemoteViews): the layout
// containers and widgets below. Plain View, Space, and any
// custom view are forbidden.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _whitelist = <String>{
  // Layout containers.
  'FrameLayout',
  'LinearLayout',
  'RelativeLayout',
  'GridLayout',
  // Widgets.
  'TextView',
  'ImageView',
  'Button',
  'ImageButton',
  'ProgressBar',
  'Chronometer',
  'AnalogClock',
  'ViewFlipper',
  'ListView',
  'GridView',
  'StackView',
  'AdapterViewFlipper',
  'ViewStub',
};

const _layouts = <String>[
  'android/app/src/main/res/layout/notification_service_expanded.xml',
  'android/app/src/main/res/layout/notification_service_collapsed.xml',
];

List<String> _elementTags(String xml) {
  // Strip comments first so prose like "<View>" inside a
  // comment is not mistaken for a real element.
  final withoutComments =
      xml.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
  return RegExp(r'<([A-Za-z][A-Za-z0-9_.]*)')
      .allMatches(withoutComments)
      .map((match) => match.group(1)!)
      .toList();
}

void main() {
  group('RemoteViews whitelist (R-345 crash fix)', () {
    for (final path in _layouts) {
      test('$path uses only whitelisted view classes', () {
        final file = File(path);
        expect(file.existsSync(), isTrue, reason: 'missing layout $path');
        final tags = _elementTags(file.readAsStringSync());
        expect(tags, isNotEmpty, reason: 'no elements parsed from $path');
        for (final tag in tags) {
          expect(
            _whitelist,
            contains(tag),
            reason: '<$tag> in $path is not in the RemoteViews '
                'whitelist; SystemUI would fail to inflate the '
                'foreground-service notification and Android '
                'would kill the app '
                '(BadForegroundServiceNotificationException)',
          );
        }
      });
    }

    test('no plain View or Space spacer sneaks back in', () {
      for (final path in _layouts) {
        final tags = _elementTags(File(path).readAsStringSync());
        expect(tags, isNot(contains('View')), reason: path);
        expect(tags, isNot(contains('Space')), reason: path);
      }
    });
  });
}
