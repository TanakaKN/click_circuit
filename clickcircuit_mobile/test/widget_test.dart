import 'package:flutter_test/flutter_test.dart';
import 'package:clickcircuit_mobile/main.dart';

void main() {
  testWidgets('DewLitePOS sign-in screen loads', (WidgetTester tester) async {
    await tester.pumpWidget(const ClickCircuitApp());

    expect(find.text('DewLitePOS'), findsOneWidget);
    expect(find.bySemanticsLabel('DewLitePOS logo'), findsOneWidget);
    expect(find.text('Inventory, Sales & Business Management'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text('Username'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
  });
}
