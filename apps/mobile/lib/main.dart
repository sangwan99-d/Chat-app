import 'dart:async';
import 'dart:convert';
// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'services/chat_api.dart';
import 'chat_thread_page.dart';
import 'device_backup_page.dart';
import 'services/device_backup_service.dart';
import 'services/conversation_list.dart';
import 'services/message_receipt_status.dart';
import 'services/realtime_client.dart';
import 'widgets/cinematic_auth_backdrop.dart';
import 'widgets/cinematic_orb_badge.dart';
import 'widgets/cinematic_depth_field.dart';
import 'widgets/cinematic_avatar.dart';
import 'widgets/cinematic_parallax.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDeviceBackupScheduler();
  runApp(const ChatApp());
}

class _CinematicPageTransitionsBuilder extends PageTransitionsBuilder {
  const _CinematicPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.of(context).disableAnimations) return child;
    return AnimatedBuilder(
      animation: Listenable.merge([animation, secondaryAnimation]),
      child: child,
      builder: (context, page) {
        final enter = Curves.easeOutCubic.transform(animation.value).clamp(0.0, 1.0).toDouble();
        final exit = Curves.easeInCubic.transform(secondaryAnimation.value).clamp(0.0, 1.0).toDouble();
        final transform = Matrix4.identity()
          ..setEntry(3, 2, 0.0015)
          ..rotateY((1 - enter) * 0.055 - exit * 0.028)
          ..rotateX((1 - enter) * 0.018)
          ..scale(1 - exit * 0.025)
          ..translate(0.0, (1 - enter) * 18 + exit * 7);
        return Opacity(
          opacity: (enter * (1 - exit * 0.28)).clamp(0.0, 1.0).toDouble(),
          child: Transform(
            alignment: Alignment.center,
            transform: transform,
            child: page,
          ),
        );
      },
    );
  }
}

class ChatApp extends StatelessWidget {
  const ChatApp({super.key, this.api});
  final ChatApi? api;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF6558E8);
    return MaterialApp(
      title: 'Chat',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        pageTransitionsTheme: const PageTransitionsTheme(builders: {
          TargetPlatform.android: _CinematicPageTransitionsBuilder(),
          TargetPlatform.iOS: _CinematicPageTransitionsBuilder(),
          TargetPlatform.linux: _CinematicPageTransitionsBuilder(),
          TargetPlatform.macOS: _CinematicPageTransitionsBuilder(),
          TargetPlatform.windows: _CinematicPageTransitionsBuilder(),
          TargetPlatform.fuchsia: _CinematicPageTransitionsBuilder(),
        }),
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed),
        scaffoldBackgroundColor: const Color(0xFFF5F4FA),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFF5F4FA),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          centerTitle: false,
          titleTextStyle: TextStyle(color: Color(0xFF17152B), fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.6),
          iconTheme: IconThemeData(color: Color(0xFF5145B8)),
        ),
        cardTheme: CardThemeData(color: Colors.white, elevation: 0, margin: EdgeInsets.zero, shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(20)), side: BorderSide(color: Color(0xFFECEAF5)))),
        inputDecorationTheme: InputDecorationTheme(
          filled: true, fillColor: Colors.white,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: Color(0xFFE8E7F0))),
        )),
      darkTheme: ThemeData(useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark)),
      themeMode: ThemeMode.system,
      home: SessionGate(api: api ?? ChatApi()),
    );
  }
}

class SessionGate extends StatefulWidget {
  const SessionGate({super.key, required this.api});
  final ChatApi api;
  @override
  State<SessionGate> createState() => _SessionGateState();
}

class _SessionGateState extends State<SessionGate> {
  late Future<bool> _session;
  @override
  void initState() { super.initState(); _session = _restore(); }
  Future<bool> _restore() async {
    if (await widget.api.tokenStore.read() == null) return false;
    try { await widget.api.me(); return true; }
    on ChatApiException catch (error) {
      if (error.retryable) rethrow;
      await widget.api.logout();
      return false;
    }
  }
  void _signedIn() => setState(() => _session = Future.value(true));
  void _signedOut() => setState(() => _session = Future.value(false));
  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _session,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      if (snapshot.hasError) {
        final error = snapshot.error;
        final message = error is ChatApiException ? error.message : 'Chat could not connect to the server.';
        return Scaffold(body: SafeArea(child: Center(child: Padding(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.cloud_off_rounded, size: 52),
              const SizedBox(height: 18),
              Text('You are still signed in', style: Theme.of(context).textTheme.headlineSmall,
                textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text(message, textAlign: TextAlign.center),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () => setState(() => _session = _restore()),
                icon: const Icon(Icons.refresh_rounded), label: const Text('Try again')),
            ])),
        ))));
      }
      return snapshot.data == true
        ? ConversationsPage(api: widget.api, onSignOut: _signedOut)
        : AuthPage(api: widget.api, onSignedIn: _signedIn);
    });
}

class AuthPage extends StatefulWidget {
  const AuthPage({super.key, required this.api, required this.onSignedIn});
  final ChatApi api;
  final VoidCallback onSignedIn;
  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final _form = GlobalKey<FormState>();
  final _identifier = TextEditingController();
  final _displayName = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _register = false, _busy = false, _obscure = true;
  String? _error;

