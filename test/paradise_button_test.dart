// Widget tests for the Paradise button components
// (lib/ui/widgets/paradise_button.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_button.dart';

Future<void> pumpButton(
  WidgetTester tester,
  Widget child,
) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  testWidgets('primary button shows its label and fires onPressed',
      (tester) async {
    var tapped = false;
    await pumpButton(
      tester,
      ParadiseButton(
        label: 'ادامه',
        onPressed: () => tapped = true,
      ),
    );
    expect(find.text('ادامه'), findsOneWidget);
    await tester.tap(find.text('ادامه'));
    expect(tapped, isTrue);
  });

  testWidgets('disabled button (null onPressed) does not fire',
      (tester) async {
    const tapped = false;
    await pumpButton(
      tester,
      const ParadiseButton(label: 'ادامه', onPressed: null),
    );
    await tester.tap(find.text('ادامه'));
    expect(tapped, isFalse);
  });

  testWidgets('loading button shows a spinner and ignores taps',
      (tester) async {
    var tapped = false;
    await pumpButton(
      tester,
      ParadiseButton(
        label: 'در حال ارسال',
        loading: true,
        onPressed: () => tapped = true,
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.text('در حال ارسال'));
    expect(tapped, isFalse);
  });

  testWidgets('danger variant renders and fires', (tester) async {
    var tapped = false;
    await pumpButton(
      tester,
      ParadiseButton(
        label: 'حذف',
        variant: ParadiseButtonVariant.danger,
        onPressed: () => tapped = true,
      ),
    );
    await tester.tap(find.text('حذف'));
    expect(tapped, isTrue);
  });

  testWidgets('text button renders and fires', (tester) async {
    var tapped = false;
    await pumpButton(
      tester,
      ParadiseTextButton(
        label: 'لغو',
        onPressed: () => tapped = true,
      ),
    );
    await tester.tap(find.text('لغو'));
    expect(tapped, isTrue);
  });

  testWidgets('icon button is 48 dp and carries its tooltip',
      (tester) async {
    await pumpButton(
      tester,
      ParadiseIconButton(
        icon: Icons.refresh_outlined,
        tooltip: 'به‌روزرسانی',
        onPressed: () {},
      ),
    );
    final button = find.byType(IconButton);
    expect(button, findsOneWidget);
    expect(tester.getSize(button), const Size(48, 48));
    expect(find.byTooltip('به‌روزرسانی'), findsOneWidget);
  });

  // No chevron tests any more (R-249, D-048): the forward
  // chevron was removed from the whole app at the owner's
  // request, so there is nothing left to point anywhere.
}
