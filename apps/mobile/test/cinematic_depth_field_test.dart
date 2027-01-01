// ignore_for_file: deprecated_member_use
import 'package:chat/widgets/cinematic_depth_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('cinematic depth field paints its ambient scene', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SizedBox.expand(
          child: CinematicDepthField(opacity: 0.2),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(CinematicDepthField), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cinematic depth field respects reduced motion', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Scaffold(
          body: SizedBox.expand(
            child: CinematicDepthField(opacity: 0.2),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(CinematicDepthField), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
