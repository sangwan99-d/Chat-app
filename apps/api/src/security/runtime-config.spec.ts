import { loadRuntimeConfig } from './runtime-config';

const databasePassword = 'd'.repeat(48);
const redisPassword = 'r'.repeat(48);

const baseEnv = {
  NODE_ENV: 'development',
  JWT_ACCESS_SECRET: 'a'.repeat(48),
} as NodeJS.ProcessEnv;

describe('loadRuntimeConfig', () => {
  it('provides explicit localhost origins for local development', () => {
    expect(loadRuntimeConfig(baseEnv)).toEqual({
      port: 3000,
      corsOrigins: ['http://localhost:5173', 'http://localhost:3000'],
    });
  });

  it('rejects duplicate origins after URL normalization', () => {
    expect(() => loadRuntimeConfig({
      ...baseEnv,
      CORS_ORIGINS: 'https://chat.example,https://chat.example/',
    })).toThrow('duplicate origins');
  });

  it('rejects a missing, short, or example access-token secret', () => {
    for (const secret of [undefined, 'short', 'replace-with-a-random-secret-at-least-32-characters']) {
      expect(() => loadRuntimeConfig({ ...baseEnv, JWT_ACCESS_SECRET: secret }))
        .toThrow('JWT_ACCESS_SECRET');
    }
  });

  it('rejects local-only signing secrets in production', () => {
    expect(() => loadRuntimeConfig({
      ...baseEnv, NODE_ENV: 'production',
      JWT_ACCESS_SECRET: 'local-only-access-secret-change-before-deploy-123456789',
      CORS_ORIGINS: 'https://chat.example',
    })).toThrow('JWT_ACCESS_SECRET');
  });

  it('requires explicitly configured HTTPS origins in production', () => {
    expect(() => loadRuntimeConfig({ ...baseEnv, NODE_ENV: 'production' }))
      .toThrow('CORS_ORIGINS');
    expect(() => loadRuntimeConfig({
      ...baseEnv, NODE_ENV: 'production', CORS_ORIGINS: 'http://chat.example',
    })).toThrow('HTTPS');
    expect(loadRuntimeConfig({
      ...baseEnv, NODE_ENV: 'production', CORS_ORIGINS: 'https://chat.example',
      DATABASE_URL: `postgresql://chat:${databasePassword}@db.example/chat?schema=public`,
      REDIS_URL: `rediss://:${redisPassword}@redis.example:6379`,
    }).corsOrigins).toEqual(['https://chat.example']);
  });

  it('rejects wildcard, malformed, credentialed, or path-based CORS entries', () => {
    for (const origin of ['*', 'not-a-url', 'https://user:pass@chat.example', 'https://chat.example/app']) {
      expect(() => loadRuntimeConfig({ ...baseEnv, CORS_ORIGINS: origin })).toThrow();
    }
  });


  it('requires a unique PostgreSQL password in production', () => {
    const production = {
      ...baseEnv,
      NODE_ENV: 'production',
      CORS_ORIGINS: 'https://chat.example',
      DATABASE_URL: `postgresql://chat:${databasePassword}@db.example/chat?schema=public`,
      REDIS_URL: `rediss://:${redisPassword}@redis.example:6379`,
    };
    expect(loadRuntimeConfig(production).port).toBe(3000);
    expect(loadRuntimeConfig({
      ...production,
      DATABASE_URL: 'postgresql://avnadmin:Ab12Cd34Ef56Gh78Ij90Kl12@db.example/defaultdb?sslmode=require',
    }).port).toBe(3000);
    for (const databaseUrl of [
      undefined,
      'not-a-url',
      'postgresql://chat:chat_dev_password@db.example/chat',
      'postgresql://chat:postgres@db.example/chat',
      'postgresql://chat:replace-with-a-secret@db.example/chat',
      'mysql://chat:unique-secret@db.example/chat',
      'postgresql://chat@db.example/chat',
      'postgresql://chat:short-secret@db.example/chat',
    ]) {
      expect(() => loadRuntimeConfig({ ...production, DATABASE_URL: databaseUrl }))
        .toThrow('DATABASE_URL');
    }
  });

  it('requires an authenticated Redis URL in production', () => {
    const production = {
      ...baseEnv,
      NODE_ENV: 'production',
      CORS_ORIGINS: 'https://chat.example',
      DATABASE_URL: `postgresql://chat:${databasePassword}@db.example/chat?schema=public`,
      REDIS_URL: `rediss://:${redisPassword}@redis.example:6379`,
    };
    expect(loadRuntimeConfig(production).port).toBe(3000);
    for (const redisUrl of [
      undefined,
      'not-a-url',
      'redis://redis.example:6379',
      'redis://:password@redis.example:6379',
      'redis://:replace-with-a-secret@redis.example:6379',
      'redis://:short-secret@redis.example:6379',
      'https://:secret@redis.example:6379',
    ]) {
      expect(() => loadRuntimeConfig({ ...production, REDIS_URL: redisUrl }))
        .toThrow('REDIS_URL');
    }
  });

  it('requires private HTTPS storage and unique credentials for production attachments', () => {
    const production = {
      ...baseEnv,
      NODE_ENV: 'production',
      CORS_ORIGINS: 'https://chat.example',
      DATABASE_URL: `postgresql://chat:${databasePassword}@db.example/chat?schema=public`,
      REDIS_URL: `rediss://:${redisPassword}@redis.example:6379`,
      ATTACHMENTS_ENABLED: 'true',
      S3_ENDPOINT: 'https://objects.internal.example',
      S3_PUBLIC_ENDPOINT: 'https://files.example',
      S3_ACCESS_KEY: 'production-access-key',
      S3_SECRET_KEY: 'production-secret-key-that-is-not-default',
    };
    expect(loadRuntimeConfig(production).port).toBe(3000);

    for (const patch of [
      { S3_ACCESS_KEY: 'minioadmin' },
      { S3_SECRET_KEY: 'minioadmin' },
      { S3_PUBLIC_ENDPOINT: 'http://files.example' },
      { S3_ENDPOINT: 'http://minio:9000' },
      { S3_PUBLIC_ENDPOINT: undefined },
    ]) {
      expect(() => loadRuntimeConfig({ ...production, ...patch })).toThrow();
    }
  });

  it('does not require storage credentials when production attachments are disabled', () => {
    expect(loadRuntimeConfig({
      ...baseEnv,
      NODE_ENV: 'production',
      CORS_ORIGINS: 'https://chat.example',
      DATABASE_URL: `postgresql://chat:${databasePassword}@db.example/chat?schema=public`,
      REDIS_URL: `rediss://:${redisPassword}@redis.example:6379`,
      ATTACHMENTS_ENABLED: 'false',
    }).port).toBe(3000);
  });

  it('validates the listening port', () => {
    expect(loadRuntimeConfig({ ...baseEnv, API_PORT: '8080' }).port).toBe(8080);
    for (const port of ['0', '65536', '3.14', 'abc']) {
      expect(() => loadRuntimeConfig({ ...baseEnv, API_PORT: port })).toThrow('API_PORT');
    }
  });
});