  @override
  void dispose() {
    _identifier.dispose(); _displayName.dispose(); _email.dispose(); _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() { _busy = true; _error = null; });
    try {
      if (_register) {
        await widget.api.register(username: _identifier.text.trim(),
          displayName: _displayName.text.trim(),
          email: _email.text.trim().isEmpty ? null : _email.text.trim(),
          password: _password.text);
      } else {
        await widget.api.login(identifier: _identifier.text.trim(), password: _password.text);
      }
      if (mounted) widget.onSignedIn();
    } on ChatApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (error) {
      // Never leave authentication failures silent (for example secure-storage
      // platform errors that are not wrapped by ChatApiException).
      debugPrint('Authentication submission failed: $error');
      if (mounted) setState(() => _error =
        'Sign-in could not be completed. Please try again. If this continues, contact support.');
    } finally { if (mounted) setState(() => _busy = false); }
  }

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF090B16);
    const panel = Color(0xFF14182A);
    const violet = Color(0xFF8B7CFF);
    final fieldDecoration = InputDecoration(
      filled: true,
      fillColor: Colors.white.withOpacity(0.055),
      labelStyle: const TextStyle(color: Color(0xFFB9BDD0)),
      prefixIconColor: const Color(0xFFAAA4FF),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: Colors.white.withOpacity(0.08))),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: Colors.white.withOpacity(0.09))),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: violet, width: 1.4)),
      errorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: Color(0xFFFF7188))),
    );

    return Scaffold(
      backgroundColor: ink,
      body: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(-0.85, -0.9), radius: 1.25,
                  colors: [Color(0xFF29245C), ink],
                ),
              ),
            ),
          ),
          const Positioned.fill(child: CinematicAuthBackdrop()),
          const Positioned.fill(
            child: IgnorePointer(
              child: CinematicDepthField(opacity: 0.12, tint: Color(0xFFB9B0FF)),
            ),
          ),
          Positioned(top: -95, right: -85,
            child: Container(width: 250, height: 250,
              decoration: BoxDecoration(shape: BoxShape.circle,
                color: violet.withOpacity(0.10))),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 34, 22, 24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 850),
                    curve: Curves.easeOutCubic,
                    builder: (context, value, child) => Opacity(
                      opacity: value,
                      child: Transform.translate(
                        offset: Offset(0, 22 * (1 - value)),
                        child: child,
                      ),
                    ),
                    child: Form(
                      key: _form,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TweenAnimationBuilder<double>(
                            tween: Tween(begin: 0.72, end: 1),
                            duration: const Duration(milliseconds: 1100),
                            curve: Curves.easeOutBack,
                            builder: (context, scale, child) => Transform.rotate(
                              angle: -0.10 * (1 - scale),
                              child: Transform.scale(scale: scale, child: child),
                            ),
                            child: Center(
                              child: Container(
                                width: 76, height: 76,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(25),
                                  gradient: const LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [Color(0xFFA99EFF), Color(0xFF6254D9)],
                                  ),
                                  boxShadow: [BoxShadow(
                                    color: violet.withOpacity(0.30),
                                    blurRadius: 32, spreadRadius: 1,
                                  )],
                                ),
                                child: const Icon(Icons.forum_rounded,
                                  color: Colors.white, size: 37),
                              ),
                            ),
                          ),
                          const SizedBox(height: 22),
                          const Center(child: Text('PRIVATE CONVERSATIONS • REAL CONNECTIONS',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Color(0xFF8F87D6),
                              fontSize: 9, fontWeight: FontWeight.w700,
                              letterSpacing: 2.1))),
                          const SizedBox(height: 10),
                          const Center(child: Text('CHAT',
                            style: TextStyle(color: Colors.white,
                              fontSize: 13, fontWeight: FontWeight.w800,
                              letterSpacing: 5))),
                          const SizedBox(height: 34),
                          Container(
                            padding: const EdgeInsets.fromLTRB(22, 25, 22, 22),
                            decoration: BoxDecoration(
                              color: panel.withOpacity(0.88),
                              borderRadius: BorderRadius.circular(28),
                              border: Border.all(color: Colors.white.withOpacity(0.09)),
                              boxShadow: [BoxShadow(
                                color: Colors.black.withOpacity(0.28),
                                blurRadius: 35, offset: const Offset(0, 18),
                              )],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 300),
                                  transitionBuilder: (child, animation) =>
                                    FadeTransition(opacity: animation,
                                      child: SlideTransition(
                                        position: Tween<Offset>(
                                          begin: const Offset(0, 0.12),
                                          end: Offset.zero,
                                        ).animate(animation),
                                        child: child,
                                      )),
                                  child: Column(
                                    key: ValueKey(_register),
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(_register ? 'Create your account' : 'Welcome back',
                                        style: const TextStyle(color: Colors.white,
                                          fontSize: 27, height: 1.15,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.7)),
                                      const SizedBox(height: 9),
                                      Text(_register
                                        ? 'Make space for the conversations that matter.'
                                        : 'Your people. Your conversations. All in one place.',
                                        style: const TextStyle(color: Color(0xFFAEB3C8),
                                          fontSize: 14, height: 1.5)),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 25),
                                if (_register) ...[
                                  TextFormField(controller: _displayName,
                                    textCapitalization: TextCapitalization.words,
                                    style: const TextStyle(color: Colors.white),
                                    decoration: fieldDecoration.copyWith(
                                      labelText: 'Display name',
                                      prefixIcon: const Icon(Icons.badge_outlined)),
                                    validator: (v) => v == null || v.trim().isEmpty
                                      ? 'Enter your display name.' : null),
                                  const SizedBox(height: 13),
                                ],
                                TextFormField(controller: _identifier,
                                  style: const TextStyle(color: Colors.white),
                                  decoration: fieldDecoration.copyWith(
                                    labelText: _register ? 'Username' : 'Username or email',
                                    prefixIcon: const Icon(Icons.person_outline_rounded)),
                                  validator: (v) {
                                    if (v == null || v.trim().isEmpty) return 'This field is required.';
                                    if (_register && !RegExp(r'^[a-zA-Z0-9_]{3,32}$').hasMatch(v.trim())) {
                                      return 'Use 3–32 letters, numbers or underscores.';
                                    }
                                    return null;
                                  }),
                                if (_register) ...[
                                  const SizedBox(height: 13),
                                  TextFormField(controller: _email,
                                    keyboardType: TextInputType.emailAddress,
                                    style: const TextStyle(color: Colors.white),
                                    decoration: fieldDecoration.copyWith(
                                      labelText: 'Email (optional)',
                                      prefixIcon: const Icon(Icons.mail_outline_rounded))),
                                ],
                                const SizedBox(height: 13),
                                TextFormField(controller: _password,
                                  obscureText: _obscure,
                                  style: const TextStyle(color: Colors.white),
                                  decoration: fieldDecoration.copyWith(
                                    labelText: 'Password',
                                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                                    suffixIcon: IconButton(
                                      onPressed: () => setState(() => _obscure = !_obscure),
                                      color: const Color(0xFFAAA4FF),
                                      icon: Icon(_obscure
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined)),
                                  ),
                                  validator: (v) => v == null || v.length < 12
                                    ? 'Password must be at least 12 characters.'
                                    : v.length > 128 ? 'Password is too long.' : null),
                                if (_error != null) ...[
                                  const SizedBox(height: 14),
                                  Container(
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFF7188).withOpacity(0.10),
                                      borderRadius: BorderRadius.circular(13)),
                                    child: Text(_error!,
                                      style: const TextStyle(color: Color(0xFFFF9AAA))),
                                  ),
                                ],
                                const SizedBox(height: 22),
                                SizedBox(
                                  height: 55,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: const LinearGradient(
                                        colors: [Color(0xFF9A8DFF), Color(0xFF6658E8)]),
                                      borderRadius: BorderRadius.circular(16),
                                      boxShadow: [BoxShadow(
                                        color: violet.withOpacity(0.25),
                                        blurRadius: 18, offset: const Offset(0, 7))],
                                    ),
                                    child: FilledButton(
                                      onPressed: _busy ? null : _submit,
                                      style: FilledButton.styleFrom(
                                        backgroundColor: Colors.transparent,
                                        disabledBackgroundColor: Colors.white12,
                                        shadowColor: Colors.transparent,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(16))),
                                      child: _busy
                                        ? const SizedBox(width: 21, height: 21,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2, color: Colors.white))
                                        : Text(_register ? 'Create account' : 'Sign in',
                                            style: const TextStyle(fontSize: 16,
                                              fontWeight: FontWeight.w700)),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 9),
                                TextButton(
                                  onPressed: _busy ? null : () => setState(() {
                                    _register = !_register; _error = null;
                                  }),
                                  child: Text(_register
                                    ? 'Already have an account?  Sign in'
                                    : 'New to Chat?  Create an account',
                                    style: const TextStyle(color: Color(0xFFC0B9FF),
                                      fontWeight: FontWeight.w600)),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                          const Text(
                            'Messages sync across your devices. Message content is stored on the Chat server and is not end-to-end encrypted.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Color(0xFF858BA3),
                              fontSize: 11, height: 1.5),
                          ),
                          const SizedBox(height: 26),
                          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                            Container(width: 24, height: 1,
                              color: Colors.white.withOpacity(0.18)),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 12),
                              child: Text('DESIGNED BY SAHIL SANGWAN',
                                style: TextStyle(color: Color(0xFFAAA4FF),
                                  fontSize: 10, fontWeight: FontWeight.w700,
                                  letterSpacing: 2.0)),
                            ),
                            Container(width: 24, height: 1,
                              color: Colors.white.withOpacity(0.18)),
                          ]),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ConversationsPage extends StatefulWidget {
  const ConversationsPage({super.key, required this.api, required this.onSignOut});
  final ChatApi api;
  final VoidCallback onSignOut;
  @override
  State<ConversationsPage> createState() => _ConversationsPageState();
}

