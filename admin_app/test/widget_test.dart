import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wandershots_admin/screens/login_screen.dart';

void main() {
  testWidgets('Login screen shows username, password and log in button', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    expect(find.text('Wandershots Admin'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Username'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Password'), findsOneWidget);

    await tester.tap(find.text('Log in'));
    await tester.pump();
    expect(find.text('Enter your username and password.'), findsOneWidget);
  });
}
