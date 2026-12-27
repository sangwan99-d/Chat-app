import { ConfigService } from '@nestjs/config';
import { Logger } from '@nestjs/common';
import { JwtService } from '@nestjs/jwt';
import {
  ConnectedSocket,
  MessageBody,
  OnGatewayConnection,
  OnGatewayDisconnect,
  OnGatewayInit,
  SubscribeMessage,
  WebSocketGateway,
  WebSocketServer,
} from '@nestjs/websockets';
import { isUUID } from 'class-validator';
import type { Namespace, Socket } from 'socket.io';
import { createAdapter } from '@socket.io/redis-adapter';
import { RedisService } from '../redis/redis.service';
import { PrismaService } from '../database/prisma.service';

const MAX_JOINED_CONVERSATION_ROOMS_PER_SOCKET = 50;

/**
 * Normalize origins like the HTTP runtime config. The allowlist itself is
 * evaluated by the Socket.IO CORS callback at handshake time, after main.ts
 * has loaded .env; invalid values remain unchanged and fail startup validation.
 */
export function realtimeCorsOrigins(env: NodeJS.ProcessEnv = process.env): string[] {
  return (env.CORS_ORIGINS ?? 'http://localhost:5173,http://localhost:3000')
    .split(',')
    .map((origin) => origin.trim())
    .filter(Boolean)
    .map((origin) => {
      try {
        return new URL(origin).origin;
      } catch {
        return origin;
      }
    });
}

/** Evaluate the allowlist at handshake time, after dotenv has loaded in main.ts. */
export function isRealtimeCorsOriginAllowed(
  origin: string | undefined,
  env: NodeJS.ProcessEnv = process.env,
): boolean {
  // Native clients and non-browser clients may omit Origin; CORS is not auth.
  return origin === undefined || realtimeCorsOrigins(env).includes(origin);
}

type AccessPayload = { sub?: string; username?: string; typ?: string; sid?: string; did?: string };

@WebSocketGateway({
  namespace: '/realtime',
  cors: {
    origin: (origin, callback) => {
      callback(null, isRealtimeCorsOriginAllowed(origin));
    },
    credentials: true,
  },
})
export class RealtimeGateway implements OnGatewayInit, OnGatewayConnection, OnGatewayDisconnect {
  @WebSocketServer()
  private server!: Namespace;
  private readonly logger = new Logger(RealtimeGateway.name);
  private readonly presenceTimers = new Map<string, NodeJS.Timeout>();
  private readonly sessionChecksInFlight = new Set<string>();
  private readonly pendingRoomJoins = new Map<string, Set<string>>();
  private readonly cancelledRoomJoins = new Map<string, Set<string>>();
  private readonly typingTimers = new Map<string, NodeJS.Timeout>();
  private readonly typingConversationBySocket = new Map<string, string>();
  private readonly typingLastAt = new Map<string, number>();
  private readonly typingUpdateVersions = new Map<string, number>();

  constructor(
    private readonly jwt: JwtService,
    private readonly config: ConfigService,
    private readonly prisma: PrismaService,
    private readonly redis: RedisService,
  ) {
    this.redis.onInstallationRevoked(({ userId, installationId }) => {
      if (!this.server) return;
      // This listener runs on every API replica; close only sockets owned by
      // the revoked installation on this replica.
      for (const socket of this.server.sockets.values()) {
        if (socket.data.userId === userId && socket.data.installationId === installationId) {
          socket.disconnect(true);
        }
      }
    });
  }

  afterInit(server: Namespace) {
    server.server.adapter(createAdapter(this.redis.pubClient, this.redis.subClient));
  }