class _ConversationsPageState extends State<ConversationsPage> with WidgetsBindingObserver {
  static const _avatarPalette = <List<Color>>[
    [Color(0xFFE9E5FF), Color(0xFFD9D2FF)],
    [Color(0xFFE0F2FE), Color(0xFFC7E8FA)],
    [Color(0xFFFCE7F3), Color(0xFFF8D5E8)],
    [Color(0xFFE3F4EC), Color(0xFFCDEBDD)],
  ];
  late Future<List<Map<String, dynamic>>> _items;
  final _username = TextEditingController();
  RealtimeClient? _realtime;
  StreamSubscription<Map<String, dynamic>>? _listMessageSubscription;
  StreamSubscription<Map<String, dynamic>>? _listReceiptSubscription;
  StreamSubscription<Map<String, dynamic>>? _listEditSubscription;
  StreamSubscription<Map<String, dynamic>>? _listDeleteSubscription;
  StreamSubscription<bool>? _listConnectionSubscription;
  Timer? _listRefreshTimer;
  bool _listRefreshInFlight = false;
  bool _listRefreshQueued = false;
  bool _creating = false;
  bool _profileBusy = false;
  bool _showArchived = false;
  bool _showUnreadOnly = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _items = widget.api.conversations();
    _items.then(_syncRealtimeRooms).catchError((_) {});
    _startConversationRealtime();
    _resumeAutomaticBackup();
  }

  Future<void> _resumeAutomaticBackup() async {
    try { await DeviceBackupService(widget.api).syncIfEnabled(); } catch (_) { /* Backup must not block messaging. */ }
  }
  String _conversationQuery = '';

  @override
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _listRefreshTimer?.cancel();
    _listMessageSubscription?.cancel();
    _listReceiptSubscription?.cancel();
    _listEditSubscription?.cancel();
    _listDeleteSubscription?.cancel();
    _listConnectionSubscription?.cancel();
    _realtime?.dispose();
    _username.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _scheduleConversationRefresh();
  }

  void _startConversationRealtime() {
    final client = RealtimeClient(
      baseUrl: widget.api.baseUrl,
      tokenProvider: widget.api.realtimeAccessToken,
    );
    _realtime = client;
    _listMessageSubscription = client.messages.listen((_) => _scheduleConversationRefresh());
    _listReceiptSubscription = client.receipts.listen((_) => _scheduleConversationRefresh());
    _listEditSubscription = client.messageEdits.listen((_) => _scheduleConversationRefresh());
    _listDeleteSubscription = client.messageDeletions.listen((_) => _scheduleConversationRefresh());
    // A reconnect can happen without any new message event (for example after
    // this device was offline while another device marked messages as read).
    // Refresh the authoritative conversation list so unread badges and previews
    // converge even when the socket's missed-event window was empty.
    _listConnectionSubscription = client.connectionChanges.listen((connected) {
      if (connected) _scheduleConversationRefresh();
    });
  }

  void _syncRealtimeRooms(List<Map<String, dynamic>> conversations) {
    if (!mounted) return;
    final ids = conversations
        .map((conversation) => conversation['id'])
        .whereType<String>()
        .take(50);
    _realtime?.connectConversations(ids);
  }

  void _scheduleConversationRefresh() {
    if (!mounted) return;
    _listRefreshTimer?.cancel();
    _listRefreshTimer = Timer(const Duration(milliseconds: 300), () {
      _refreshFromRealtime();
    });
  }

  Future<void> _refreshFromRealtime() async {
    if (!mounted) return;
    if (_listRefreshInFlight) {
      _listRefreshQueued = true;
      return;
    }
    _listRefreshInFlight = true;
    try {
      final next = widget.api.conversations();
      if (mounted) setState(() => _items = next);
      final conversations = await next;
      _syncRealtimeRooms(conversations);
    } catch (_) {
      // Keep the last good list visible; a later socket event or pull-to-refresh retries.
    } finally {
      _listRefreshInFlight = false;
      if (_listRefreshQueued && mounted) {
        _listRefreshQueued = false;
        _scheduleConversationRefresh();
      }
    }
  }

  Future<void> _refresh() async {
    final next = widget.api.conversations();
    setState(() => _items = next);
    final conversations = await next;
    _syncRealtimeRooms(conversations);
  }

  Future<void> _editProfile() async {
    if (_profileBusy) return;
    setState(() => _profileBusy = true);
    TextEditingController? controller;
    try {
      final profile = await widget.api.me();
      if (!mounted) return;
      final user = profile['user'] as Map<String, dynamic>? ?? const {};
      final currentName = user['displayName'] as String? ?? '';
      final username = user['username'] as String? ?? '';
      controller = TextEditingController(text: currentName);
      final formKey = GlobalKey<FormState>();
      final name = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) => StatefulBuilder(
          builder: (sheetContext, setSheetState) => Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(sheetContext).viewInsets.bottom),
            child: Container(
              decoration: const BoxDecoration(
                color: Color(0xFFF8F7FC),
                borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 14, 22, 24),
                  child: Form(
                    key: formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(child: Container(
                          width: 40, height: 4,
                          decoration: BoxDecoration(color: const Color(0xFFD9D6E7),
                            borderRadius: BorderRadius.circular(4)),
                        )),
                        const SizedBox(height: 22),
                        const Text('YOUR IDENTITY', textAlign: TextAlign.center,
                          style: TextStyle(color: Color(0xFF7668DC), fontSize: 10,
                            fontWeight: FontWeight.w900, letterSpacing: 2.2)),
                        const SizedBox(height: 14),
                        Center(child: CinematicParallax(
                          child: CinematicAvatar(
                            label: controller!.text.trim().isEmpty ? currentName : controller.text.trim(),
                            size: 92, paletteIndex: 0,
                          ),
                        )),
                        const SizedBox(height: 12),
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 180),
                          child: Text(
                            controller.text.trim().isEmpty ? currentName : controller.text.trim(),
                            key: ValueKey(controller.text.trim()),
                            textAlign: TextAlign.center, maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Color(0xFF292454), fontSize: 20,
                              fontWeight: FontWeight.w900, letterSpacing: -0.5),
                          ),
                        ),
                        if (username.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text('@$username', textAlign: TextAlign.center,
                            style: const TextStyle(color: Color(0xFF817B9A))),
                        ],
                        const SizedBox(height: 24),
                        TextFormField(
                          controller: controller, autofocus: true, maxLength: 80,
                          textCapitalization: TextCapitalization.words,
                          onChanged: (_) => setSheetState(() {}),
                          decoration: InputDecoration(
                            labelText: 'Display name', hintText: 'How people see you',
                            prefixIcon: const Icon(Icons.badge_outlined),
                            filled: true, fillColor: Colors.white,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(17),
                              borderSide: const BorderSide(color: Color(0xFFE7E3F2))),
                            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(17),
                              borderSide: const BorderSide(color: Color(0xFFE7E3F2))),
                          ),
                          validator: (value) {
                            final normalized = value?.trim() ?? '';
                            if (normalized.isEmpty) return 'Enter a display name.';
                            if (normalized.length > 80) return 'Use 80 characters or fewer.';
                            return null;
                          },
                        ),
                        const SizedBox(height: 10),
                        Row(children: [
                          Expanded(child: OutlinedButton(
                            onPressed: () => Navigator.of(sheetContext).pop(),
                            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                            child: const Text('Cancel'),
                          )),
                          const SizedBox(width: 10),
                          Expanded(child: FilledButton.icon(
                            onPressed: () {
                              if (formKey.currentState?.validate() == true) {
                                Navigator.of(sheetContext).pop(controller!.text.trim());
                              }
                            },
                            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF6557DC),
                              minimumSize: const Size.fromHeight(50),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                            icon: const Icon(Icons.check_rounded),
                            label: const Text('Save profile'),
                          )),
                        ]),
                        const SizedBox(height: 18),
                        const Text('DESIGNED BY SAHIL SANGWAN', textAlign: TextAlign.center,
                          style: TextStyle(color: Color(0xFF9A92C9), fontSize: 9,
                            fontWeight: FontWeight.w800, letterSpacing: 1.8)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      if (name == null || name.trim().isEmpty || name.trim() == currentName) return;
      await widget.api.updateProfile(displayName: name.trim());
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile updated.')),
      );
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      controller?.dispose();
      if (mounted) setState(() => _profileBusy = false);
    }
  }

  Future<void> _openAccountHub() async {
    if (_profileBusy) return;
    Map<String, dynamic> user = const {};
    setState(() => _profileBusy = true);
    try {
      final profile = await widget.api.me();
      user = profile['user'] as Map<String, dynamic>? ?? const {};
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message)));
      return;
    } finally {
      if (mounted) setState(() => _profileBusy = false);
    }
    if (!mounted) return;
    final displayName = user['displayName'] as String? ?? 'Your account';
    final username = user['username'] as String? ?? '';
    final email = user['email'] as String? ?? '';
    final createdAt = DateTime.tryParse(user['createdAt'] as String? ?? '');
    final memberSince = createdAt == null ? '' : 'Member since ${createdAt.toLocal().year}';
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetContext) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFFF8F7FC),
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 38, height: 4,
                decoration: BoxDecoration(color: const Color(0xFFD9D6E7),
                  borderRadius: BorderRadius.circular(4))),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft, end: Alignment.bottomRight,
                    colors: [Color(0xFF292454), Color(0xFF7668DC)]),
                ),
                child: Row(children: [
                  CinematicAvatar(label: displayName, size: 52, paletteIndex: 0),
                  const SizedBox(width: 13),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 17,
                        fontWeight: FontWeight.w800)),
                    if (username.isNotEmpty)
                      Text('@$username', style: const TextStyle(color: Color(0xFFD5D0FF))),
                    if (email.isNotEmpty || memberSince.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        [if (email.isNotEmpty) email, if (memberSince.isNotEmpty) memberSince].join('  •  '),
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xFFE0DCFF), fontSize: 10),
                      ),
                    ],
                    const SizedBox(height: 3),
                    const Text('CHAT ACCOUNT', style: TextStyle(color: Color(0xFFBDB5FF),
                      fontSize: 9, letterSpacing: 1.8, fontWeight: FontWeight.w800)),
                  ])),
                  const Icon(Icons.verified_user_outlined, color: Colors.white70),
                ]),
              ),
              const SizedBox(height: 18),
              _accountHubTile(sheetContext, Icons.account_circle_outlined,
                'Edit profile', 'Update your display name', 'profile'),
              _accountHubTile(sheetContext, Icons.privacy_tip_outlined,
                'Privacy settings', 'Read receipts and online visibility', 'privacy'),
              _accountHubTile(sheetContext, Icons.lock_reset_rounded,
                'Change password', 'Update your sign-in credentials', 'password'),
              _accountHubTile(sheetContext, Icons.devices_rounded,
                'Devices and sessions', 'Review signed-in devices', 'devices'),
              _accountHubTile(sheetContext, Icons.block_rounded,
                'Blocked users', 'Manage people you have blocked', 'blocked'),
              const Divider(height: 20),
              _accountHubTile(sheetContext, Icons.cloud_upload_outlined,
                'Device backup', 'Manage local device backups', 'backup'),
              _accountHubTile(sheetContext, Icons.download_rounded,
                'Export account data', 'Copy a portable JSON export', 'export'),
              _accountHubTile(sheetContext, Icons.info_outline_rounded,
                'How Chat handles your data', 'Understand storage and privacy', 'privacy-info'),
              _accountHubTile(sheetContext, Icons.logout_rounded,
                'Sign out', 'Sign out of this device', 'signout',
                color: const Color(0xFFB9435B)),
              const SizedBox(height: 8),
              const Text('DESIGNED BY SAHIL SANGWAN',
                style: TextStyle(color: Color(0xFF8C84C9), fontSize: 9,
                  fontWeight: FontWeight.w800, letterSpacing: 2)),
              ]),
            ),
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'profile': await _editProfile(); break;
      case 'privacy': await _managePrivacy(); break;
      case 'password': await _changePassword(); break;
      case 'devices':
        await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => InstallationsPage(api: widget.api)));
        break;
      case 'blocked':
        await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => BlockedUsersPage(api: widget.api)));
        break;
      case 'backup':
        await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => DeviceBackupPage(api: widget.api)));
        break;
      case 'export': await _exportAccountData(); break;
      case 'privacy-info': await _showPrivacyNotice(); break;
      case 'signout':
        final confirm = await showDialog<bool>(context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Sign out of Chat?'),
            content: const Text('You can sign back in any time with your account credentials.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Sign out')),
            ],
          ));
        if (confirm == true && mounted) {
          await widget.api.logout();
          if (mounted) widget.onSignOut();
        }
        break;
    }
  }

  Widget _accountHubTile(BuildContext sheetContext, IconData icon,
      String title, String subtitle, String value, {Color? color}) {
    final tint = color ?? const Color(0xFF6254D9);
    return Container(
      margin: const EdgeInsets.only(bottom: 7),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(17),
        border: Border.all(color: const Color(0xFFEAE8F3)),
        boxShadow: [BoxShadow(
          color: const Color(0xFF292454).withOpacity(0.035),
          blurRadius: 12, offset: const Offset(0, 4),
        )],
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17)),
        leading: Container(width: 42, height: 42,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft, end: Alignment.bottomRight,
              colors: [tint.withOpacity(0.16), tint.withOpacity(0.07)],
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(icon, color: tint, size: 21)),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 11)),
        trailing: const Icon(Icons.chevron_right_rounded, color: Color(0xFFAAA6BC)),
        onTap: () => Navigator.pop(sheetContext, value),
      ),
    );
  }

  Future<void> _showPrivacyNotice() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Your privacy in Chat'),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Messages are not end-to-end encrypted. Message text and file contents are sent to and stored by the Chat server so the service can deliver and display them.'),
              SizedBox(height: 12),
              Text('Who can access content?'),
              SizedBox(height: 4),
              Text('Conversation members can see messages shared with them. The server operator and anyone with authorized access to the server or its backups may also be able to access stored content. Use a deployment you trust.'),
              SizedBox(height: 12),
              Text('Files and account data'),
              SizedBox(height: 4),
              Text('Attachments are stored in private object storage. The API issues short-lived upload and download links after checking your account and conversation access. Account exports include message content and private conversation metadata.'),
              SizedBox(height: 12),
              Text('Connection security'),
              SizedBox(height: 4),
              Text('Use Chat only through a deployment configured with HTTPS. Transport encryption protects data in transit, but it does not make server-stored messages end-to-end encrypted.'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _managePrivacy() async {
    if (_profileBusy) return;
    setState(() => _profileBusy = true);
    try {
      final profile = await widget.api.me();
      if (!mounted) return;
      final user = profile['user'] as Map<String, dynamic>? ?? const {};
      var enabled = user['readReceiptsEnabled'] != false;
      var onlineEnabled = user['showOnlineStatus'] != false;
      final selected = await showDialog<List<bool>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Privacy settings'),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Read receipts'),
                subtitle: const Text('When off, others will not see when you have read their messages. Delivery status may still be visible.'),
                value: enabled,
                onChanged: (value) => setDialogState(() => enabled = value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show online status'),
                subtitle: const Text('When off, other members will see you as offline.'),
                value: onlineEnabled,
                onChanged: (value) => setDialogState(() => onlineEnabled = value),
              ),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, [enabled, onlineEnabled]),
                child: const Text('Save')),
            ],
          ),
        ),
      );
      if (selected == null || !mounted) return;
      await widget.api.updatePrivacySettings(readReceiptsEnabled: selected[0], showOnlineStatus: selected[1]);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Privacy settings updated.')));
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _profileBusy = false);
    }
  }

  Future<void> _exportAccountData() async {
    if (_profileBusy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Export account data'),
        content: const Text(
          'Chat will prepare a JSON export of your profile, conversation metadata, '
          'message content, attachment metadata, privacy preferences, blocks and installations. '
          'Message content is included in this export and can be read by the Chat server. '
          'The export may contain sensitive information; copy it only to a trusted location.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Prepare export')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _profileBusy = true);
    try {
      final data = await widget.api.exportMyData();
      if (!mounted) return;
      final limits = data['limits'] as Map<String, dynamic>? ?? const {};
      final json = const JsonEncoder.withIndent('  ').convert(data);
      final copied = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Your export is ready'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${limits['messagesIncluded'] ?? 0} messages included'),
            Text('${limits['attachmentsIncluded'] ?? 0} attachment records included'),
            if (limits['attachmentsTruncated'] == true)
              const Padding(padding: EdgeInsets.only(top: 8),
                child: Text('The export reached the 10,000-attachment limit. Some older attachment records are not included.')),
            if (limits['messagesTruncated'] == true)
              const Padding(padding: EdgeInsets.only(top: 8),
                child: Text('The export reached the 10,000-message limit. Some older messages are not included.')),
            const SizedBox(height: 8),
            const Text('Copy the JSON export to a trusted location. Keep in mind it contains private account and conversation metadata.'),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Close')),
            FilledButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: json));
                if (dialogContext.mounted) Navigator.pop(dialogContext, true);
              },
              icon: const Icon(Icons.copy_rounded),
              label: const Text('Copy JSON'),
            ),
          ],
        ),
      );
      if (copied == true && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Account export copied to clipboard.')));
      }
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not prepare or copy the account export.')));
    } finally {
      if (mounted) setState(() => _profileBusy = false);
    }
  }

  Future<void> _changePassword() async {
    if (_profileBusy) return;
    final current = TextEditingController();
    final next = TextEditingController();
    final confirm = TextEditingController();
    final formKey = GlobalKey<FormState>();
    setState(() => _profileBusy = true);
    try {
      final values = await showDialog<List<String>>(context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Change password'),
          content: SizedBox(width: 420, child: Form(key: formKey, child: Column(
            mainAxisSize: MainAxisSize.min, children: [
              TextFormField(controller: current, obscureText: true,
                decoration: const InputDecoration(labelText: 'Current password'),
                validator: (value) => value == null || value.isEmpty ? 'Enter your current password.' : null),
              const SizedBox(height: 12),
              TextFormField(controller: next, obscureText: true,
                decoration: const InputDecoration(labelText: 'New password'),
                validator: (value) => value == null || value.length < 12
                  ? 'Use at least 12 characters.' : value.length > 128 ? 'Password is too long.' : null),
              const SizedBox(height: 12),
              TextFormField(controller: confirm, obscureText: true,
                decoration: const InputDecoration(labelText: 'Confirm new password'),
                validator: (value) => value != next.text ? 'Passwords do not match.' : null),
            ]))),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(onPressed: () { if (formKey.currentState?.validate() == true) {
              Navigator.pop(dialogContext, [current.text, next.text]);
            }}, child: const Text('Change password')),
          ],
        ));
      if (values == null || !mounted) return;
      await widget.api.changePassword(currentPassword: values[0], newPassword: values[1]);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Password changed. Please sign in again on this and other devices.')));
      widget.onSignOut();
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      current.dispose(); next.dispose(); confirm.dispose();
      if (mounted) setState(() => _profileBusy = false);
    }
  }

  Future<void> _newChat() async {
    _username.clear();
    var results = <Map<String, dynamic>>[];
    var searching = false;
    var query = '';
    String? searchError;
    var requestVersion = 0;
    var dialogOpen = true;
    Map<String, dynamic>? selected;
    try {
      selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Start a conversation'),
          content: SizedBox(width: 420, child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _username,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Search people',
                  hintText: 'Enter a username or name',
                  prefixIcon: Icon(Icons.search_rounded),
                ),
                onChanged: (value) async {
                  query = value.trim();
                  final version = ++requestVersion;
                  if (query.length < 3) {
                    if (dialogOpen && dialogContext.mounted) {
                      setDialogState(() { results = []; searching = false; searchError = null; });
                    }
                    return;
                  }
                  setDialogState(() { searching = true; searchError = null; });
                  final requested = query;
                  try {
                    final found = await widget.api.searchUsers(requested);
                    if (dialogOpen && dialogContext.mounted && query == requested && version == requestVersion) {
                      setDialogState(() { results = found; searching = false; });
                    }
                  } on ChatApiException catch (e) {
                    if (dialogOpen && dialogContext.mounted && query == requested && version == requestVersion) {
                      setDialogState(() { searchError = e.message; searching = false; });
                    }
                  } catch (_) {
                    if (dialogOpen && dialogContext.mounted && query == requested && version == requestVersion) {
                      setDialogState(() { searchError = 'People could not be loaded. Please try again.'; searching = false; });
                    }
                  }
                },
              ),
              const SizedBox(height: 12),
              if (searching) const LinearProgressIndicator(),
              if (searchError != null) Text(searchError!,
                style: TextStyle(color: Theme.of(dialogContext).colorScheme.error)),
              if (query.length < 3) const Text('Type at least 3 characters to find people.'),
              if (query.length >= 3 && !searching && searchError == null && results.isEmpty)
                const Text('No matching people found.'),
              if (results.isNotEmpty) SizedBox(
                height: 240,
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: results.length,
                  itemBuilder: (context, index) {
                    final user = results[index];
                    final display = user['displayName'] as String? ?? user['username'] as String? ?? 'User';
                    final username = user['username'] as String? ?? '';
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(child: Text(display.isEmpty ? '?' : display[0].toUpperCase())),
                      title: Text(display, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('@$username'),
                      trailing: IconButton(
                        tooltip: 'Block @$username',
                        icon: const Icon(Icons.person_off_outlined),
                        onPressed: () async {
                          final confirmed = await showDialog<bool>(
                            context: dialogContext,
                            builder: (confirmContext) => AlertDialog(
                              title: Text('Block @$username?'),
                              content: const Text(
                                'They will no longer be able to find you in search or start a new direct conversation with you. Existing group memberships and messages will remain.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(confirmContext, false),
                                  child: const Text('Cancel'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(confirmContext, true),
                                  child: const Text('Block user'),
                                ),
                              ],
                            ),
                          );
                          if (confirmed != true) return;
                          try {
                            await widget.api.blockUser(username);
                            if (dialogContext.mounted) {
                              setDialogState(() {
                                results = results.where(
                                  (entry) => entry['username'] != username,
                                ).toList();
                              });
                            }
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('@$username blocked.')),
                              );
                            }
                          } on ChatApiException catch (error) {
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(error.message)),
                              );
                            }
                          }
                        },
                      ),
                      onTap: () => Navigator.pop(dialogContext, user),
                    );
                  },
                ),
              ),
            ],
          )),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          ],
        ),
      ),
      );
    } finally {
      dialogOpen = false;
      requestVersion++;
    }
    final name = selected?['username'] as String?;
    if (name == null || name.isEmpty || !mounted) return;
    setState(() => _creating = true);
    try {
      await widget.api.createDirectConversation(name);
      await _refresh();
    } on ChatApiException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally { if (mounted) setState(() => _creating = false); }
  }

  Future<List<Map<String, dynamic>>?> _pickGroupMembers({
    String title = 'Select group members',
    Set<String> excludeUsernames = const {},
  }) async {
    final searchController = TextEditingController();
    final selected = <String, Map<String, dynamic>>{};
    var query = '';
    var results = <Map<String, dynamic>>[];
    var searching = false;
    String? searchError;
    var requestVersion = 0;
    var dialogOpen = true;

    List<Map<String, dynamic>>? picked;
    try {
      picked = await showDialog<List<Map<String, dynamic>>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 440,
              height: (MediaQuery.of(dialogContext).size.height * 0.58)
                  .clamp(280.0, 460.0).toDouble(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: searchController,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Find people',
                      hintText: 'Search by name or username',
                      prefixIcon: Icon(Icons.search_rounded),
                    ),
                    onChanged: (value) async {
                      query = value.trim();
                      final version = ++requestVersion;
                      if (query.length < 3) {
                        if (dialogOpen && dialogContext.mounted) {
                          setDialogState(() {
                            results = [];
                            searching = false;
                            searchError = null;
                          });
                        }
                        return;
                      }
                      final requested = query;
                      setDialogState(() {
                        searching = true;
                        searchError = null;
                      });
                      try {
                        final found = await widget.api.searchUsers(requested);
                        if (dialogOpen && dialogContext.mounted &&
                            version == requestVersion && query == requested) {
                          setDialogState(() {
                            results = found;
                            searching = false;
                          });
                        }
                      } on ChatApiException catch (error) {
                        if (dialogOpen && dialogContext.mounted &&
                            version == requestVersion && query == requested) {
                          setDialogState(() {
                            searchError = error.message;
                            searching = false;
                          });
                        }
                      } catch (_) {
                        if (dialogOpen && dialogContext.mounted &&
                            version == requestVersion && query == requested) {
                          setDialogState(() {
                            searchError = 'People could not be loaded. Please try again.';
                            searching = false;
                          });
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  if (selected.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final entry in selected.entries)
                            InputChip(
                              label: Text('@${entry.key}'),
                              onDeleted: () => setDialogState(
                                () => selected.remove(entry.key)),
                            ),
                        ],
                      ),
                    ),
                  if (searching) const LinearProgressIndicator(),
                  if (searchError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(searchError!,
                        style: TextStyle(color: Theme.of(dialogContext).colorScheme.error)),
                    ),
                  if (query.length < 3)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('Type at least 3 characters to search.')),
                  if (query.length >= 3 && !searching &&
                      searchError == null && results.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('No matching people found.')),
                  Expanded(
                    child: ListView.builder(
                      itemCount: results.length,
                      itemBuilder: (context, index) {
                        final user = results[index];
                        final username = user['username'] as String? ?? '';
                        if (excludeUsernames.contains(username)) return const SizedBox.shrink();
                        final display = user['displayName'] as String? ?? username;
                        final isSelected = selected.containsKey(username);
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            child: Text(display.isEmpty ? '?' : display.substring(0, 1).toUpperCase())),
                          title: Text(display, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text('@$username'),
                          trailing: Icon(
                            isSelected ? Icons.check_circle : Icons.add_circle_outline,
                            color: isSelected ? Theme.of(context).colorScheme.primary : null,
                          ),
                          onTap: username.isEmpty ? null : () => setDialogState(() {
                            if (isSelected) {
                              selected.remove(username);
                            } else {
                              selected[username] = user;
                            }
                          }),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.of(dialogContext).pop(selected.values.toList()),
                child: Text('Select ${selected.length}'),
              ),
            ],
          ),
        ),
      );
    } finally {
      dialogOpen = false;
      requestVersion++;
      searchController.dispose();
    }
    return picked;
  }

  Future<void> _newGroup() async {
    if (_creating) return;
    final titleController = TextEditingController();
    final searchController = TextEditingController();
    final selected = <String, Map<String, dynamic>>{};
    var query = '';
    var results = <Map<String, dynamic>>[];
    var searching = false;
    String? searchError;
    var requestVersion = 0;
    var dialogOpen = true;

    Map<String, dynamic>? result;
    try {
      result = await showDialog<Map<String, dynamic>>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('Create a group'),
            content: SizedBox(
              width: 460,
              height: (MediaQuery.of(dialogContext).size.height * 0.62)
                  .clamp(300.0, 520.0).toDouble(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: titleController,
                    autofocus: true,
                    maxLength: 100,
                    textCapitalization: TextCapitalization.words,
                    onChanged: (_) => setDialogState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Group name',
                      hintText: 'Give your group a name',
                      prefixIcon: Icon(Icons.groups_rounded),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: searchController,
                    decoration: const InputDecoration(
                      labelText: 'Add people',
                      hintText: 'Search by name or username',
                      prefixIcon: Icon(Icons.search_rounded),
                    ),
                    onChanged: (value) async {
                      query = value.trim();
                      final version = ++requestVersion;
                      if (query.length < 3) {
                        if (dialogOpen && dialogContext.mounted) {
                          setDialogState(() {
                            results = [];
                            searching = false;
                            searchError = null;
                          });
                        }
                        return;
                      }
                      final requested = query;
                      setDialogState(() {
                        searching = true;
                        searchError = null;
                      });
                      try {
                        final found = await widget.api.searchUsers(requested);
                        if (dialogOpen && dialogContext.mounted &&
                            version == requestVersion && query == requested) {
                          setDialogState(() {
                            results = found;
                            searching = false;
                          });
                        }
                      } on ChatApiException catch (error) {
                        if (dialogOpen && dialogContext.mounted &&
                            version == requestVersion && query == requested) {
                          setDialogState(() {
                            searchError = error.message;
                            searching = false;
                          });
                        }
                      } catch (_) {
                        if (dialogOpen && dialogContext.mounted &&
                            version == requestVersion && query == requested) {
                          setDialogState(() {
                            searchError = 'People could not be loaded. Please try again.';
                            searching = false;
                          });
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  if (selected.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final entry in selected.entries)
                            InputChip(
                              label: Text('@${entry.key}'),
                              onDeleted: () => setDialogState(
                                () => selected.remove(entry.key)),
                            ),
                        ],
                      ),
                    ),
                  if (searching) const LinearProgressIndicator(),
                  if (searchError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(searchError!,
                        style: TextStyle(color: Theme.of(dialogContext).colorScheme.error)),
                    ),
                  if (query.length < 3)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('Type at least 3 characters to find people.')),
                  if (query.length >= 3 && !searching &&
                      searchError == null && results.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('No matching people found.')),
                  Expanded(
                    child: ListView.builder(
                      itemCount: results.length,
                      itemBuilder: (context, index) {
                        final user = results[index];
                        final username = user['username'] as String? ?? '';
                        final display = user['displayName'] as String? ?? username;
                        final isSelected = selected.containsKey(username);
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            child: Text(display.isEmpty ? '?' : display.substring(0, 1).toUpperCase())),
                          title: Text(display, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text('@$username'),
                          trailing: Icon(
                            isSelected ? Icons.check_circle : Icons.add_circle_outline,
                            color: isSelected ? Theme.of(context).colorScheme.primary : null,
                          ),
                          onTap: username.isEmpty ? null : () => setDialogState(() {
                            if (isSelected) {
                              selected.remove(username);
                            } else {
                              selected[username] = user;
                            }
                          }),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: titleController.text.trim().isEmpty || selected.isEmpty
                    ? null
                    : () => Navigator.of(dialogContext).pop({
                        'title': titleController.text.trim(),
                        'members': selected.values.toList(),
                      }),
                icon: const Icon(Icons.group_add_rounded),
                label: Text('Create group · ${selected.length}'),
              ),
            ],
          ),
        ),
      );
    } finally {
      dialogOpen = false;
      requestVersion++;
      titleController.dispose();
      searchController.dispose();
    }

    if (result == null || !mounted) return;
    final title = result['title'] as String?;
    final members = result['members'] as List<Map<String, dynamic>>?;
    if (title == null || title.isEmpty || members == null || members.isEmpty) return;

    setState(() => _creating = true);
    try {
      await widget.api.createGroupConversation(
        title: title,
        participantUsernames: members
            .map((user) => user['username'])
            .whereType<String>()
            .toList(),
      );
      await _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$title created.')),
        );
      }
    } on ChatApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.message)),
        );
      }
    } catch (error) {
      debugPrint('Group creation failed: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('The group could not be created. Please try again.')),
        );
      }
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _manageConversationPreferences(Map<String, dynamic> item) async {
    final id = item['id'] as String?;
    if (id == null) return;
    final preferences = item['myPreferences'] as Map<String, dynamic>? ?? const {};
    final archived = preferences['archivedAt'] != null;
    final muteValue = preferences['mutedUntil'];
    final mutedUntil = muteValue is String && (DateTime.tryParse(muteValue)?.isAfter(DateTime.now()) ?? false) ? muteValue : null;
    final pinned = preferences['pinnedAt'] != null;
    final choice = await showModalBottomSheet<String>(context: context, builder: (sheetContext) => SafeArea(child: Wrap(children: [
      ListTile(leading: Icon(pinned ? Icons.push_pin_outlined : Icons.push_pin), title: Text(pinned ? 'Unpin conversation' : 'Pin conversation to top'), onTap: () => Navigator.pop(sheetContext, 'pin')),
      ListTile(leading: Icon(archived ? Icons.unarchive_outlined : Icons.archive_outlined), title: Text(archived ? 'Unarchive conversation' : 'Archive conversation'), onTap: () => Navigator.pop(sheetContext, 'archive')),
      ListTile(leading: Icon(mutedUntil == null ? Icons.notifications_off_outlined : Icons.notifications_active_outlined), title: Text(mutedUntil == null ? 'Mute for 8 hours' : 'Unmute conversation'), onTap: () => Navigator.pop(sheetContext, 'mute')),
    ])));
    if (choice == null || !mounted) return;
    try {
      if (choice == 'pin') {
        await widget.api.updateConversationPreferences(id, pinned: !pinned);
      } else if (choice == 'archive') {
        await widget.api.updateConversationPreferences(id, archived: !archived);
      } else if (mutedUntil == null) {
        await widget.api.updateConversationPreferences(id, mutedUntil: DateTime.now().add(const Duration(hours: 8)).toUtc().toIso8601String());
      } else {
        await widget.api.updateConversationPreferences(id, clearMute: true);
      }
      await _refresh();
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  Future<void> _manageGroup(Map<String, dynamic> item) async {
    final id = item['id'] as String?;
    if (id == null) return;
    final myRole = (item['myMembership'] as Map?)?['role'] as String? ?? 'MEMBER';
    final canManage = myRole == 'OWNER' || myRole == 'ADMIN';
    final isOwner = myRole == 'OWNER';
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(child: Wrap(children: [
        if (canManage) ...[
          ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Rename group'),
            onTap: () => Navigator.pop(sheetContext, 'rename')),
          ListTile(leading: const Icon(Icons.person_add_alt_1), title: const Text('Add members'),
            onTap: () => Navigator.pop(sheetContext, 'add')),
          ListTile(leading: const Icon(Icons.person_remove_outlined), title: const Text('Remove a member'),
            onTap: () => Navigator.pop(sheetContext, 'remove')),
        ],
        if (isOwner) ...[
          ListTile(leading: const Icon(Icons.admin_panel_settings_outlined), title: const Text('Manage member roles'),
            onTap: () => Navigator.pop(sheetContext, 'roles')),
          ListTile(leading: const Icon(Icons.workspace_premium_outlined), title: const Text('Transfer ownership'),
            onTap: () => Navigator.pop(sheetContext, 'transfer')),
        ],
        ListTile(leading: const Icon(Icons.exit_to_app_rounded), title: const Text('Leave group'),
          onTap: () => Navigator.pop(sheetContext, 'leave')),
      ])),
    );
    if (action == null || !mounted) return;

    if (action == 'leave') {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Leave group?'),
          content: const Text('You will stop receiving new group messages. Your existing message history will remain.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Leave')),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
      try {
        await widget.api.leaveGroup(id);
        await _refresh();
      } on ChatApiException catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }

    if (action == 'transfer') {
      final entries = item['memberships'] is List
          ? (item['memberships'] as List).whereType<Map<String, dynamic>>().toList()
          : <Map<String, dynamic>>[];
      final candidates = entries
          .where((entry) => (entry['role'] as String? ?? 'MEMBER') != 'OWNER')
          .map((entry) => entry['user'])
          .whereType<Map<String, dynamic>>()
          .where((user) => user['username'] is String)
          .toList();
      if (candidates.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Add another member before transferring ownership.')));
        return;
      }
      final username = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Choose the new group owner'),
          content: SizedBox(width: 420, child: ListView(shrinkWrap: true,
            children: candidates.map((user) => ListTile(
              title: Text(user['displayName'] as String? ?? user['username'] as String),
              subtitle: Text('@${user['username']}'),
              onTap: () => Navigator.pop(dialogContext, user['username'] as String),
            )).toList(),
          )),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'))],
        ),
      );
      if (username == null || !mounted) return;
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Transfer ownership?'),
          content: Text('$username will become the group owner. You will become an admin.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Transfer')),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
      try {
        await widget.api.transferGroupOwnership(id, username);
        await _refresh();
      } on ChatApiException catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }

    if (action == 'roles') {
      final memberships = item['memberships'];
      final entries = memberships is List
          ? memberships.whereType<Map<String, dynamic>>().toList()
          : <Map<String, dynamic>>[];
      final members = entries.where((entry) => (entry['role'] as String? ?? 'MEMBER') != 'OWNER')
          .map((entry) => entry['user']).whereType<Map<String, dynamic>>()
          .where((user) => user['username'] is String).toList();
      if (members.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('There are no other active members yet.')));
        return;
      }
      final selected = await showDialog<Map<String, String>>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Manage member roles'),
          content: SizedBox(width: 420, child: ListView(shrinkWrap: true,
            children: members.map((member) {
              final username = member['username'] as String;
              final entry = entries.firstWhere((value) =>
                (value['user'] as Map?)?['username'] == username);
              final role = entry['role'] as String? ?? 'MEMBER';
              final display = member['displayName'] as String? ?? username;
              final nextRole = role == 'ADMIN' ? 'MEMBER' : 'ADMIN';
              return ListTile(title: Text(display),
                subtitle: Text('$username · ${role.toLowerCase()}'),
                trailing: TextButton(
                  onPressed: () => Navigator.pop(dialogContext,
                    {'username': username, 'role': nextRole}),
                  child: Text(role == 'ADMIN' ? 'Demote' : 'Promote')));
            }).toList(),
          )),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'))],
        ),
      );
      if (selected == null || !mounted) return;
      try {
        await widget.api.updateGroupMemberRole(id, selected['username']!, selected['role']!);
        await _refresh();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${selected['username']} is now ${selected['role']!.toLowerCase()}.'),
        ));
      } on ChatApiException catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }

    if (action == 'add') {
      final currentUsernames = (item['memberships'] as List? ?? const [])
          .whereType<Map>()
          .map((entry) => (entry['user'] as Map?)?['username'])
          .whereType<String>()
          .toSet();
      final members = await _pickGroupMembers(
        title: 'Add members', excludeUsernames: currentUsernames);
      if (members == null || members.isEmpty || !mounted) return;
      try {
        final usernames = members.map((user) => user['username'] as String).toList();
        await widget.api.addGroupMembers(id, usernames);
        await _refresh();
      } on ChatApiException catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }

    if (action == 'rename') {
      final value = TextEditingController(text: item['title'] as String? ?? '');
      final answer = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Rename group'),
          content: TextField(
            controller: value,
            autofocus: true,
            maxLength: 100,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Group name'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final next = value.text.trim();
                if (next.isNotEmpty) Navigator.pop(dialogContext, next);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      );
      value.dispose();
      if (answer == null || !mounted) return;
      try {
        await widget.api.updateGroupTitle(id, answer);
        await _refresh();
      } on ChatApiException catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }

    final entries = (item['memberships'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .where((entry) => (entry['role'] as String? ?? 'MEMBER') != 'OWNER')
        .toList();
    final candidates = entries
        .map((entry) => entry['user'])
        .whereType<Map<String, dynamic>>()
        .where((user) => user['username'] is String)
        .toList();
    if (candidates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('There are no removable members in this group.')));
      return;
    }
    final username = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove a member'),
        content: SizedBox(
          width: 420,
          child: ListView(
            shrinkWrap: true,
            children: candidates.map((user) {
              final name = user['username'] as String;
              final display = user['displayName'] as String? ?? name;
              return ListTile(
                leading: CircleAvatar(child: Text(
                  display.isEmpty ? '?' : display.substring(0, 1).toUpperCase())),
                title: Text(display),
                subtitle: Text('@$name'),
                trailing: const Icon(Icons.person_remove_outlined),
                onTap: () => Navigator.pop(dialogContext, name),
              );
            }).toList(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel')),
        ],
      ),
    );
    if (username == null || !mounted) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove member?'),
        content: Text('@$username will be removed from this group.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(dialogContext).colorScheme.error),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      await widget.api.removeGroupMember(id, username);
      await _refresh();
    } on ChatApiException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  String _title(Map<String, dynamic> item) {
    final title = item['title'] as String?;
    if (title != null && title.isNotEmpty) return title;
    final memberships = item['memberships'];
    if (memberships is List) {
      final names = memberships.whereType<Map<String, dynamic>>()
        .map((m) => m['user']).whereType<Map<String, dynamic>>()
        .map((u) => u['displayName'] as String? ?? u['username'] as String? ?? '')
        .where((s) => s.isNotEmpty).toList();
      if (names.isNotEmpty) return names.join(', ');
    }
    return 'Conversation';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 34, height: 34, decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          gradient: const LinearGradient(colors: [Color(0xFF9B8CFF), Color(0xFF6254D9)])),
          child: const Icon(Icons.forum_rounded, color: Colors.white, size: 19)),
        const SizedBox(width: 10),
        const Text('Chat', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.5)),
      ]),
        actions: [
          IconButton(
            tooltip: 'Create group',
            onPressed: _creating ? null : _newGroup,
            icon: const Icon(Icons.group_add_rounded),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: IconButton(
              tooltip: 'Account and settings',
              onPressed: _profileBusy ? null : _openAccountHub,
              icon: _profileBusy
                  ? const SizedBox(width: 20, height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Container(
                      width: 34, height: 34,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: const LinearGradient(
                          colors: [Color(0xFF9B8CFF), Color(0xFF6254D9)]),
                      ),
                      child: const Icon(Icons.person_rounded, color: Colors.white, size: 20),
                    ),
            ),
          ),
        ],
      ),
      body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760),
        child: Padding(padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.0, end: 1.0),
              duration: const Duration(milliseconds: 850),
              curve: Curves.easeOutCubic,
              builder: (context, progress, child) => Opacity(
                opacity: progress,
                child: Transform.translate(
                  offset: Offset(0, 18 * (1 - progress)),
                  child: child,
                ),
              ),
              child: CinematicParallax(
                child: Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(22, 22, 22, 21),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(26),
                  gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                    colors: [Color(0xFF292454), Color(0xFF5143A8), Color(0xFF7668DC)]),
                  boxShadow: [BoxShadow(color: const Color(0xFF6558E8).withOpacity(0.18), blurRadius: 24, offset: const Offset(0, 10))],
                ),
                child: Stack(children: [
                  const Positioned.fill(
                    child: IgnorePointer(
                      child: CinematicDepthField(opacity: 0.34, tint: Color(0xFFD8D2FF)),
                    ),
                  ),
                  Positioned(
                    right: -34,
                    top: -43,
                    child: const CinematicOrbBadge(size: 104),
                  ),
                  Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      const Expanded(child: Text('YOUR SPACE,\nYOUR PEOPLE.', style: TextStyle(color: Colors.white, fontSize: 24, height: 1.12, fontWeight: FontWeight.w900, letterSpacing: -0.7))),
                      TweenAnimationBuilder<double>(
                        tween: Tween(begin: -0.12, end: 0.0),
                        duration: const Duration(milliseconds: 1000),
                        curve: Curves.easeOutBack,
                        builder: (context, angle, child) => Transform.rotate(angle: angle, child: child),
                        child: Container(
                          width: 54,
                          height: 54,
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.13),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: Colors.white24),
                          ),
                          child: const Icon(Icons.forum_rounded, color: Colors.white, size: 28),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 10),
                    Text('Every conversation starts somewhere.', style: TextStyle(color: Colors.white.withOpacity(0.78), fontSize: 13)),
                    const SizedBox(height: 15),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.lock_outline_rounded, color: Color(0xFFD8D2FF), size: 13),
                      const SizedBox(width: 6),
                      Text('YOUR SPACE TO CONNECT', style: TextStyle(
                        color: Colors.white.withOpacity(0.72),
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.6,
                      )),
                    ]),
                  ]),
                ]),
                ),
              ),
            ),
            const SizedBox(height: 22),
            Row(children: [
              Expanded(child: Text('Your conversations', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.5))),
              Text('CHAT', style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.w900, letterSpacing: 2)),
            ]),
            const SizedBox(height: 13),
            Expanded(child: FutureBuilder<List<Map<String, dynamic>>>(future: _items,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done && !snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) return _EmptyState(icon: Icons.cloud_off_rounded,
                  title: 'Could not load conversations', subtitle: snapshot.error.toString(),
                  action: TextButton(onPressed: _refresh, child: const Text('Try again')));
                final list = snapshot.data ?? const [];
                if (list.isEmpty) return _EmptyState(icon: Icons.forum_rounded,
                  title: 'Your chats will appear here',
                  subtitle: 'Start a conversation to say hello.');
                final searched = ConversationList.filter(list, _conversationQuery);
                final filtered = searched.where((conversation) {
                  final preferences = conversation['myPreferences'] as Map<String, dynamic>? ?? const {};
                  final archived = preferences['archivedAt'] != null;
                  final unreadCount = (conversation['unreadCount'] as num?)?.toInt() ?? 0;
                  return archived == _showArchived && (!_showUnreadOnly || unreadCount > 0);
                }).toList();
                return Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 0, 0, 12),
                    child: TextField(
                      onChanged: (value) => setState(() => _conversationQuery = value),
                      decoration: InputDecoration(
                        hintText: 'Search conversations or people',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _conversationQuery.isEmpty ? null : IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => setState(() => _conversationQuery = ''),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        ChoiceChip(label: const Text('All chats'),
                          selected: !_showArchived && !_showUnreadOnly,
                          onSelected: (_) => setState(() {
                            _showArchived = false;
                            _showUnreadOnly = false;
                          })),
                        ChoiceChip(label: const Text('Unread'),
                          avatar: const Icon(Icons.mark_chat_unread_outlined, size: 16),
                          selected: _showUnreadOnly,
                          onSelected: (_) => setState(() {
                            _showArchived = false;
                            _showUnreadOnly = !_showUnreadOnly;
                          })),
                        ChoiceChip(label: const Text('Archived'),
                          selected: _showArchived,
                          onSelected: (_) => setState(() {
                            _showArchived = true;
                            _showUnreadOnly = false;
                          })),
                      ],
                    ),
                  ),
                  Expanded(child: filtered.isEmpty
                    ? _EmptyState(icon: Icons.search_off_rounded,
                        title: _showArchived ? 'No archived conversations' : _showUnreadOnly ? 'You are all caught up' : 'No matching conversations',
                        subtitle: _showArchived
                          ? 'Conversations you archive will appear here.'
                          : _showUnreadOnly ? 'Unread conversations will appear here.' : 'Try another name or username.',
                        action: _conversationQuery.isNotEmpty
                          ? TextButton.icon(
                              onPressed: () => setState(() => _conversationQuery = ''),
                              icon: const Icon(Icons.close_rounded),
                              label: const Text('Clear search'))
                          : _showArchived
                            ? TextButton(
                                onPressed: () => setState(() => _showArchived = false),
                                child: const Text('Back to all chats'))
                            : null)
                    : RefreshIndicator(onRefresh: _refresh, child: ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const Divider(height: 1, indent: 76),
                      itemBuilder: (context, i) {
                        final conversation = filtered[i];
                        final title = _title(conversation);
                        final unreadCount = (conversation['unreadCount'] as num?)?.toInt() ?? 0;
                        final isGroup = conversation['type'] == 'GROUP';
                        final avatarIndex = title.codeUnits.fold<int>(0, (sum, unit) => sum + unit) % _avatarPalette.length;
                        final messages = conversation['messages'];
                        final latestMessage = messages is List && messages.isNotEmpty && messages.first is Map
                            ? Map<String, dynamic>.from(messages.first as Map)
                            : null;
                        final memberships = conversation['memberships'];
                        final recipientIds = memberships is List
                            ? memberships.whereType<Map>().map((membership) => membership['user'] is Map
                                ? (membership['user'] as Map)['id'] : null)
                                .whereType<String>().toSet()
                            : <String>{};
                        final receiptLabel = latestMessage?['isMine'] == true
                            ? MessageReceiptStatus.label(message: latestMessage!,
                                recipientIds: recipientIds, isGroup: isGroup)
                            : null;
                        final preview = ConversationList.preview(conversation, now: DateTime.now());
                        return TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0, end: 1),
                          duration: Duration(milliseconds: 360 + (i.clamp(0, 8) * 35).toInt()),
                          curve: Curves.easeOutCubic,
                          builder: (context, progress, child) => Opacity(
                            opacity: progress,
                            child: Transform.translate(
                              offset: Offset(0, 12 * (1 - progress)),
                              child: child,
                            ),
                          ),
                          child: AnimatedContainer(
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                          margin: const EdgeInsets.only(bottom: 10),
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              begin: Alignment.topLeft, end: Alignment.bottomRight,
                              colors: [Color(0xFFFFFFFF), Color(0xFFFCFBFF)],
                            ),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: const Color(0xFFE9E6F4)),
                            boxShadow: [BoxShadow(
                              color: const Color(0xFF211A55).withOpacity(0.045),
                              blurRadius: 18, offset: const Offset(0, 6),
                            )],
                          ),
                          child: ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          leading: CinematicAvatar(
                            label: title,
                            size: 52,
                            paletteIndex: avatarIndex,
                            isGroup: isGroup,
                          ),
                          title: Row(children: [
                            if ((conversation['myPreferences'] as Map<String, dynamic>?)?['pinnedAt'] != null)
                              Padding(padding: const EdgeInsets.only(right: 6), child: Icon(Icons.push_pin, size: 15, color: theme.colorScheme.primary)),
                            Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w700))),
                          ]),
                          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min, children: [
                              Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis),
                              if (receiptLabel != null)
                                Padding(padding: const EdgeInsets.only(top: 3),
                                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                                    Icon(receiptLabel.startsWith('Seen')
                                      ? Icons.done_all_rounded : Icons.done_rounded,
                                      size: 13, color: receiptLabel.startsWith('Seen')
                                        ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant),
                                    const SizedBox(width: 4),
                                    Flexible(child: Text(receiptLabel, maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall?.copyWith(
                                        color: theme.colorScheme.onSurfaceVariant))),
                                  ])),
                            ]),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            if (unreadCount > 0)
                              Padding(
                                padding: const EdgeInsets.only(right: 5),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.primary.withOpacity(0.10),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: theme.colorScheme.primary.withOpacity(0.16)),
                                  ),
                                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                                    Icon(Icons.mark_chat_unread_rounded,
                                      size: 13, color: theme.colorScheme.primary),
                                    const SizedBox(width: 5),
                                    Text(unreadCount > 99 ? '99+' : '$unreadCount',
                                      style: TextStyle(
                                        color: theme.colorScheme.primary,
                                        fontSize: 11, fontWeight: FontWeight.w800)),
                                  ]),
                                ),
                              ),
                            IconButton(tooltip: 'Conversation settings', icon: const Icon(Icons.more_horiz_rounded), onPressed: () => _manageConversationPreferences(conversation)),
                            if (conversation['type'] == 'GROUP')
                              IconButton(tooltip: 'Manage group', icon: const Icon(Icons.more_vert),
                                onPressed: () => _manageGroup(conversation)),
                            const Icon(Icons.chevron_right_rounded),
                          ]),
                          onTap: () async {
                            await Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) => ChatThreadPage(api: widget.api,
                                conversation: {...conversation, 'title': title}),
                            ));
                            if (mounted) await _refresh();
                          })));
                      }))),
                ]);
              })),
          ])))),
      floatingActionButton: FloatingActionButton.extended(onPressed: _creating ? null : _newChat,
        icon: _creating ? const SizedBox(width: 18, height: 18,
          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
          : const Icon(Icons.edit_rounded), label: const Text('New chat')),
    );
  }
}

