import 'package:flutter_test/flutter_test.dart';

import 'package:bmi160_ble_recorder/main.dart';

void main() {
  testWidgets('Recorder screen renders', (WidgetTester tester) async {
    await tester.pumpWidget(const BmiRecorderApp());

    expect(find.text('BMI160 Recorder'), findsOneWidget);
    expect(find.text('Wrist sensor'), findsOneWidget);
    expect(find.text('Leg sensor'), findsOneWidget);
    expect(find.text('Connect'), findsNWidgets(2));
    expect(find.text('Start recording'), findsOneWidget);
    expect(find.text('Idle'), findsOneWidget);
  });
}