  async handleConnection(client: Socket) {
    try {
      const remoteAddress = client.handshake.address || 'unknown';
      if (!(await this.redis.allowSocketHandshake(remoteAddress))) {
        client.disconnect(true);
        return;
      }
    } catch (error) {
      this.logger.error(`Could not apply realtime handshake rate limit: ${error instanceof Error ? error.message : 'unknown error'}`);
      client.disconnect(true);
      return;
    }

    const authorization = client.handshake.headers.authorization;
    const bearerMatch = typeof authorization === 'string'
      ? /^Bearer ([^\s]+)$/i.exec(authorization)
      : null;
    const headerToken = bearerMatch?.[1];
    const authToken = typeof client.handshake.auth?.token === 'string'
      ? client.handshake.auth.token
      : undefined;
    const token = authToken ?? headerToken;
    const secret = this.config.get<string>('JWT_ACCESS_SECRET');
    if (!token || !secret || secret.length < 32) { client.disconnect(true); return; }

    try {
      const payload = await this.jwt.verifyAsync<AccessPayload>(token, {
        secret,
        issuer: 'chat-api',
        audience: 'chat-clients',
      });
      const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
      if (
        payload.typ !== 'access' ||
        !payload.sub || !uuidPattern.test(payload.sub) ||
        !payload.sid || !uuidPattern.test(payload.sid) ||
        !payload.did || !uuidPattern.test(payload.did) ||
        !payload.username || !/^[a-z0-9_]{3,32}$/.test(payload.username)
      ) {
        client.disconnect(true);
        return;
      }
      const activeFamily = await this.prisma.refreshSession.findFirst({
        where: { familyId: payload.sid, userId: payload.sub, installationId: payload.did, revokedAt: null, expiresAt: { gt: new Date() }, installation: { is: { revokedAt: null } } },
        select: { id: true },
      });
      if (!activeFamily) { client.disconnect(true); return; }
      client.data.sessionFamilyId = payload.sid;
      client.data.installationId = payload.did;
      client.data.userId = payload.sub;
      client.data.username = payload.username;
      client.data.disconnected = false;
    } catch {
      client.disconnect(true);
      return;
    }

    const userId = client.data.userId as string;
    try {
      const becameOnline = await this.redis.registerSocketPresence(userId, client.id);
      const timer = setInterval(() => {
        if (this.sessionChecksInFlight.has(client.id)) return;
        this.sessionChecksInFlight.add(client.id);
        void (async () => {
          try {
            if (client.data.disconnected === true) return;
            if (!(await this.validateActiveSocketSession(client))) return;
            if (client.data.disconnected === true) return;
            await this.redis.refreshSocketPresence(userId, client.id);
            // Disconnect can race an in-flight Redis refresh. Re-remove the lease
            // if the disconnect handler already ran, otherwise it can be recreated.
            if (client.data.disconnected === true) {
              const remainsOnline = await this.redis.removeSocketPresence(userId, client.id);
              if (!remainsOnline) await this.publishPresence(userId, 'offline');
            }
          } catch (error) {
            this.logger.warn(`Realtime session/presence refresh failed: ${error instanceof Error ? error.message : 'unknown error'}`);
            client.disconnect(true);
          } finally {
            this.sessionChecksInFlight.delete(client.id);
          }
        })();
      }, 30_000);
      timer.unref();
      this.presenceTimers.set(client.id, timer);
      if (becameOnline) await this.publishPresence(userId, 'online');
    } catch (error) {
      this.logger.error(`Could not register realtime presence: ${error instanceof Error ? error.message : 'unknown error'}`);
      client.disconnect(true);
    }
  }

  async handleDisconnect(client: Socket) {
    // Mark before awaiting Redis so an in-flight lease refresh cannot resurrect
    // this socket after its presence has been removed.
    client.data.disconnected = true;
    const timer = this.presenceTimers.get(client.id);
    if (timer) clearInterval(timer);
    this.presenceTimers.delete(client.id);
    this.sessionChecksInFlight.delete(client.id);
    // A disconnected socket must not retain room reservations while an
    // outstanding database/Redis operation is still resolving.
    this.pendingRoomJoins.delete(client.id);
    this.cancelledRoomJoins.delete(client.id);
    this.clearTypingState(client);
    this.typingUpdateVersions.delete(client.id);

    const userId = client.data.userId as string | undefined;
    if (!userId) return;
    try {
      const remainsOnline = await this.redis.removeSocketPresence(userId, client.id);
      if (!remainsOnline) await this.publishPresence(userId, 'offline');
    } catch (error) {
      this.logger.warn(`Could not clear realtime presence: ${error instanceof Error ? error.message : 'unknown error'}`);
    }
  }

  async refreshUserPresence(userId: string) {
    // Privacy-off is a fail-safe path: do not depend on Redis to clear a
    // previously broadcast online indicator after the user hides their status.
    const user = await this.prisma.user.findUnique({
      where: { id: userId },
      select: { showOnlineStatus: true },
    });
    if (user?.showOnlineStatus === false) {
      await this.publishPresence(userId, 'offline');
      return;
    }
    const online = await this.redis.isUserOnline(userId);
    await this.publishPresence(userId, online ? 'online' : 'offline');
  }

