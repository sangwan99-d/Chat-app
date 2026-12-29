import { Injectable, Logger, OnModuleDestroy, OnModuleInit } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import Redis from 'ioredis';
import { createHash } from 'node:crypto';

const SOCKET_HANDSHAKE_LIMIT_SCRIPT = `
local hits = redis.call('INCR', KEYS[1])
if hits == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end
return hits
`;

const SOCKET_CONVERSATION_JOIN_LIMIT_SCRIPT = `
local hits = redis.call('INCR', KEYS[1])
if hits == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end
return hits
`;

const SOCKET_TYPING_LIMIT_SCRIPT = `
local hits = redis.call('INCR', KEYS[1])
if hits == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end
return hits
`;

const AUTH_LOGIN_LIMIT_SCRIPT = `
local hits = redis.call('INCR', KEYS[1])
if hits == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end
return hits
`;

const AUTH_REGISTRATION_LIMIT_SCRIPT = `
local hits = redis.call('INCR', KEYS[1])
if hits == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end
return hits
`;

const REGISTER_SOCKET_SCRIPT = `
local members = redis.call('SMEMBERS', KEYS[1])
for _, member in ipairs(members) do
  if redis.call('EXISTS', ARGV[1] .. member) == 0 then
    redis.call('SREM', KEYS[1], member)
  end
end
redis.call('SET', ARGV[1] .. ARGV[2], ARGV[3], 'EX', ARGV[4])
redis.call('SADD', KEYS[1], ARGV[2])
redis.call('EXPIRE', KEYS[1], ARGV[4])
return redis.call('SCARD', KEYS[1])
`;

const CHECK_USER_ONLINE_SCRIPT = `
local members = redis.call('SMEMBERS', KEYS[1])
for _, member in ipairs(members) do
  if redis.call('EXISTS', ARGV[1] .. member) == 0 then
    redis.call('SREM', KEYS[1], member)
  end
end
local remaining = redis.call('SCARD', KEYS[1])
if remaining == 0 then redis.call('DEL', KEYS[1]) end
return remaining
`;

const REMOVE_SOCKET_SCRIPT = `
redis.call('DEL', ARGV[1] .. ARGV[2])
redis.call('SREM', KEYS[1], ARGV[2])
local members = redis.call('SMEMBERS', KEYS[1])
for _, member in ipairs(members) do
  if redis.call('EXISTS', ARGV[1] .. member) == 0 then
    redis.call('SREM', KEYS[1], member)
  end
end
local remaining = redis.call('SCARD', KEYS[1])
if remaining == 0 then redis.call('DEL', KEYS[1]) end
return remaining
`;

