import 'package:flutter_test/flutter_test.dart';
import 'package:clickcircuit_mobile/main.dart';

void main() {
  testWidgets('DewlitePOS sign-in screen loads', (WidgetTester tester) async {
    await tester.pumpWidget(const ClickCircuitApp());

    expect(find.text('DewlitePOS'), findsOneWidget);
    expect(find.bySemanticsLabel('DewlitePOS logo'), findsOneWidget);
    expect(
      find.text('Inventory, Sales & Business Management'),
      findsOneWidget,
    );
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text('Username'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
  });
}
