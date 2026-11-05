
import 'package:flutter_test/flutter_test.dart';
import 'package:clickcircuit_mobile/main.dart';

void main() {
  testWidgets('ClickCircuit sign-in screen loads', (WidgetTester tester) async {
    await tester.pumpWidget(const ClickCircuitApp());

    expect(find.text('ClickCircuit'), findsOneWidget);
    expect(find.text('Business Management System'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text('Username'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
  });
}