  private async publishPresence(userId: string, status: 'online' | 'offline') {
    if (!this.server) return;
    const user = await this.prisma.user.findUnique({
      where: { id: userId },
      select: { showOnlineStatus: true },
    });
    // An offline-shaped update clears stale indicators without disclosing connectivity.
    const visibleStatus = user?.showOnlineStatus === false ? 'offline' : status;
    const memberships = await this.prisma.membership.findMany({
      where: { userId, leftAt: null },
      select: {
        conversationId: true,
        conversation: {
          select: {
            type: true,
            memberships: {
              where: { leftAt: null, userId: { not: userId } },
              select: { userId: true },
            },
          },
        },
      },
    });
    for (const membership of memberships) {
      if (membership.conversation.type === 'DIRECT') {
        const peer = membership.conversation.memberships[0];
        if (peer) {
          const blocked = await this.prisma.userBlock.findFirst({
            where: {
              OR: [
                { blockerId: userId, blockedId: peer.userId },
                { blockerId: peer.userId, blockedId: userId },
              ],
            },
            select: { id: true },
          });
          if (blocked) {
            // Clear any previously visible online indicator without revealing
            // whether the blocked peer is currently connected.
            this.server.to(this.room(membership.conversationId)).emit('presence:update', {
              userId,
              status: 'offline',
            });
            continue;
          }
        }
      }
      this.server.to(this.room(membership.conversationId)).emit('presence:update', { userId, status: visibleStatus });
    }
  }

  @SubscribeMessage('conversation:join')
  async joinConversation(@ConnectedSocket() client: Socket, @MessageBody() body: { conversationId?: string }) {
    const userId = client.data.userId as string | undefined;
    const conversationId = body?.conversationId;
    if (!userId || !conversationId || !isUUID(conversationId)) return { ok: false, error: 'Invalid conversation' };

    const room = this.room(conversationId);
    const pending = this.pendingRoomJoins.get(client.id) ?? new Set<string>();
    if (pending.has(room)) return { ok: false, error: 'Conversation join already in progress' };

    const alreadyJoined = client.rooms?.has(room) ?? false;
    const joinedConversationCount = [...(client.rooms ?? [])].filter((name) => name.startsWith('conversation:')).length;
    if (!alreadyJoined && joinedConversationCount + pending.size >= MAX_JOINED_CONVERSATION_ROOMS_PER_SOCKET) {
      return { ok: false, error: 'Conversation room limit reached' };
    }

    pending.add(room);
    this.pendingRoomJoins.set(client.id, pending);
    const cancelled = this.cancelledRoomJoins.get(client.id) ?? new Set<string>();
    cancelled.delete(room);
    this.cancelledRoomJoins.set(client.id, cancelled);
    try {
      try {
        if (!(await this.redis.allowSocketConversationJoin(userId))) {
          return { ok: false, error: 'Rate limit exceeded' };
        }
      } catch (error) {
        this.logger.warn(`Realtime room-join rate limit failed: ${error instanceof Error ? error.message : 'unknown error'}`);
        client.disconnect(true);
        return { ok: false, error: 'Realtime temporarily unavailable' };
      }
      if (!(await this.validateActiveSocketSession(client))) return { ok: false, error: 'Session expired' };
      const membership = await this.prisma.membership.findFirst({
        where: { userId, conversationId, leftAt: null },
        select: { id: true, conversation: { select: { type: true } } },
      });
      if (!membership) return { ok: false, error: 'Not a conversation member' };
      const participants = await this.prisma.membership.findMany({
        where: { conversationId, leftAt: null, userId: { not: userId } },
        select: { userId: true, user: { select: { showOnlineStatus: true } } },
      });
      const visibleParticipants = membership.conversation.type === 'DIRECT'
        ? await Promise.all(participants.map(async (participant) => {
            const blocked = await this.prisma.userBlock.findFirst({
              where: {
                OR: [
                  { blockerId: userId, blockedId: participant.userId },
                  { blockerId: participant.userId, blockedId: userId },
                ],
              },
              select: { id: true },
            });
            return blocked ? null : participant;
          }))
        : participants;
      const onlineUserIds = (await Promise.all(
        visibleParticipants.filter((participant): participant is NonNullable<typeof participant> => participant !== null).map(async (participant) =>
          participant.user?.showOnlineStatus !== false && (await this.redis.isUserOnline(participant.userId))
            ? participant.userId : null,
        ),
      )).filter((id): id is string => id !== null);
      // Disconnect may happen during any awaited membership/presence lookup.
      // Do not rejoin a room or emit a snapshot for a dead socket.
      if (client.data.disconnected === true) return { ok: false, error: 'Session expired' };
      if (this.cancelledRoomJoins.get(client.id)?.has(room)) {
        return { ok: false, error: 'Conversation join cancelled' };
      }
      await client.join(room);
      // A leave request can arrive while membership/presence lookups or the
      // adapter join are pending. Never let that older join win the race.
      if (client.data.disconnected === true) {
        await client.leave(room);
        return { ok: false, error: 'Session expired' };
      }
      if (this.cancelledRoomJoins.get(client.id)?.has(room)) {
        await client.leave(room);
        return { ok: false, error: 'Conversation join cancelled' };
      }
      client.emit('presence:snapshot', { conversationId, onlineUserIds });
      return { ok: true, conversationId };
    } finally {
      pending.delete(room);
      this.cancelledRoomJoins.get(client.id)?.delete(room);
      if (pending.size === 0) {
        this.pendingRoomJoins.delete(client.id);
        this.cancelledRoomJoins.delete(client.id);
      }
    }
  }

