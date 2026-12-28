import { ConfigService } from '@nestjs/config';
import { JwtService } from '@nestjs/jwt';
import type { Socket } from 'socket.io';
import { PrismaService } from '../database/prisma.service';
import { RedisService } from '../redis/redis.service';
import { isRealtimeCorsOriginAllowed, realtimeCorsOrigins, RealtimeGateway } from './realtime.gateway';

describe('realtimeCorsOrigins', () => {
  it('normalizes configured origins like runtime CORS validation', () => {
    expect(realtimeCorsOrigins({
      CORS_ORIGINS: ' https://chat.example/ , http://localhost:5173/ ',
    } as NodeJS.ProcessEnv)).toEqual([
      'https://chat.example',
      'http://localhost:5173',
    ]);
  });

  it('uses explicit localhost defaults in development', () => {
    expect(realtimeCorsOrigins({} as NodeJS.ProcessEnv)).toEqual([
      'http://localhost:5173',
      'http://localhost:3000',
    ]);
  });

  it('evaluates the configured allowlist at request time for deployed origins', () => {
    const env = { CORS_ORIGINS: ' https://chat.example/ , https://admin.example ' } as NodeJS.ProcessEnv;
    expect(isRealtimeCorsOriginAllowed('https://chat.example', env)).toBe(true);
    expect(isRealtimeCorsOriginAllowed('https://admin.example', env)).toBe(true);
    expect(isRealtimeCorsOriginAllowed('http://localhost:5173', env)).toBe(false);
  });

  it('allows clients without an Origin header without treating CORS as authentication', () => {
    expect(isRealtimeCorsOriginAllowed(undefined, { CORS_ORIGINS: 'https://chat.example' } as NodeJS.ProcessEnv)).toBe(true);
  });
});

