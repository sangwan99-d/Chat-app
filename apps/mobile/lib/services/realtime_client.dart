import 'dart:async';
import 'dart:math' as math;
import 'package:socket_io_client/socket_io_client.dart' as IO;

typedef RealtimeTokenProvider = Future<String?> Function();

class RealtimeClient {
  RealtimeClient({required this.baseUrl, required this.tokenProvider});
  final String baseUrl;
  final RealtimeTokenProvider tokenProvider;
  IO.Socket? _socket;
  Timer? _retryTimer;
  final Set<String> _conversationIds = <String>{};
  String? _activeTypingConversationId;
  int _retryAttempt = 0;
  bool _disposed = false;
  bool _connecting = false;
  bool _replacingSocket = false;

  final _messages = StreamController<Map<String, dynamic>>.broadcast();
  final _receipts = StreamController<Map<String, dynamic>>.broadcast();
  final _messageDeletions = StreamController<Map<String, dynamic>>.broadcast();
  final _messageEdits = StreamController<Map<String, dynamic>>.broadcast();
  final _reactions = StreamController<Map<String, dynamic>>.broadcast();
  final _pins = StreamController<Map<String, dynamic>>.broadcast();
  final _connection = StreamController<bool>.broadcast();
  final _presenceUpdates = StreamController<Map<String, dynamic>>.broadcast();
  final _presenceSnapshots = StreamController<Map<String, dynamic>>.broadcast();
  final _typingUpdates = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get messages => _messages.stream;
  Stream<Map<String, dynamic>> get receipts => _receipts.stream;
  Stream<Map<String, dynamic>> get messageDeletions => _messageDeletions.stream;
  Stream<Map<String, dynamic>> get messageEdits => _messageEdits.stream;
  Stream<Map<String, dynamic>> get reactions => _reactions.stream;
  Stream<Map<String, dynamic>> get pins => _pins.stream;
  Stream<bool> get connectionChanges => _connection.stream;
  Stream<Map<String, dynamic>> get presenceUpdates => _presenceUpdates.stream;
  Stream<Map<String, dynamic>> get presenceSnapshots => _presenceSnapshots.stream;
  Stream<Map<String, dynamic>> get typingUpdates => _typingUpdates.stream;

  void connect(String conversationId) {
    _activeTypingConversationId = conversationId;
    connectConversations([conversationId]);
  }

  /// Subscribes to a bounded set of conversation rooms using one authenticated
  /// socket. The server enforces membership and a 50-room limit per socket.
  void connectConversations(Iterable<String> conversationIds) {
    if (_disposed) return;
    final next = conversationIds.where((id) => id.isNotEmpty).take(50).toSet();
    final removed = _conversationIds.difference(next);
    final added = next.difference(_conversationIds);
    _conversationIds
      ..removeAll(removed)
      ..addAll(added);
    final socket = _socket;
    if (socket != null && socket.connected) {
      for (final id in removed) {
        socket.emit('conversation:leave', {'conversationId': id});
      }
      for (final id in added) {
        socket.emit('conversation:join', {'conversationId': id});
      }
    }
    if (socket == null) {
      _retryTimer?.cancel();
      _retryTimer = null;
      _retryAttempt = 0;
      unawaited(_connectWithFreshToken());
    }
  }

  Future<void> _connectWithFreshToken() async {
    if (_disposed || _connecting) return;
    _connecting = true;
    try {
      final token = await tokenProvider();
      if (_disposed) return;
      if (token == null || token.isEmpty) {
        _connection.add(false);
        _scheduleReconnect();
        return;
      }
      _replaceSocket();
      final apiUri = Uri.parse(baseUrl);
      final socket = IO.io('${apiUri.origin}/realtime', IO.OptionBuilder()
          .setTransports(['websocket'])
          .setAuth({'token': token})
          .disableReconnection()
          .enableForceNew()
          .build());
      _socket = socket;
      socket.onConnect((_) {
        _retryAttempt = 0;
        _connection.add(true);
        for (final conversationId in _conversationIds) {
          socket.emit('conversation:join', {'conversationId': conversationId});
        }
      });
      socket.onDisconnect((_) {
        _connection.add(false);
        if (!_replacingSocket) _scheduleReconnect();
      });
      socket.onConnectError((_) {
        _connection.add(false);
        if (!_replacingSocket) _scheduleReconnect();
      });
      socket.on('message:new', (data) { if (data is Map) _messages.add(Map<String, dynamic>.from(data)); });
      socket.on('message:edited', (data) { if (data is Map) _messageEdits.add(Map<String, dynamic>.from(data)); });
      socket.on('message:deleted', (data) { if (data is Map) _messageDeletions.add(Map<String, dynamic>.from(data)); });
      socket.on('message:reaction', (data) { if (data is Map) _reactions.add(Map<String, dynamic>.from(data)); });
      socket.on('message:pinned', (data) { if (data is Map) _pins.add(Map<String, dynamic>.from(data)); });
      socket.on('message:receipt', (data) { if (data is Map) _receipts.add(Map<String, dynamic>.from(data)); });
      socket.on('presence:update', (data) { if (data is Map) _presenceUpdates.add(Map<String, dynamic>.from(data)); });
      socket.on('presence:snapshot', (data) { if (data is Map) _presenceSnapshots.add(Map<String, dynamic>.from(data)); });
      socket.on('typing:update', (data) { if (data is Map) _typingUpdates.add(Map<String, dynamic>.from(data)); });
    } catch (_) {
      if (!_disposed) { _connection.add(false); _scheduleReconnect(); }
    } finally {
      _connecting = false;
    }
  }

  void _replaceSocket() {
    _replacingSocket = true;
    try { _socket?.dispose(); _socket = null; }
    finally { _replacingSocket = false; }
  }

  void _scheduleReconnect() {
    if (_disposed || _retryTimer?.isActive == true) return;
    final exponent = math.min(_retryAttempt, 5).toInt();
    final delay = Duration(seconds: math.min(30, 1 << exponent).toInt());
    _retryAttempt++;
    _retryTimer = Timer(delay, () { _retryTimer = null; unawaited(_connectWithFreshToken()); });
  }

  void setTyping(bool typing) {
    final conversationId = _activeTypingConversationId;
    if (conversationId != null) setTypingInConversation(conversationId, typing);
  }

  void setTypingInConversation(String conversationId, bool typing) {
    final socket = _socket;
    if (_disposed || socket == null || !socket.connected || !_conversationIds.contains(conversationId)) return;
    socket.emit('conversation:typing', {'conversationId': conversationId, 'typing': typing});
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    _conversationIds.clear();
    _activeTypingConversationId = null;
    _replaceSocket();
    _messages.close(); _receipts.close(); _messageDeletions.close(); _messageEdits.close();
    _reactions.close(); _pins.close(); _connection.close();
    _presenceUpdates.close(); _presenceSnapshots.close(); _typingUpdates.close();
  }
}
