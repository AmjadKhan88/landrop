import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('basic widget tree renders', (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: Text('LanDrop')),
        ),
      ),
    );

    expect(find.text('LanDrop'), findsOneWidget);
  });
}
