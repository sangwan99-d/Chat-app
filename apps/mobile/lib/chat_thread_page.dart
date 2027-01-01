// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'services/chat_api.dart';
import 'services/realtime_client.dart';
import 'services/message_receipt_status.dart';
import 'services/conversation_draft_store.dart';
import 'services/multipart_attachment_uploader.dart';
import 'services/attachment_download_service.dart';
import 'services/message_sync.dart';
import 'services/message_cache.dart';
import 'services/shared_media.dart';
import 'widgets/cinematic_orb_badge.dart';
import 'widgets/cinematic_avatar.dart';
import 'widgets/cinematic_parallax.dart';
import 'widgets/cinematic_depth_field.dart';

class _SharedMediaSheet extends StatefulWidget {
  const _SharedMediaSheet({required this.items, required this.onDownload});
  final List<SharedMediaItem> items;
  final ValueChanged<SharedMediaItem> onDownload;

  @override
  State<_SharedMediaSheet> createState() => _SharedMediaSheetState();
}

class _SharedMediaSheetState extends State<_SharedMediaSheet> {
  SharedMediaKind _selected = SharedMediaKind.image;

  @override
  Widget build(BuildContext context) {
    final filtered = widget.items.where((item) =>
      _selected == SharedMediaKind.file
        ? item.kind == SharedMediaKind.file
        : item.kind == _selected).toList();
    final label = switch (_selected) {
      SharedMediaKind.image => 'Images',
      SharedMediaKind.video => 'Videos',
      SharedMediaKind.audio => 'Audio',
      SharedMediaKind.file => 'Files',
    };
    final icon = switch (_selected) {
      SharedMediaKind.image => Icons.image_outlined,
      SharedMediaKind.video => Icons.movie_outlined,
      SharedMediaKind.audio => Icons.audio_file_outlined,
      SharedMediaKind.file => Icons.insert_drive_file_outlined,
    };
    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.78),
      decoration: const BoxDecoration(
        color: Color(0xFFF8F7FC),
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      child: SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 12),
          Container(width: 38, height: 4, decoration: BoxDecoration(
            color: const Color(0xFFD9D6E7), borderRadius: BorderRadius.circular(4))),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
            child: Row(children: [
              const Expanded(child: Text('Shared media',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900,
                  color: Color(0xFF292545)))),
              Text('${widget.items.length} items',
                style: const TextStyle(color: Color(0xFF817D95), fontSize: 12)),
            ]),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(children: [
              for (final entry in [
                (SharedMediaKind.image, 'Images', Icons.image_outlined),
                (SharedMediaKind.video, 'Videos', Icons.movie_outlined),
                (SharedMediaKind.audio, 'Audio', Icons.audio_file_outlined),
                (SharedMediaKind.file, 'Files', Icons.insert_drive_file_outlined),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    avatar: Icon(entry.$3, size: 16),
                    label: Text(entry.$2),
                    selected: _selected == entry.$1,
                    onSelected: (_) => setState(() => _selected = entry.$1),
                  ),
                ),
            ]),
          ),
          const Divider(height: 1),
          Flexible(
            child: filtered.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 44, horizontal: 24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, size: 38, color: const Color(0xFF9A92C9)),
                    const SizedBox(height: 10),
                    Text('No $label yet', style: const TextStyle(
                      fontWeight: FontWeight.w800, color: Color(0xFF38344F))),
                    const SizedBox(height: 4),
                    const Text('Shared items from the loaded conversation history appear here.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF817D95), fontSize: 12)),
                  ]),
                )
              : ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) => const Divider(height: 1, indent: 58),
                  itemBuilder: (context, index) {
                    final item = filtered[index];
                    final sender = item.message['sender'] is Map
                      ? Map<String, dynamic>.from(item.message['sender'] as Map)
                      : <String, dynamic>{};
                    final senderName = sender['displayName'] as String?
                      ?? sender['username'] as String? ?? 'Member';
                    final date = item.createdAt?.toLocal();
                    final dateLabel = date == null ? '' :
                      '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
                    final size = item.sizeBytes == null ? '' :
                      item.sizeBytes! < 1024 * 1024
                        ? '${(item.sizeBytes! / 1024).toStringAsFixed(1)} KB'
                        : '${(item.sizeBytes! / (1024 * 1024)).toStringAsFixed(1)} MB';
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      leading: Container(width: 42, height: 42,
                        decoration: BoxDecoration(color: const Color(0xFFECE9FF),
                          borderRadius: BorderRadius.circular(13)),
                        child: Icon(switch (item.kind) {
                          SharedMediaKind.image => Icons.image_rounded,
                          SharedMediaKind.video => Icons.movie_rounded,
                          SharedMediaKind.audio => Icons.audio_file_rounded,
                          SharedMediaKind.file => Icons.insert_drive_file_rounded,
                        }, color: const Color(0xFF6557DC))),
                      title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text([senderName, if (size.isNotEmpty) size, if (dateLabel.isNotEmpty) dateLabel].join(' · '),
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: IconButton(
                        tooltip: 'Download ${item.name}',
                        icon: const Icon(Icons.download_rounded),
                        onPressed: () => widget.onDownload(item),
                      ),
                      onTap: () => widget.onDownload(item),
                    );
                  },
                ),
          ),
        ]),
      ),
    );
  }
}

class ChatThreadPage extends StatefulWidget {
  const ChatThreadPage({super.key, required this.api, required this.conversation, this.draftStore});
  final ChatApi api;
  final Map<String, dynamic> conversation;
  final ConversationDraftStore? draftStore;
  @override
  State<ChatThreadPage> createState() => _ChatThreadPageState();
}

class _ChatThreadPageState extends State<ChatThreadPage> with WidgetsBindingObserver {
  late Future<List<Map<String, dynamic>>> _history;
  RealtimeClient? _realtime;
  StreamSubscription<Map<String, dynamic>>? _messageSubscription;
  StreamSubscription<Map<String, dynamic>>? _receiptSubscription;
  StreamSubscription<Map<String, dynamic>>? _deletionSubscription;
  StreamSubscription<Map<String, dynamic>>? _editSubscription;
  StreamSubscription<Map<String, dynamic>>? _reactionSubscription;
  StreamSubscription<Map<String, dynamic>>? _pinSubscription;
  StreamSubscription<bool>? _connectionSubscription;
  StreamSubscription<Map<String, dynamic>>? _presenceUpdateSubscription;
  StreamSubscription<Map<String, dynamic>>? _presenceSnapshotSubscription;
  StreamSubscription<Map<String, dynamic>>? _typingSubscription;
  final List<Map<String, dynamic>> _messages = [];
  final Map<String, GlobalKey> _messageKeys = {};
  final ScrollController _messageScrollController = ScrollController();
  List<Map<String, dynamic>> _pinnedMessages = [];
  bool _loadingPinned = false;
  late final ConversationDraftStore _draftStore = widget.draftStore ?? SecureConversationDraftStore();
  late final SecurePendingMessageStore _pendingMessageStore = SecurePendingMessageStore();
  late final SecureConversationMessageCache _messageCache = SecureConversationMessageCache();
  late final SecurePendingAttachmentStore _pendingAttachmentStore = SecurePendingAttachmentStore();
  final TextEditingController _draftController = TextEditingController();
  bool _draftLoaded = false;
  bool _draftBusy = false;
  bool _sending = false;
  Map<String, dynamic>? _replyTarget;
  bool _pickingAttachment = false;
  PlatformFile? _selectedAttachment;
  PlatformFile? _pendingAttachmentFile;
  Map<String, dynamic>? _pendingAttachmentReservation;
  String? _pendingAttachmentClientMessageId;
  String? _pendingAttachmentCaption;
  String? _pendingAttachmentId;
  String? _pendingAttachmentSha256;
  bool _pendingAttachmentUploaded = false;
  bool _pendingAttachmentSubmissionStarted = false;
  Set<int> _pendingAttachmentCompletedParts = <int>{};
  int _uploadTransferredBytes = 0;
  PendingAttachmentRecord? _savedPendingAttachment;
  final MultipartAttachmentUploader _attachmentUploader = MultipartAttachmentUploader();
  final AttachmentDownloadService _attachmentDownloadService = AttachmentDownloadService();
  String? _draftError;
  Timer? _draftSaveTimer;
  Timer? _typingTimer;
  Timer? _typingKeepAliveTimer;
  final Map<String, Timer> _typingExpiryTimers = {};
  final Set<String> _typingUsernames = {};
  bool _typingActive = false;
  Future<void> _draftWriteQueue = Future<void>.value();
  static const Duration _draftAutosaveDelay = Duration(milliseconds: 700);
  final Set<String> _receiptRequests = {};
  bool _connected = false;
  bool _syncInFlight = false;
  bool _syncQueued = false;
  bool _presenceKnown = false;
  final Set<String> _onlineUserIds = {};
  bool _loadingMore = false;
  bool _hasMoreHistory = true;
  bool _showJumpToLatest = false;
  static const double _latestEdgeThreshold = 140;
  String? _error;
  String? _currentUserId;
  String get _conversationId => widget.conversation['id'] as String;
  static const _reactionEmojis = ['👍', '❤️', '😂', '😮', '😢', '🙏', '🔥', '👏'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _messageScrollController.addListener(_handleMessageScroll);
    _history = _loadHistory();
    _loadDraft();
    _startRealtime();
  }

