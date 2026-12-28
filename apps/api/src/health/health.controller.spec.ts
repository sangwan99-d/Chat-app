import { HealthController } from './health.controller';

describe('HealthController', () => {
  let prisma: { $queryRaw: jest.Mock };
  let redis: { client: { ping: jest.Mock } };
  let controller: HealthController;

  beforeEach(() => {
    prisma = { $queryRaw: jest.fn().mockResolvedValue([{ '?column?': 1 }]) };
    redis = { client: { ping: jest.fn().mockResolvedValue('PONG') } };
    controller = new HealthController(prisma as any, redis as any);
  });

  it('reports liveness without probing dependencies', () => {
    expect(controller.check()).toEqual(expect.objectContaining({
      status: 'ok',
      service: 'chat-api',
    }));
    expect(prisma.$queryRaw).not.toHaveBeenCalled();
    expect(redis.client.ping).not.toHaveBeenCalled();
  });

  it('reports readiness only when PostgreSQL and Redis are healthy', async () => {
    await expect(controller.readiness()).resolves.toEqual({
      status: 'ready',
      dependencies: { postgres: 'ok', redis: 'ok' },
    });
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(redis.client.ping).toHaveBeenCalledTimes(1);
  });


  it('bounds readiness probes when a dependency hangs', async () => {
    jest.useFakeTimers();
    try {
      prisma.$queryRaw.mockReturnValue(new Promise(() => undefined));
      const pending = controller.readiness().then(() => null, (error: unknown) => error);
      await jest.advanceTimersByTimeAsync(3_000);
      const error = await pending;
      expect(error).toMatchObject({
        response: {
          status: 'not_ready',
          dependencies: { postgres: 'unavailable', redis: 'ok' },
        },
      });
    } finally {
      jest.useRealTimers();
    }
  });

  it('bounds readiness when Redis hangs', async () => {
    jest.useFakeTimers();
    try {
      redis.client.ping.mockReturnValue(new Promise(() => undefined));
      const expectation = expect(controller.readiness()).rejects.toMatchObject({
        response: {
          status: 'not_ready',
          dependencies: { postgres: 'ok', redis: 'unavailable' },
        },
      });
      await jest.advanceTimersByTimeAsync(3_000);
      await expectation;
    } finally {
      jest.useRealTimers();
    }
  });

  it('returns service unavailable when PostgreSQL is unavailable', async () => {
    prisma.$queryRaw.mockRejectedValue(new Error('database unavailable'));
    await expect(controller.readiness()).rejects.toMatchObject({
      response: {
        status: 'not_ready',
        dependencies: { postgres: 'unavailable', redis: 'ok' },
      },
    });
  });

  it('returns service unavailable when Redis is unavailable or not ready', async () => {
    redis.client.ping.mockResolvedValue('LOADING');
    await expect(controller.readiness()).rejects.toMatchObject({
      response: {
        status: 'not_ready',
        dependencies: { postgres: 'ok', redis: 'unavailable' },
      },
    });
  });
});