class InstallationsPage extends StatefulWidget {
  const InstallationsPage({super.key, required this.api});
  final ChatApi api;

  @override
  State<InstallationsPage> createState() => _InstallationsPageState();
}

class _InstallationsPageState extends State<InstallationsPage> {
  late Future<List<Map<String, dynamic>>> _installations;
  late Future<String> _currentId;
  bool _revoking = false;

  @override
  void initState() {
    super.initState();
    _installations = widget.api.installations();
    _currentId = widget.api.currentInstallationId();
  }

  Future<void> _refresh() async {
    final next = widget.api.installations();
    setState(() { _installations = next; });
    await next;
  }

  Future<void> _revokeOtherInstallations() async {
    if (_revoking) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sign out other devices?'),
        content: const Text('Every other active installation will be signed out and its sessions and cryptographic device keys revoked. This device will stay signed in.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Sign out others')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _revoking = true);
    try {
      final count = await widget.api.revokeOtherInstallations();
      await _refresh();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(count == 0
          ? 'No other active installations were found.'
          : 'Signed out $count other ${count == 1 ? 'installation' : 'installations'}.')));
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _revoking = false);
    }
  }

  Future<void> _revoke(Map<String, dynamic> item) async {
    if (_revoking) return;
    final id = item['id'] as String?;
    if (id == null) return;
    final label = item['label'] as String? ?? 'This installation';
    setState(() => _revoking = true);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Revoke this installation?'),
        content: Text('$label will be signed out and its active sessions will be revoked. Other installations remain signed in.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true),
            child: const Text('Revoke')),
        ],
      ),
    );
    if (confirmed != true || !mounted) { if (mounted) setState(() => _revoking = false); return; }
    try {
      await widget.api.revokeInstallation(id);
      await _refresh();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Installation revoked.')));
    } on ChatApiException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _revoking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Devices and sessions')),
      body: FutureBuilder<List<dynamic>>(
        future: Future.wait<dynamic>([_installations, _currentId]),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(child: Padding(padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.cloud_off_rounded, size: 40),
                const SizedBox(height: 12),
                Text('Could not load sessions: ${snapshot.error}',
                  textAlign: TextAlign.center),
                TextButton(onPressed: _refresh, child: const Text('Try again')),
              ])));
          }
          final items = snapshot.data![0] as List<Map<String, dynamic>>;
          final currentId = snapshot.data![1] as String;
          if (items.isEmpty) {
            return const Center(child: Text('No active installations found.'));
          }
          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text('Signed-in installations',
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                Text('Revoke an installation you no longer use. Revocation blocks its refresh tokens, API access and realtime connections.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant)),
                const SizedBox(height: 18),
                SizedBox(width: double.infinity, child: OutlinedButton.icon(
                  onPressed: _revoking ? null : _revokeOtherInstallations,
                  icon: _revoking
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.logout_rounded),
                  label: const Text('Sign out other devices'),
                )),
                const SizedBox(height: 8),
                for (final item in items) ...[
                  Card(
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      leading: CircleAvatar(
                        backgroundColor: theme.colorScheme.primaryContainer,
                        child: Icon(Icons.devices_rounded, color: theme.colorScheme.primary)),
                      title: Text(item['label'] as String? ?? 'Chat installation',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Text('Last active: ${item['lastSeenAt'] ?? 'Unknown'}')),
                      trailing: (item['id'] == currentId)
                        ? const Chip(label: Text('This device'))
                        : IconButton(
                            tooltip: 'Revoke installation',
                            color: theme.colorScheme.error,
                            onPressed: _revoking ? null : () => _revoke(item),
                            icon: const Icon(Icons.remove_circle_outline_rounded)),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Text('Revoking an installation signs it out and blocks future API and realtime access. It cannot remotely erase data already stored on an offline device.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant)),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.icon, required this.title, required this.subtitle, this.action});
  final IconData icon;
  final String title, subtitle;
  final Widget? action;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 76, height: 76, decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer, borderRadius: BorderRadius.circular(26)),
        child: Icon(icon, size: 36, color: theme.colorScheme.primary)),
      const SizedBox(height: 18),
      Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        textAlign: TextAlign.center),
      const SizedBox(height: 6),
      Text(subtitle, style: theme.textTheme.bodyMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant), textAlign: TextAlign.center),
      if (action != null) action!,
    ]));
  }
}


