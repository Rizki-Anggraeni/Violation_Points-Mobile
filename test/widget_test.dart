import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_ortu/pages/login_page.dart';

void main() {
  testWidgets('LoginPage renders login form', (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginPage()));

    expect(find.text('Login Orang Tua'), findsOneWidget);
    expect(find.text('SMK Negeri Pringsurat'), findsOneWidget);
    expect(find.text('LOGIN'), findsOneWidget);
  });
}