  Future<List<Map<String, dynamic>>> _loadHistory() async {
    List<Map<String, dynamic>> cached = const [];
    try {
      try {
        cached = await _messageCache.read(_conversationId);
      } catch (_) {
        cached = const [];
      }
      if (cached.isNotEmpty && mounted) {
        setState(() {
          _messages
            ..clear()
            ..addAll(cached);
          _error = null;
        });
      }
      final profile = await widget.api.me();
      _currentUserId = (profile['user'] as Map<String, dynamic>?)?['id'] as String?;
      await _loadPeerBlockState();
      final page = await widget.api.messagesPage(_conversationId);
      final reconciled = mergeLatestMessages(cached, page.messages);
      await _refreshPinnedMessages();
      if (mounted) setState(() {
        _messages
          ..clear()
          ..addAll(reconciled);
        _hasMoreHistory = page.hasMore;
        _error = null;
      });
      await _messageCache.save(_conversationId, reconciled).catchError((Object _) {});
      await _markIncomingRead(page.messages);
      return reconciled.reversed.toList();
    } catch (error) {
      if (cached.isNotEmpty) {
        // Keep the last securely cached page visible while the network is down.
        return cached.reversed.toList();
      }
      if (mounted) setState(() => _error = error.toString());
      rethrow;
    }
  }

  void _persistMessageCache() {
    unawaited(_messageCache.save(_conversationId, _messages).catchError((Object _) {}));
  }

  Future<void> _loadDraft() async {
    try {
      final draft = await _draftStore.read(_conversationId);
      final pendingAttachment = await _pendingAttachmentStore.read(_conversationId);
      if (!mounted) return;
      _savedPendingAttachment = pendingAttachment;
      _draftController.text = draft ?? '';
      _draftController.addListener(_onDraftChanged);
      setState(() { _draftLoaded = true; _draftError = null; });
      if (_connected) _retryPendingTextMessage();
    } catch (_) {
      if (!mounted) return;
      _draftController.addListener(_onDraftChanged);
      setState(() { _draftLoaded = true; _draftError = 'Could not load this device’s saved draft.'; });
      if (_connected) _retryPendingTextMessage();
    }
  }

  void _onDraftChanged() {
    if (mounted) setState(() {});
    if (!_draftLoaded || _draftBusy) return;
    _draftSaveTimer?.cancel();
    _draftSaveTimer = Timer(_draftAutosaveDelay, () {
      _autosaveDraft(_draftController.text);
    });
  }

  Future<void> _autosaveDraft(String text) async {
    try {
      await _enqueueDraftWrite(text);
      if (mounted) setState(() => _draftError = null);
    } catch (_) {
      if (mounted) setState(() => _draftError = 'Auto-save failed. Your text is still here; try Save draft again.');
    }
  }

  Future<void> _enqueueDraftWrite(String text) {
    final conversationId = _conversationId;
    final write = _draftWriteQueue.then((_) => _draftStore.save(conversationId, text));
    // Keep the queue usable after a failed write while returning this write's
    // error to callers that explicitly await it.
    _draftWriteQueue = write.catchError((Object _) {});
    return write;
  }

