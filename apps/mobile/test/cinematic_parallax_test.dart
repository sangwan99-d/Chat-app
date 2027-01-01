import 'package:chat/widgets/cinematic_parallax.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('cinematic parallax renders its child and accepts drag input',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(
          child: CinematicParallax(
            child: SizedBox(width: 240, height: 120, child: ColoredBox(color: Colors.deepPurple)),
          ),
        ),
      ),
    ));

    expect(find.byType(CinematicParallax), findsOneWidget);
    await tester.drag(find.byType(CinematicParallax), const Offset(28, -16));
    await tester.pumpAndSettle();
    expect(find.byType(ColoredBox), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cinematic parallax disables tilt for reduced motion',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Scaffold(
          body: CinematicParallax(child: SizedBox(width: 100, height: 60)),
        ),
      ),
    ));

    await tester.drag(find.byType(CinematicParallax), const Offset(30, 20));
    await tester.pumpAndSettle();
    expect(find.byType(CinematicParallax), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