@Injectable()
export class RedisService implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(RedisService.name);
  readonly client: Redis;
  readonly pubClient: Redis;
  readonly subClient: Redis;
  private readonly revocationPublisher: Redis;
  private readonly revocationSubscriber: Redis;
  private readonly revocationListeners = new Set<(event: { userId: string; installationId: string }) => void>();

  constructor(config: ConfigService) {
    const url = config.get<string>('REDIS_URL') ?? 'redis://localhost:6379';
    const options = {
      lazyConnect: true,
      maxRetriesPerRequest: 1,
      enableReadyCheck: true,
    };
    this.client = new Redis(url, options);
    this.pubClient = this.client.duplicate(options);
    this.subClient = this.client.duplicate(options);
    // Reuse the adapter's dedicated pub/sub connections for revocation events.
    // This keeps the deployment to three Redis TCP connections instead of five,
    // which is friendlier to serverless instances and managed Redis limits.
    this.revocationPublisher = this.pubClient;
    this.revocationSubscriber = this.subClient;
    this.revocationSubscriber.on('message', (channel, message) => {
      if (channel !== 'chat:installation-revoked') return;
      try {
        const event = JSON.parse(message) as { userId?: unknown; installationId?: unknown };
        if (typeof event.userId !== 'string' || typeof event.installationId !== 'string') return;
        for (const listener of this.revocationListeners) {
          try {
            listener({ userId: event.userId, installationId: event.installationId });
          } catch (error) {
            this.logger.warn(`Installation-revocation listener failed: ${error instanceof Error ? error.message : 'unknown error'}`);
          }
        }
      } catch (error) {
        this.logger.warn(`Ignoring malformed installation-revocation event: ${error instanceof Error ? error.message : 'unknown error'}`);
      }
    });

    for (const connection of [this.client, this.pubClient, this.subClient, this.revocationPublisher, this.revocationSubscriber]) {
      connection.on('error', (error) => this.logger.error(`Redis connection error: ${error.message}`));
    }
  }

  onInstallationRevoked(listener: (event: { userId: string; installationId: string }) => void): () => void {
    this.revocationListeners.add(listener);
    return () => this.revocationListeners.delete(listener);
  }

  async publishInstallationRevoked(userId: string, installationId: string): Promise<void> {
    await this.revocationPublisher.publish(
      'chat:installation-revoked',
      JSON.stringify({ userId, installationId }),
    );
  }

  async allowSocketHandshake(remoteAddress: string): Promise<boolean> {
    const addressHash = createHash('sha256').update(remoteAddress).digest('hex');
    const hits = Number(await this.client.eval(
      SOCKET_HANDSHAKE_LIMIT_SCRIPT,
      1,
      `chat:throttle:socket-handshake:${addressHash}`,
      '60',
    ));
    return hits <= 60;
  }

  async allowSocketConversationJoin(userId: string): Promise<boolean> {
    const userHash = createHash('sha256').update(userId).digest('hex');
    const hits = Number(await this.client.eval(
      SOCKET_CONVERSATION_JOIN_LIMIT_SCRIPT,
      1,
      `chat:throttle:socket-conversation-join:${userHash}`,
      '60',
    ));
    return hits <= 30;
  }

  async allowAuthRegistration(remoteAddress: string): Promise<boolean> {
    const addressHash = createHash('sha256').update(remoteAddress).digest('hex');
    const hits = Number(await this.client.eval(
      AUTH_REGISTRATION_LIMIT_SCRIPT,
      1,
      `chat:throttle:auth-registration:${addressHash}`,
      '3600',
    ));
    return Number.isSafeInteger(hits) && hits <= 5;
  }

  async allowAuthLogin(identifier: string, remoteAddress: string): Promise<boolean> {
    const keyHash = createHash('sha256')
      .update(identifier.trim().toLowerCase())
      .update(String.fromCharCode(0))
      .update(remoteAddress)
      .digest('hex');
    const hits = Number(await this.client.eval(
      AUTH_LOGIN_LIMIT_SCRIPT,
      1,
      `chat:throttle:auth-login:${keyHash}`,
      '900',
    ));
    return Number.isSafeInteger(hits) && hits <= 10;
  }

  async allowSocketTyping(userId: string): Promise<boolean> {
    const userHash = createHash('sha256').update(userId).digest('hex');
    const hits = Number(await this.client.eval(
      SOCKET_TYPING_LIMIT_SCRIPT,
      1,
      `chat:throttle:socket-typing:${userHash}`,
      '1',
    ));
    return hits <= 2;
  }

  async registerSocketPresence(userId: string, socketId: string): Promise<boolean> {
    const count = Number(await this.client.eval(
      REGISTER_SOCKET_SCRIPT,
      1,
      `chat:presence:user:${userId}`,
      'chat:presence:socket:',
      socketId,
      userId,
      '90',
    ));
    return count === 1;
  }

  async isUserOnline(userId: string): Promise<boolean> {
    const count = Number(await this.client.eval(
      CHECK_USER_ONLINE_SCRIPT,
      1,
      `chat:presence:user:${userId}`,
      'chat:presence:socket:',
    ));
    return count > 0;
  }

  async refreshSocketPresence(userId: string, socketId: string): Promise<void> {
    const userKey = `chat:presence:user:${userId}`;
    const socketKey = `chat:presence:socket:${socketId}`;
    await this.client.multi()
      .set(socketKey, userId, 'EX', 90)
      .sadd(userKey, socketId)
      .expire(userKey, 90)
      .exec();
  }

  async removeSocketPresence(userId: string, socketId: string): Promise<boolean> {
    const remaining = Number(await this.client.eval(
      REMOVE_SOCKET_SCRIPT,
      1,
      `chat:presence:user:${userId}`,
      'chat:presence:socket:',
      socketId,
    ));
    return remaining > 0;
  }

  async onModuleInit() {
    const connections = [this.client, this.pubClient, this.subClient];
    // A client can already be connecting when this lifecycle hook runs.
    // ioredis rejects a second connect() call in that state.
    await Promise.all(
      connections
        .filter((connection) => connection.status === 'wait')
        .map((connection) => connection.connect()),
    );
    await Promise.all(connections.map((connection) => connection.ping()));
    await this.revocationSubscriber.subscribe('chat:installation-revoked');
    this.logger.log('Connected to Redis (commands, Socket.IO adapter and revocation pub/sub)');
  }

  async onModuleDestroy() {
    const connections = [this.client, this.pubClient, this.subClient];
    await Promise.all(
      connections
        .filter((connection) => connection.status !== 'end')
        .map((connection) => connection.quit()),
    );
  }
}