describe('RealtimeGateway', () => {
  const userId = '00000000-0000-4000-8000-000000000001';
  const conversationId = '550e8400-e29b-41d4-a716-446655440000';
  let jwt: { verifyAsync: jest.Mock };
  let config: { get: jest.Mock };
  let prisma: { user: { findUnique: jest.Mock }; userBlock: { findFirst: jest.Mock }; membership: { findFirst: jest.Mock; findMany: jest.Mock }; refreshSession: { findFirst: jest.Mock } };
  let redis: {
    pubClient: object;
    subClient: object;
    registerSocketPresence: jest.Mock;
    refreshSocketPresence: jest.Mock;
    removeSocketPresence: jest.Mock;
    isUserOnline: jest.Mock;
    allowSocketHandshake: jest.Mock;
    allowSocketConversationJoin: jest.Mock;
    allowSocketTyping: jest.Mock;
    onInstallationRevoked: jest.Mock;
  };
  let gateway: RealtimeGateway;

  const socket = (id = 'socket-default') => ({
    id,
    handshake: { headers: {}, auth: {}, address: '127.0.0.1' },
    data: {} as Record<string, unknown>,
    rooms: new Set([id]),
    disconnect: jest.fn(),
    join: jest.fn().mockResolvedValue(undefined),
    leave: jest.fn().mockResolvedValue(undefined),
    emit: jest.fn(),
    to: jest.fn().mockReturnValue({ emit: jest.fn() }),
  }) as unknown as Socket & {
    data: Record<string, unknown>;
    disconnect: jest.Mock;
    join: jest.Mock;
    leave: jest.Mock;
    emit: jest.Mock;
  };

  beforeEach(() => {
    jwt = { verifyAsync: jest.fn() };
    config = { get: jest.fn().mockReturnValue('a'.repeat(32)) };
    prisma = {
      user: { findUnique: jest.fn().mockResolvedValue({ showOnlineStatus: true }) },
      userBlock: { findFirst: jest.fn().mockResolvedValue(null) },
      refreshSession: { findFirst: jest.fn().mockResolvedValue({ id: 'session-1' }) },
      membership: {
        findFirst: jest.fn().mockResolvedValue({ id: 'membership-1', conversation: { type: 'GROUP' } }),
        findMany: jest.fn().mockResolvedValue([{ conversationId, userId: 'other-user', user: { showOnlineStatus: true }, conversation: { type: 'GROUP', memberships: [] } }]),
      },
    };
    redis = {
      pubClient: {},
      subClient: {},
      registerSocketPresence: jest.fn().mockResolvedValue(true),
      refreshSocketPresence: jest.fn().mockResolvedValue(undefined),
      removeSocketPresence: jest.fn().mockResolvedValue(false),
      isUserOnline: jest.fn().mockResolvedValue(true),
      allowSocketHandshake: jest.fn().mockResolvedValue(true),
      allowSocketConversationJoin: jest.fn().mockResolvedValue(true),
      allowSocketTyping: jest.fn().mockResolvedValue(true),
      onInstallationRevoked: jest.fn().mockReturnValue(jest.fn()),
    };
    gateway = new RealtimeGateway(
      jwt as unknown as JwtService,
      config as unknown as ConfigService,
      prisma as unknown as PrismaService,
      redis as unknown as RedisService,
    );
  });

  describe('privacy-preserving presence refresh', () => {
    it('broadcasts offline without consulting Redis when online visibility is disabled', async () => {
      prisma.user.findUnique.mockResolvedValue({ showOnlineStatus: false });
      prisma.membership.findMany.mockResolvedValue([{
        conversationId,
        conversation: { type: 'GROUP', memberships: [] },
      }]);
      const emit = jest.fn();
      gateway['server'] = { to: jest.fn().mockReturnValue({ emit }) } as any;

      await gateway.refreshUserPresence(userId);

      expect(redis.isUserOnline).not.toHaveBeenCalled();
      expect(emit).toHaveBeenCalledWith('presence:update', {
        userId,
        status: 'offline',
      });
    });

    it('continues to use Redis presence when online visibility is enabled', async () => {
      prisma.user.findUnique.mockResolvedValue({ showOnlineStatus: true });
      prisma.membership.findMany.mockResolvedValue([]);
      await gateway.refreshUserPresence(userId);
      expect(redis.isUserOnline).toHaveBeenCalledWith(userId);
    });
  });

  describe('adapter setup', () => {
    it('configures the Socket.IO Redis adapter using dedicated pub/sub clients', () => {
      const adapter = jest.fn();
      gateway.afterInit({ server: { adapter } } as any);
      expect(adapter).toHaveBeenCalledTimes(1);
      expect(typeof adapter.mock.calls[0][0]).toBe('function');
    });
  });

  describe('installation revocation events', () => {
    it('disconnects only local sockets belonging to the revoked installation', () => {
      const listener = jest.fn();
      redis.onInstallationRevoked.mockImplementation((callback) => {
        listener.mockImplementation(callback);
        return jest.fn();
      });
      const first = socket('first');
      first.data.userId = 'user-1';
      first.data.installationId = 'revoked-installation';
      const second = socket('second');
      second.data.userId = 'user-1';
      second.data.installationId = 'other-installation';
      const third = socket('third');
      third.data.userId = 'other-user';
      third.data.installationId = 'revoked-installation';
      gateway['server'] = { sockets: new Map([
        ['first', first], ['second', second], ['third', third],
      ]) } as any;

      // The constructor registers the callback, so replay it through the
      // captured registration hook on a fresh gateway instance.
      const localRedis = {
        ...redis,
        onInstallationRevoked: jest.fn((callback) => {
          listener.mockImplementation(callback);
          return jest.fn();
        }),
      };
      const localGateway = new RealtimeGateway(
        jwt as any, config as any, prisma as any, localRedis as any,
      );
      localGateway['server'] = gateway['server'];
      listener({ userId: 'user-1', installationId: 'revoked-installation' });

      expect(first.disconnect).toHaveBeenCalledWith(true);
      expect(second.disconnect).not.toHaveBeenCalled();
      expect(third.disconnect).not.toHaveBeenCalled();
      expect(localRedis.onInstallationRevoked).toHaveBeenCalledTimes(1);
    });
  });

  describe('typing indicators', () => {
    it('broadcasts typing only to an authorized joined conversation and clears on stop', async () => {
      const client = socket('typing-socket') as any;
      client.data.userId = userId;
      client.data.username = 'alice';
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      client.data.disconnected = false;
      client.rooms.add(`conversation:${conversationId}`);
      const emit = jest.fn();
      client.to.mockReturnValue({ emit });

      await expect(gateway.updateTyping(client, { conversationId, typing: true }))
        .resolves.toMatchObject({ ok: true, typing: true });
      expect(emit).toHaveBeenNthCalledWith(1, 'typing:update', {
        conversationId, userId, username: 'alice', typing: true,
      });

      await expect(gateway.updateTyping(client, { conversationId, typing: false }))
        .resolves.toMatchObject({ ok: true, typing: false });
      expect(emit).toHaveBeenNthCalledWith(2, 'typing:update', {
        conversationId, userId, username: 'alice', typing: false,
      });
    });


    it('prevents an older delayed typing-on update from overriding a newer typing-off update', async () => {
      const client = socket('typing-order-race') as any;
      client.data.userId = userId;
      client.data.username = 'alice';
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      client.data.disconnected = false;
      client.rooms.add(`conversation:${conversationId}`);
      const emit = jest.fn();
      client.to.mockReturnValue({ emit });
      let releaseFirstLookup: ((value: any) => void) | undefined;
      prisma.membership.findFirst.mockImplementationOnce(() => new Promise((resolve) => {
        releaseFirstLookup = resolve;
      }));

      const olderTypingOn = gateway.updateTyping(client, { conversationId, typing: true });
      await new Promise<void>((resolve) => setImmediate(resolve));
      const newerTypingOff = gateway.updateTyping(client, { conversationId, typing: false });
      await expect(newerTypingOff).resolves.toMatchObject({ ok: true, typing: false });
      releaseFirstLookup!({ conversation: { type: 'GROUP', memberships: [] } });
      await expect(olderTypingOn).resolves.toEqual({ ok: false, error: 'Typing update superseded' });
      expect(emit).toHaveBeenCalledTimes(1);
      expect(emit).toHaveBeenCalledWith('typing:update', {
        conversationId, userId, username: 'alice', typing: false,
      });
    });

    it('uses a shared account-level typing limit across sockets', async () => {
      redis.allowSocketTyping.mockResolvedValue(false);
      const client = socket('typing-rate-limited') as any;
      client.data.userId = userId;
      client.data.username = 'alice';
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      client.data.disconnected = false;
      client.rooms.add(`conversation:${conversationId}`);

      await expect(gateway.updateTyping(client, { conversationId, typing: true }))
        .resolves.toEqual({ ok: false, error: 'Typing update rate limited' });
      expect(redis.allowSocketTyping).toHaveBeenCalledWith(userId);
      expect(prisma.membership.findFirst).not.toHaveBeenCalled();
      expect(client.to).not.toHaveBeenCalled();
    });

    it('fails closed when the shared typing limiter is unavailable', async () => {
      redis.allowSocketTyping.mockRejectedValue(new Error('Redis unavailable'));
      const client = socket('typing-rate-limit-unavailable') as any;
      client.data.userId = userId;
      client.data.username = 'alice';
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      client.data.disconnected = false;
      client.rooms.add(`conversation:${conversationId}`);

      await expect(gateway.updateTyping(client, { conversationId, typing: true }))
        .resolves.toEqual({ ok: false, error: 'Realtime temporarily unavailable' });
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(prisma.membership.findFirst).not.toHaveBeenCalled();
    });

    it('does not reveal typing in a blocked direct conversation', async () => {
      const client = socket('blocked-typing') as any;
      client.data.userId = userId;
      client.data.username = 'alice';
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      client.data.disconnected = false;
      client.rooms.add(`conversation:${conversationId}`);
      client.to = jest.fn().mockReturnValue({ emit: jest.fn() });
      prisma.membership.findFirst.mockResolvedValue({
        id: 'membership-1',
        conversation: { type: 'DIRECT', memberships: [{ userId: 'peer-1' }] },
      });
      prisma.userBlock.findFirst.mockResolvedValue({ id: 'block-1' });

      await expect(gateway.updateTyping(client, { conversationId, typing: true }))
        .resolves.toMatchObject({ ok: false });
      expect(client.to).not.toHaveBeenCalled();
    });
  });

  describe('handleConnection', () => {

    it('announces online and offline status to shared conversation rooms', async () => {
      const emit = jest.fn();
      gateway['server'] = { to: jest.fn().mockReturnValue({ emit }) } as any;
      jwt.verifyAsync.mockResolvedValue({ sub: userId, username: 'alice', typ: 'access', sid: '00000000-0000-4000-8000-000000000002', did: '00000000-0000-4000-8000-000000000003' });
      const client = socket('socket-1');
      client.handshake.auth = { token: 'valid-token' };

      await gateway.handleConnection(client);
      expect(prisma.membership.findMany).toHaveBeenCalledWith({
        where: { userId, leftAt: null },
        select: { conversationId: true, conversation: { select: { type: true, memberships: { where: { leftAt: null, userId: { not: userId } }, select: { userId: true } } } } },
      });
      expect(emit).toHaveBeenNthCalledWith(1, 'presence:update', { userId, status: 'online' });

      await gateway.handleDisconnect(client);
      expect(redis.removeSocketPresence).toHaveBeenCalledWith(userId, 'socket-1');
      expect(emit).toHaveBeenNthCalledWith(2, 'presence:update', { userId, status: 'offline' });
    });

    it('removes a presence lease recreated by an in-flight refresh after disconnect', async () => {
      let tick: (() => void) | undefined;
      let finishRefresh: (() => void) | undefined;
      const intervalSpy = jest.spyOn(global, 'setInterval').mockImplementation(((handler: () => void) => {
        tick = handler;
        return { unref: jest.fn() } as unknown as NodeJS.Timeout;
      }) as typeof setInterval);
      redis.refreshSocketPresence.mockImplementation(() => new Promise<void>((resolve) => {
        finishRefresh = resolve;
      }));
      jwt.verifyAsync.mockResolvedValue({ sub: userId, username: 'alice', typ: 'access', sid: '00000000-0000-4000-8000-000000000002', did: '00000000-0000-4000-8000-000000000003' });
      const client = socket('socket-refresh-race');
      client.handshake.auth = { token: 'valid-token' };

      try {
        await gateway.handleConnection(client);
        expect(tick).toBeDefined();
        tick!();
        await new Promise<void>((resolve) => setImmediate(resolve));
        expect(redis.refreshSocketPresence).toHaveBeenCalledWith(userId, 'socket-refresh-race');

        await gateway.handleDisconnect(client);
        expect(redis.removeSocketPresence).toHaveBeenCalledTimes(1);
        finishRefresh!();
        await new Promise<void>((resolve) => setImmediate(resolve));

        expect(redis.removeSocketPresence).toHaveBeenCalledTimes(2);
        expect(client.data.disconnected).toBe(true);
      } finally {
        intervalSpy.mockRestore();
      }
    });

    it('does not announce offline while another device remains connected', async () => {
      const emit = jest.fn();
      gateway['server'] = { to: jest.fn().mockReturnValue({ emit }) } as any;
      jwt.verifyAsync.mockResolvedValue({ sub: userId, username: 'alice', typ: 'access', sid: '00000000-0000-4000-8000-000000000002', did: '00000000-0000-4000-8000-000000000003' });
      redis.removeSocketPresence.mockResolvedValue(true);
      const client = socket('socket-2');
      client.handshake.auth = { token: 'valid-token' };

      await gateway.handleConnection(client);
      await gateway.handleDisconnect(client);
      expect(emit).toHaveBeenCalledTimes(1);
      expect(emit).toHaveBeenCalledWith('presence:update', { userId, status: 'online' });
    });

    it('disconnects when the Redis handshake rate limit is exceeded', async () => {
      redis.allowSocketHandshake.mockResolvedValue(false);
      const client = socket();
      client.handshake.auth = { token: 'valid-token' };
      await gateway.handleConnection(client);
      expect(redis.allowSocketHandshake).toHaveBeenCalledWith('127.0.0.1');
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(jwt.verifyAsync).not.toHaveBeenCalled();
    });

    it('fails closed when the Redis handshake limiter is unavailable', async () => {
      redis.allowSocketHandshake.mockRejectedValue(new Error('Redis unavailable'));
      const client = socket();
      client.handshake.auth = { token: 'valid-token' };
      await gateway.handleConnection(client);
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(jwt.verifyAsync).not.toHaveBeenCalled();
    });

    it('disconnects when no token is supplied', async () => {
      const client = socket();
      await gateway.handleConnection(client);
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(jwt.verifyAsync).not.toHaveBeenCalled();
    });

    it('disconnects when the configured JWT secret is too short', async () => {
      config.get.mockReturnValue('short');
      const client = socket();
      client.handshake.auth = { token: 'token' };
      await gateway.handleConnection(client);
      expect(client.disconnect).toHaveBeenCalledWith(true);
    });

    it('accepts an access token and attaches its user identity', async () => {
      jwt.verifyAsync.mockResolvedValue({ sub: userId, username: 'alice', typ: 'access', sid: '00000000-0000-4000-8000-000000000002', did: '00000000-0000-4000-8000-000000000003' });
      const client = socket();
      client.handshake.auth = { token: 'valid-token' };
      await gateway.handleConnection(client);
      expect(jwt.verifyAsync).toHaveBeenCalledWith('valid-token', {
        secret: 'a'.repeat(32),
        issuer: 'chat-api',
        audience: 'chat-clients',
      });
      expect(client.data).toMatchObject({ userId, username: 'alice', sessionFamilyId: '00000000-0000-4000-8000-000000000002', installationId: '00000000-0000-4000-8000-000000000003' });
      expect(redis.registerSocketPresence).toHaveBeenCalledWith(userId, expect.any(String));
      expect(client.disconnect).not.toHaveBeenCalled();
    });

    it('rejects an access token whose refresh-session family was revoked', async () => {
      prisma.refreshSession.findFirst.mockResolvedValue(null);
      jwt.verifyAsync.mockResolvedValue({ sub: userId, username: 'alice', typ: 'access', sid: '00000000-0000-4000-8000-000000000004', did: '00000000-0000-4000-8000-000000000003' });
      const client = socket();
      client.handshake.auth = { token: 'revoked-token' };
      await gateway.handleConnection(client);
      expect(prisma.refreshSession.findFirst).toHaveBeenCalledWith({
        where: { familyId: '00000000-0000-4000-8000-000000000004', userId, installationId: '00000000-0000-4000-8000-000000000003', revokedAt: null, expiresAt: { gt: expect.any(Date) }, installation: { is: { revokedAt: null } } },
        select: { id: true },
      });
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(redis.registerSocketPresence).not.toHaveBeenCalled();
    });

    it('rejects non-access tokens', async () => {
      jwt.verifyAsync.mockResolvedValue({ sub: userId, username: 'alice', typ: 'refresh' });
      const client = socket();
      client.handshake.auth = { token: 'refresh-token' };
      await gateway.handleConnection(client);
      expect(client.disconnect).toHaveBeenCalledWith(true);
    });


    it('rejects an access token without a complete user identity', async () => {
      jwt.verifyAsync.mockResolvedValue({ sub: userId, typ: 'access' });
      const client = socket();
      client.handshake.auth = { token: 'incomplete-token' };
      await gateway.handleConnection(client);
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(client.data.userId).toBeUndefined();
    });

    it('rejects malformed bearer headers containing extra credentials', async () => {
      const client = socket();
      client.handshake.headers.authorization = 'Bearer valid-token extra';
      await gateway.handleConnection(client);
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(jwt.verifyAsync).not.toHaveBeenCalled();
    });

    it('rejects malformed identity claims before querying the session store', async () => {
      jwt.verifyAsync.mockResolvedValue({
        sub: 'not-a-uuid',
        username: 'alice',
        typ: 'access',
        sid: '00000000-0000-4000-8000-000000000002',
        did: '00000000-0000-4000-8000-000000000003',
      });
      const client = socket();
      client.handshake.auth = { token: 'signed-token' };
      await gateway.handleConnection(client);
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(prisma.refreshSession.findFirst).not.toHaveBeenCalled();
    });

    it('disconnects when token verification fails', async () => {
      jwt.verifyAsync.mockRejectedValue(new Error('expired'));
      const client = socket();
      client.handshake.auth = { token: 'expired-token' };
      await gateway.handleConnection(client);
      expect(client.disconnect).toHaveBeenCalledWith(true);
    });

    it('accepts a bearer authorization header', async () => {
      jwt.verifyAsync.mockResolvedValue({ sub: userId, username: 'alice', typ: 'access', sid: '00000000-0000-4000-8000-000000000002', did: '00000000-0000-4000-8000-000000000003' });
      const client = socket();
      client.handshake.headers.authorization = 'Bearer header-token';
      await gateway.handleConnection(client);
      expect(jwt.verifyAsync).toHaveBeenCalledWith('header-token', expect.any(Object));
    });
  });

  describe('conversation rooms', () => {
    it('rejects invalid conversation identifiers', async () => {
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      await expect(gateway.joinConversation(client, { conversationId: 'not-a-uuid' }))
        .resolves.toEqual({ ok: false, error: 'Invalid conversation' });
      expect(prisma.membership.findFirst).not.toHaveBeenCalled();
    });


    it('rejects room joins before the socket has an authenticated identity', async () => {
      const client = socket();
      await expect(gateway.joinConversation(client, { conversationId }))
        .resolves.toEqual({ ok: false, error: 'Invalid conversation' });
      expect(prisma.membership.findFirst).not.toHaveBeenCalled();
      expect(client.join).not.toHaveBeenCalled();
    });

    it('reserves room capacity before asynchronous checks to prevent concurrent joins exceeding the cap', async () => {
      const client = socket('socket-concurrent');
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      for (let index = 0; index < 49; index += 1) client.rooms.add(`conversation:room-${index}`);

      let releaseMembership: ((value: any) => void) | undefined;
      prisma.membership.findFirst.mockImplementationOnce(() => new Promise((resolve) => {
        releaseMembership = resolve;
      }));
      const firstJoin = gateway.joinConversation(client, { conversationId });
      await Promise.resolve();
      await Promise.resolve();

      await expect(gateway.joinConversation(client, { conversationId: '650e8400-e29b-41d4-a716-446655440000' }))
        .resolves.toEqual({ ok: false, error: 'Conversation room limit reached' });
      expect(client.join).not.toHaveBeenCalled();

      releaseMembership!({ id: 'membership-1', conversation: { type: 'GROUP' } });
      await expect(firstJoin).resolves.toEqual({ ok: true, conversationId });
      expect(client.join).toHaveBeenCalledTimes(1);
    });

    it('does not join or emit a snapshot when the socket disconnects during membership lookup', async () => {
      const client = socket('socket-disconnect-during-join');
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      let releaseMembership: ((value: any) => void) | undefined;
      prisma.membership.findFirst.mockImplementationOnce(() => new Promise((resolve) => {
        releaseMembership = resolve;
      }));

      const joining = gateway.joinConversation(client, { conversationId });
      await Promise.resolve();
      await Promise.resolve();
      expect((gateway as any).pendingRoomJoins.get(client.id)?.size).toBe(1);

      await gateway.handleDisconnect(client);
      expect((gateway as any).pendingRoomJoins.has(client.id)).toBe(false);
      releaseMembership!({ id: 'membership-1', conversation: { type: 'GROUP' } });

      await expect(joining).resolves.toEqual({ ok: false, error: 'Session expired' });
      expect(client.join).not.toHaveBeenCalled();
      expect(client.emit).not.toHaveBeenCalledWith('presence:snapshot', expect.anything());
      expect((gateway as any).pendingRoomJoins.has(client.id)).toBe(false);
    });

    it('does not emit a presence snapshot when disconnect races the room join', async () => {
      const client = socket('socket-disconnect-during-room-join');
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      let finishJoin: (() => void) | undefined;
      client.join.mockImplementationOnce(() => new Promise<void>((resolve) => {
        finishJoin = resolve;
      }));

      const joining = gateway.joinConversation(client, { conversationId });
      for (let attempt = 0; attempt < 10 && !finishJoin; attempt += 1) {
        await new Promise<void>((resolve) => setImmediate(resolve));
      }
      expect(finishJoin).toBeDefined();

      await gateway.handleDisconnect(client);
      finishJoin!();
      await expect(joining).resolves.toEqual({ ok: false, error: 'Session expired' });
      expect(client.emit).not.toHaveBeenCalledWith('presence:snapshot', expect.anything());
    });

    it('rejects a duplicate concurrent join for the same room', async () => {
      const client = socket('socket-duplicate');
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      let releaseMembership: ((value: any) => void) | undefined;
      prisma.membership.findFirst.mockImplementationOnce(() => new Promise((resolve) => {
        releaseMembership = resolve;
      }));
      const firstJoin = gateway.joinConversation(client, { conversationId });
      await Promise.resolve();
      await Promise.resolve();

      await expect(gateway.joinConversation(client, { conversationId }))
        .resolves.toEqual({ ok: false, error: 'Conversation join already in progress' });
      releaseMembership!({ id: 'membership-1', conversation: { type: 'GROUP' } });
      await expect(firstJoin).resolves.toEqual({ ok: true, conversationId });
      expect(prisma.membership.findFirst).toHaveBeenCalledTimes(1);
    });

    it('caps the number of distinct conversation rooms held by one socket', async () => {
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      for (let index = 0; index < 50; index += 1) client.rooms.add(`conversation:room-${index}`);

      await expect(gateway.joinConversation(client, { conversationId }))
        .resolves.toEqual({ ok: false, error: 'Conversation room limit reached' });
      expect(redis.allowSocketConversationJoin).not.toHaveBeenCalled();
      expect(prisma.refreshSession.findFirst).not.toHaveBeenCalled();
      expect(prisma.membership.findFirst).not.toHaveBeenCalled();
      expect(client.join).not.toHaveBeenCalled();
    });

    it('allows an already joined room to be revalidated at the room cap', async () => {
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      for (let index = 0; index < 50; index += 1) client.rooms.add(`conversation:room-${index}`);
      client.rooms.add(`conversation:${conversationId}`);

      await expect(gateway.joinConversation(client, { conversationId }))
        .resolves.toEqual({ ok: true, conversationId });
      expect(client.join).toHaveBeenCalledWith(`conversation:${conversationId}`);
    });

    it('rate limits conversation room joins per account before database membership work', async () => {
      redis.allowSocketConversationJoin.mockResolvedValue(false);
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';

      await expect(gateway.joinConversation(client, { conversationId }))
        .resolves.toEqual({ ok: false, error: 'Rate limit exceeded' });
      expect(redis.allowSocketConversationJoin).toHaveBeenCalledWith(userId);
      expect(prisma.refreshSession.findFirst).not.toHaveBeenCalled();
      expect(prisma.membership.findFirst).not.toHaveBeenCalled();
      expect(client.join).not.toHaveBeenCalled();
    });

    it('disconnects when the shared room-join limiter is unavailable', async () => {
      redis.allowSocketConversationJoin.mockRejectedValue(new Error('Redis unavailable'));
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';

      await expect(gateway.joinConversation(client, { conversationId }))
        .resolves.toEqual({ ok: false, error: 'Realtime temporarily unavailable' });
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(prisma.membership.findFirst).not.toHaveBeenCalled();
    });

    it('revalidates the installation session before joining a conversation room', async () => {
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      await gateway.joinConversation(client, { conversationId });
      expect(prisma.refreshSession.findFirst).toHaveBeenCalledWith({
        where: {
          familyId: '00000000-0000-4000-8000-000000000002',
          userId,
          installationId: '00000000-0000-4000-8000-000000000003',
          revokedAt: null,
          expiresAt: { gt: expect.any(Date) },
          installation: { is: { revokedAt: null } },
        },
        select: { id: true },
      });
    });

    it('disconnects and refuses a room join after the installation session is revoked', async () => {
      prisma.refreshSession.findFirst.mockResolvedValue(null);
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000004';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      await expect(gateway.joinConversation(client, { conversationId }))
        .resolves.toEqual({ ok: false, error: 'Session expired' });
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(prisma.membership.findFirst).not.toHaveBeenCalled();
      expect(client.join).not.toHaveBeenCalled();
    });

    it('fails closed when active-session validation cannot reach the database', async () => {
      prisma.refreshSession.findFirst.mockRejectedValue(new Error('database unavailable'));
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      await expect(gateway.joinConversation(client, { conversationId }))
        .resolves.toEqual({ ok: false, error: 'Session expired' });
      expect(client.disconnect).toHaveBeenCalledWith(true);
      expect(prisma.membership.findFirst).not.toHaveBeenCalled();
    });

    it('does not join a room for a non-member', async () => {
      prisma.membership.findFirst.mockResolvedValue(null);
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      await expect(gateway.joinConversation(client, { conversationId }))
        .resolves.toEqual({ ok: false, error: 'Not a conversation member' });
      expect(client.join).not.toHaveBeenCalled();
    });

    it('joins only after confirming active membership', async () => {
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      await expect(gateway.joinConversation(client, { conversationId }))
        .resolves.toEqual({ ok: true, conversationId });
      expect(prisma.membership.findFirst).toHaveBeenCalledWith({
        where: { userId, conversationId, leftAt: null },
        select: { id: true, conversation: { select: { type: true } } },
      });
      expect(client.join).toHaveBeenCalledWith(`conversation:${conversationId}`);
      expect(redis.isUserOnline).toHaveBeenCalledWith('other-user');
      expect(prisma.membership.findMany).toHaveBeenCalledWith({
        where: { conversationId, leftAt: null, userId: { not: userId } },
        select: { userId: true, user: { select: { showOnlineStatus: true } } },
      });
      expect(client.emit).toHaveBeenCalledWith('presence:snapshot', {
        conversationId,
        onlineUserIds: ['other-user'],
      });
    });


    it('omits a blocked peer from a direct-conversation presence snapshot', async () => {
      prisma.membership.findFirst.mockResolvedValue({ id: 'membership-1', conversation: { type: 'DIRECT' } });
      prisma.membership.findMany.mockResolvedValue([
        { userId: 'blocked-peer', user: { showOnlineStatus: true } },
      ]);
      prisma.userBlock.findFirst.mockResolvedValue({ id: 'block-1' });
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      await gateway.joinConversation(client, { conversationId });
      expect(prisma.userBlock.findFirst).toHaveBeenCalledWith({
        where: { OR: [{ blockerId: userId, blockedId: 'blocked-peer' }, { blockerId: 'blocked-peer', blockedId: userId }] },
        select: { id: true },
      });
      expect(client.join).toHaveBeenCalledWith(`conversation:${conversationId}`);
      expect(client.emit).toHaveBeenCalledWith('presence:snapshot', { conversationId, onlineUserIds: [] });
      expect(redis.isUserOnline).not.toHaveBeenCalled();
    });

    it('omits participants who hide online status from presence snapshots', async () => {
      prisma.membership.findMany.mockResolvedValue([
        { userId: 'visible-user', user: { showOnlineStatus: true } },
        { userId: 'hidden-user', user: { showOnlineStatus: false } },
      ]);
      const client = socket();
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      await gateway.joinConversation(client, { conversationId });
      expect(client.emit).toHaveBeenCalledWith('presence:snapshot', {
        conversationId, onlineUserIds: ['visible-user'],
      });
      expect(redis.isUserOnline).toHaveBeenCalledTimes(1);
      expect(redis.isUserOnline).toHaveBeenCalledWith('visible-user');
    });

    it('clears stale direct-chat presence with an offline-shaped update when either participant blocked the other', async () => {
      const emit = jest.fn();
      const to = jest.fn().mockReturnValue({ emit });
      gateway['server'] = { to } as any;
      prisma.membership.findMany.mockResolvedValue([{
        conversationId,
        conversation: { type: 'DIRECT', memberships: [{ userId: 'blocked-peer' }] },
      }]);
      prisma.userBlock.findFirst.mockResolvedValue({ id: 'block-1' });

      await (gateway as any).publishPresence(userId, 'online');

      expect(prisma.userBlock.findFirst).toHaveBeenCalledWith({
        where: { OR: [{ blockerId: userId, blockedId: 'blocked-peer' }, { blockerId: 'blocked-peer', blockedId: userId }] },
        select: { id: true },
      });
      expect(to).toHaveBeenCalledWith(`conversation:${conversationId}`);
      expect(emit).toHaveBeenCalledTimes(1);
      expect(emit).toHaveBeenCalledWith('presence:update', { userId, status: 'offline' });
    });

    it('broadcasts an offline-shaped update when a user hides their online state', async () => {
      const emit = jest.fn();
      gateway['server'] = { to: jest.fn().mockReturnValue({ emit }) } as any;
      prisma.user.findUnique.mockResolvedValue({ showOnlineStatus: false });
      await (gateway as any).publishPresence(userId, 'online');
      expect(emit).toHaveBeenCalledWith('presence:update', { userId, status: 'offline' });
    });

    it('publishes messages, edits and receipts only through the intended conversation room', () => {
      const emit = jest.fn();
      gateway['server'] = { to: jest.fn().mockReturnValue({ emit }) } as any;
      const message = { id: 'message-1', ciphertext: 'opaque' };
      const edited = { id: 'message-1', content: 'revised' };
      const receipt = { messageId: 'message-1', userId };

      expect(gateway.publishMessage(conversationId, message)).toBe(true);
      expect(gateway.publishMessageEdited(conversationId, edited)).toBe(true);
      expect(gateway.publishReceipt(conversationId, receipt)).toBe(true);
      expect(gateway['server'].to).toHaveBeenNthCalledWith(1, `conversation:${conversationId}`);
      expect(gateway['server'].to).toHaveBeenNthCalledWith(2, `conversation:${conversationId}`);
      expect(gateway['server'].to).toHaveBeenNthCalledWith(3, `conversation:${conversationId}`);
      expect(emit).toHaveBeenNthCalledWith(1, 'message:new', message);
      expect(emit).toHaveBeenNthCalledWith(2, 'message:edited', edited);
      expect(emit).toHaveBeenNthCalledWith(3, 'message:receipt', receipt);
    });

    it('reports unavailable realtime transport instead of claiming publication', () => {
      expect(gateway.publishMessage(conversationId, {})).toBe(false);
      expect(gateway.publishMessageEdited(conversationId, {})).toBe(false);
      expect(gateway.publishReceipt(conversationId, {})).toBe(false);
    });

    it('cancels a pending join when leave arrives during membership lookup', async () => {
      const client = socket('join-leave-race');
      client.data.userId = userId;
      client.data.sessionFamilyId = 'family-1';
      client.data.installationId = 'installation-1';
      client.data.disconnected = false;
      let releaseMembership: ((value: { id: string; conversation: { type: string } }) => void) | undefined;
      prisma.membership.findFirst.mockImplementationOnce(() => new Promise((resolve) => {
        releaseMembership = resolve;
      }));

      const joining = gateway.joinConversation(client, { conversationId });
      for (let attempt = 0; attempt < 10 && !releaseMembership; attempt += 1) {
        await new Promise<void>((resolve) => setImmediate(resolve));
      }
      await expect(gateway.leaveConversation(client, { conversationId }))
        .resolves.toEqual({ ok: true, conversationId });
      releaseMembership!({ id: 'membership-1', conversation: { type: 'GROUP' } });

      await expect(joining).resolves.toEqual({
        ok: false, error: 'Conversation join cancelled',
      });
      expect(client.join).not.toHaveBeenCalled();
      expect(client.emit).not.toHaveBeenCalledWith('presence:snapshot',
        expect.objectContaining({ conversationId }));
      expect(gateway['pendingRoomJoins'].has(client.id)).toBe(false);
      expect(gateway['cancelledRoomJoins'].has(client.id)).toBe(false);
    });

    it('removes a room if leave races the asynchronous adapter join', async () => {
      const client = socket('adapter-join-leave-race');
      client.data.userId = userId;
      client.data.sessionFamilyId = '00000000-0000-4000-8000-000000000002';
      client.data.installationId = '00000000-0000-4000-8000-000000000003';
      client.data.disconnected = false;
      let releaseJoin: (() => void) | undefined;
      client.join.mockImplementationOnce(() => new Promise<void>((resolve) => {
        releaseJoin = resolve;
      }));

      const joining = gateway.joinConversation(client, { conversationId });
      for (let attempt = 0; attempt < 10 && !releaseJoin; attempt += 1) {
        await new Promise<void>((resolve) => setImmediate(resolve));
      }
      await expect(gateway.leaveConversation(client, { conversationId }))
        .resolves.toEqual({ ok: true, conversationId });
      releaseJoin!();

      await expect(joining).resolves.toEqual({
        ok: false, error: 'Conversation join cancelled',
      });
      expect(client.leave).toHaveBeenCalledWith(`conversation:${conversationId}`);
      expect(client.emit).not.toHaveBeenCalledWith('presence:snapshot',
        expect.objectContaining({ conversationId }));
    });

    it('leaves a valid conversation room', async () => {
      const client = socket();
      await expect(gateway.leaveConversation(client, { conversationId }))
        .resolves.toEqual({ ok: true, conversationId });
      expect(client.leave).toHaveBeenCalledWith(`conversation:${conversationId}`);
    });
  });
});
