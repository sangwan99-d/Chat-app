import { createHash } from 'node:crypto';
import { RedisService } from './redis.service';

const mockConnections: any[] = [];
let mockCreateConnection: jest.Mock;

jest.mock('ioredis', () => ({
  __esModule: true,
  default: jest.fn((...args: unknown[]) => mockCreateConnection(...args)),
}));

describe('RedisService revocation pub/sub', () => {
  let service: RedisService;
  let config: { get: jest.Mock };

  beforeEach(() => {
    mockConnections.length = 0;
    mockCreateConnection = jest.fn(() => {
      const handlers = new Map<string, (...args: any[]) => void>();
      const connection: any = {
        status: 'ready',
        handlers,
        on: jest.fn((event: string, handler: (...args: any[]) => void) => {
          handlers.set(event, handler);
          return connection;
        }),
        duplicate: jest.fn(() => mockCreateConnection()),
        connect: jest.fn().mockResolvedValue('OK'),
        ping: jest.fn().mockResolvedValue('PONG'),
        subscribe: jest.fn().mockResolvedValue(1),
        publish: jest.fn().mockResolvedValue(1),
        eval: jest.fn().mockResolvedValue(1),
        multi: jest.fn(() => ({
          set: jest.fn().mockReturnThis(),
          sadd: jest.fn().mockReturnThis(),
          expire: jest.fn().mockReturnThis(),
          exec: jest.fn().mockResolvedValue([]),
        })),
        quit: jest.fn().mockResolvedValue('OK'),
      };
      mockConnections.push(connection);
      return connection;
    });
    config = { get: jest.fn().mockReturnValue('redis://localhost:6379') };
    service = new RedisService(config as any);
  });

  it('reuses the adapter publisher and subscriber for installation revocations', async () => {
    await service.onModuleInit();

    expect(mockConnections).toHaveLength(3);
    expect(mockConnections[2].subscribe).toHaveBeenCalledWith('chat:installation-revoked');
    // All mocked connections begin in the ready state; onModuleInit must not
    // call connect() again because ioredis rejects duplicate connect attempts.
    expect(mockConnections.every((connection) => connection.connect.mock.calls.length === 0)).toBe(true);
    expect(mockConnections.every((connection) => connection.ping.mock.calls.length === 1)).toBe(true);

    await service.publishInstallationRevoked('user-1', 'installation-1');
    expect(mockConnections[1].publish).toHaveBeenCalledWith(
      'chat:installation-revoked',
      JSON.stringify({ userId: 'user-1', installationId: 'installation-1' }),
    );
    expect(mockConnections[2].publish).not.toHaveBeenCalled();
  });

  it('delivers valid revocation events and isolates failing listeners', () => {
    const first = jest.fn(() => { throw new Error('listener failed'); });
    const second = jest.fn();
    service.onInstallationRevoked(first);
    const unsubscribe = service.onInstallationRevoked(second);
    const onMessage = mockConnections[2].handlers.get('message');

    onMessage('unrelated-channel', JSON.stringify({ userId: 'user-1', installationId: 'installation-1' }));
    onMessage('chat:installation-revoked', '{malformed');
    onMessage('chat:installation-revoked', JSON.stringify({ userId: 42, installationId: 'installation-1' }));
    onMessage('chat:installation-revoked', JSON.stringify({ userId: 'user-1', installationId: 'installation-1' }));

    expect(first).toHaveBeenCalledTimes(1);
    expect(first).toHaveBeenCalledWith({ userId: 'user-1', installationId: 'installation-1' });
    expect(second).toHaveBeenCalledTimes(1);

    unsubscribe();
    onMessage('chat:installation-revoked', JSON.stringify({ userId: 'user-2', installationId: 'installation-2' }));
    expect(second).toHaveBeenCalledTimes(1);
  });

  it('hashes remote addresses before applying the shared socket handshake limit', async () => {
    const address = '203.0.113.7';
    const digest = createHash('sha256').update(address).digest('hex');
    mockConnections[0].eval.mockResolvedValueOnce(60).mockResolvedValueOnce(61);

    await expect(service.allowSocketHandshake(address)).resolves.toBe(true);
    await expect(service.allowSocketHandshake(address)).resolves.toBe(false);

    expect(mockConnections[0].eval).toHaveBeenNthCalledWith(
      1, expect.any(String), 1, `chat:throttle:socket-handshake:${digest}`, '60',
    );
    expect(mockConnections[0].eval).toHaveBeenNthCalledWith(
      2, expect.any(String), 1, `chat:throttle:socket-handshake:${digest}`, '60',
    );
    expect(mockConnections[0].eval.mock.calls[0].join(' ')).not.toContain(address);
  });

  it('hashes account IDs and enforces the shared conversation-join limit', async () => {
    const userId = 'private-user-id';
    const digest = createHash('sha256').update(userId).digest('hex');
    mockConnections[0].eval.mockResolvedValueOnce(30).mockResolvedValueOnce(31);

    await expect(service.allowSocketConversationJoin(userId)).resolves.toBe(true);
    await expect(service.allowSocketConversationJoin(userId)).resolves.toBe(false);

    expect(mockConnections[0].eval).toHaveBeenNthCalledWith(
      1, expect.any(String), 1, `chat:throttle:socket-conversation-join:${digest}`, '60',
    );
    expect(mockConnections[0].eval).toHaveBeenNthCalledWith(
      2, expect.any(String), 1, `chat:throttle:socket-conversation-join:${digest}`, '60',
    );
    expect(mockConnections[0].eval.mock.calls[0].join(' ')).not.toContain(userId);
  });

  it('hashes remote addresses and enforces the shared registration limit', async () => {
    const address = '203.0.113.9';
    const digest = createHash('sha256').update(address).digest('hex');
    mockConnections[0].eval.mockResolvedValueOnce(5).mockResolvedValueOnce(6);

    await expect(service.allowAuthRegistration(address)).resolves.toBe(true);
    await expect(service.allowAuthRegistration(address)).resolves.toBe(false);

    expect(mockConnections[0].eval).toHaveBeenNthCalledWith(
      1, expect.any(String), 1, `chat:throttle:auth-registration:${digest}`, '3600',
    );
    expect(mockConnections[0].eval.mock.calls[0].join(' ')).not.toContain(address);
  });

  it('hashes the normalized login identifier and IP before enforcing the shared login limit', async () => {
    const identifier = '  Alice@Example.com  ';
    const address = '203.0.113.7';
    const digest = createHash('sha256').update('alice@example.com').update(String.fromCharCode(0)).update(address).digest('hex');
    mockConnections[0].eval.mockResolvedValueOnce(10).mockResolvedValueOnce(11);

    await expect(service.allowAuthLogin(identifier, address)).resolves.toBe(true);
    await expect(service.allowAuthLogin(identifier, address)).resolves.toBe(false);

    expect(mockConnections[0].eval).toHaveBeenNthCalledWith(
      1, expect.any(String), 1, `chat:throttle:auth-login:${digest}`, '900',
    );
    expect(mockConnections[0].eval.mock.calls[0].join(' ')).not.toContain(identifier);
    expect(mockConnections[0].eval.mock.calls[0].join(' ')).not.toContain(address);
  });

  it('hashes account IDs and enforces the shared typing event limit', async () => {
    const userId = 'private-user-id';
    const digest = createHash('sha256').update(userId).digest('hex');
    mockConnections[0].eval.mockResolvedValueOnce(2).mockResolvedValueOnce(3);

    await expect(service.allowSocketTyping(userId)).resolves.toBe(true);
    await expect(service.allowSocketTyping(userId)).resolves.toBe(false);

    expect(mockConnections[0].eval).toHaveBeenNthCalledWith(
      1, expect.any(String), 1, `chat:throttle:socket-typing:${digest}`, '1',
    );
    expect(mockConnections[0].eval.mock.calls[0].join(' ')).not.toContain(userId);
  });

  it('closes every Redis connection during module shutdown', async () => {
    await service.onModuleDestroy();
    expect(mockConnections).toHaveLength(3);
    expect(mockConnections.every((connection) => connection.quit.mock.calls.length === 1)).toBe(true);
  });
});
