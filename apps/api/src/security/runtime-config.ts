export interface RuntimeConfig {
  port: number;
  corsOrigins: string[];
}

/** Validate security-sensitive settings before opening the HTTP listener. */
export function loadRuntimeConfig(env: NodeJS.ProcessEnv): RuntimeConfig {
  const secret = env.JWT_ACCESS_SECRET;
  if (!secret || secret.length < 32 || secret.includes('replace-with') ||
    (env.NODE_ENV === 'production' && secret.includes('local-only'))) {
    throw new Error('Set JWT_ACCESS_SECRET to a unique random value of at least 32 characters.');
  }

  const production = env.NODE_ENV === 'production';
  const rawOrigins = env.CORS_ORIGINS ??
    (production ? '' : 'http://localhost:5173,http://localhost:3000');
  const corsOrigins = rawOrigins.split(',').map((origin) => origin.trim()).filter(Boolean);
  if (corsOrigins.length === 0 || corsOrigins.includes('*')) {
    throw new Error('CORS_ORIGINS must contain explicit trusted origins; wildcard origins are not allowed.');
  }

  const normalizedOrigins = corsOrigins.map((origin) => {
    let parsed: URL;
    try {
      parsed = new URL(origin);
    } catch {
      throw new Error(`CORS_ORIGINS contains an invalid URL: ${origin}`);
    }
    if (!['http:', 'https:'].includes(parsed.protocol) ||
      parsed.username || parsed.password || parsed.pathname !== '/' ||
      parsed.search || parsed.hash) {
      throw new Error(`CORS_ORIGINS must contain only HTTP(S) origins: ${origin}`);
    }
    if (production && parsed.protocol !== 'https:') {
      throw new Error('Production CORS_ORIGINS must use HTTPS origins.');
    }
    return parsed.origin;
  });
  if (new Set(normalizedOrigins).size !== normalizedOrigins.length) {
    throw new Error('CORS_ORIGINS contains duplicate origins.');
  }


  // Refuse the well-known local Compose database credentials in production.
  // DATABASE_URL is also used by Prisma, so validate it before Nest opens providers.
  if (production) {
    const rawDatabaseUrl = env.DATABASE_URL;
    if (!rawDatabaseUrl) {
      throw new Error('Production requires an explicit DATABASE_URL with unique credentials.');
    }
    let database: URL;
    try {
      database = new URL(rawDatabaseUrl);
    } catch {
      throw new Error('Production DATABASE_URL must be a valid PostgreSQL connection URL.');
    }
    let databasePassword = '';
    try {
      databasePassword = decodeURIComponent(database.password);
    } catch {
      throw new Error('Production DATABASE_URL contains an invalid encoded password.');
    }
    const weakPasswords = new Set(['chat_dev_password', 'postgres', 'password', 'changeme', 'minioadmin']);
    if (!['postgres:', 'postgresql:'].includes(database.protocol) ||
      !database.hostname || !database.username || databasePassword.length < 24 ||
      weakPasswords.has(databasePassword.toLowerCase()) ||
      /replace-with|local-only|change-me/i.test(databasePassword)) {
      throw new Error('Production DATABASE_URL must use PostgreSQL with a unique, non-example password.');
    }
  }

  // Redis backs shared throttles, presence and cross-replica session revocation.
  // Do not allow production to silently connect to an unauthenticated local Redis.
  if (production) {
    const rawRedisUrl = env.REDIS_URL;
    if (!rawRedisUrl) {
      throw new Error('Production requires an explicit authenticated REDIS_URL.');
    }
    let redis: URL;
    try {
      redis = new URL(rawRedisUrl);
    } catch {
      throw new Error('Production REDIS_URL must be a valid Redis connection URL.');
    }
    let redisPassword = '';
    try {
      redisPassword = decodeURIComponent(redis.password);
    } catch {
      throw new Error('Production REDIS_URL contains an invalid encoded password.');
    }
    const weakRedisPasswords = new Set(['redis', 'password', 'changeme', 'replace-with', 'local-only']);
    if (!['redis:', 'rediss:'].includes(redis.protocol) || !redis.hostname ||
      redisPassword.length < 32 || weakRedisPasswords.has(redisPassword.toLowerCase()) ||
      /replace-with|local-only|change-me/i.test(redisPassword)) {
      throw new Error('Production REDIS_URL must use Redis with a unique, non-example password.');
    }
  }

  // Production file transfer must never sign client URLs to a plaintext endpoint
  // or use the well-known local MinIO credentials.
  if (production && env.ATTACHMENTS_ENABLED === 'true') {
    const accessKey = env.S3_ACCESS_KEY;
    const secretKey = env.S3_SECRET_KEY;
    if (!accessKey || !secretKey || accessKey === 'minioadmin' ||
      secretKey === 'minioadmin' || accessKey.includes('replace-with') ||
      secretKey.includes('replace-with')) {
      throw new Error('Production attachments require unique S3_ACCESS_KEY and S3_SECRET_KEY values.');
    }
    for (const key of ['S3_ENDPOINT', 'S3_PUBLIC_ENDPOINT'] as const) {
      const value = env[key];
      if (!value) throw new Error(`Production attachments require ${key}.`);
      let endpoint: URL;
      try {
        endpoint = new URL(value);
      } catch {
        throw new Error(`${key} must be a valid HTTPS URL in production.`);
      }
      if (endpoint.protocol !== 'https:' || endpoint.username || endpoint.password) {
        throw new Error(`${key} must be an HTTPS URL without embedded credentials in production.`);
      }
    }
  }

  const rawPort = env.API_PORT ?? '3000';
  const port = Number(rawPort);
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error('API_PORT must be an integer between 1 and 65535.');
  }

  return { port, corsOrigins: normalizedOrigins };
}
