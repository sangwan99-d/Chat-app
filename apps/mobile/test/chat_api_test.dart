import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'package:chat/services/chat_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class BlockingReadTokenStore extends MemoryTokenStore {
  final readStarted = Completer<void>();
  final releaseRead = Completer<void>();
  bool blockNextRead = true;

  @override
  Future<String?> read() async {
    if (blockNextRead) {
      blockNextRead = false;
      readStarted.complete();
      await releaseRead.future;
    }
    return super.read();
  }
}

class MemoryTokenStore implements RefreshTokenStore {
  String? token;
  String? refreshToken;
  @override
  Future<String?> read() async => token;
  @override
  Future<void> write(String value) async { token = value; }
  @override
  Future<String?> readRefresh() async => refreshToken;
  @override
  Future<void> writeRefresh(String value) async { refreshToken = value; }
  @override
  Future<void> clear() async { token = null; refreshToken = null; }
}

String jwt(int expiresAt) {
  final payload = base64Url.encode(utf8.encode(jsonEncode({'exp': expiresAt}))).replaceAll('=', '');
  return 'e30.$payload.signature';
}

http.Response jsonResponse(int status, Map<String, dynamic> body) =>
    http.Response(jsonEncode(body), status,
      headers: {'content-type': 'application/json'});

void main() {
  test('login persists both access and refresh tokens', () async {
    final store = MemoryTokenStore();
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/auth/login');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['identifier'], 'sahil');
      expect(body['password'], 'a-very-long-password');
      expect(body['installationLabel'], 'Chat app');
      expect(body['installationId'], isA<String>());
      expect((body['installationId'] as String).length, 36);
      return jsonResponse(200, {
        'accessToken': 'access-1',
        'refreshToken': 'refresh-1',
        'tokenType': 'Bearer',
        'expiresIn': 900,
        'user': {'id': 'user-1', 'username': 'sahil'},
      });
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await api.login(identifier: 'sahil', password: 'a-very-long-password');

    expect(store.token, 'access-1');
    expect(store.refreshToken, 'refresh-1');
    api.dispose();
  });

  test('installation listing and revocation use authenticated endpoints', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer access-token');
      if (request.method == 'GET') {
        expect(request.url.path, '/api/v1/installations/me');
        return jsonResponse(200, {'installations': [{'id': 'installation-1'}]});
      }
      expect(request.method, 'DELETE');
      expect(request.url.path, '/api/v1/installations/installation-1');
      return jsonResponse(200, {'revoked': true});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    expect((await api.installations()).single['id'], 'installation-1');
    await api.revokeInstallation('installation-1');
    api.dispose();
  });

  test('revoking other installations uses the authenticated bulk endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/installations/revoke-others');
      expect(request.headers['Authorization'], 'Bearer access-token');
      return jsonResponse(200, {'revoked': true, 'installationsRevoked': 3});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    expect(await api.revokeOtherInstallations(), 3);
    api.dispose();
  });

  test('rejects malformed bulk installation revocation responses', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((_) async => jsonResponse(200, {'installationsRevoked': -1}));
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(api.revokeOtherInstallations(), throwsA(isA<ChatApiException>()));
    api.dispose();
  });

  test('blocked user list, block and unblock use authenticated endpoints', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer access-token');
      if (request.method == 'GET') {
        expect(request.url.path, '/api/v1/users/blocks');
        return jsonResponse(200, {'users': [{'username': 'alice'}]});
      }
      if (request.method == 'POST') {
        expect(request.url.path, '/api/v1/users/blocks/alice');
        return jsonResponse(201, {'blocked': true});
      }
      expect(request.method, 'DELETE');
      expect(request.url.path, '/api/v1/users/blocks/alice');
      return jsonResponse(200, {'unblocked': true});
    });
    final api = ChatApi(client: client, tokenStore: store, baseUrl: 'https://chat.example/api/v1');
    expect((await api.blockedUsers()).single['username'], 'alice');
    await api.blockUser('alice');
    await api.unblockUser('alice');
    api.dispose();
  });

  test('updating read receipt privacy uses authenticated profile settings endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'PATCH');
      expect(request.url.path, '/api/v1/users/me/privacy');
      expect(request.headers['Authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {'readReceiptsEnabled': false, 'showOnlineStatus': false});
      return jsonResponse(200, {'settings': {'readReceiptsEnabled': false, 'showOnlineStatus': false}});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final settings = await api.updatePrivacySettings(readReceiptsEnabled: false, showOnlineStatus: false);

    expect(settings['readReceiptsEnabled'], isFalse);
    expect(settings['showOnlineStatus'], isFalse);
    api.dispose();
  });

  test('blocking and unblocking a direct conversation peer use authenticated endpoints', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final calls = <String>[];
    final client = MockClient((request) async {
      calls.add('${request.method} ${request.url.path}');
      expect(request.headers['authorization'], 'Bearer access-token');
      return jsonResponse(request.method == 'POST' ? 201 : 200,
        {'blocked': true, 'unblocked': true});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await api.blockUser('alice');
    await api.unblockUser('alice');

    expect(calls, [
      'POST /api/v1/users/blocks/alice',
      'DELETE /api/v1/users/blocks/alice',
    ]);
    api.dispose();
  });

  test('user search encodes the query and returns only decoded user results', () async {
    final store = MemoryTokenStore()..token = 'saved-token';
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.headers['Authorization'], 'Bearer saved-token');
      expect(request.url.path, '/api/v1/users/search');
      expect(request.url.queryParameters['query'], 'Alice Example');
      return jsonResponse(200, {'users': [
        {'id': 'user-2', 'username': 'alice', 'displayName': 'Alice Example', 'avatarKey': null}
      ]});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final users = await api.searchUsers(' Alice Example ');

    expect(users.single['username'], 'alice');
    api.dispose();
  });

  test('user search avoids a network request for fewer than three characters', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return jsonResponse(200, {'users': []});
    });
    final api = ChatApi(client: client, tokenStore: MemoryTokenStore(),
      baseUrl: 'https://chat.example/api/v1');

    expect(await api.searchUsers(' ab '), isEmpty);
    expect(calls, 0);
    api.dispose();
  });

  test('conversation archive and mute preferences use the authenticated endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'PATCH');
      expect(request.url.path, '/api/v1/conversations/conversation-1/preferences');
      expect(request.headers['authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {'archived': true, 'pinned': true, 'mutedUntil': '2026-12-06T20:00:00.000Z'});
      return jsonResponse(200, {'preferences': {'archived': true, 'pinned': true, 'mutedUntil': '2026-12-06T20:00:00.000Z'}});
    });
    final api = ChatApi(client: client, tokenStore: store, baseUrl: 'https://chat.example/api/v1');
    final result = await api.updateConversationPreferences('conversation-1', archived: true, pinned: true, mutedUntil: '2026-12-06T20:00:00.000Z');
    expect(result['archived'], isTrue);
    expect(result['pinned'], isTrue);
    api.dispose();
  });

  test('conversation requests include the saved bearer token', () async {
    final store = MemoryTokenStore()..token = 'saved-token';
    final client = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer saved-token');
      return jsonResponse(200, {'conversations': []});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    expect(await api.conversations(), isEmpty);
    api.dispose();
  });

  test('message history uses the before cursor and returns envelopes', () async {
    final store = MemoryTokenStore()..token = 'saved-token';
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/conversations/conversation-1/messages');
      expect(request.url.queryParameters['before'], 'message-older');
      return jsonResponse(200, {
        'messages': [
          {'id': 'message-newer', 'kind': 'TEXT', 'ciphertext': 'Y2lwaGVydGV4dA=='}
        ],
        'nextCursor': null,
      });
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final messages = await api.messages('conversation-1', before: 'message-older');

    expect(messages.single['ciphertext'], 'Y2lwaGVydGV4dA==');
    api.dispose();
  });

  test('device registration sends public key material to the authenticated endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/devices');
      expect(request.headers['Authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {
        'deviceLabel': 'Android phone',
        'identityKey': 'aWRlbnRpdHk=',
        'signedPreKey': 'c2lnbmVk',
        'signedPreKeyId': 7,
        'signedPreKeySignature': 'c2lnbmF0dXJl',
        'oneTimePreKeys': [{'keyId': 8, 'publicKey': 'b25lLXRpbWU='}],
      });
      return jsonResponse(201, {'device': {'id': 'device-1'}});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final device = await api.registerDevice(
      deviceLabel: 'Android phone',
      identityKey: 'aWRlbnRpdHk=',
      signedPreKey: 'c2lnbmVk',
      signedPreKeyId: 7,
      signedPreKeySignature: 'c2lnbmF0dXJl',
      oneTimePreKeys: [{'keyId': 8, 'publicKey': 'b25lLXRpbWU='}],
    );

    expect(device['id'], 'device-1');
    api.dispose();
  });

  test('device listing and public key bundle retrieval decode collections', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/devices/me')) {
        return jsonResponse(200, {'devices': [{
          'id': 'device-1', 'deviceLabel': 'This phone',
          'identityKey': 'aWRlbnRpdHk=',
          'signedPreKey': 'c2lnbmVk', 'signedPreKeyId': 7,
          'signedPreKeySignature': 'c2lnbmF0dXJl',
          'identityKeyFingerprint': 'sha256:${sha256.convert(utf8.encode('aWRlbnRpdHk='))}',
          'createdAt': '2026-12-08T10:00:00.000Z',
          'lastSeenAt': '2026-12-08T10:00:00.000Z',
          '_count': {'oneTimePreKeys': 12},
        }]});
      }
      expect(request.url.path, '/api/v1/keys/alice');
      return jsonResponse(200, {'username': 'alice', 'deviceRosterVersion': 1,
        'devices': [{
          'id': 'device-2', 'identityKey': 'cHVibGlj',
          'signedPreKey': 'c2lnbmVk', 'signedPreKeyId': 1,
          'signedPreKeySignature': 'c2lnbmF0dXJl', 'oneTimePreKey': null,
        }],
        'revokedDevices': [],
      });
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    expect((await api.devices()).single['id'], 'device-1');
    expect((await api.keyBundles('alice')).single['identityKey'], 'cHVibGlj');
    api.dispose();
  });

  test('device inventory rejects incomplete entries and mismatched identity fingerprints', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    var entry = <String, dynamic>{
      'id': 'device-1', 'deviceLabel': 'Phone',
      'identityKey': 'aWRlbnRpdHk=', 'signedPreKey': 'c2lnbmVk',
      'signedPreKeyId': 7, 'signedPreKeySignature': 'c2lnbmF0dXJl',
      'identityKeyFingerprint': 'sha256:${sha256.convert(utf8.encode('wrong'))}',
      'createdAt': '2026-12-08T10:00:00.000Z',
      'lastSeenAt': '2026-12-08T10:00:00.000Z',
      '_count': {'oneTimePreKeys': 2},
    };
    final client = MockClient((_) async => jsonResponse(200, {'devices': [entry]}));
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    await expectLater(api.devices(), throwsA(isA<ChatApiException>()));
    entry = {
      'id': 'device-1', 'deviceLabel': 'Phone',
      'identityKey': 'aWRlbnRpdHk=', 'signedPreKey': 'c2lnbmVk',
      'signedPreKeyId': 7, 'signedPreKeySignature': 'c2lnbmF0dXJl',
      'identityKeyFingerprint': 'sha256:${sha256.convert(utf8.encode('aWRlbnRpdHk='))}',
      'createdAt': 'not-a-date', 'lastSeenAt': '2026-12-08T10:00:00.000Z',
      '_count': {'oneTimePreKeys': 2},
    };
    await expectLater(api.devices(), throwsA(isA<ChatApiException>()));
    entry = {
      'id': 'device-1', 'deviceLabel': 'Phone',
      'identityKey': 'aWRlbnRpdHk=', 'signedPreKey': 'not-base64!',
      'signedPreKeyId': 7, 'signedPreKeySignature': 'c2lnbmF0dXJl',
      'identityKeyFingerprint': 'sha256:${sha256.convert(utf8.encode('aWRlbnRpdHk='))}',
      'createdAt': '2026-12-08T10:00:00.000Z',
      'lastSeenAt': null, '_count': {'oneTimePreKeys': 0},
    };
    await expectLater(api.devices(), throwsA(isA<ChatApiException>()));
    api.dispose();
  });

  test('key bundle roster exposes revoked-device tombstones without key material', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/keys/alice');
      return jsonResponse(200, {
        'username': 'alice',
        'deviceRosterVersion': 2,
        'devices': [{
          'id': 'new-device', 'identityKey': 'bmV3',
          'signedPreKey': 'c2lnbmVk', 'signedPreKeyId': 2,
          'signedPreKeySignature': 'c2lnbmF0dXJl', 'oneTimePreKey': null,
        }],
        'revokedDevices': [{
          'id': 'old-device',
          'deviceLabel': 'Old phone',
          'identityKeyFingerprint': 'sha256:' + List.filled(64, 'a').join(),
          'revokedAt': '2026-12-01T10:00:00.000Z',
        }],
      });
    });
    final api = ChatApi(client: client, tokenStore: store, baseUrl: 'https://chat.example/api/v1');
    final roster = await api.keyBundleRoster('alice');
    expect((roster['devices'] as List).single['id'], 'new-device');
    expect((roster['revokedDevices'] as List).single['id'], 'old-device');
    api.dispose();
  });

  test('key bundle roster rejects a missing revision or incomplete device entry', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    var response = <String, dynamic>{
      'username': 'alice', 'devices': [], 'revokedDevices': [],
    };
    final client = MockClient((_) async => jsonResponse(200, response));
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(api.keyBundleRoster('alice'),
      throwsA(isA<ChatApiException>()));

    response = {
      'username': 'alice', 'deviceRosterVersion': 1,
      'devices': [{'id': 'device-1', 'identityKey': 'a2V5'}],
      'revokedDevices': [],
    };
    await expectLater(api.keyBundleRoster('alice'),
      throwsA(isA<ChatApiException>()));
    api.dispose();
  });

  test('key bundle roster rejects duplicate IDs and malformed revocation fingerprints', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final response = <String, dynamic>{
      'username': 'alice', 'deviceRosterVersion': 3,
      'devices': [], 'revokedDevices': [{
        'id': 'old-device', 'identityKeyFingerprint': 'not-a-fingerprint',
        'revokedAt': '2026-12-01T10:00:00.000Z',
      }],
    };
    final client = MockClient((_) async => jsonResponse(200, response));
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    await expectLater(api.keyBundleRoster('alice'),
      throwsA(isA<ChatApiException>()));
    api.dispose();
  });

  test('key bundle roster rejects public key material in revoked tombstones', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((_) async => jsonResponse(200, {
      'username': 'alice', 'deviceRosterVersion': 4,
      'devices': [],
      'revokedDevices': [{
        'id': 'old-device',
        'identityKeyFingerprint': 'sha256:' + List.filled(64, 'b').join(),
        'revokedAt': '2026-12-01T10:00:00.000Z',
        'identityKey': 'c2VjcmV0',
      }],
    }));
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    await expectLater(api.keyBundleRoster('alice'),
      throwsA(isA<ChatApiException>()));
    api.dispose();
  });

  test('key bundle roster rejects duplicate active and cross-roster device IDs', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final active = {
      'id': 'device-1', 'identityKey': 'aWRlbnRpdHk=',
      'signedPreKey': 'c2lnbmVk', 'signedPreKeyId': 1,
      'signedPreKeySignature': 'c2lnbmF0dXJl',
    };
    final client = MockClient((_) async => jsonResponse(200, {
      'username': 'alice', 'deviceRosterVersion': 5,
      'devices': [active, Map<String, dynamic>.from(active)],
      'revokedDevices': [],
    }));
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    await expectLater(api.keyBundleRoster('alice'),
      throwsA(isA<ChatApiException>()));
    api.dispose();
  });

  test('key bundle roster rejects an ID shared by active and revoked devices', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((_) async => jsonResponse(200, {
      'username': 'alice', 'deviceRosterVersion': 6,
      'devices': [{
        'id': 'device-shared', 'identityKey': 'aWRlbnRpdHk=',
        'signedPreKey': 'c2lnbmVk', 'signedPreKeyId': 1,
        'signedPreKeySignature': 'c2lnbmF0dXJl',
      }],
      'revokedDevices': [{
        'id': 'device-shared',
        'identityKeyFingerprint': 'sha256:' + List.filled(64, 'c').join(),
        'revokedAt': '2026-12-01T10:00:00.000Z',
      }],
    }));
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    await expectLater(api.keyBundleRoster('alice'),
      throwsA(isA<ChatApiException>()));
    api.dispose();
  });

  test('key bundle roster rejects malformed optional one-time prekeys', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    var oneTimePreKey = <String, dynamic>{
      'keyId': -1, 'publicKey': 'b25lLXRpbWU=',
    };
    var signedPreKeyId = 1;
    final client = MockClient((_) async => jsonResponse(200, {
      'username': 'alice', 'deviceRosterVersion': 7,
      'devices': [{
        'id': 'device-1', 'identityKey': 'aWRlbnRpdHk=',
        'signedPreKey': 'c2lnbmVk', 'signedPreKeyId': signedPreKeyId,
        'signedPreKeySignature': 'c2lnbmF0dXJl',
        'oneTimePreKey': oneTimePreKey,
      }],
      'revokedDevices': [],
    }));
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(api.keyBundleRoster('alice'),
      throwsA(isA<ChatApiException>()));
    oneTimePreKey = {'keyId': 0, 'publicKey': 'b25lLXRpbWU='};
    await expectLater(api.keyBundleRoster('alice'),
      throwsA(isA<ChatApiException>()));
    oneTimePreKey = {'keyId': 1, 'publicKey': 'not-base64!'};
    await expectLater(api.keyBundleRoster('alice'),
      throwsA(isA<ChatApiException>()));
    oneTimePreKey = {'keyId': 1, 'publicKey': 'b25lLXRpbWU='};
    signedPreKeyId = 0;
    await expectLater(api.keyBundleRoster('alice'),
      throwsA(isA<ChatApiException>()));
    api.dispose();
  });

  test('device revocation uses the authenticated device endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'DELETE');
      expect(request.url.path, '/api/v1/devices/device-1');
      expect(request.headers['Authorization'], 'Bearer access-token');
      return jsonResponse(200, {'revoked': true});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await api.revokeDevice('device-1');
    api.dispose();
  });

  test('one-time prekey replenishment uses an authenticated device-scoped endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/devices/device-1/one-time-prekeys');
      expect(request.headers['Authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {'oneTimePreKeys': [
        {'keyId': 9, 'publicKey': 'cHVibGlj'}
      ]});
      return jsonResponse(201, {'uploaded': 1, 'remaining': 10});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final result = await api.uploadOneTimePreKeys(deviceId: 'device-1',
      oneTimePreKeys: [{'keyId': 9, 'publicKey': 'cHVibGlj'}]);

    expect(result['remaining'], 10);
    api.dispose();
  });

  test('message deletion uses the authenticated conversation-scoped endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'DELETE');
      expect(request.url.path, '/api/v1/conversations/conversation-1/messages/message-1');
      expect(request.headers['Authorization'], 'Bearer access-token');
      return jsonResponse(200, {'deleted': true, 'messageId': 'message-1'});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await api.deleteMessage(conversationId: 'conversation-1', messageId: 'message-1');
    api.dispose();
  });

  test('editing a text message uses the authenticated PATCH endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'PATCH');
      expect(request.url.path, '/api/v1/conversations/conversation-1/messages/message-1');
      expect(request.headers['authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {'content': 'revised text'});
      return jsonResponse(200, {'message': {'id': 'message-1', 'content': 'revised text'}});
    });
    final api = ChatApi(client: client, tokenStore: store, baseUrl: 'https://chat.example/api/v1');
    final result = await api.editMessage(conversationId: 'conversation-1',
      messageId: 'message-1', content: '  revised text  ');
    expect(result['content'], 'revised text');
    api.dispose();
  });

  test('setting a message reaction uses the authenticated endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'PUT');
      expect(request.url.path, '/api/v1/conversations/conversation-1/messages/message-1/reaction');
      expect(request.headers['Authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {'emoji': '👍'});
      return jsonResponse(200, {'reaction': {'emoji': '👍'}});
    });
    final api = ChatApi(client: client, tokenStore: store, baseUrl: 'https://chat.example/api/v1');
    await api.setReaction(conversationId: 'conversation-1', messageId: 'message-1', emoji: '👍');
    api.dispose();
  });
  test('message route identifiers are encoded as individual path segments', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'PUT');
      expect(request.url.toString(), contains(
        '/conversations/conversation%2Funsafe/messages/message%2Funsafe/reaction'));
      return jsonResponse(200, {'reaction': {'emoji': '👍'}});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await api.setReaction(
      conversationId: 'conversation/unsafe',
      messageId: 'message/unsafe',
      emoji: '👍',
    );
    api.dispose();
  });

  test('removing a message reaction uses the authenticated endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'DELETE');
      expect(request.url.path, '/api/v1/conversations/conversation-1/messages/message-1/reaction');
      expect(request.headers['Authorization'], 'Bearer access-token');
      return jsonResponse(200, {'removed': true});
    });
    final api = ChatApi(client: client, tokenStore: store, baseUrl: 'https://chat.example/api/v1');
    await api.removeReaction(conversationId: 'conversation-1', messageId: 'message-1');
    api.dispose();
  });
  test('read receipts use the authenticated conversation message endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/conversations/conversation-1/messages/message-1/receipt');
      expect(request.headers['Authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {'status': 'read'});
      return jsonResponse(200, {'receipt': {'messageId': 'message-1', 'readAt': '2026-11-30T10:00:00Z'}});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await api.recordReceipt(conversationId: 'conversation-1',
      messageId: 'message-1', status: 'read');
    api.dispose();
  });

  test('group creation sends title and participant usernames', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/conversations');
      expect(request.headers['Authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {
        'type': 'GROUP', 'title': 'Project team',
        'participantUsernames': ['alice', 'bob'],
      });
      return jsonResponse(201, {'conversation': {'id': 'group-1'}});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    expect(await api.createGroupConversation(title: 'Project team',
      participantUsernames: ['alice', 'bob']), 'group-1');
    api.dispose();
  });

  test('group rename, add and remove use authenticated endpoints', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer access-token');
      if (request.method == 'PATCH') {
        expect(request.url.path, '/api/v1/conversations/group-1/group');
        expect(jsonDecode(request.body), {'title': 'New name'});
      } else if (request.method == 'POST') {
        expect(request.url.path, '/api/v1/conversations/group-1/members');
        expect(jsonDecode(request.body), {'usernames': ['alice', 'bob']});
      } else {
        expect(request.method, 'DELETE');
        expect(request.url.path, '/api/v1/conversations/group-1/members/alice');
      }
      return jsonResponse(200, {'ok': true});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await api.updateGroupTitle('group-1', 'New name');
    await api.addGroupMembers('group-1', ['alice', 'bob']);
    await api.removeGroupMember('group-1', 'alice');
    api.dispose();
  });

  test('group member role changes use the authenticated role endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'PATCH');
      expect(request.url.path, '/api/v1/conversations/group-1/members/alice/role');
      expect(request.headers['Authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {'role': 'ADMIN'});
      return jsonResponse(200, {'updated': true, 'username': 'alice', 'role': 'ADMIN'});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    await api.updateGroupMemberRole('group-1', 'alice', 'ADMIN');
    api.dispose();
  });

  test('group member role changes reject owner assignment locally', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    var requests = 0;
    final client = MockClient((_) async { requests++; return jsonResponse(200, {}); });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    await expectLater(api.updateGroupMemberRole('group-1', 'alice', 'OWNER'),
      throwsA(isA<ChatApiException>()));
    expect(requests, 0);
    api.dispose();
  });


  test('group leave and ownership transfer use authenticated routes', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      expect(request.headers['Authorization'], 'Bearer access-token');
      return jsonResponse(200, {'ok': true});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await api.leaveGroup('group-1');
    await api.transferGroupOwnership('group-1', 'alice');

    expect(requests.map((request) => request.method), ['POST', 'PATCH']);
    expect(requests.map((request) => request.url.path), [
      '/api/v1/conversations/group-1/leave',
      '/api/v1/conversations/group-1/owner/alice',
    ]);
    expect(requests.first.body, isEmpty);
    expect(requests.last.body, isEmpty);
    api.dispose();
  });

  test('pin and unpin message use authenticated message endpoints', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final methods = <String>[];
    final paths = <String>[];
    final client = MockClient((request) async {
      methods.add(request.method);
      paths.add(request.url.path);
      return jsonResponse(200, {'pinned': request.method == 'PUT'});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    await api.pinMessage(conversationId: 'group-1', messageId: 'message-1');
    await api.unpinMessage(conversationId: 'group-1', messageId: 'message-1');
    expect(methods, ['PUT', 'DELETE']);
    expect(paths, [
      '/api/v1/conversations/group-1/messages/message-1/pin',
      '/api/v1/conversations/group-1/messages/message-1/pin',
    ]);
    api.dispose();
  });

  test('expired access token is refreshed and the request is retried once', () async {
    final store = MemoryTokenStore()
      ..token = 'expired-access'
      ..refreshToken = 'refresh-1';
    var protectedCalls = 0;
    var refreshCalls = 0;
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/auth/refresh')) {
        refreshCalls++;
        expect(jsonDecode(request.body)['refreshToken'], 'refresh-1');
        return jsonResponse(200, {
          'accessToken': 'access-2',
          'refreshToken': 'refresh-2',
          'tokenType': 'Bearer',
          'expiresIn': 900,
        });
      }
      protectedCalls++;
      if (request.headers['authorization'] == 'Bearer expired-access') {
        return jsonResponse(401, {'message': 'Expired'});
      }
      expect(request.headers['authorization'], 'Bearer access-2');
      return jsonResponse(200, {'user': {'id': 'user-1'}});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final result = await api.me();

    expect(result['user']['id'], 'user-1');
    expect(refreshCalls, 1);
    expect(protectedCalls, 2);
    expect(store.token, 'access-2');
    expect(store.refreshToken, 'refresh-2');
    api.dispose();
  });

  test('realtime token provider refreshes an access JWT before expiry', () async {
    String jwt(int expiresAt) { final payload = base64Url.encode(utf8.encode(jsonEncode({'exp': expiresAt}))).replaceAll('=', ''); return 'header.$payload.signature'; }
    final store = MemoryTokenStore()..token = jwt(DateTime.now().toUtc().add(const Duration(seconds: 10)).millisecondsSinceEpoch ~/ 1000)..refreshToken = 'refresh-old';
    var refreshCalls = 0;
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/auth/refresh'); refreshCalls++;
      return jsonResponse(200, {'accessToken': jwt(DateTime.now().toUtc().add(const Duration(minutes: 10)).millisecondsSinceEpoch ~/ 1000), 'refreshToken': 'refresh-new'});
    });
    final api = ChatApi(client: client, tokenStore: store, baseUrl: 'https://chat.example/api/v1');
    final token = await api.realtimeAccessToken();
    expect(token, store.token); expect(refreshCalls, 1); expect(store.refreshToken, 'refresh-new');
    api.dispose();
  });

  test('realtime token provider reuses a JWT outside the refresh window', () async {
    final payload = base64Url.encode(utf8.encode(jsonEncode({'exp': DateTime.now().toUtc().add(const Duration(minutes: 5)).millisecondsSinceEpoch ~/ 1000}))).replaceAll('=', '');
    final validToken = 'header.$payload.signature';
    final store = MemoryTokenStore()..token = validToken..refreshToken = 'refresh-old';
    var requests = 0;
    final client = MockClient((_) async { requests++; return jsonResponse(500, {}); });
    final api = ChatApi(client: client, tokenStore: store, baseUrl: 'https://chat.example/api/v1');
    expect(await api.realtimeAccessToken(), validToken); expect(requests, 0);
    api.dispose();
  });

  test('password change uses the authenticated endpoint and clears local sessions', () async {
    final store = MemoryTokenStore()..token = 'access-token'..refreshToken = 'refresh-token';
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/auth/change-password');
      expect(request.headers['authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {
        'currentPassword': 'current-password-123',
        'newPassword': 'new-password-456',
      });
      return jsonResponse(200, {'changed': true, 'sessionsRevoked': true});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    await api.changePassword(currentPassword: 'current-password-123',
      newPassword: 'new-password-456');
    expect(store.token, isNull);
    expect(store.refreshToken, isNull);
    api.dispose();
  });

  test('updates profile display name through authenticated profile endpoint', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'PATCH');
      expect(request.url.path, '/api/v1/users/me');
      expect(request.headers['authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {'displayName': 'Sahil Sangwan'});
      return jsonResponse(200, {'user': {
        'id': 'user-1', 'username': 'sahil', 'displayName': 'Sahil Sangwan',
        'avatarKey': null,
      }});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final profile = await api.updateProfile(displayName: 'Sahil Sangwan');

    expect(profile['displayName'], 'Sahil Sangwan');
    api.dispose();
  });

  test('temporary refresh network failure preserves saved session tokens', () async {
    final store = MemoryTokenStore()
      ..token = 'expired-access'
      ..refreshToken = 'refresh-1';
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/auth/refresh')) {
        throw Exception('network unavailable');
      }
      return jsonResponse(401, {'message': 'Expired'});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(api.me(), throwsA(isA<ChatApiException>()
      .having((error) => error.retryable, 'retryable', isTrue)));
    expect(store.token, 'expired-access');
    expect(store.refreshToken, 'refresh-1');
    api.dispose();
  });

  test('temporary refresh server failure preserves saved session tokens', () async {
    final store = MemoryTokenStore()
      ..token = 'expired-access'
      ..refreshToken = 'refresh-1';
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/auth/refresh')) {
        return jsonResponse(503, {'message': 'Temporarily unavailable'});
      }
      return jsonResponse(401, {'message': 'Expired'});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(api.me(), throwsA(isA<ChatApiException>()
      .having((error) => error.retryable, 'retryable', isTrue)));
    expect(store.token, 'expired-access');
    expect(store.refreshToken, 'refresh-1');
    api.dispose();
  });

  test('failed refresh clears both saved tokens', () async {
    final store = MemoryTokenStore()
      ..token = 'expired-access'
      ..refreshToken = 'revoked-refresh';
    final client = MockClient((_) async => jsonResponse(401, {'message': 'Invalid'}));
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(api.me(), throwsA(isA<ChatApiException>()));
    expect(store.token, isNull);
    expect(store.refreshToken, isNull);
    api.dispose();
  });

  test('unauthorized response without a refresh store clears access token', () async {
    final store = _LegacyTokenStore()..token = 'expired-token';
    final client = MockClient((_) async => jsonResponse(401, {'message': 'Unauthorized'}));
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(api.me(), throwsA(isA<ChatApiException>()));
    expect(store.token, isNull);
    api.dispose();
  });

  test('message history exposes the server next cursor and encodes before cursor', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/api/v1/conversations/conversation-1/messages');
      expect(request.url.queryParameters['before'], 'cursor / 1');
      expect(request.headers['authorization'], 'Bearer access-token');
      return jsonResponse(200, {
        'messages': [{'id': 'message-1', 'ciphertext': 'Y2lwaGVydGV4dA=='}],
        'nextCursor': 'message-1',
      });
    });
    final api = ChatApi(client: client, tokenStore: store, baseUrl: 'https://example.test/api/v1');
    final page = await api.messagesPage('conversation-1', before: 'cursor / 1');
    expect(page.messages, hasLength(1));
    expect(page.nextCursor, 'message-1');
    expect(page.hasMore, isTrue);
    api.dispose();
  });

  test('message history marks the final page when next cursor is null', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async => jsonResponse(200, {
      'messages': [{'id': 'message-1'}],
      'nextCursor': null,
    }));
    final api = ChatApi(client: client, tokenStore: store, baseUrl: 'https://example.test');
    final page = await api.messagesPage('conversation-1');
    expect(page.hasMore, isFalse);
    expect(page.nextCursor, isNull);
    api.dispose();
  });
  test('MLS KeyPackage claim uses a stable idempotency ID and authenticated POST', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final bytes = <int>[1, 2, 3];
    final encoded = base64Encode(bytes);
    final digest = sha256.convert(bytes).toString();
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/keys/alice/mls-key-package/claim');
      expect(request.headers['authorization'], 'Bearer access-token');
      expect(jsonDecode(request.body), {'claimId': 'claim_token_001'});
      return jsonResponse(201, {
        'deviceId': 'device_1',
        'packageId': 'package_1',
        'packageHash': digest,
        'keyPackage': encoded,
      });
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final claim = await api.claimMlsKeyPackage(
      username: 'alice', claimId: 'claim_token_001');
    expect(claim.serializedPackage, bytes);
    api.dispose();
  });

  test('MLS KeyPackage claim preserves HTTP 410 so expired claims can be reset', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async =>
      jsonResponse(410, {'message': 'The claimed MLS KeyPackage has expired.'}));
    final api = ChatApi(
      client: client,
      tokenStore: store,
      baseUrl: 'https://chat.example/api/v1',
    );

    try {
      await api.claimMlsKeyPackage(username: 'alice', claimId: 'claim_token_01');
      fail('Expected the expired claim to be rejected.');
    } on ChatApiException catch (error) {
      expect(error.statusCode, 410);
      expect(error.retryable, isFalse);
    }
    api.dispose();
  });

  test('recoverable MLS claims refuse transient storage instead of losing retry IDs', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return jsonResponse(500, {});
    });
    final api = ChatApi(
      client: client,
      tokenStore: store,
      baseUrl: 'https://chat.example/api/v1',
    );

    await expectLater(
      api.claimMlsKeyPackageRecoverably(username: 'alice'),
      throwsA(isA<ChatApiException>()),
    );
    expect(requests, 0);
    api.dispose();
  });

  test('MLS KeyPackage claim rejects an unsafe id before making a request', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    var requests = 0;
    final client = MockClient((request) async {
      requests += 1;
      return jsonResponse(500, {});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    await expectLater(api.claimMlsKeyPackage(
      username: 'alice', claimId: 'bad/id'), throwsArgumentError);
    expect(requests, 0);
    api.dispose();
  });


  group('MLS control-event pagination', () {
    Map<String, dynamic> eventJson(String id) {
      final payload = <int>[1, 2, 3];
      return {
        'id': id,
        'conversationId': '00000000-0000-4000-8000-000000000002',
        'senderId': '00000000-0000-4000-8000-000000000003',
        'senderDeviceId': '00000000-0000-4000-8000-000000000004',
        'clientEventId': 'client_event_01',
        'eventType': 'WELCOME',
        'epoch': 0,
        'payloadSha256': sha256.convert(payload).toString(),
        'payload': base64Encode(payload),
        'createdAt': '2026-12-25T10:00:00.000Z',
      };
    }

    test('passes an opaque cursor unchanged and parses a bounded page', () async {
      final store = MemoryTokenStore()..token = 'access-token';
      final eventId = '00000000-0000-4000-8000-000000000001';
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/v1/conversations/conversation-1/mls/events');
        expect(request.url.queryParameters['after'], '00000000-0000-4000-8000-000000000099');
        expect(request.headers['authorization'], 'Bearer access-token');
        return jsonResponse(200, {
          'events': [eventJson(eventId)],
          'nextCursor': eventId,
        });
      });
      final api = ChatApi(client: client, tokenStore: store,
        baseUrl: 'https://chat.example/api/v1');

      final page = await api.mlsControlEventPage(
        'conversation-1',
        after: '00000000-0000-4000-8000-000000000099',
      );

      expect(page.events, hasLength(1));
      expect(page.nextCursor, eventId);
      api.dispose();
    });

    test('rejects a page whose cursor does not identify its final event', () async {
      final store = MemoryTokenStore()..token = 'access-token';
      final client = MockClient((_) async => jsonResponse(200, {
        'events': [eventJson('00000000-0000-4000-8000-000000000001')],
        'nextCursor': '00000000-0000-4000-8000-000000000099',
      }));
      final api = ChatApi(client: client, tokenStore: store,
        baseUrl: 'https://chat.example/api/v1');

      await expectLater(
        api.mlsControlEventPage('conversation-1'),
        throwsA(isA<ChatApiException>()),
      );
      api.dispose();
    });

    test('legacy convenience method returns only the parsed first page', () async {
      final store = MemoryTokenStore()..token = 'access-token';
      final client = MockClient((_) async => jsonResponse(200, {
        'events': [eventJson('00000000-0000-4000-8000-000000000001')],
        'nextCursor': null,
      }));
      final api = ChatApi(client: client, tokenStore: store,
        baseUrl: 'https://chat.example/api/v1');

      final events = await api.mlsControlEvents('conversation-1');

      expect(events, hasLength(1));
      expect(events.single.eventType, 'WELCOME');
      api.dispose();
    });
  });

  test('uploads and downloads attachments using Android emulator MinIO URLs', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final bytes = <int>[1, 2, 3, 4];
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/attachments') && request.method == 'POST') {
        return jsonResponse(201, {
          'attachmentId': 'attachment-1',
          'uploadUrl': 'http://10.0.2.2:9000/chat-attachments/objects/attachment-1',
          'headers': {'content-type': 'application/octet-stream'},
        });
      }
      if (request.method == 'PUT') {
        expect(request.url.host, '10.0.2.2');
        expect(request.headers['content-type'], 'application/octet-stream');
        expect(request.bodyBytes, bytes);
        return http.Response('', 200);
      }
      if (request.url.path.endsWith('/attachments/attachment-1/complete')) {
        return jsonResponse(200, {'attachmentId': 'attachment-1', 'state': 'READY'});
      }
      if (request.url.path.endsWith('/attachments/attachment-1/download')) {
        return jsonResponse(200, {
          'downloadUrl': 'http://10.0.2.2:9000/chat-attachments/objects/attachment-1',
        });
      }
      if (request.method == 'GET' && request.url.host == '10.0.2.2') {
        return http.Response.bytes(bytes, 200);
      }
      throw StateError('Unexpected request: ${request.method} ${request.url}');
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final reservation = await api.createAttachmentUpload(
      conversationId: 'conversation-1', sizeBytes: bytes.length);
    await api.putAttachmentBytes(
      uploadUrl: reservation['uploadUrl'] as String,
      headers: {'content-type': 'application/octet-stream'},
      bytes: bytes,
    );
    await api.completeAttachmentUpload(
      conversationId: 'conversation-1', attachmentId: 'attachment-1');
    final downloaded = await api.downloadAttachmentBytes(
      conversationId: 'conversation-1', attachmentId: 'attachment-1');

    expect(downloaded, bytes);
    api.dispose();
  });

  test('rejects public insecure HTTP attachment URLs before uploading', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    var putRequests = 0;
    final client = MockClient((request) async {
      if (request.method == 'POST') {
        return jsonResponse(201, {
          'attachmentId': 'attachment-1',
          'uploadUrl': 'http://attacker.example/upload',
          'headers': {'content-type': 'application/octet-stream'},
        });
      }
      if (request.method == 'PUT') putRequests++;
      return http.Response('', 200);
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    final reservation = await api.createAttachmentUpload(
      conversationId: 'conversation-1', sizeBytes: 4);

    await expectLater(
      api.putAttachmentBytes(
        uploadUrl: reservation['uploadUrl'] as String,
        headers: {'content-type': 'application/octet-stream'},
        bytes: [1, 2, 3, 4],
      ),
      throwsA(isA<ChatApiException>()),
    );
    expect(putRequests, 0);
    api.dispose();
  });


  test('searches messages within a conversation using an encoded query', () async {
    final store = _LegacyTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path,
        '/api/v1/conversations/conversation-1/messages/search');
      expect(request.url.queryParameters['query'], 'hello world');
      expect(request.headers['authorization'], 'Bearer access-token');
      return jsonResponse(200, {
        'query': 'hello world',
        'hasMore': false,
        'messages': [
          {'id': 'message-1', 'content': 'Hello world'},
        ],
      });
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    final results = await api.searchMessages(
      conversationId: 'conversation-1', query: ' hello world ');
    expect(results, hasLength(1));
    expect(results.single['id'], 'message-1');
    api.dispose();
  });

  test('rejects too-short message searches without a network request', () async {
    var requests = 0;
    final api = ChatApi(
      client: MockClient((_) async { requests++; return http.Response('{}', 200); }),
      tokenStore: _LegacyTokenStore()..token = 'access-token',
      baseUrl: 'https://chat.example/api/v1',
    );
    await expectLater(
      api.searchMessages(conversationId: 'conversation-1', query: 'x'),
      throwsA(isA<ChatApiException>()),
    );
    expect(requests, 0);
    api.dispose();
  });

  test('attachment PUT requests disable redirects before sending private file bytes', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      expect(request.method, 'PUT');
      expect(request.followRedirects, isFalse);
      expect(request.url.host, 'storage.example');
      return http.Response('', 302, headers: {'location': 'https://attacker.example/collect'});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(
      api.putAttachmentBytes(
        uploadUrl: 'https://storage.example/upload',
        headers: {'content-type': 'application/octet-stream'},
        bytes: [1, 2, 3],
      ),
      throwsA(isA<ChatApiException>()),
    );
    expect(requests, 1);
    api.dispose();
  });

  test('attachment GET requests disable redirects and reject redirect responses', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      expect(request.method, 'GET');
      expect(request.followRedirects, isFalse);
      return http.Response('', 302, headers: {'location': 'https://attacker.example/file'});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(
      api.downloadAttachmentBytes(
        conversationId: 'conversation-1',
        attachmentId: 'attachment-1',
      ),
      throwsA(isA<ChatApiException>()),
    );
    expect(requests, 1);
    api.dispose();
  });

  test('attachment downloads enforce the 25 MiB limit while streaming', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/attachments/attachment-1/download')) {
        return jsonResponse(200, {'downloadUrl': 'https://storage.example/file'});
      }
      if (request.url.host == 'storage.example') {
        return http.Response.bytes(List<int>.filled(25 * 1024 * 1024 + 1, 7), 200);
      }
      throw StateError('Unexpected request: ${request.url}');
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(
      api.downloadAttachmentBytes(
        conversationId: 'conversation-1',
        attachmentId: 'attachment-1',
      ),
      throwsA(isA<ChatApiException>()),
    );
    api.dispose();
  });

  test('logout waits for an in-flight refresh and revokes the rotated token', () async {
    final store = MemoryTokenStore()
      ..token = 'expired-access'
      ..refreshToken = 'refresh-old';
    final refreshStarted = Completer<void>();
    final releaseRefresh = Completer<void>();
    final calls = <String>[];
    final client = MockClient((request) async {
      calls.add('${request.method} ${request.url.path}');
      if (request.url.path == '/api/v1/auth/me') {
        if (request.headers['authorization'] == 'Bearer expired-access') {
          return jsonResponse(401, {'message': 'expired'});
        }
        return jsonResponse(200, {'ok': true});
      }
      if (request.url.path == '/api/v1/auth/refresh') {
        refreshStarted.complete();
        await releaseRefresh.future;
        expect(jsonDecode(request.body), {'refreshToken': 'refresh-old'});
        return jsonResponse(200, {
          'accessToken': 'fresh-access',
          'refreshToken': 'refresh-new',
        });
      }
      if (request.url.path == '/api/v1/auth/logout') {
        expect(jsonDecode(request.body), {'refreshToken': 'refresh-new'});
        return jsonResponse(200, {'revoked': true});
      }
      throw StateError('Unexpected request: ${request.url}');
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final protectedRequest = api.me();
    await refreshStarted.future;
    final logout = api.logout();
    releaseRefresh.complete();

    await protectedRequest;
    await logout;

    expect(calls.where((call) => call.endsWith('/auth/refresh')), hasLength(1));
    expect(calls.last, 'POST /api/v1/auth/logout');
    expect(store.token, isNull);
    expect(store.refreshToken, isNull);
    api.dispose();
  });

  test('logout prevents a later 401 from starting another refresh', () async {
    final store = MemoryTokenStore()
      ..token = 'expired-access'
      ..refreshToken = 'refresh-old';
    var refreshCalls = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/api/v1/auth/logout') {
        return jsonResponse(200, {'revoked': true});
      }
      if (request.url.path == '/api/v1/auth/refresh') {
        refreshCalls++;
        return jsonResponse(200, {'accessToken': 'fresh', 'refreshToken': 'fresh-refresh'});
      }
      return jsonResponse(401, {'message': 'expired'});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await api.logout();
    await expectLater(api.me(), throwsA(isA<ChatApiException>()));

    expect(refreshCalls, 0);
    expect(store.token, isNull);
    api.dispose();
  });
  test('authenticated request waiting on token storage is blocked by logout', () async {
    final store = BlockingReadTokenStore()
      ..token = 'access-current'
      ..refreshToken = 'refresh-current';
    final logoutStarted = Completer<void>();
    final releaseLogout = Completer<void>();
    final client = MockClient((request) async {
      if (request.url.path == '/api/v1/auth/logout') {
        logoutStarted.complete();
        await releaseLogout.future;
        return jsonResponse(200, {'revoked': true});
      }
      fail('An authenticated request must not be sent after logout begins.');
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final request = api.conversations();
    await store.readStarted.future;
    final logout = api.logout();
    await logoutStarted.future;
    store.releaseRead.complete();
    await expectLater(request, throwsA(isA<ChatApiException>()));
    releaseLogout.complete();
    await logout;
    api.dispose();
  });

  test('realtime token read cannot escape after logout begins', () async {
    final store = BlockingReadTokenStore()
      ..token = jwt(DateTime.now().toUtc().add(const Duration(minutes: 10)).millisecondsSinceEpoch ~/ 1000)
      ..refreshToken = 'refresh-current';
    final logoutStarted = Completer<void>();
    final releaseLogout = Completer<void>();
    final client = MockClient((request) async {
      if (request.url.path == '/api/v1/auth/logout') {
        logoutStarted.complete();
        await releaseLogout.future;
        return jsonResponse(200, {'revoked': true});
      }
      fail('No refresh or other request should be issued.');
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final tokenFuture = api.realtimeAccessToken();
    await store.readStarted.future;
    final logoutFuture = api.logout();
    await logoutStarted.future;
    store.releaseRead.complete();

    expect(await tokenFuture, isNull);
    releaseLogout.complete();
    await logoutFuture;
    expect(store.token, isNull);
    expect(store.refreshToken, isNull);
    api.dispose();
  });

  test('concurrent logout calls share one operation and wait for completion', () async {
    final store = MemoryTokenStore()
      ..token = 'access'
      ..refreshToken = 'refresh-current';
    final logoutStarted = Completer<void>();
    final releaseLogout = Completer<void>();
    var logoutCalls = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/api/v1/auth/logout') {
        logoutCalls++;
        logoutStarted.complete();
        await releaseLogout.future;
        return jsonResponse(200, {'revoked': true});
      }
      throw StateError('Unexpected request: ${request.url}');
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    final first = api.logout();
    await logoutStarted.future;
    final second = api.logout();
    var secondCompleted = false;
    second.then((_) => secondCompleted = true);
    await Future<void>.delayed(Duration.zero);

    expect(secondCompleted, isFalse);
    expect(logoutCalls, 1);
    releaseLogout.complete();
    await Future.wait([first, second]);

    expect(secondCompleted, isTrue);
    expect(store.token, isNull);
    expect(store.refreshToken, isNull);
    api.dispose();
  });

  test('message send reuses a caller-provided idempotency ID', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final bodies = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/conversations/conversation-1/messages');
      bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
      return jsonResponse(201, {'message': {'id': 'message-1'}});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    for (var attempt = 0; attempt < 2; attempt++) {
      await api.sendMessage(
        conversationId: 'conversation-1',
        content: ' hello ',
        clientMessageId: 'pending_msg_001',
      );
    }

    expect(bodies, hasLength(2));
    expect(bodies[0]['clientMessageId'], 'pending_msg_001');
    expect(bodies[1]['clientMessageId'], 'pending_msg_001');
    expect(bodies[0]['content'], 'hello');
    api.dispose();
  });

  test('device backup multipart endpoints create, reconcile, upload, complete and abort', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final calls = <String>[];
    final client = MockClient((request) async {
      calls.add('${request.method} ${request.url.path}');
      if (request.url.path == '/api/v1/backups/multipart') {
        expect(request.method, 'POST');
        expect(request.headers['Authorization'], 'Bearer access-token');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['sizeBytes'], 20 * 1024 * 1024);
        expect(body['category'], 'VIDEO');
        return jsonResponse(201, {'status': 'created', 'sessionId': '00000000-0000-4000-8000-000000000001',
          'partSizeBytes': 8 * 1024 * 1024, 'partCount': 3});
      }
      if (request.url.path.endsWith('/parts')) {
        return jsonResponse(200, {'sessionId': '00000000-0000-4000-8000-000000000001',
          'partSizeBytes': 8 * 1024 * 1024, 'partCount': 3,
          'completedParts': [{'partNumber': 1, 'etag': 'etag-1', 'sizeBytes': 8 * 1024 * 1024}],
          'uploadParts': [{'partNumber': 2, 'uploadUrl': 'https://storage.example/part-2', 'headers': {}}]});
      }
      if (request.url.path == '/part-2') {
        expect(request.method, 'PUT');
        expect(request.bodyBytes, [1, 2, 3]);
        return http.Response('', 200);
      }
      if (request.url.path.endsWith('/complete')) return jsonResponse(200, {'status': 'stored'});
      if (request.method == 'DELETE') return jsonResponse(200, {'status': 'aborted'});
      return jsonResponse(404, {'message': 'not found'});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    final session = await api.createDeviceBackupMultipartUpload(
      category: 'VIDEO', sizeBytes: 20 * 1024 * 1024,
      sha256Hex: List.filled(64, 'a').join(),
      modifiedAt: DateTime.utc(2026, 12, 28), fileName: 'clip.mp4',
    );
    final id = session['sessionId'] as String;
    final progress = await api.deviceBackupMultipartParts(id);
    expect(progress['completedParts'], hasLength(1));
    await api.putDeviceBackupMultipartPart(
      uploadUrl: 'https://storage.example/part-2', bytes: [1, 2, 3],
    );
    await api.completeDeviceBackupMultipartUpload(id);
    await api.abortDeviceBackupMultipartUpload(id);
    expect(calls, contains('POST /api/v1/backups/multipart'));
    expect(calls, contains('POST /api/v1/backups/multipart/$id/parts'));
    expect(calls, contains('POST /api/v1/backups/multipart/$id/complete'));
    expect(calls, contains('DELETE /api/v1/backups/multipart/$id'));
    api.dispose();
  });

  test('attachment download URL is requested through authenticated API', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/conversations/conversation-1/attachments/attachment-1/download');
      expect(request.headers['Authorization'], 'Bearer access-token');
      return jsonResponse(200, {'downloadUrl': 'https://storage.example/object?signature=short-lived'});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');
    expect(await api.attachmentDownloadUrl(
      conversationId: 'conversation-1', attachmentId: 'attachment-1',
    ), startsWith('https://storage.example/'));
    api.dispose();
  });

  test('new client message IDs use the accepted safe UUID format', () {
    final api = ChatApi(
      client: MockClient((_) async => http.Response('{}', 200)),
      tokenStore: _LegacyTokenStore(),
      baseUrl: 'https://chat.example/api/v1',
    );

    expect(
      api.newClientMessageId(),
      matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')),
    );
    api.dispose();
  });

  test('message send rejects unsafe caller-provided retry IDs before network I/O', () async {
    final store = MemoryTokenStore()..token = 'access-token';
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return jsonResponse(201, {'message': {'id': 'message-1'}});
    });
    final api = ChatApi(client: client, tokenStore: store,
      baseUrl: 'https://chat.example/api/v1');

    await expectLater(
      api.sendMessage(
        conversationId: 'conversation-1',
        content: 'hello',
        clientMessageId: '../bad-id',
      ),
      throwsA(isA<ChatApiException>()),
    );
    expect(requests, 0);
    api.dispose();
  });

}

class _LegacyTokenStore implements TokenStore {
  String? token;
  @override
  Future<String?> read() async => token;
  @override
  Future<void> write(String value) async { token = value; }
  @override
  Future<void> clear() async { token = null; }
}