  @SubscribeMessage('conversation:leave')
  async leaveConversation(@ConnectedSocket() client: Socket, @MessageBody() body: { conversationId?: string }) {
    const conversationId = body?.conversationId;
    if (!conversationId || !isUUID(conversationId)) return { ok: false };
    const room = this.room(conversationId);
    if (this.pendingRoomJoins.get(client.id)?.has(room)) {
      const cancelled = this.cancelledRoomJoins.get(client.id) ?? new Set<string>();
      cancelled.add(room);
      this.cancelledRoomJoins.set(client.id, cancelled);
    }
    // Invalidate any typing update still waiting on session, Redis or DB work.
    this.typingUpdateVersions.set(client.id, (this.typingUpdateVersions.get(client.id) ?? 0) + 1);
    if (this.typingConversationBySocket.get(client.id) === conversationId) {
      this.clearTypingState(client);
    }
    await client.leave(room);
    return { ok: true, conversationId };
  }

  @SubscribeMessage('conversation:typing')
  async updateTyping(
    @ConnectedSocket() client: Socket,
    @MessageBody() body: { conversationId?: string; typing?: boolean },
  ) {
    const userId = client.data.userId as string | undefined;
    const username = client.data.username as string | undefined;
    const conversationId = body?.conversationId;
    if (!userId || !username || !conversationId || !isUUID(conversationId) ||
        typeof body?.typing !== 'boolean') {
      return { ok: false, error: 'Invalid typing update' };
    }
    const room = this.room(conversationId);
    if (!client.rooms?.has(room)) return { ok: false, error: 'Join the conversation first' };
    const updateVersion = (this.typingUpdateVersions.get(client.id) ?? 0) + 1;
    this.typingUpdateVersions.set(client.id, updateVersion);
    if (!(await this.validateActiveSocketSession(client))) {
      if (this.typingUpdateVersions.get(client.id) === updateVersion) this.clearTypingState(client);
      return { ok: false, error: 'Session expired' };
    }
    if (!this.isCurrentTypingUpdate(client, updateVersion, room)) {
      return { ok: false, error: 'Typing update superseded' };
    }

    const typing = body!.typing!;
    const now = Date.now();
    if (typing && now - (this.typingLastAt.get(client.id) ?? 0) < 500) {
      return { ok: false, error: 'Typing update rate limited' };
    }
    if (typing) {
      try {
        if (!(await this.redis.allowSocketTyping(userId))) {
          return { ok: false, error: 'Typing update rate limited' };
        }
      } catch (error) {
        this.logger.warn(`Realtime typing rate limit failed: ${error instanceof Error ? error.message : 'unknown error'}`);
        client.disconnect(true);
        return { ok: false, error: 'Realtime temporarily unavailable' };
      }
    }
    if (!this.isCurrentTypingUpdate(client, updateVersion, room)) {
      return { ok: false, error: 'Typing update superseded' };
    }
    const membership = await this.prisma.membership.findFirst({
      where: { userId, conversationId, leftAt: null },
      select: { conversation: { select: {
        type: true,
        memberships: { where: { leftAt: null, userId: { not: userId } }, select: { userId: true } },
      } } },
    });
    if (!this.isCurrentTypingUpdate(client, updateVersion, room)) {
      return { ok: false, error: 'Typing update superseded' };
    }
    if (!membership) {
      this.clearTypingState(client);
      return { ok: false, error: 'Not a conversation member' };
    }
    if (membership.conversation.type === 'DIRECT') {
      const peer = membership.conversation.memberships[0];
      if (peer) {
        const blocked = await this.prisma.userBlock.findFirst({
          where: { OR: [
            { blockerId: userId, blockedId: peer.userId },
            { blockerId: peer.userId, blockedId: userId },
          ] },
          select: { id: true },
        });
        if (!this.isCurrentTypingUpdate(client, updateVersion, room)) {
          return { ok: false, error: 'Typing update superseded' };
        }
        if (blocked) {
          this.clearTypingState(client);
          return { ok: false, error: 'Typing updates are unavailable' };
        }
      }
    }
    if (!this.isCurrentTypingUpdate(client, updateVersion, room)) {
      return { ok: false, error: 'Typing update superseded' };
    }
    if (client.data.disconnected === true || !client.rooms?.has(room)) {
      this.clearTypingState(client);
      return { ok: false, error: 'Session expired' };
    }

    const previousConversation = this.typingConversationBySocket.get(client.id);
    if (previousConversation && previousConversation !== conversationId) {
      this.clearTypingState(client);
    }
    const existingTimer = this.typingTimers.get(client.id);
    if (existingTimer) clearTimeout(existingTimer);
    if (!typing) {
      this.typingTimers.delete(client.id);
      this.typingConversationBySocket.delete(client.id);
      this.typingLastAt.delete(client.id);
      client.to(room).emit('typing:update', { conversationId, userId, username, typing: false });
      return { ok: true, conversationId, typing: false };
    }

    this.typingLastAt.set(client.id, now);
    this.typingConversationBySocket.set(client.id, conversationId);
    client.to(room).emit('typing:update', { conversationId, userId, username, typing: true });
    const timer = setTimeout(() => {
      this.typingTimers.delete(client.id);
      if (this.typingConversationBySocket.get(client.id) !== conversationId) return;
      this.typingConversationBySocket.delete(client.id);
      this.typingLastAt.delete(client.id);
      this.server?.to(room).emit('typing:update', { conversationId, userId, username, typing: false });
    }, 5_000);
    timer.unref();
    this.typingTimers.set(client.id, timer);
    return { ok: true, conversationId, typing: true };
  }