  Future<void> _saveDraft() async {
    if (_draftBusy || !_draftLoaded) return;
    _draftSaveTimer?.cancel();
    final text = _draftController.text;
    setState(() => _draftBusy = true);
    try {
      await _enqueueDraftWrite(text);
      if (!mounted) return;
      setState(() => _draftError = null);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(text.trim().isEmpty ? 'Draft cleared.' : 'Draft saved securely on this device.')));
    } catch (_) {
      if (mounted) setState(() => _draftError = 'Could not save the draft. Check this device’s secure storage.');
    } finally {
      if (mounted) setState(() => _draftBusy = false);
    }
  }

  Future<void> _clearDraft() async {
    if (_draftBusy || !_draftLoaded) return;
    _draftController.clear();
    await _saveDraft();
  }

  Future<void> _markIncomingRead(Iterable<Map<String, dynamic>> messages) async {
    final userId = _currentUserId;
    if (userId == null) return;
    final pending = messages.where((message) {
      final id = message['id'];
      return message['senderId'] != userId && id is String &&
          _receiptRequests.add(id);
    }).toList();
    await Future.wait(pending.map((message) async {
      try {
        await widget.api.recordReceipt(conversationId: _conversationId,
          messageId: message['id'] as String, status: 'read');
      } catch (_) {
        _receiptRequests.remove(message['id']);
      }
    }));
  }

  Future<void> _startRealtime() async {
    if (!mounted) return;
    final client = RealtimeClient(
      baseUrl: widget.api.baseUrl,
      tokenProvider: widget.api.realtimeAccessToken,
    );
    _realtime = client;
    _messageSubscription = client.messages.listen(_appendMessage);
    _receiptSubscription = client.receipts.listen(_applyReceipt);
    _deletionSubscription = client.messageDeletions.listen(_applyDeletion);
    _editSubscription = client.messageEdits.listen(_applyEdit);
    _reactionSubscription = client.reactions.listen(_applyReaction);
    _pinSubscription = client.pins.listen(_applyPin);
    _presenceUpdateSubscription = client.presenceUpdates.listen(_applyPresenceUpdate);
    _presenceSnapshotSubscription = client.presenceSnapshots.listen(_applyPresenceSnapshot);
    _typingSubscription = client.typingUpdates.listen(_applyTypingUpdate);
    _connectionSubscription = client.connectionChanges.listen((connected) {
      if (mounted) setState(() => _connected = connected);
      if (connected && _typingActive) _realtime?.setTyping(true);
      if (connected) {
        _syncAfterReconnect();
        _retryPendingTextMessage();
      }
    });
    client.connect(_conversationId);
  }

  void _applyPresenceSnapshot(Map<String, dynamic> snapshot) {
    if (snapshot['conversationId'] != _conversationId || !mounted) return;
    final ids = (snapshot['onlineUserIds'] as List? ?? const []).whereType<String>().toSet();
    setState(() {
      _onlineUserIds
        ..clear()
        ..addAll(ids);
      _presenceKnown = true;
    });
  }

  void _applyPresenceUpdate(Map<String, dynamic> update) {
    final userId = update['userId'];
    final status = update['status'];
    if (userId is! String || !mounted) return;
    final participantIds = (widget.conversation['memberships'] as List? ?? const [])
        .whereType<Map>()
        .map((membership) => (membership['user'] as Map?)?['id'])
        .whereType<String>()
        .toSet();
    if (!participantIds.contains(userId)) return;
    setState(() {
      if (status == 'online') {
        _onlineUserIds.add(userId);
      } else if (status == 'offline') {
        _onlineUserIds.remove(userId);
      }
      _presenceKnown = true;
    });
  }

  void _applyTypingUpdate(Map<String, dynamic> update) {
    if (!mounted || update['conversationId'] != _conversationId || _currentUserId == null) return;
    final userId = update['userId'];
    final username = update['username'];
    if (userId is! String || userId == _currentUserId || username is! String || username.isEmpty) return;
    final existing = _typingExpiryTimers.remove(username);
    existing?.cancel();
    if (update['typing'] == true) {
      setState(() => _typingUsernames.add(username));
      _typingExpiryTimers[username] = Timer(const Duration(seconds: 6), () {
        _typingExpiryTimers.remove(username);
        if (mounted) setState(() => _typingUsernames.remove(username));
      });
    } else {
      setState(() => _typingUsernames.remove(username));
    }
  }

  String? get _typingLabel {
    if (_typingUsernames.isEmpty) return null;
    if (_typingUsernames.length == 1) return '${_typingUsernames.first} is typing…';
    return '${_typingUsernames.length} people are typing…';
  }

  void _onComposerTextChanged(String value) {
    if (!_draftLoaded) return;
    if (value.trim().isEmpty) {
      _stopTyping();
      return;
    }
    if (!_typingActive) {
      _typingActive = true;
      _realtime?.setTyping(true);
      _typingKeepAliveTimer?.cancel();
      _typingKeepAliveTimer = Timer.periodic(
        const Duration(seconds: 2), (_) => _realtime?.setTyping(true),
      );
    }
    _typingTimer?.cancel();
    _typingTimer = Timer(const Duration(milliseconds: 1200), _stopTyping);
  }

  void _stopTyping() {
    _typingTimer?.cancel();
    _typingTimer = null;
    _typingKeepAliveTimer?.cancel();
    _typingKeepAliveTimer = null;
    if (_typingActive) {
      _typingActive = false;
      _realtime?.setTyping(false);
    }
  }

  String get _presenceLabel {
    if (!_connected) return 'Connecting…';
    if (!_presenceKnown) return 'Checking presence…';
    if (_onlineUserIds.isEmpty) return 'Offline';
    return _onlineUserIds.length == 1 ? 'Online' : '${_onlineUserIds.length} online';
  }

  Future<void> _syncAfterReconnect() async {
    if (!mounted) return;
    if (_syncInFlight) {
      _syncQueued = true;
      return;
    }
    _syncInFlight = true;
    try {
      final page = await widget.api.messagesPage(_conversationId);
      if (!mounted) return;
      final merged = mergeLatestMessages(_messages, page.messages);
      setState(() {
        _messages
          ..clear()
          ..addAll(merged);
        _hasMoreHistory = page.hasMore;
      });
      _persistMessageCache();
      await _refreshPinnedMessages();
      await _markIncomingRead(page.messages);
    } catch (_) {
      // Keep the last good history visible; the next reconnect or foreground
      // resume will retry the authoritative server reconciliation.
    } finally {
      _syncInFlight = false;
      if (_syncQueued && mounted) {
        _syncQueued = false;
        unawaited(_syncAfterReconnect());
      }
    }
  }

  void _applyReceipt(Map<String, dynamic> receipt) {
    final messageId = receipt['messageId'];
    final userId = receipt['userId'];
    if (messageId is! String || userId is! String || !mounted) return;
    setState(() {
      final index = _messages.indexWhere((message) => message['id'] == messageId);
      if (index < 0) return;
      final message = Map<String, dynamic>.from(_messages[index]);
      final receipts = (message['receipts'] as List? ?? const [])
          .whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList();
      final receiptIndex = receipts.indexWhere((item) => item['userId'] == userId);
      if (receiptIndex < 0) {
        receipts.add(Map<String, dynamic>.from(receipt));
      } else {
        receipts[receiptIndex] = {...receipts[receiptIndex], ...receipt};
      }
      message['receipts'] = receipts;
      _messages[index] = message;
    });
    _persistMessageCache();
  }

  void _applyEdit(Map<String, dynamic> event) {
    if (event['conversationId'] != _conversationId || event['id'] is! String || !mounted) return;
    final index = _messages.indexWhere((message) => message['id'] == event['id']);
    if (index < 0) return;
    setState(() => _messages[index] = {..._messages[index],
      'content': event['content'], 'editedAt': event['editedAt']});
    _persistMessageCache();
  }

  void _applyDeletion(Map<String, dynamic> event) {
    if (event['conversationId'] != _conversationId || event['id'] is! String || !mounted) return;
    // Refresh even when the deleted message is outside the currently loaded page.
    unawaited(_refreshPinnedMessages());
    final index = _messages.indexWhere((message) => message['id'] == event['id']);
    if (index < 0) return;
    setState(() {
      _messages[index] = {..._messages[index], 'deletedAt': event['deletedAt'], 'ciphertext': '', 'content': '', 'pinnedAt': null, 'pinnedById': null};
    });
    _persistMessageCache();
  }

  void _applyReaction(Map<String, dynamic> event) {
    if (event['conversationId'] != _conversationId || !mounted) return;
    final messageId = event['messageId'], userId = event['userId'], emoji = event['emoji'];
    if (messageId is! String || userId is! String) return;
    final index = _messages.indexWhere((m) => m['id'] == messageId);
    if (index < 0) return;
    final message = Map<String, dynamic>.from(_messages[index]);
    final reactions = (message['reactions'] as List? ?? const []).whereType<Map>().map((m) => Map<String,dynamic>.from(m)).toList();
    reactions.removeWhere((m) => m['userId'] == userId);
    if (event['action'] == 'added' && emoji is String) reactions.add({'userId': userId, 'emoji': emoji});
    message['reactions'] = reactions;
    setState(() => _messages[index] = message);
    _persistMessageCache();
  }
  void _applyPin(Map<String, dynamic> event) {
    if (event['conversationId'] != _conversationId || !mounted) return;
    // The pinned message may be older than the locally loaded history window.
    unawaited(_refreshPinnedMessages());
    final messageId = event['messageId'];
    if (messageId is! String) return;
    final index = _messages.indexWhere((message) => message['id'] == messageId);
    if (index < 0) return;
    setState(() => _messages[index] = {..._messages[index],
      'pinnedAt': event['pinnedAt'], 'pinnedById': event['pinnedById']});
    _persistMessageCache();
  }

  Future<void> _refreshPinnedMessages() async {
    if (_loadingPinned) return;
    _loadingPinned = true;
    try {
      final pinned = await widget.api.pinnedMessages(_conversationId);
      if (mounted) setState(() => _pinnedMessages = pinned);
    } catch (_) {
      // Supplementary pinned metadata must not block normal message history.
    } finally {
      _loadingPinned = false;
    }
  }

  void _showPinnedMessages() {
    showModalBottomSheet<void>(context: context, showDragHandle: true,
      builder: (context) => SafeArea(child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Pinned messages', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          if (_pinnedMessages.isEmpty) const Text('No pinned messages.'),
          for (final message in _pinnedMessages)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.push_pin_outlined),
              title: Text(
                _messageText(message),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${_kindLabel(message['kind'])} · ${message['pinnedAt'] ?? ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 14),
              onTap: message['id'] is String
                  ? () => _jumpToMessage(message['id'] as String)
                  : null,
            ),
        ]),
      )),
    );
  }

  Future<void> _togglePin(Map<String, dynamic> message) async {
    final id = message['id'];
    if (id is! String || message['deletedAt'] != null) return;
    final pinned = message['pinnedAt'] != null;
    try {
      if (pinned) {
        await widget.api.unpinMessage(conversationId: _conversationId, messageId: id);
      } else {
        await widget.api.pinMessage(conversationId: _conversationId, messageId: id);
      }
      await _refreshPinnedMessages();
      _applyPin({'conversationId': _conversationId, 'messageId': id,
        'pinnedAt': pinned ? null : DateTime.now().toUtc().toIso8601String(),
        'pinnedById': pinned ? null : _currentUserId});
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not ${pinned ? 'unpin' : 'pin'} message: $error')));
    }
  }

  Future<void> _copyMessage(Map<String, dynamic> message) async {
    if (message['deletedAt'] != null) return;
    final text = _messageText(message).trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Message copied'),
          duration: Duration(milliseconds: 1400),
        ),
      );
    }
  }

  void _jumpToMessage(String messageId) {
    final key = _messageKeys[messageId];
    final targetContext = key?.currentContext;
    if (targetContext == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Load the message in history first, then try again.')),
      );
      return;
    }
    Navigator.of(context).maybePop();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !targetContext.mounted) return;
      Scrollable.ensureVisible(
        targetContext,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeOutCubic,
        alignment: 0.35,
      );
    });
  }

  Future<void> _toggleReaction(Map<String, dynamic> message, String emoji) async {
    final id = message['id'];
    if (id is! String || message['deletedAt'] != null) return;
    Map? mine;
    for (final r in (message['reactions'] as List? ?? const []).whereType<Map>()) {
      if (r['userId'] == _currentUserId) { mine = r; break; }
    }
    try {
      if (mine != null && mine['emoji'] == emoji) {
        await widget.api.removeReaction(conversationId: _conversationId, messageId: id);
        _applyReaction({'conversationId': _conversationId, 'messageId': id, 'userId': _currentUserId, 'action': 'removed'});
      } else {
        await widget.api.setReaction(conversationId: _conversationId, messageId: id, emoji: emoji);
        _applyReaction({'conversationId': _conversationId, 'messageId': id, 'userId': _currentUserId, 'emoji': emoji, 'action': 'added'});
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not update reaction: $error')));
    }
  }
  Future<void> _editMessage(Map<String, dynamic> message) async {
    if (message['kind'] != 'TEXT' || message['senderId'] != _currentUserId || message['deletedAt'] != null) return;
    final controller = TextEditingController(text: _messageText(message));
    final content = await showDialog<String>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Edit message'),
      content: TextField(controller: controller, autofocus: true, minLines: 1, maxLines: 5,
        maxLength: 4000, decoration: const InputDecoration(hintText: 'Message')),
      actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text), child: const Text('Save'))],
    ));
    final edited = content?.trim();
    controller.dispose();
    if (edited == null || edited.isEmpty || edited == _messageText(message) || !mounted) return;
    try {
      final result = await widget.api.editMessage(conversationId: _conversationId,
        messageId: message['id'] as String, content: edited);
      if (!mounted) return;
      setState(() {
        final index = _messages.indexWhere((item) => item['id'] == message['id']);
        if (index >= 0) _messages[index] = {..._messages[index], ...result};
      });
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  Future<void> _deleteMessage(Map<String, dynamic> message) async {
    final messageId = message['id'];
    if (messageId is! String || message['senderId'] != _currentUserId || message['deletedAt'] != null) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Delete message?'),
      content: const Text('This removes the stored message for everyone in this conversation.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete for everyone')),
      ],
    ));
    if (confirmed != true || !mounted) return;
    try {
      await widget.api.deleteMessage(conversationId: _conversationId, messageId: messageId);
      _applyDeletion({'id': messageId, 'conversationId': _conversationId, 'deletedAt': DateTime.now().toUtc().toIso8601String()});
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not delete message: $error')));
    }
  }

  bool get _isNearLatest {
    if (!_messageScrollController.hasClients) return true;
    final position = _messageScrollController.position;
    return position.maxScrollExtent - position.pixels <= _latestEdgeThreshold;
  }

  void _handleMessageScroll() {
    if (!_messageScrollController.hasClients || !mounted) return;
    final show = !_isNearLatest;
    if (show != _showJumpToLatest) {
      setState(() => _showJumpToLatest = show);
    }
  }

  void _scrollToLatest({bool animated = true}) {
    if (!_messageScrollController.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_messageScrollController.hasClients) return;
      final target = _messageScrollController.position.maxScrollExtent;
      if (animated) {
        _messageScrollController.animateTo(target,
          duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
      } else {
        _messageScrollController.jumpTo(target);
      }
      if (mounted) setState(() => _showJumpToLatest = false);
    });
  }

  void _appendMessage(Map<String, dynamic> message) {
    if (message['conversationId'] != _conversationId) return;
    if (_messages.any((item) => item['id'] == message['id'])) return;
    final shouldFollow = _isNearLatest;
    if (mounted) setState(() => _messages.add(message));
    if (shouldFollow) _scrollToLatest();
    else if (mounted) setState(() => _showJumpToLatest = true);
    _persistMessageCache();
    unawaited(_markIncomingRead([message]));
  }

  Future<void> _pickAttachment() async {
    if (_pickingAttachment || _sending) return;
    setState(() => _pickingAttachment = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: false, withData: false, withReadStream: true, type: FileType.any,
      );
      if (!mounted || result == null || result.files.isEmpty) return;
      final file = result.files.single;
      if (_draftController.text.trim().length > 3500) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Shorten the caption to 3,500 characters before attaching a file.')),
        );
        return;
      }
      if (file.readStream == null || file.size < 1 ||
          file.size > MultipartAttachmentUploader.maximumBytes) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Choose a readable file up to 500 MiB.')),
        );
        return;
      }
      final saved = await _pendingAttachmentStore.read(_conversationId);
      // The content hash is verified during the streaming pass. Name and size
      // are only a prompt to reuse the pending session, never proof of identity.
      final matches = saved != null && saved.fileName == file.name &&
          saved.sizeBytes == file.size;
      if (!matches) {
        await _discardPendingAttachment();
        if (saved != null) await _pendingAttachmentStore.clear(_conversationId);
      }
      if (matches) {
        _pendingAttachmentFile = file;
        _pendingAttachmentClientMessageId = saved.clientMessageId;
        _pendingAttachmentCaption = saved.caption;
        _pendingAttachmentSubmissionStarted = saved.submissionStarted;
        _pendingAttachmentUploaded = saved.uploaded;
        _pendingAttachmentId = saved.attachmentId;
        _pendingAttachmentSha256 = saved.sha256;
        _pendingAttachmentCompletedParts = saved.completedParts.toSet();
        _uploadTransferredBytes = (saved.completedParts.length *
            MultipartAttachmentUploader.defaultPartBytes).clamp(0, file.size).toInt();
        _pendingAttachmentReservation = saved.attachmentId == null
            ? null : {'attachmentId': saved.attachmentId};
        _draftBusy = true;
        _draftController.text = saved.caption;
        _draftBusy = false;
      } else {
        _pendingAttachmentFile = file;
        _pendingAttachmentClientMessageId = widget.api.newClientMessageId();
        _pendingAttachmentCaption = _draftController.text.trim();
        _pendingAttachmentSha256 = List.filled(64, '0').join();
        _pendingAttachmentCompletedParts = <int>{};
        _pendingAttachmentUploaded = false;
        _pendingAttachmentSubmissionStarted = false;
        _pendingAttachmentId = null;
        _pendingAttachmentReservation = null;
        await _persistPendingAttachment(file);
      }
      setState(() {
        _selectedAttachment = file;
        _uploadTransferredBytes = 0;
      });
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not select file: $error')),
      );
    } finally {
      if (mounted) setState(() => _pickingAttachment = false);
    }
  }


  Future<void> _downloadAttachment(Map<String, dynamic> message) async {
    try {
      final metadata = jsonDecode(message['content'] as String) as Map<String, dynamic>;
      final attachmentId = metadata['attachmentId'] as String;
      final name = (metadata['name'] as String? ?? 'chat-file')
          .replaceAll(RegExp(r'[/\\\\]'), '_');
      final expectedSize = (metadata['sizeBytes'] as num?)?.toInt();
      var lastProgress = 0;
      final saved = await _attachmentDownloadService.download(
        api: widget.api,
        conversationId: _conversationId,
        attachmentId: attachmentId,
        fileName: name,
        expectedSizeBytes: expectedSize,
        onProgress: (received, total) {
          if (received - lastProgress >= 4 * 1024 * 1024 || received == total) {
            lastProgress = received;
          }
        },
      );
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saved $name to $saved')),
      );
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not download attachment: $error')),
      );
    }
  }


  Map<String, dynamic>? _fileMetadata(Map<String, dynamic> message) {
    if (message['kind'] != 'FILE' || message['deletedAt'] != null) return null;
    try {
      final value = jsonDecode(message['content'] as String? ?? '');
      if (value is Map<String, dynamic>) return value;
    } catch (_) {
      // Older or malformed file messages still get a safe generic card.
    }
    return const <String, dynamic>{};
  }

  String _formatFileSize(dynamic value) {
    if (value is! num || value < 0) return 'File attachment';
    final bytes = value.toInt();
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Widget _buildFileMessageCard(Map<String, dynamic> message, bool ownMessage) {
    final metadata = _fileMetadata(message) ?? const <String, dynamic>{};
    final name = (metadata['name'] as String?)?.trim();
    final safeName = name == null || name.isEmpty ? 'Attachment' : name;
    final caption = (metadata['caption'] as String?)?.trim() ?? '';
    final extension = safeName.contains('.') ? safeName.split('.').last.toLowerCase() : '';
    final isImage = const {'png', 'jpg', 'jpeg', 'gif', 'webp', 'heic'}.contains(extension);
    final isVideo = const {'mp4', 'mov', 'm4v', 'webm'}.contains(extension);
    final isAudio = const {'mp3', 'wav', 'm4a', 'aac', 'ogg', 'flac'}.contains(extension);
    final icon = isImage ? Icons.image_rounded : isVideo ? Icons.movie_rounded
        : isAudio ? Icons.audio_file_rounded : Icons.insert_drive_file_rounded;
    final foreground = ownMessage ? Colors.white : const Color(0xFF302B4B);
    final secondary = ownMessage ? Colors.white70 : const Color(0xFF77738D);
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: ownMessage ? Colors.white.withOpacity(0.13) : const Color(0xFFF5F3FC),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: ownMessage ? Colors.white24 : const Color(0xFFE8E4F4)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 42, height: 42,
          decoration: BoxDecoration(
            color: ownMessage ? Colors.white.withOpacity(0.16) : const Color(0xFFE8E4FF),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: ownMessage ? Colors.white : const Color(0xFF6659D4), size: 22),
        ),
        const SizedBox(width: 11),
        Flexible(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(safeName, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: TextStyle(color: foreground, fontWeight: FontWeight.w700, fontSize: 13)),
            const SizedBox(height: 3),
            Text(_formatFileSize(metadata['sizeBytes']),
              style: TextStyle(color: secondary, fontSize: 11, fontWeight: FontWeight.w500)),
            if (caption.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(caption, maxLines: 3, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: foreground, fontSize: 13, height: 1.3)),
            ],
          ],
        )),
        const SizedBox(width: 8),
        Icon(Icons.download_rounded, color: secondary, size: 19),
      ]),
    );
  }

  String _replyPreviewText(Map<String, dynamic> message) {
    if (message['deletedAt'] != null) return 'Message deleted';
    final value = _messageText(message).trim();
    return value.isEmpty ? 'Message' : value;
  }

  void _startReply(Map<String, dynamic> message) {
    if (message['id'] is! String || message['deletedAt'] != null) return;
    setState(() => _replyTarget = Map<String, dynamic>.from(message));
  }

  Widget _buildReplyPreview(Map<String, dynamic> message, {required bool ownMessage, required bool compact}) {
    final sender = message['sender'] is Map
        ? Map<String, dynamic>.from(message['sender'] as Map)
        : <String, dynamic>{};
    final senderName = sender['displayName'] as String? ??
        sender['username'] as String? ?? 'Member';
    final preview = _replyPreviewText(message);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: message['id'] is String ? () => _jumpToMessage(message['id'] as String) : null,
      child: Container(
        width: double.infinity,
        margin: EdgeInsets.only(bottom: compact ? 7 : 0),
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: compact ? 7 : 9),
        decoration: BoxDecoration(
          color: ownMessage ? Colors.white.withOpacity(0.14) : const Color(0xFFEDEAFB),
          borderRadius: BorderRadius.circular(10),
          border: Border(
            left: BorderSide(
              color: ownMessage ? Colors.white70 : const Color(0xFF7568E8),
              width: 3,
            ),
          ),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(senderName, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: ownMessage ? Colors.white : const Color(0xFF5B50B7),
              fontSize: 11, fontWeight: FontWeight.w800,
            )),
          const SizedBox(height: 2),
          Text(preview, maxLines: compact ? 2 : 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: ownMessage ? Colors.white70 : const Color(0xFF625E75),
              fontSize: 12,
            )),
        ]),
      ),
    );
  }

  String _messageText(Map<String, dynamic> message) {
    final metadata = _fileMetadata(message);
    if (metadata != null) {
      final name = metadata['name'] as String? ?? 'Attachment';
      final caption = metadata['caption'] as String?;
      return caption == null || caption.trim().isEmpty ? name : '$name · $caption';
    }
    return message['content'] as String? ?? '';
  }

  Future<void> _discardPendingAttachment() async {
    final attachmentId = _pendingAttachmentId ??
        _pendingAttachmentReservation?['attachmentId'] as String?;
    final canDelete = !_pendingAttachmentSubmissionStarted;
    final wasUploaded = _pendingAttachmentUploaded;
    _pendingAttachmentFile = null;
    _pendingAttachmentReservation = null;
    _pendingAttachmentClientMessageId = null;
    _pendingAttachmentCaption = null;
    _pendingAttachmentId = null;
    _pendingAttachmentSha256 = null;
    _pendingAttachmentUploaded = false;
    _pendingAttachmentSubmissionStarted = false;
    _pendingAttachmentCompletedParts = <int>{};
    await _pendingAttachmentStore.clear(_conversationId);
    _savedPendingAttachment = null;
    if (canDelete && attachmentId != null) {
      try {
        if (wasUploaded) {
          await widget.api.deleteAttachment(
            conversationId: _conversationId, attachmentId: attachmentId,
          );
        } else {
          await widget.api.abortMultipartAttachmentUpload(
            conversationId: _conversationId, attachmentId: attachmentId,
          );
        }
      } catch (_) {
        // Server-side expiry cleanup remains the fallback.
      }
    }
  }


  Future<void> _persistPendingAttachment(PlatformFile file) async {
    final id = _pendingAttachmentClientMessageId;
    final fingerprint = _pendingAttachmentSha256 ?? List.filled(64, '0').join();
    if (id == null) throw const ChatApiException('Could not create an attachment retry identity.');
    _pendingAttachmentSha256 = fingerprint;
    final record = PendingAttachmentRecord(
      clientMessageId: id,
      fileName: file.name.length > 255 ? file.name.substring(0, 255) : file.name,
      sizeBytes: file.size,
      sha256: fingerprint,
      caption: _pendingAttachmentCaption ?? '',
      submissionStarted: _pendingAttachmentSubmissionStarted,
      attachmentId: _pendingAttachmentId,
      uploaded: _pendingAttachmentUploaded,
      completedParts: _pendingAttachmentCompletedParts.toList()..sort(),
    );
    await _pendingAttachmentStore.save(_conversationId, record);
    _savedPendingAttachment = record;
  }


  Future<void> _clearSelectedAttachment() async {
    await _discardPendingAttachment();
    if (mounted) setState(() => _selectedAttachment = null);
  }


  Future<void> _retryPendingTextMessage() async {
    if (!mounted || !_draftLoaded || !_connected || _sending ||
        _selectedAttachment != null) return;
    await _deliverPendingTextQueue();
  }

  /// Delivers the secure outbox strictly in insertion order. A failure leaves
  /// the head record and every later message intact for the next reconnect.
  Future<void> _deliverPendingTextQueue() async {
    if (!mounted || !_connected || _sending) return;
    setState(() => _sending = true);
    try {
      while (mounted && _connected) {
        final queue = await _pendingMessageStore.readPendingMessages(_conversationId);
        if (queue.isEmpty) break;
        final pending = queue.first;
        final message = await widget.api.sendMessage(
          conversationId: _conversationId,
          content: pending.content,
          clientMessageId: pending.id,
          replyToMessageId: pending.replyToMessageId,
        );
        await _pendingMessageStore.clear(_conversationId, expectedId: pending.id);
        if (!mounted) return;
        _appendMessage(message);
      }
    } catch (_) {
      // Preserve the failed head and later records. Retrying the same idempotency
      // key makes an accepted-but-unacknowledged send safe from duplication.
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _sendMessage() async {
    final content = _draftController.text.trim();
    final file = _selectedAttachment;
    _stopTyping();
    if (_sending || (content.isEmpty && file == null) || content.length > 4000 ||
        (file != null && content.length > 3500)) return;
    if (file != null && _replyTarget != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Send this reply as text, or clear the reply before attaching a file.')),
      );
      return;
    }
    setState(() => _sending = true);
    try {
      Map<String, dynamic> message;
      if (file != null) {
        if (!identical(_pendingAttachmentFile, file)) {
          await _discardPendingAttachment();
          _pendingAttachmentFile = file;
          _pendingAttachmentClientMessageId = widget.api.newClientMessageId();
          _pendingAttachmentCaption = content;
          _pendingAttachmentSha256 = List.filled(64, '0').join();
          _pendingAttachmentCompletedParts = <int>{};
        } else if (_pendingAttachmentSubmissionStarted &&
            _pendingAttachmentCaption != content) {
          throw const ChatApiException(
            'This file send is awaiting confirmation. Keep its caption unchanged and retry, or remove the file to start over.',
          );
        } else {
          _pendingAttachmentCaption = content;
        }
        await _persistPendingAttachment(file);
        if (_pendingAttachmentUploaded) {
          final selectedDigest = await _attachmentUploader.fingerprint(file);
          if (_pendingAttachmentSha256 != selectedDigest) {
            await _discardPendingAttachment();
            if (mounted) setState(() => _selectedAttachment = null);
            throw const ChatApiException(
              'The selected file does not match the completed upload. Its old attachment was discarded; select the intended file again.',
            );
          }
        }
        if (!_pendingAttachmentUploaded) {
          final digest = await _attachmentUploader.upload(
            api: widget.api,
            conversationId: _conversationId,
            file: file,
            attachmentId: _pendingAttachmentId,
            expectedSha256: _pendingAttachmentSha256,
            onSessionCreated: (id) async {
              _pendingAttachmentId = id;
              _pendingAttachmentReservation = {'attachmentId': id};
              _pendingAttachmentCompletedParts = <int>{};
              await _persistPendingAttachment(file);
            },
            onProgress: (parts, transferred) async {
              _pendingAttachmentCompletedParts = parts.toSet();
              _uploadTransferredBytes = transferred;
              await _persistPendingAttachment(file);
              if (mounted) setState(() {});
            },
          );
          _pendingAttachmentUploaded = true;
          _pendingAttachmentId ??= _pendingAttachmentReservation?['attachmentId'] as String?;
          _pendingAttachmentSha256 = digest;
          await _persistPendingAttachment(file);
        }
        final attachmentId = _pendingAttachmentId;
        if (attachmentId == null) {
          throw const ChatApiException('The completed upload has no attachment ID. Select the file again.');
        }
        final metadata = jsonEncode({
          'attachmentId': attachmentId,
          'name': file.name.length > 255 ? file.name.substring(0, 255) : file.name,
          'sizeBytes': file.size,
          'caption': _pendingAttachmentCaption,
        });
        _pendingAttachmentSubmissionStarted = true;
        await _persistPendingAttachment(file);
        message = await widget.api.sendMessage(
          conversationId: _conversationId,
          content: metadata,
          kind: 'FILE',
          clientMessageId: _pendingAttachmentClientMessageId,
        );
        final completedClientMessageId = _pendingAttachmentClientMessageId;
        _pendingAttachmentFile = null;
        _pendingAttachmentReservation = null;
        _pendingAttachmentClientMessageId = null;
        _pendingAttachmentCaption = null;
        _pendingAttachmentId = null;
        _pendingAttachmentSha256 = null;
        _pendingAttachmentUploaded = false;
        _pendingAttachmentSubmissionStarted = false;
        _pendingAttachmentCompletedParts = <int>{};
        await _pendingAttachmentStore.clear(_conversationId,
          expectedClientMessageId: completedClientMessageId);
        _savedPendingAttachment = null;
      } else {
        await _pendingMessageStore.enqueue(
          _conversationId, content,
          replyToMessageId: _replyTarget?['id'] as String?,
        );
        // Once durably queued, clear the composer so the user can continue
        // writing while delivery is unavailable.
        _draftController.clear();
        _replyTarget = null;
        await _enqueueDraftWrite('');
        if (_connected) {
          final queue = await _pendingMessageStore.readPendingMessages(_conversationId);
          for (final pending in queue) {
            final delivered = await widget.api.sendMessage(
              conversationId: _conversationId,
              content: pending.content,
              clientMessageId: pending.id,
              replyToMessageId: pending.replyToMessageId,
            );
            await _pendingMessageStore.clear(_conversationId, expectedId: pending.id);
            if (!mounted) return;
            _appendMessage(delivered);
          }
        }
        message = <String, dynamic>{};
      }
      if (!mounted) return;
      if (file != null) {
        if (_replyTarget != null) {
          message = {...message, 'replyTo': Map<String, dynamic>.from(_replyTarget!)};
        }
        _appendMessage(message);
      }
      _draftController.clear();
      _selectedAttachment = null;
      _replyTarget = null;
      _uploadTransferredBytes = 0;
      await _enqueueDraftWrite('');
      if (mounted) setState(() => _draftError = null);
    } catch (error) {
      if (error is ChatApiException &&
          error.message.contains('does not match the saved upload')) {
        await _discardPendingAttachment();
        if (mounted) setState(() => _selectedAttachment = null);
      }
      // S3 retains accepted parts and the local journal retains the session ID.
      // Re-select the same file to provide a fresh stream and resume missing parts.
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Message could not be sent: $error. Re-select the same file to resume.')),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }


  Future<void> _loadOlder() async {
    if (_loadingMore || _messages.isEmpty) return;
    final cursor = _messages.first['id'] as String?;
    if (cursor == null) return;
    final previousExtent = _messageScrollController.hasClients
        ? _messageScrollController.position.maxScrollExtent : 0.0;
    final previousOffset = _messageScrollController.hasClients
        ? _messageScrollController.offset : 0.0;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.api.messagesPage(_conversationId, before: cursor);
      if (mounted) {
        setState(() {
          final known = _messages.map((m) => m['id']).toSet();
          _messages.insertAll(0, page.messages.reversed.where((m) => !known.contains(m['id'])));
          _hasMoreHistory = page.hasMore;
        });
        await WidgetsBinding.instance.endOfFrame;
        if (_messageScrollController.hasClients) {
          final addedExtent = _messageScrollController.position.maxScrollExtent - previousExtent;
          _messageScrollController.jumpTo((previousOffset + addedExtent)
              .clamp(0.0, _messageScrollController.position.maxScrollExtent).toDouble());
        }
      }
      _persistMessageCache();
      await _markIncomingRead(page.messages);
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load older messages: $error')));
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _syncAfterReconnect();
      _retryPendingTextMessage();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _messageScrollController.removeListener(_handleMessageScroll);
    _messageScrollController.dispose();
    _selectedAttachment?.bytes?.fillRange(0, _selectedAttachment!.bytes!.length, 0);
    _messageSubscription?.cancel();
    _receiptSubscription?.cancel();
    _deletionSubscription?.cancel();
    _editSubscription?.cancel();
    _reactionSubscription?.cancel();
    _pinSubscription?.cancel();
    _connectionSubscription?.cancel();
    _presenceUpdateSubscription?.cancel();
    _presenceSnapshotSubscription?.cancel();
    _typingSubscription?.cancel();
    _typingTimer?.cancel();
    _typingKeepAliveTimer?.cancel();
    for (final timer in _typingExpiryTimers.values) { timer.cancel(); }
    _typingExpiryTimers.clear();
    if (_typingActive) _realtime?.setTyping(false);
    _typingActive = false;
    _realtime?.dispose();
    _draftSaveTimer?.cancel();
    if (_draftLoaded) {
      // Persist the latest edit immediately when the page is closed rather
      // than losing edits made inside the debounce window.
      _enqueueDraftWrite(_draftController.text).catchError((Object _) {});
    }
    _draftController.dispose();
    super.dispose();
  }

  String _kindLabel(dynamic kind) {
    switch (kind) {
      case 'IMAGE': return 'Image attachment';
      case 'VIDEO': return 'Video attachment';
      case 'AUDIO': return 'Audio attachment';
      case 'FILE': return 'File attachment';
      default: return 'Message';
    }
  }

  String _dateSeparatorLabel(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final messageDay = DateTime(date.year, date.month, date.day);
    final difference = today.difference(messageDay).inDays;
    if (difference == 0) return 'Today';
    if (difference == 1) return 'Yesterday';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${months[date.month - 1]} ${date.day}, ${date.year}';
  }

  Widget _buildDateSeparator(String label, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 14),
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.88),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFFEAE7F4)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x0A241B65),
                blurRadius: 10,
                offset: Offset(0, 3),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
            child: Text(label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: const Color(0xFF77738D),
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              )),
          ),
        ),
      ),
    );
  }


  String? get _directPeerUsername {
    if (widget.conversation['type'] != 'DIRECT') return null;
    final memberships = (widget.conversation['memberships'] as List? ?? const [])
        .whereType<Map>();
    for (final membership in memberships) {
      final user = membership['user'];
      if (user is Map && user['id'] != _currentUserId && user['username'] is String) {
        return user['username'] as String;
      }
    }
    return null;
  }

  bool _peerBlocked = false;
  bool _blockStateLoaded = false;
  bool _blockActionBusy = false;

  Future<void> _loadPeerBlockState() async {
    final username = _directPeerUsername;
    if (username == null) return;
    try {
      final blocked = await widget.api.blockedUsers();
      if (!mounted) return;
      setState(() {
        _peerBlocked = blocked.any((entry) => entry['username'] == username);
        _blockStateLoaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _blockStateLoaded = true);
    }
  }

  Future<void> _togglePeerBlock() async {
    final username = _directPeerUsername;
    if (username == null || _blockActionBusy) return;
    if (!_peerBlocked) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Block @$username?'),
          content: const Text(
            'You will no longer be able to exchange direct messages. They will be hidden from your people search. Existing conversation history and shared group memberships will remain.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Block user')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => _blockActionBusy = true);
    try {
      if (_peerBlocked) {
        await widget.api.unblockUser(username);
      } else {
        await widget.api.blockUser(username);
      }
      if (!mounted) return;
      setState(() => _peerBlocked = !_peerBlocked);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_peerBlocked ? '@$username has been blocked.' : 'Block removed for @$username.'),
      ));
    } on ChatApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _blockActionBusy = false);
    }
  }

  String _receiptLabel(Map<String, dynamic> message) {
    final memberships = widget.conversation['memberships'] as List? ?? const [];
    return MessageReceiptStatus.label(
      message: message,
      recipientIds: memberships.whereType<Map>()
        .map((membership) => (membership['user'] as Map?)?['id'])
        .whereType<String>().toSet(),
      isGroup: widget.conversation['type'] == 'GROUP',
    );
  }


  Future<void> _jumpToSearchResult(String messageId) async {
    var pagesLoaded = 0;
    while (mounted && !_messages.any((message) => message['id'] == messageId)
        && _hasMoreHistory && pagesLoaded < 30) {
      final beforeCount = _messages.length;
      await _loadOlder();
      pagesLoaded++;
      if (_messages.length == beforeCount) break;
    }
    if (!mounted) return;
    if (!_messages.any((message) => message['id'] == messageId)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('That message is outside the loaded history window.')));
      return;
    }
    // Create the key even when the lazy ListView has not built this row yet.
    // The incremental scroll below can then bring the target into the tree.
    final key = _messageKeys.putIfAbsent(messageId, () => GlobalKey());
    if (key.currentContext == null && _messageScrollController.hasClients) {
      await _messageScrollController.animateTo(0,
        duration: const Duration(milliseconds: 180), curve: Curves.easeOut);
      await WidgetsBinding.instance.endOfFrame;
      while (key.currentContext == null && _messageScrollController.hasClients
          && _messageScrollController.position.pixels < _messageScrollController.position.maxScrollExtent) {
        final position = _messageScrollController.position;
        await _messageScrollController.animateTo(
          (position.pixels + 500).clamp(0.0, position.maxScrollExtent).toDouble(),
          duration: const Duration(milliseconds: 100), curve: Curves.linear);
        await WidgetsBinding.instance.endOfFrame;
      }
    }
    await Scrollable.ensureVisible(key.currentContext!,
      duration: const Duration(milliseconds: 350), alignment: 0.45,
      curve: Curves.easeInOut);
  }

  Future<void> _searchConversationMessages() async {
    final controller = TextEditingController();
    Future<List<Map<String, dynamic>>>? results;
    final selectedMessageId = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Search messages'),
          content: SizedBox(
            width: 440,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: controller,
                autofocus: true,
                maxLength: 80,
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: 'Search this conversation',
                  prefixIcon: Icon(Icons.search_rounded),
                  counterText: '',
                ),
                onChanged: (_) => setDialogState(() {}),
                onSubmitted: (value) {
                  if (value.trim().length >= 2) {
                    setDialogState(() => results = widget.api.searchMessages(
                      conversationId: widget.conversation['id'] as String, query: value));
                  }
                },
              ),
              const SizedBox(height: 8),
              if (results == null)
                const Text('Enter at least 2 characters to search.')
              else
                FutureBuilder<List<Map<String, dynamic>>>(
                  future: results,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const Padding(
                        padding: EdgeInsets.all(18),
                        child: CircularProgressIndicator(),
                      );
                    }
                    if (snapshot.hasError) {
                      final error = snapshot.error;
                      return Text(error is ChatApiException ? error.message : 'Search failed. Try again.');
                    }
                    final items = snapshot.data ?? const [];
                    if (items.isEmpty) return const Text('No matching messages.');
                    return ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 320),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final item = items[index];
                          final sender = item['sender'] as Map<String, dynamic>? ?? const {};
                          final name = sender['displayName'] as String? ??
                            sender['username'] as String? ?? 'Member';
                          final content = item['content'] as String? ?? '';
                          return ListTile(
                            onTap: () => Navigator.pop(dialogContext, item['id'] as String?),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(name, style: Theme.of(context).textTheme.labelMedium),
                            subtitle: Text(content, maxLines: 3, overflow: TextOverflow.ellipsis),
                            trailing: const Icon(Icons.message_outlined, size: 18),
                          );
                        },
                      ),
                    );
                  },
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close')),
            FilledButton(
              onPressed: controller.text.trim().length < 2 ? null : () {
                setDialogState(() => results = widget.api.searchMessages(
                  conversationId: widget.conversation['id'] as String, query: controller.text));
              },
              child: const Text('Search'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (selectedMessageId != null) await _jumpToSearchResult(selectedMessageId);
  }

  Future<void> _showSharedMedia() async {
    final items = SharedMediaItem.fromMessages(_messages);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          var selectedKind = SharedMediaKind.values.first;
          // The selection is held by the sheet state below.
          return _SharedMediaSheet(
            items: items,
            onDownload: (item) {
              Navigator.of(sheetContext).pop();
              _downloadAttachment(item.message);
            },
          );
        },
      ),
    );
  }

  Future<void> _showGroupDetails() async {
    if (widget.conversation['type'] != 'GROUP') return;
    final memberships = (widget.conversation['memberships'] as List? ?? const [])
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
    memberships.sort((a, b) {
      const priority = {'OWNER': 0, 'ADMIN': 1, 'MEMBER': 2};
      final aRole = a['role'] as String? ?? 'MEMBER';
      final bRole = b['role'] as String? ?? 'MEMBER';
      return (priority[aRole] ?? 3).compareTo(priority[bRole] ?? 3);
    });
    final onlineCount = memberships.where((membership) {
      final user = membership['user'];
      if (user is! Map) return false;
      final userId = user['id'];
      return userId is String && _onlineUserIds.contains(userId);
    }).length;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(sheetContext).size.height * 0.78,
        ),
        decoration: const BoxDecoration(
          color: Color(0xFFF8F7FC),
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 12),
              Container(width: 38, height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFD9D6E7),
                  borderRadius: BorderRadius.circular(4),
                )),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                child: Row(
                  children: [
                    CinematicParallax(
                      child: CinematicAvatar(
                        label: widget.conversation['title'] as String? ?? 'Group',
                        size: 54,
                        isGroup: true,
                        paletteIndex: 2,
                      ),
                    ),
                    const SizedBox(width: 13),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.conversation['title'] as String? ?? 'Group conversation',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w800,
                              color: Color(0xFF242137),
                            ),
                          ),
                          Text('${memberships.length} members · $onlineCount online',
                            style: const TextStyle(
                              color: Color(0xFF817D95), fontSize: 12,
                            )),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                child: Row(children: [
                  const Expanded(child: Text('People in this group',
                    style: TextStyle(fontWeight: FontWeight.w800,
                      color: Color(0xFF38344F)))),
                  Text('$onlineCount online',
                    style: const TextStyle(color: Color(0xFF368A69),
                      fontSize: 12, fontWeight: FontWeight.w700)),
                ]),
              ),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
                  itemCount: memberships.length,
                  separatorBuilder: (_, __) => const Divider(
                    height: 1, indent: 58, color: Color(0xFFEAE8F1)),
                  itemBuilder: (context, index) {
                    final membership = memberships[index];
                    final user = membership['user'] is Map
                        ? Map<String, dynamic>.from(membership['user'] as Map)
                        : <String, dynamic>{};
                    final username = user['username'] as String? ?? '';
                    final displayName = user['displayName'] as String? ?? username;
                    final userId = user['id'] as String?;
                    final online = userId != null && _onlineUserIds.contains(userId);
                    final role = membership['role'] as String? ?? 'MEMBER';
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      leading: Stack(
                        children: [
                          CinematicAvatar(
                            label: displayName.isEmpty ? username : displayName,
                            size: 42,
                            paletteIndex: (displayName.codeUnits.fold<int>(
                              0, (sum, unit) => sum + unit,
                            ) % 4),
                          ),
                          Positioned(
                            right: 0, bottom: 0,
                            child: Container(
                              width: 11, height: 11,
                              decoration: BoxDecoration(
                                color: online ? const Color(0xFF35A875) : const Color(0xFFB8B5C5),
                                shape: BoxShape.circle,
                                border: Border.all(color: const Color(0xFFF8F7FC), width: 2),
                              ),
                            ),
                          ),
                        ],
                      ),
                      title: Text(displayName.isEmpty ? 'Chat member' : displayName,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text('@$username · ${online ? 'Online' : 'Offline'}',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: role == 'MEMBER'
                          ? null
                          : Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                              decoration: BoxDecoration(
                                color: const Color(0xFFECE9FF),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(role == 'OWNER' ? 'Owner' : 'Admin',
                                style: const TextStyle(
                                  color: Color(0xFF5D50C5), fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                )),
                            ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.conversation['title'] as String? ?? 'Conversation';
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFFF5F4FA),
        surfaceTintColor: Colors.transparent,
        title: Row(children: [
          CinematicAvatar(
            label: title,
            size: 34,
            paletteIndex: title.codeUnits.fold<int>(0, (sum, unit) => sum + unit) % 4,
            isGroup: widget.conversation['type'] == 'GROUP',
          ),
          const SizedBox(width: 5),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700)),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.22), end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
              child: Text(
                _typingLabel ?? _presenceLabel,
                key: ValueKey<String>(_typingLabel ?? _presenceLabel),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: _typingLabel != null ? theme.colorScheme.primary :
                    (_connected ? Colors.green : theme.colorScheme.onSurfaceVariant)),
              ),
            ),
          ])),
        ]),
        actions: [
        if (widget.conversation['type'] == 'GROUP')
          IconButton(
            tooltip: 'Group details',
            icon: const Icon(Icons.info_outline_rounded),
            onPressed: _showGroupDetails,
          ),
        IconButton(
          tooltip: 'Shared media',
          icon: const Icon(Icons.folder_shared_outlined),
          onPressed: _showSharedMedia,
        ),
        IconButton(tooltip: 'Search messages', icon: const Icon(Icons.search_rounded),
          onPressed: _searchConversationMessages),
        if (_directPeerUsername != null && _blockStateLoaded)
          IconButton(
            tooltip: _peerBlocked ? 'Unblock user' : 'Block user',
            onPressed: _blockActionBusy ? null : _togglePeerBlock,
            icon: _blockActionBusy
                ? const SizedBox(width: 18, height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(_peerBlocked ? Icons.person_add_alt_1_outlined
                    : Icons.person_off_outlined),
          ),
        ],
      ),
      body: Stack(children: [
        const Positioned.fill(
          child: IgnorePointer(child: CinematicDepthField(opacity: 0.10)),
        ),
        Column(children: [
        if (_peerBlocked && _directPeerUsername != null)
          Material(
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(children: [
                Icon(Icons.block_rounded, color: theme.colorScheme.onErrorContainer),
                const SizedBox(width: 10),
                Expanded(child: Text(
                  'You blocked @${_directPeerUsername}. Direct messaging is disabled until you unblock them.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onErrorContainer),
                )),
                TextButton(onPressed: _blockActionBusy ? null : _togglePeerBlock,
                  child: const Text('Unblock')),
              ]),
            ),
          ),
        if (_pinnedMessages.isNotEmpty)
          Material(color: theme.colorScheme.tertiaryContainer,
            child: InkWell(onTap: _showPinnedMessages,
              child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(children: [
                  Icon(Icons.push_pin_outlined, size: 18, color: theme.colorScheme.onTertiaryContainer),
                  const SizedBox(width: 8),
                  Expanded(child: Text('${_pinnedMessages.length} pinned message${_pinnedMessages.length == 1 ? '' : 's'}',
                    style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onTertiaryContainer))),
                  Icon(Icons.chevron_right, color: theme.colorScheme.onTertiaryContainer),
                ]),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text('Messages are stored on the server and are not end-to-end encrypted.',
            style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ),
        Expanded(child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _history,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done && _messages.isEmpty) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CinematicOrbBadge(size: 64),
                    const SizedBox(height: 18),
                    const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    ),
                    const SizedBox(height: 12),
                    Text('Loading conversation…',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      )),
                  ],
                ),
              );
            }
            if (snapshot.hasError && _messages.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 360),
                    padding: const EdgeInsets.all(22),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: const Color(0xFFECEAF5)),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x0D241B65),
                          blurRadius: 22,
                          offset: Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 54,
                          height: 54,
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFF1F0),
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: const Icon(Icons.cloud_off_rounded,
                            color: Color(0xFFD65B56), size: 27),
                        ),
                        const SizedBox(height: 16),
                        Text('Couldn’t load this conversation',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: const Color(0xFF292542),
                          )),
                        const SizedBox(height: 7),
                        Text(_error ?? 'Check your connection and try again.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          )),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: () => setState(() {
                            _error = null;
                            _history = _loadHistory();
                          }),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }
            if (_messages.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CinematicOrbBadge(size: 76),
                      const SizedBox(height: 22),
                      Text('Start the conversation',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: const Color(0xFF292542),
                        )),
                      const SizedBox(height: 7),
                      Text('Send a message to make this space yours.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        )),
                    ],
                  ),
                ),
              );
            }
            return Stack(
              children: [
                ListView.builder(
              controller: _messageScrollController,
              padding: const EdgeInsets.all(16),
              itemCount: _messages.length + (_hasMoreHistory ? 1 : 0),
              itemBuilder: (context, index) {
                if (_hasMoreHistory && index == 0) return Center(child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: TextButton(onPressed: _loadingMore ? null : _loadOlder,
                    child: Text(_loadingMore ? 'Loading…' : 'Load older messages'))));
                final messageIndex = index - (_hasMoreHistory ? 1 : 0);
                final message = _messages[messageIndex];
                final ownMessage = message['senderId'] == _currentUserId;
                final isGroupConversation = widget.conversation['type'] == 'GROUP';
                final sender = message['sender'] is Map
                    ? Map<String, dynamic>.from(message['sender'] as Map)
                    : <String, dynamic>{};
                final senderLabel = (sender['displayName'] as String?)?.trim().isNotEmpty == true
                    ? (sender['displayName'] as String).trim()
                    : (sender['username'] as String?)?.trim().isNotEmpty == true
                        ? (sender['username'] as String).trim() : 'Member';
                final created = DateTime.tryParse(message['createdAt']?.toString() ?? '');
                final local = created?.toLocal();
                final previousMessage = messageIndex > 0 ? _messages[messageIndex - 1] : null;
                final nextMessage = messageIndex + 1 < _messages.length ? _messages[messageIndex + 1] : null;
                final previousCreated = previousMessage == null
                    ? null : DateTime.tryParse(previousMessage['createdAt']?.toString() ?? '')?.toLocal();
                final sameSenderAsPrevious = previousMessage != null &&
                    previousMessage['senderId'] == message['senderId'] &&
                    previousMessage['deletedAt'] == null && message['deletedAt'] == null;
                final sameSenderAsNext = nextMessage != null &&
                    nextMessage['senderId'] == message['senderId'] &&
                    nextMessage['deletedAt'] == null && message['deletedAt'] == null;
                final showDateSeparator = local != null &&
                    (previousCreated == null ||
                     previousCreated.year != local.year ||
                     previousCreated.month != local.month ||
                     previousCreated.day != local.day);
                final time = local == null ? '' :
                  '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
                final messageId = message['id'] as String?;
                final messageKey = messageId == null ? null : _messageKeys.putIfAbsent(messageId, () => GlobalKey());
                final reactions = (message['reactions'] as List? ?? const []).whereType<Map>().toList();
                final reactionCounts = <String, int>{};
                for (final reaction in reactions) {
                  final emoji = reaction['emoji'];
                  if (emoji is String) reactionCounts[emoji] = (reactionCounts[emoji] ?? 0) + 1;
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showDateSeparator)
                      _buildDateSeparator(_dateSeparatorLabel(local), theme),
                    TweenAnimationBuilder<double>(
                  key: messageKey,
                  tween: Tween<double>(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOutCubic,
                  builder: (context, progress, child) => Opacity(
                    opacity: progress,
                    child: Transform.translate(
                      offset: Offset(0, (1 - progress) * 12),
                      child: child,
                    ),
                  ),
                  child: Align(
                    alignment: ownMessage ? Alignment.centerRight : Alignment.centerLeft,
                    child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (MediaQuery.sizeOf(context).width * 0.84).clamp(0.0, 440.0),
                    ),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOut,
                      margin: EdgeInsets.only(bottom: sameSenderAsNext ? 4 : 12),
                      padding: const EdgeInsets.fromLTRB(15, 12, 10, 10),
                      decoration: BoxDecoration(
                        gradient: ownMessage
                            ? const LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [Color(0xFF7668F2), Color(0xFF5849CE)],
                              )
                            : null,
                        color: ownMessage ? null : Colors.white,
                        borderRadius: BorderRadius.only(
                          topLeft: const Radius.circular(21),
                          topRight: const Radius.circular(21),
                          bottomLeft: Radius.circular(
                            ownMessage ? (sameSenderAsPrevious ? 9 : 21) : (sameSenderAsNext ? 9 : 6)),
                          bottomRight: Radius.circular(
                            ownMessage ? (sameSenderAsNext ? 9 : 6) : (sameSenderAsPrevious ? 9 : 21)),
                        ),
                        border: ownMessage ? null : Border.all(color: const Color(0xFFECEAF5)),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF241B65).withOpacity(ownMessage ? 0.12 : 0.045),
                            blurRadius: ownMessage ? 18 : 12,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isGroupConversation && !ownMessage && !sameSenderAsPrevious)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6, left: 1),
                              child: Text(senderLabel,
                                maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: ownMessage ? Colors.white70 : const Color(0xFF6659D4),
                                  fontSize: 11, fontWeight: FontWeight.w800,
                                  letterSpacing: 0.15,
                                )),
                            ),
                          if (message['deletedAt'] != null)
                            Text('Message deleted',
                              style: TextStyle(fontWeight: FontWeight.w600,
                                color: ownMessage ? Colors.white : const Color(0xFF28253A)))
                          else ...[
                            Text(_kindLabel(message['kind']),
                              style: TextStyle(
                                color: ownMessage ? Colors.white.withOpacity(0.78) : const Color(0xFF77738D),
                                fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.25)),
                            const SizedBox(height: 5),
                            if (message['replyTo'] is Map)
                              _buildReplyPreview(
                                Map<String, dynamic>.from(message['replyTo'] as Map),
                                ownMessage: ownMessage,
                                compact: true,
                              ),
                            if (message['kind'] == 'FILE')
                              _buildFileMessageCard(message, ownMessage)
                            else
                              Text(_messageText(message),
                                style: TextStyle(
                                  color: ownMessage ? Colors.white : const Color(0xFF242137),
                                  fontSize: 15, height: 1.42, fontWeight: FontWeight.w500)),
                            const SizedBox(height: 8),
                            Row(mainAxisSize: MainAxisSize.min, children: [
                              if (message['pinnedAt'] != null) ...[
                                Icon(Icons.push_pin_rounded, size: 12,
                                  color: ownMessage ? Colors.white70 : const Color(0xFF7165D8)),
                                const SizedBox(width: 4),
                                Text('Pinned',
                                  style: TextStyle(fontSize: 10,
                                    color: ownMessage ? Colors.white70 : const Color(0xFF7165D8))),
                                const SizedBox(width: 7),
                              ],
                              if (message['editedAt'] != null)
                                Text('Edited · ',
                                  style: TextStyle(fontSize: 10,
                                    color: ownMessage ? Colors.white70 : const Color(0xFF8A879A))),
                              Text(time,
                                style: TextStyle(fontSize: 10,
                                  color: ownMessage ? Colors.white70 : const Color(0xFF8A879A))),
                              if (ownMessage) ...[
                                const SizedBox(width: 6),
                                Text(_receiptLabel(message),
                                  style: const TextStyle(fontSize: 10, color: Colors.white70)),
                              ],
                              if (message['deletedAt'] == null)
                                PopupMenuButton<String>(
                                  tooltip: 'Message actions',
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 32,
                                    minHeight: 30,
                                  ),
                                  onSelected: (action) {
                                    if (action == 'edit') _editMessage(message);
                                    else if (action == 'delete') _deleteMessage(message);
                                    else if (action.startsWith('react:')) {
                                      _toggleReaction(message, action.substring(6));
                                    } else if (action == 'pin') {
                                      _togglePin(message);
                                    } else if (action == 'download') {
                                      _downloadAttachment(message);
                                    } else if (action == 'copy') {
                                      _copyMessage(message);
                                    } else if (action == 'reply') {
                                      _startReply(message);
                                    }
                                  },
                                  itemBuilder: (context) => [
                                    if (ownMessage && message['kind'] == 'TEXT' &&
                                        message['protocolVersion'] == 0)
                                      const PopupMenuItem(
                                        value: 'edit',
                                        child: Text('Edit message'),
                                      ),
                                    const PopupMenuItem(
                                      value: 'reply',
                                      child: Row(children: [
                                        Icon(Icons.reply_rounded, size: 18),
                                        SizedBox(width: 10),
                                        Text('Reply'),
                                      ]),
                                    ),
                                    const PopupMenuItem(
                                      value: 'copy',
                                      child: Row(children: [
                                        Icon(Icons.copy_rounded, size: 18),
                                        SizedBox(width: 10),
                                        Text('Copy message'),
                                      ]),
                                    ),
                                    if (message['kind'] == 'FILE')
                                      const PopupMenuItem(
                                        value: 'download',
                                        child: Text('Download file'),
                                      ),
                                    for (final emoji in _reactionEmojis)
                                      PopupMenuItem(
                                        value: 'react:$emoji',
                                        child: Text('React $emoji'),
                                      ),
                                    PopupMenuItem(
                                      value: 'pin',
                                      child: Text(message['pinnedAt'] == null
                                          ? 'Pin message'
                                          : 'Unpin message'),
                                    ),
                                    if (ownMessage)
                                      const PopupMenuItem(
                                        value: 'delete',
                                        child: Text('Delete for everyone'),
                                      ),
                                  ],
                                  icon: Icon(
                                    Icons.more_horiz_rounded,
                                    size: 17,
                                    color: ownMessage
                                        ? Colors.white70
                                        : const Color(0xFF8A879A),
                                  ),
                                ),
                            ]),
                            if (reactionCounts.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Wrap(spacing: 5, runSpacing: 4,
                                children: reactionCounts.entries.map((entry) => ActionChip(
                                  visualDensity: VisualDensity.compact,
                                  backgroundColor: ownMessage
                                      ? Colors.white.withOpacity(0.16)
                                      : const Color(0xFFF4F2FF),
                                  side: BorderSide.none,
                                  label: Text('${entry.key} ${entry.value}',
                                    style: TextStyle(fontSize: 11,
                                      color: ownMessage ? Colors.white : const Color(0xFF5145B8))),
                                  onPressed: () => _toggleReaction(message, entry.key),
                                )).toList()),
                            ],
                          ],
                        ],
                      ),
                    ),
                  ),
                  ),
                    ),
                  ],
                );
              },
            ),
                if (_showJumpToLatest)
                  Positioned(
                    right: 22,
                    bottom: 18,
                    child: Material(
                      color: const Color(0xFF6557DC),
                      elevation: 7,
                      borderRadius: BorderRadius.circular(24),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(24),
                        onTap: () => _scrollToLatest(),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 15, vertical: 10),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.south_rounded, size: 17, color: Colors.white),
                            SizedBox(width: 7),
                            Text('Latest messages', style: TextStyle(
                              color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12)),
                          ]),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        )),
        SafeArea(top: false, child: Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: Colors.white,
            border: const Border(top: BorderSide(color: Color(0xFFECEAF5))),
            boxShadow: [BoxShadow(
              color: const Color(0xFF211A55).withOpacity(0.045),
              blurRadius: 18, offset: const Offset(0, -5),
            )],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_replyTarget != null)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F0FC),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE6E2F5)),
                ),
                child: Row(children: [
                  Expanded(child: _buildReplyPreview(
                    _replyTarget!, ownMessage: false, compact: false,
                  )),
                  IconButton(
                    tooltip: 'Cancel reply',
                    onPressed: () => setState(() => _replyTarget = null),
                    icon: const Icon(Icons.close_rounded, size: 19),
                  ),
                ]),
              ),
            Row(children: [
              const Icon(Icons.chat_bubble_outline_rounded, size: 16),
              const SizedBox(width: 6),
              Expanded(child: Text('Chat message',
                style: theme.textTheme.labelMedium)),
              TextButton(
                onPressed: !_draftLoaded || _draftBusy || _draftController.text.isEmpty ? null : _clearDraft,
                child: const Text('Clear')),
              FilledButton.tonal(
                onPressed: !_draftLoaded || _draftBusy ? null : _saveDraft,
                child: _draftBusy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Save draft'),
              ),
            ]),
            if (_selectedAttachment != null) Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                const Icon(Icons.attach_file_rounded, size: 18),
                const SizedBox(width: 8),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_selectedAttachment!.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(_pendingAttachmentUploaded
                      ? 'Upload complete'
                      : 'Resumable upload · ${_pendingAttachmentCompletedParts.length} parts confirmed · ${(_uploadTransferredBytes / (1024 * 1024)).toStringAsFixed(1)} / ${(_selectedAttachment!.size / (1024 * 1024)).toStringAsFixed(1)} MiB',
                    style: theme.textTheme.labelSmall),
                ])),
                IconButton(
                  tooltip: 'Remove file',
                  onPressed: _sending ? null : _clearSelectedAttachment,
                  icon: const Icon(Icons.close_rounded),
                ),
              ]),
            ) else if (_savedPendingAttachment != null) Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Material(
                color: theme.colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Row(children: [
                    Icon(Icons.cloud_upload_outlined, color: theme.colorScheme.onSecondaryContainer),
                    const SizedBox(width: 8),
                    Expanded(child: Text(
                      'Unfinished upload: ${_savedPendingAttachment!.fileName}. Select the same file to resume (${_savedPendingAttachment!.completedParts.length} parts saved).',
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSecondaryContainer),
                    )),
                    TextButton(onPressed: _pickingAttachment || _sending ? null : _pickAttachment,
                      child: const Text('Resume')),
                  ]),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xFFF7F6FC),
                borderRadius: BorderRadius.circular(27),
                border: Border.all(color: const Color(0xFFE8E5F3)),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x0D241B65),
                    blurRadius: 14,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: 'Attach file',
                    onPressed: _pickingAttachment || _sending ? null : _pickAttachment,
                    visualDensity: VisualDensity.compact,
                    icon: _pickingAttachment
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.add_rounded),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _draftController,
                      onChanged: _onComposerTextChanged,
                      enabled: _draftLoaded && !_draftBusy && !_sending,
                      minLines: 1,
                      maxLines: 4,
                      maxLength: _selectedAttachment == null ? 4000 : 3500,
                      textCapitalization: TextCapitalization.sentences,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      decoration: InputDecoration(
                        hintText: _draftLoaded ? 'Write a message…' : 'Loading…',
                        counterText: '',
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Tooltip(
                    message: _sending ? 'Sending message' : 'Send message',
                    child: AnimatedScale(
                      duration: const Duration(milliseconds: 170),
                      curve: Curves.easeOutCubic,
                      scale: !_draftLoaded || _sending ||
                              (_draftController.text.trim().isEmpty && _selectedAttachment == null)
                          ? 0.94 : 1,
                      child: FilledButton(
                        onPressed: !_draftLoaded || _sending ||
                                (_draftController.text.trim().isEmpty && _selectedAttachment == null)
                            ? null
                            : _sendMessage,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(46, 46),
                          maximumSize: const Size(46, 46),
                          padding: EdgeInsets.zero,
                          shape: const CircleBorder(),
                          backgroundColor: const Color(0xFF6557DC),
                          foregroundColor: Colors.white,
                        ),
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 180),
                          switchInCurve: Curves.easeOutBack,
                          switchOutCurve: Curves.easeInCubic,
                          transitionBuilder: (child, animation) => ScaleTransition(
                            scale: animation,
                            child: FadeTransition(opacity: animation, child: child),
                          ),
                          child: _sending
                              ? const SizedBox(
                                  key: ValueKey('message-sending'),
                                  width: 17,
                                  height: 17,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(
                                  Icons.arrow_upward_rounded,
                                  key: ValueKey('message-send'),
                                  size: 21,
                                ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_draftError != null) Padding(
              padding: const EdgeInsets.only(top: 6, left: 8),
              child: Row(children: [
                Icon(Icons.info_outline_rounded, size: 14,
                  color: theme.colorScheme.error),
                const SizedBox(width: 5),
                Expanded(child: Text(_draftError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error))),
              ]),
            ),
            ]),
          ),
        ),
      ]),
      ]),
    );
  }
}