class BlockedUsersPage extends StatefulWidget {
  const BlockedUsersPage({super.key, required this.api});
  final ChatApi api;

  @override
  State<BlockedUsersPage> createState() => _BlockedUsersPageState();
}

class _BlockedUsersPageState extends State<BlockedUsersPage> {
  late Future<List<Map<String, dynamic>>> _blocked;
  final _username = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _blocked = widget.api.blockedUsers();
  }

  @override
  void dispose() {
    _username.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final next = widget.api.blockedUsers();
    setState(() => _blocked = next);
    await next;
  }

  Future<void> _block() async {
    final username = _username.text.trim();
    if (username.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.api.blockUser(username);
      _username.clear();
      await _refresh();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('@${username.toLowerCase()} blocked.')));
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unblock(Map<String, dynamic> user) async {
    final username = user['username'] as String?;
    if (username == null || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.api.unblockUser(username);
      await _refresh();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('@$username unblocked.')));
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Blocked users')),
      body: Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Row(children: [
              Expanded(child: TextField(
                controller: _username,
                enabled: !_busy,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _block(),
                decoration: const InputDecoration(
                  labelText: 'Username to block',
                  prefixIcon: Icon(Icons.person_off_outlined),
                ),
              )),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: _busy ? null : _block,
                child: const Text('Block'),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Text(
              'Blocked accounts cannot find you in search or start a new direct chat with you. Existing group memberships and messages are not automatically removed.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          Expanded(child: FutureBuilder<List<Map<String, dynamic>>>(
            future: _blocked,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Could not load blocked users.'),
                    TextButton(onPressed: _refresh, child: const Text('Try again')),
                  ],
                ));
              }
              final users = snapshot.data ?? const [];
              if (users.isEmpty) {
                return const Center(child: Text('You have not blocked anyone.'));
              }
              return RefreshIndicator(
                onRefresh: _refresh,
                child: ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: users.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final user = users[index];
                    final username = user['username'] as String? ?? '';
                    final display = user['displayName'] as String? ?? username;
                    return ListTile(
                      leading: CircleAvatar(
                        child: Text(display.isEmpty ? '?' : display[0].toUpperCase())),
                      title: Text(display),
                      subtitle: Text('@$username'),
                      trailing: TextButton(
                        onPressed: _busy ? null : () => _unblock(user),
                        child: const Text('Unblock'),
                      ),
                    );
                  },
                ),
              );
            },
          )),
        ]),
      )),
    );
  }
}

