// ignore_for_file: deprecated_member_use
import 'package:chat/widgets/cinematic_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('cinematic avatar renders identity and group marker', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(
          child: CinematicAvatar(
            label: 'Sahil Sangwan',
            size: 56,
            paletteIndex: 2,
            isGroup: true,
          ),
        ),
      ),
    ));

    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('S'), findsOneWidget);
    expect(find.byIcon(Icons.groups_rounded), findsOneWidget);
    expect(find.byType(AnimatedBuilder), findsNothing);
  });

  testWidgets('cinematic avatar accepts a tactile drag gesture', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(child: CinematicAvatar(label: 'Chat', size: 52)),
      ),
    ));

    await tester.pump(const Duration(milliseconds: 80));
    await tester.drag(find.byType(CinematicAvatar), const Offset(12, -8));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('C'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