  private isCurrentTypingUpdate(client: Socket, version: number, room: string): boolean {
    return client.data.disconnected !== true &&
      this.typingUpdateVersions.get(client.id) === version &&
      (client.rooms?.has(room) ?? false);
  }

  private clearTypingState(client: Socket) {
    const timer = this.typingTimers.get(client.id);
    if (timer) clearTimeout(timer);
    this.typingTimers.delete(client.id);
    this.typingLastAt.delete(client.id);
    const conversationId = this.typingConversationBySocket.get(client.id);
    this.typingConversationBySocket.delete(client.id);
    const userId = client.data.userId as string | undefined;
    const username = client.data.username as string | undefined;
    if (conversationId && userId && username && this.server) {
      this.server.to(this.room(conversationId)).emit('typing:update', {
        conversationId, userId, username, typing: false,
      });
    }
  }

  publishMessage(conversationId: string, message: Record<string, unknown>): boolean {
    if (!this.server) return false;
    this.server.to(this.room(conversationId)).emit('message:new', message);
    return true;
  }

  publishMessageEdited(conversationId: string, message: Record<string, unknown>): boolean {
    if (!this.server) return false;
    this.server.to(this.room(conversationId)).emit('message:edited', message);
    return true;
  }

  publishMessageDeleted(conversationId: string, message: Record<string, unknown>): boolean {
    if (!this.server) return false;
    this.server.to(this.room(conversationId)).emit('message:deleted', message);
    return true;
  }

  publishReaction(conversationId: string, reaction: Record<string, unknown>): boolean {
    if (!this.server) return false;
    this.server.to(this.room(conversationId)).emit('message:reaction', reaction);
    return true;
  }
  publishPinned(conversationId: string, event: Record<string, unknown>): boolean {
    if (!this.server) return false;
    this.server.to(this.room(conversationId)).emit('message:pinned', event);
    return true;
  }

  publishReceipt(conversationId: string, receipt: Record<string, unknown>): boolean {
    if (!this.server) return false;
    this.server.to(this.room(conversationId)).emit('message:receipt', receipt);
    return true;
  }

  private async validateActiveSocketSession(client: Socket): Promise<boolean> {
    const userId = client.data.userId as string | undefined;
    const familyId = client.data.sessionFamilyId as string | undefined;
    const installationId = client.data.installationId as string | undefined;
    if (client.data.disconnected === true || !userId || !familyId || !installationId) {
      client.disconnect(true);
      return false;
    }
    try {
      const active = await this.prisma.refreshSession.findFirst({
        where: {
          familyId,
          userId,
          installationId,
          revokedAt: null,
          expiresAt: { gt: new Date() },
          installation: { is: { revokedAt: null } },
        },
        select: { id: true },
      });
      if (!active) client.disconnect(true);
      return Boolean(active);
    } catch (error) {
      this.logger.warn(`Realtime session validation failed: ${error instanceof Error ? error.message : 'unknown error'}`);
      client.disconnect(true);
      return false;
    }
  }

  private room(conversationId: string) {
    return `conversation:${conversationId}`;
  }
}
