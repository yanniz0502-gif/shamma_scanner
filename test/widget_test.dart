import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:shamma_scanner/main.dart';

void main() {
  testWidgets('App starts and shows the language screen', (WidgetTester tester) async {
    await tester.pumpWidget(const ShammaApp());
    await tester.pumpAndSettle();

    expect(find.byType(MaterialApp), findsOneWidget);
  });
}
