import 'package:flutter_test/flutter_test.dart';
import 'package:chat/main.dart';
import 'package:chat/services/chat_api.dart';

class MemoryTokenStore implements TokenStore {
  String? token;
  @override
  Future<String?> read() async => token;
  @override
  Future<void> write(String value) async { token = value; }
  @override
  Future<void> clear() async { token = null; }
}

void main() {
  const registerToggle = 'New to Chat?  Create an account';

  testWidgets('shows sign-in when no session exists', (tester) async {
    final api = ChatApi(tokenStore: MemoryTokenStore());
    await tester.pumpWidget(ChatApp(api: api));
    // The auth backdrop is intentionally animated continuously, so avoid
    // pumpAndSettle and advance a bounded amount of virtual time instead.
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.text('Welcome back'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text(registerToggle), findsOneWidget);
    api.dispose();
  });

  testWidgets('registration form displays account fields', (tester) async {
    final api = ChatApi(tokenStore: MemoryTokenStore());
    await tester.pumpWidget(ChatApp(api: api));
    await tester.pump(const Duration(milliseconds: 900));
    final registerLink = find.text(registerToggle);
    await tester.ensureVisible(registerLink);
    await tester.pump();
    await tester.tap(registerLink);
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('Create your account'), findsOneWidget);
    expect(find.text('Display name'), findsOneWidget);
    expect(find.text('Email (optional)'), findsOneWidget);
    api.dispose();
  });
}
