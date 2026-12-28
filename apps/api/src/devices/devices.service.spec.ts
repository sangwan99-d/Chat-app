import { DevicesService } from './devices.service';
import { Prisma } from '@prisma/client';
import { RedisService } from '../redis/redis.service';

describe('DevicesService', () => {
  let prisma: any;
  let service: DevicesService;
  let redis: { publishInstallationRevoked: jest.Mock };

  beforeEach(() => {
    prisma = {
      user: { findUnique: jest.fn().mockResolvedValue({ id: 'user-1', deviceRosterVersion: 0 }) },
      userBlock: { findFirst: jest.fn().mockResolvedValue(null) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }), findMany: jest.fn().mockResolvedValue([{
        id: 'device-1',
        installationId: 'installation-1',
        identityKey: 'identity-public',
        signedPreKey: 'signed-prekey-public',
        signedPreKeyId: 7,
        signedPreKeySignature: 'signature',
      }]) },
      $transaction: jest.fn(),
    };
    prisma.$transaction.mockImplementation((callback: (transaction: any) => unknown) => callback({
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'requester-1' }, { id: 'user-1' }]),
      userBlock: { findFirst: jest.fn().mockResolvedValue(null) },
      user: { findUnique: jest.fn().mockImplementation((args: unknown) => prisma.user.findUnique(args)) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      oneTimePreKey: { findFirst: jest.fn().mockResolvedValue(null), updateMany: jest.fn() },
    }));
    redis = { publishInstallationRevoked: jest.fn().mockResolvedValue(undefined) };
    service = new DevicesService(prisma, redis as unknown as RedisService);
  });

  it('registers public key material only against the authenticated active installation', async () => {
    const createdDevice = {
      id: 'device-1',
      deviceLabel: 'My phone',
      identityKey: 'identity-public',
      signedPreKey: 'signed-prekey-public',
      signedPreKeyId: 7,
      signedPreKeySignature: 'signature',
      createdAt: new Date('2026-01-01T00:00:00.000Z'),
      _count: { oneTimePreKeys: 1 },
    };
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      clientInstallation: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      device: { findFirst: jest.fn().mockResolvedValue(null), create: jest.fn().mockResolvedValue(createdDevice) },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    const result = await service.register('user-1', 'installation-1', {
      deviceLabel: 'My phone',
      identityKey: 'identity-public',
      signedPreKey: 'signed-prekey-public',
      signedPreKeyId: 7,
      signedPreKeySignature: 'signature',
      oneTimePreKeys: [{ keyId: 11, publicKey: 'one-time-public' }],
    });

    expect(result.device).toEqual(createdDevice);
    expect(tx.$queryRaw).toHaveBeenCalled();
    expect(tx.$queryRaw.mock.invocationCallOrder[0])
      .toBeLessThan(tx.clientInstallation.updateMany.mock.invocationCallOrder[0]);
    expect(tx.clientInstallation.updateMany).toHaveBeenCalledWith({
      where: { id: 'installation-1', userId: 'user-1', revokedAt: null },
      data: { lastSeenAt: expect.any(Date) },
    });
    expect(tx.device.findFirst).toHaveBeenCalledWith({
      where: { userId: 'user-1', installationId: 'installation-1', revokedAt: null },
      select: { id: true },
    });
    expect(tx.user.update).toHaveBeenCalledWith({
      where: { id: 'user-1' }, data: { deviceRosterVersion: { increment: 1 } },
    });
    expect(tx.device.create).toHaveBeenCalledWith(expect.objectContaining({
      data: expect.objectContaining({
        userId: 'user-1',
        installationId: 'installation-1',
        deviceLabel: 'My phone',
      }),
    }));
  });

  it('rejects duplicate one-time prekey IDs before opening a registration transaction', async () => {
    await expect(service.register('user-1', 'installation-1', {
      deviceLabel: 'My phone',
      identityKey: 'identity-public',
      signedPreKey: 'signed-prekey-public',
      signedPreKeyId: 7,
      signedPreKeySignature: 'signature',
      oneTimePreKeys: [
        { keyId: 11, publicKey: 'one-time-public-a' },
        { keyId: 11, publicKey: 'one-time-public-b' },
      ],
    })).rejects.toThrow('One-time prekey IDs must be unique within a registration batch');

    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('rejects duplicate registration instead of creating a replacement identity', async () => {
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]), user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      clientInstallation: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      device: {
        findFirst: jest.fn().mockResolvedValue({ id: 'existing-device' }),
        create: jest.fn(),
      },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    await expect(service.register('user-1', 'installation-1', {
      deviceLabel: 'My phone',
      identityKey: 'different-identity',
      signedPreKey: 'signed-prekey-public',
      signedPreKeyId: 8,
      signedPreKeySignature: 'signature',
      oneTimePreKeys: [{ keyId: 12, publicKey: 'one-time-public' }],
    })).rejects.toThrow('already has an active cryptographic device');
    expect(tx.device.create).not.toHaveBeenCalled();
  });

  it('maps a concurrent active-device uniqueness race to a conflict', async () => {
    const uniqueError = new Prisma.PrismaClientKnownRequestError('Unique constraint failed', {
      code: 'P2002',
      clientVersion: 'test',
    });
    prisma.$transaction.mockRejectedValue(uniqueError);

    await expect(service.register('user-1', 'installation-1', {
      deviceLabel: 'My phone',
      identityKey: 'identity-public',
      signedPreKey: 'signed-prekey-public',
      signedPreKeyId: 7,
      signedPreKeySignature: 'signature',
      oneTimePreKeys: [],
    })).rejects.toThrow('already has an active cryptographic device');
  });

  it('rejects key registration when the authenticated installation is revoked or unavailable', async () => {
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]), user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      clientInstallation: { updateMany: jest.fn().mockResolvedValue({ count: 0 }) },
      device: { findFirst: jest.fn().mockResolvedValue(null), create: jest.fn() },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    await expect(service.register('user-1', 'revoked-installation', {
      deviceLabel: 'My phone',
      identityKey: 'identity-public',
      signedPreKey: 'signed-prekey-public',
      signedPreKeyId: 7,
      signedPreKeySignature: 'signature',
      oneTimePreKeys: [{ keyId: 11, publicKey: 'one-time-public' }],
    })).rejects.toThrow('Active client installation not found');
    expect(tx.device.create).not.toHaveBeenCalled();
  });

  it('uploads additional one-time prekeys to an owned active device', async () => {
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]), user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      oneTimePreKey: {
        count: jest.fn().mockResolvedValue(12),
        createMany: jest.fn().mockResolvedValue({ count: 2 }),
      },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    const result = await service.uploadOneTimePreKeys('user-1', 'device-1', {
      oneTimePreKeys: [
        { keyId: 101, publicKey: 'public-key-101' },
        { keyId: 102, publicKey: 'public-key-102' },
      ],
    });

    expect(result).toEqual({ uploaded: 2, remaining: 14 });
    expect(tx.device.updateMany).toHaveBeenCalledWith(expect.objectContaining({
      where: { id: 'device-1', userId: 'user-1', revokedAt: null, installation: { is: { revokedAt: null } } },
      data: { lastSeenAt: expect.any(Date) },
    }));
    expect(tx.oneTimePreKey.createMany).toHaveBeenCalledWith({
      data: [
        { deviceId: 'device-1', keyId: 101, publicKey: 'public-key-101' },
        { deviceId: 'device-1', keyId: 102, publicKey: 'public-key-102' },
      ],
    });
  });

  it('rejects duplicate prekey IDs in one upload batch', async () => {
    await expect(service.uploadOneTimePreKeys('user-1', 'device-1', {
      oneTimePreKeys: [
        { keyId: 101, publicKey: 'public-key-101' },
        { keyId: 101, publicKey: 'public-key-duplicate' },
      ],
    })).rejects.toThrow('One-time prekey IDs must be unique within a batch');
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('caps each device at 100 unconsumed one-time prekeys', async () => {
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]), user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      oneTimePreKey: {
        count: jest.fn().mockResolvedValue(100),
        createMany: jest.fn(),
      },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    await expect(service.uploadOneTimePreKeys('user-1', 'device-1', {
      oneTimePreKeys: [{ keyId: 101, publicKey: 'public-key-101' }],
    })).rejects.toThrow('At most 100 unconsumed one-time prekeys are allowed per device');
    expect(tx.oneTimePreKey.createMany).not.toHaveBeenCalled();
  });

  it('does not replenish a device that is not active and owned by the caller', async () => {
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]), user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 0 }) },
      oneTimePreKey: {
        count: jest.fn(),
        createMany: jest.fn(),
      },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    await expect(service.uploadOneTimePreKeys('user-1', 'other-device', {
      oneTimePreKeys: [{ keyId: 101, publicKey: 'public-key-101' }],
    })).rejects.toThrow('Active device not found');
    expect(tx.device.updateMany).toHaveBeenCalledWith({
      where: {
        id: 'other-device',
        userId: 'user-1',
        revokedAt: null,
        installation: { is: { revokedAt: null } },
      },
      data: { lastSeenAt: expect.any(Date) },
    });
    expect(tx.oneTimePreKey.count).not.toHaveBeenCalled();
    expect(tx.oneTimePreKey.createMany).not.toHaveBeenCalled();
  });

  it('revokes only the selected cryptographic device and its prekeys', async () => {
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      oneTimePreKey: { deleteMany: jest.fn().mockResolvedValue({ count: 4 }) },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    const result = await service.revoke('user-1', 'device-1');

    expect(result).toEqual({ revoked: true, accountSessionsRevoked: false });
    expect(tx.$queryRaw).toHaveBeenCalled();
    expect(tx.$queryRaw.mock.invocationCallOrder[0])
      .toBeLessThan(tx.device.updateMany.mock.invocationCallOrder[0]);
    expect(tx.device.updateMany).toHaveBeenCalledWith({
      where: { id: 'device-1', userId: 'user-1', revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
    expect(tx.user.update).toHaveBeenCalledWith({
      where: { id: 'user-1' }, data: { deviceRosterVersion: { increment: 1 } },
    });
    expect(tx.oneTimePreKey.deleteMany).toHaveBeenCalledWith({ where: { deviceId: 'device-1' } });
  });

  it('does not revoke sessions when the requested device is not active and owned', async () => {
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 0 }) },
      oneTimePreKey: { deleteMany: jest.fn() },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    await expect(service.revoke('user-1', 'missing-device')).rejects.toThrow('Active device not found');
    expect(tx.oneTimePreKey.deleteMany).not.toHaveBeenCalled();
  });

  it('revokes only the selected installation and its refresh sessions', async () => {
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      clientInstallation: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      refreshSession: { updateMany: jest.fn().mockResolvedValue({ count: 2 }) },
      device: {
        findMany: jest.fn().mockResolvedValue([{ id: 'device-1' }]),
        updateMany: jest.fn().mockResolvedValue({ count: 1 }),
      },
      oneTimePreKey: { deleteMany: jest.fn().mockResolvedValue({ count: 3 }) },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    const result = await service.revokeInstallation('user-1', 'installation-1');

    expect(result).toEqual({ revoked: true, installationSessionsRevoked: true });
    expect(tx.$queryRaw).toHaveBeenCalled();
    expect(tx.$queryRaw.mock.invocationCallOrder[0])
      .toBeLessThan(tx.clientInstallation.updateMany.mock.invocationCallOrder[0]);
    expect(tx.clientInstallation.updateMany).toHaveBeenCalledWith({
      where: { id: 'installation-1', userId: 'user-1', revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
    expect(tx.refreshSession.updateMany).toHaveBeenCalledWith({
      where: { userId: 'user-1', installationId: 'installation-1', revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
    expect(tx.device.updateMany).toHaveBeenCalledWith({
      where: { userId: 'user-1', installationId: 'installation-1', revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
    expect(tx.user.update).toHaveBeenCalledWith({
      where: { id: 'user-1' }, data: { deviceRosterVersion: { increment: 1 } },
    });
    expect(tx.oneTimePreKey.deleteMany).toHaveBeenCalledWith({
      where: { deviceId: { in: ['device-1'] } },
    });
    expect(redis.publishInstallationRevoked).toHaveBeenCalledWith('user-1', 'installation-1');
  });

  it('does not publish a revocation event when the database transaction fails', async () => {
    prisma.$transaction.mockRejectedValue(new Error('database unavailable'));
    await expect(service.revokeInstallation('user-1', 'installation-1')).rejects.toThrow('database unavailable');
    expect(redis.publishInstallationRevoked).not.toHaveBeenCalled();
  });

  it('keeps a committed installation revocation successful if Redis publication is unavailable', async () => {
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      clientInstallation: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      refreshSession: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      device: {
        findMany: jest.fn().mockResolvedValue([]),
        updateMany: jest.fn().mockResolvedValue({ count: 0 }),
      },
      oneTimePreKey: { deleteMany: jest.fn().mockResolvedValue({ count: 0 }) },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));
    redis.publishInstallationRevoked.mockRejectedValue(new Error('Redis unavailable'));

    await expect(service.revokeInstallation('user-1', 'installation-1'))
      .resolves.toEqual({ revoked: true, installationSessionsRevoked: true });
    expect(tx.clientInstallation.updateMany).toHaveBeenCalledTimes(1);
  });

  it('does not revoke sessions when an installation is not owned or active', async () => {
    const tx = { $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      clientInstallation: { updateMany: jest.fn().mockResolvedValue({ count: 0 }) },
      refreshSession: { updateMany: jest.fn() },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    await expect(service.revokeInstallation('user-1', 'other-installation'))
      .rejects.toThrow('Active installation not found');
    expect(tx.refreshSession.updateMany).not.toHaveBeenCalled();
  });

  it('does not disclose key bundles or consume prekeys when either account blocked the other', async () => {
    prisma.userBlock.findFirst.mockResolvedValue({ id: 'block-1' });

    await expect(service.getKeyBundle('requester-1', 'Alice'))
      .rejects.toThrow('Key bundle unavailable');

    expect(prisma.userBlock.findFirst).toHaveBeenCalledWith({
      where: { OR: [
        { blockerId: 'requester-1', blockedId: 'user-1' },
        { blockerId: 'user-1', blockedId: 'requester-1' },
      ] },
      select: { id: true },
    });
    expect(prisma.device.findMany).not.toHaveBeenCalled();
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('withholds an assembled key bundle if a block is created during assembly', async () => {
    prisma.userBlock.findFirst
      .mockResolvedValueOnce(null)
      .mockResolvedValueOnce({ id: 'new-block' });

    const candidate = { id: 'prekey-row-1', keyId: 42, publicKey: 'one-time-public' };
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'requester-1' }, { id: 'user-1' }]),
      userBlock: { findFirst: jest.fn().mockResolvedValue({ id: 'new-block' }) },
      user: { findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      oneTimePreKey: {
        findFirst: jest.fn().mockResolvedValue(candidate),
        updateMany: jest.fn().mockResolvedValue({ count: 1 }),
      },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    await expect(service.getKeyBundle('requester-1', 'Alice'))
      .rejects.toThrow('Key bundle unavailable');

    expect(prisma.userBlock.findFirst).toHaveBeenCalledTimes(1);
    expect(tx.userBlock.findFirst).toHaveBeenCalledTimes(1);
    expect(tx.oneTimePreKey.updateMany).toHaveBeenCalled();
  });

  it('claims one one-time prekey and returns only its public material', async () => {
    const candidate = { id: 'prekey-row-1', keyId: 42, publicKey: 'one-time-public' };
    const tx = { userBlock: { findFirst: jest.fn().mockResolvedValue(null) }, $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]), user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      oneTimePreKey: {
        findFirst: jest.fn().mockResolvedValue(candidate),
        updateMany: jest.fn().mockResolvedValue({ count: 1 }),
      },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    const result = await service.getKeyBundle('requester-1', 'Alice');

    expect(result).toEqual({
      username: 'alice',
      deviceRosterVersion: 0,
      devices: [{
        id: 'device-1',
        installationId: 'installation-1',
        identityKey: 'identity-public',
        signedPreKey: 'signed-prekey-public',
        signedPreKeyId: 7,
        signedPreKeySignature: 'signature',
        identityKeyFingerprint: 'sha256:5639db03756c380a76cc1c27272cc54d6af409e98f95d3275612cb9adb9a0ba6',
        oneTimePreKey: { keyId: 42, publicKey: 'one-time-public' },
      }],
      revokedDevices: [],
    });
    expect(tx.oneTimePreKey.findFirst).toHaveBeenCalledWith(expect.objectContaining({
      where: { deviceId: 'device-1', consumedAt: null },
    }));
    expect(tx.oneTimePreKey.updateMany).toHaveBeenCalledWith({
      where: { id: 'prekey-row-1', consumedAt: null },
      data: { consumedAt: expect.any(Date) },
    });
  });

  it('retries a one-time prekey claim when another request wins the race', async () => {
    const candidates = [
      { id: 'prekey-row-1', keyId: 41, publicKey: 'claimed-by-another-request' },
      { id: 'prekey-row-2', keyId: 42, publicKey: 'available-public-key' },
    ];
    const tx = { userBlock: { findFirst: jest.fn().mockResolvedValue(null) }, $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]), user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      oneTimePreKey: {
        findFirst: jest.fn()
          .mockResolvedValueOnce(candidates[0])
          .mockResolvedValueOnce(candidates[1]),
        updateMany: jest.fn()
          .mockResolvedValueOnce({ count: 0 })
          .mockResolvedValueOnce({ count: 1 }),
      },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    const result = await service.getKeyBundle('requester-1', 'Alice');

    expect(result.devices[0].oneTimePreKey).toEqual({
      keyId: 42,
      publicKey: 'available-public-key',
    });
    expect(tx.oneTimePreKey.findFirst).toHaveBeenCalledTimes(2);
    expect(tx.oneTimePreKey.updateMany).toHaveBeenNthCalledWith(1, {
      where: { id: 'prekey-row-1', consumedAt: null },
      data: { consumedAt: expect.any(Date) },
    });
    expect(tx.oneTimePreKey.updateMany).toHaveBeenNthCalledWith(2, {
      where: { id: 'prekey-row-2', consumedAt: null },
      data: { consumedAt: expect.any(Date) },
    });
  });

  it('does not publish key bundles for devices revoked after the initial lookup', async () => {
    prisma.device.findMany
      .mockResolvedValueOnce([{
        id: 'device-1', identityKey: 'identity-public', signedPreKey: 'signed-prekey-public',
        signedPreKeyId: 7, signedPreKeySignature: 'signature',
      }])
      .mockResolvedValueOnce([])
      .mockResolvedValueOnce([{
        id: 'device-1', deviceLabel: 'Revoked phone', identityKey: 'identity-public',
        revokedAt: new Date('2026-12-08T10:00:00.000Z'),
      }]);
    const tx = { userBlock: { findFirst: jest.fn().mockResolvedValue(null) }, $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]), user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 0 }) },
      oneTimePreKey: {
        findFirst: jest.fn().mockResolvedValue(null),
        updateMany: jest.fn(),
      },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    const result = await service.getKeyBundle('requester-1', 'Alice');

    expect(result.devices).toEqual([]);
    expect(result.revokedDevices).toHaveLength(1);
    expect(prisma.device.findMany).toHaveBeenNthCalledWith(2, expect.objectContaining({
      where: expect.objectContaining({
        id: { in: ['device-1'] },
        userId: 'user-1',
        revokedAt: null,
        installation: { is: { revokedAt: null } },
      }),
      select: { id: true },
    }));
    expect(tx.device.updateMany).toHaveBeenCalledWith({
      where: {
        id: 'device-1',
        userId: 'user-1',
        revokedAt: null,
        installation: { is: { revokedAt: null } },
      },
      data: { lastSeenAt: expect.any(Date) },
    });
    expect(tx.oneTimePreKey.findFirst).not.toHaveBeenCalled();
    expect(prisma.device.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: expect.objectContaining({
        installationId: { not: null },
        installation: { is: { revokedAt: null } },
        revokedAt: null,
      }),
    }));
  });

  it('returns null when a device has no unconsumed one-time prekeys', async () => {
    const tx = { userBlock: { findFirst: jest.fn().mockResolvedValue(null) }, $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]), user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      oneTimePreKey: {
        findFirst: jest.fn().mockResolvedValue(null),
        updateMany: jest.fn(),
      },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    const result = await service.getKeyBundle('requester-1', 'Alice');

    expect(result.devices[0].oneTimePreKey).toBeNull();
    expect(tx.oneTimePreKey.updateMany).not.toHaveBeenCalled();
  });

  it('rejects malformed key-bundle usernames before database access', async () => {
    for (const username of ['ab', 'bad username', 'name!', 'a'.repeat(33), '   ', null, 42] as any[]) {
      await expect(service.getKeyBundle('requester-1', username))
        .rejects.toThrow('Username must contain 3 to 32 letters, numbers, or underscores.');
    }
    expect(prisma.user.findUnique).not.toHaveBeenCalled();
    expect(prisma.userBlock.findFirst).not.toHaveBeenCalled();
    expect(prisma.device.findMany).not.toHaveBeenCalled();
  });

  it('trims and lowercases key-bundle usernames before lookup', async () => {
    await service.getKeyBundle('requester-1', '  ALICE_1  ');
    expect(prisma.user.findUnique).toHaveBeenCalledWith({
      where: { username: 'alice_1' }, select: { id: true },
    });
  });

  it('does not disclose whether a user exists through a key bundle for an unknown username', async () => {
    prisma.user.findUnique.mockResolvedValue(null);

    await expect(service.getKeyBundle('requester-1', 'missing_user')).rejects.toThrow('User not found');
    expect(prisma.device.findMany).not.toHaveBeenCalled();
  });

  it('returns a key bundle only when the roster revision stays stable during assembly', async () => {
    prisma.user.findUnique
      .mockResolvedValueOnce({ id: 'user-1' })
      .mockResolvedValueOnce({ deviceRosterVersion: 3 })
      .mockResolvedValueOnce({ deviceRosterVersion: 3 });

    const result = await service.getKeyBundle('requester-1', 'Alice');

    expect(result.deviceRosterVersion).toBe(3);
    expect(prisma.user.findUnique).toHaveBeenNthCalledWith(2, {
      where: { id: 'user-1' },
      select: { deviceRosterVersion: true },
    });
    expect(prisma.user.findUnique).toHaveBeenNthCalledWith(3, {
      where: { id: 'user-1' },
      select: { deviceRosterVersion: true },
    });
  });

  it('rejects a mixed key-bundle snapshot when the device roster changes during assembly', async () => {
    prisma.user.findUnique
      .mockResolvedValueOnce({ id: 'user-1' })
      .mockResolvedValueOnce({ deviceRosterVersion: 3 })
      .mockResolvedValueOnce({ deviceRosterVersion: 4 });

    await expect(service.getKeyBundle('requester-1', 'Alice'))
      .rejects.toThrow('Device roster changed while assembling key bundle; retry the request');
  });

  it('returns a stable SHA-256 fingerprint for a public identity key', async () => {
    const result = await service.getKeyBundle('requester-1', 'Alice');
    expect(result.devices[0].identityKeyFingerprint).toBe('sha256:5639db03756c380a76cc1c27272cc54d6af409e98f95d3275612cb9adb9a0ba6');
  });

  it('lists only devices attached to active client installations', async () => {
    prisma.device.findMany.mockResolvedValue([]);

    await service.listMine('user-1');

    expect(prisma.device.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: expect.objectContaining({
        userId: 'user-1',
        revokedAt: null,
        installationId: { not: null },
        installation: { is: { revokedAt: null } },
      }),
    }));
  });

  it('lists only complete cryptographic device registrations', async () => {
    prisma.device.findMany.mockResolvedValue([]);
    await service.listMine('user-1');
    expect(prisma.device.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: expect.objectContaining({
        identityKey: { not: null },
        signedPreKey: { not: null },
        signedPreKeyId: { not: null },
        signedPreKeySignature: { not: null },
      }),
    }));
  });

  it('returns revoked device tombstones without exposing their public key material', async () => {
    prisma.device.findMany
      .mockResolvedValueOnce([{
        id: 'active-device',
        identityKey: 'identity-public',
        signedPreKey: 'signed-prekey-public',
        signedPreKeyId: 7,
        signedPreKeySignature: 'signature',
      }])
      .mockResolvedValueOnce([{ id: 'active-device' }])
      .mockResolvedValueOnce([{
        id: 'revoked-device',
        deviceLabel: 'Old phone',
        identityKey: 'identity-public',
        revokedAt: new Date('2026-12-01T10:00:00.000Z'),
      }]);
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'requester-1' }, { id: 'user-1' }]),
      userBlock: { findFirst: jest.fn().mockResolvedValue(null) },
      user: { findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }), update: jest.fn().mockResolvedValue({}) },
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      oneTimePreKey: { findFirst: jest.fn().mockResolvedValue(null), updateMany: jest.fn() },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    const result = await service.getKeyBundle('requester-1', 'Alice');

    expect(result.revokedDevices).toEqual([{
      id: 'revoked-device',
      deviceLabel: 'Old phone',
      identityKeyFingerprint: 'sha256:5639db03756c380a76cc1c27272cc54d6af409e98f95d3275612cb9adb9a0ba6',
      revokedAt: new Date('2026-12-01T10:00:00.000Z'),
    }]);
    expect(prisma.device.findMany).toHaveBeenNthCalledWith(3, {
      where: {
        userId: 'user-1',
        revokedAt: { not: null },
        installationId: { not: null },
        identityKey: { not: null },
      },
      orderBy: { revokedAt: 'desc' },
      take: 50,
      select: { id: true, deviceLabel: true, identityKey: true, revokedAt: true },
    });
  });

  it('rotates a signed prekey only for the expected active device identity and prior key ID', async () => {
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      device: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    const result = await service.rotateSignedPreKey('user-1', 'device-1', {
      expectedIdentityKey: 'identity-public',
      expectedSignedPreKeyId: 7,
      signedPreKeyId: 8,
      signedPreKey: 'next-signed-prekey',
      signedPreKeySignature: 'next-signature',
    });

    expect(result).toEqual({ rotated: true, signedPreKeyId: 8 });
    expect(tx.$queryRaw).toHaveBeenCalled();
    expect(tx.$queryRaw.mock.invocationCallOrder[0]).toBeLessThan(tx.device.updateMany.mock.invocationCallOrder[0]);
    expect(tx.device.updateMany).toHaveBeenCalledWith({
      where: {
        id: 'device-1',
        userId: 'user-1',
        revokedAt: null,
        identityKey: 'identity-public',
        signedPreKeyId: 7,
        installation: { is: { revokedAt: null } },
      },
      data: {
        signedPreKeyId: 8,
        signedPreKey: 'next-signed-prekey',
        signedPreKeySignature: 'next-signature',
        lastSeenAt: expect.any(Date),
      },
    });
    expect(tx.user.update).toHaveBeenCalledWith({
      where: { id: 'user-1' }, data: { deviceRosterVersion: { increment: 1 } },
    });
  });

  it('rejects a signed prekey rotation when the prior key ID is stale or device is inactive', async () => {
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      device: { updateMany: jest.fn().mockResolvedValue({ count: 0 }) },
      user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    await expect(service.rotateSignedPreKey('user-1', 'device-1', {
      expectedIdentityKey: 'identity-public',
      expectedSignedPreKeyId: 7,
      signedPreKeyId: 8,
      signedPreKey: 'next-signed-prekey',
      signedPreKeySignature: 'next-signature',
    })).rejects.toThrow('Device key state changed or device is inactive');
    expect(tx.user.update).not.toHaveBeenCalled();
  });

  it('does not allow a signed prekey rotation to reuse its current key ID', async () => {
    await expect(service.rotateSignedPreKey('user-1', 'device-1', {
      expectedIdentityKey: 'identity-public',
      expectedSignedPreKeyId: 7,
      signedPreKeyId: 7,
      signedPreKey: 'next-signed-prekey',
      signedPreKeySignature: 'next-signature',
    })).rejects.toThrow('must use a new key ID');
    expect(prisma.device.updateMany).not.toHaveBeenCalled();
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('revokes every other active installation, its sessions and devices, but preserves the current installation', async () => {
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      clientInstallation: {
        findMany: jest.fn().mockResolvedValue([{ id: 'old-installation-1' }, { id: 'old-installation-2' }]),
        updateMany: jest.fn().mockResolvedValue({ count: 2 }),
      },
      refreshSession: { updateMany: jest.fn().mockResolvedValue({ count: 3 }) },
      device: {
        findMany: jest.fn().mockResolvedValue([{ id: 'device-1' }, { id: 'device-2' }]),
        updateMany: jest.fn().mockResolvedValue({ count: 2 }),
      },
      user: { update: jest.fn().mockResolvedValue({}), findUnique: jest.fn().mockResolvedValue({ deviceRosterVersion: 0 }) },
      oneTimePreKey: { deleteMany: jest.fn().mockResolvedValue({ count: 5 }) },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    await expect(service.revokeOtherInstallations('user-1', 'current-installation'))
      .resolves.toEqual({ revoked: true, installationsRevoked: 2 });

    expect(tx.$queryRaw).toHaveBeenCalled();
    expect(tx.clientInstallation.findMany).toHaveBeenCalledWith({
      where: { userId: 'user-1', revokedAt: null, id: { not: 'current-installation' } },
      select: { id: true },
    });
    expect(tx.clientInstallation.updateMany).toHaveBeenCalledWith({
      where: { userId: 'user-1', id: { in: ['old-installation-1', 'old-installation-2'] }, revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
    expect(tx.refreshSession.updateMany).toHaveBeenCalledWith({
      where: { userId: 'user-1', installationId: { in: ['old-installation-1', 'old-installation-2'] }, revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
    expect(tx.device.updateMany).toHaveBeenCalledWith({
      where: { userId: 'user-1', installationId: { in: ['old-installation-1', 'old-installation-2'] }, revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
    expect(tx.user.update).toHaveBeenCalledWith({
      where: { id: 'user-1' }, data: { deviceRosterVersion: { increment: 1 } },
    });
    expect(tx.oneTimePreKey.deleteMany).toHaveBeenCalledWith({
      where: { deviceId: { in: ['device-1', 'device-2'] } },
    });
    expect(redis.publishInstallationRevoked).toHaveBeenNthCalledWith(1, 'user-1', 'old-installation-1');
    expect(redis.publishInstallationRevoked).toHaveBeenNthCalledWith(2, 'user-1', 'old-installation-2');
  });

  it('does not change the device roster or publish events when there are no other installations', async () => {
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      clientInstallation: { findMany: jest.fn().mockResolvedValue([]), updateMany: jest.fn() },
      refreshSession: { updateMany: jest.fn() },
      device: { findMany: jest.fn(), updateMany: jest.fn() },
      user: { update: jest.fn() },
      oneTimePreKey: { deleteMany: jest.fn() },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

    await expect(service.revokeOtherInstallations('user-1', 'current-installation'))
      .resolves.toEqual({ revoked: true, installationsRevoked: 0 });

    expect(tx.clientInstallation.updateMany).not.toHaveBeenCalled();
    expect(tx.refreshSession.updateMany).not.toHaveBeenCalled();
    expect(tx.device.findMany).not.toHaveBeenCalled();
    expect(tx.user.update).not.toHaveBeenCalled();
    expect(redis.publishInstallationRevoked).not.toHaveBeenCalled();
  });

  it('keeps bulk revocation committed when an individual Redis notification fails', async () => {
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
      clientInstallation: {
        findMany: jest.fn().mockResolvedValue([{ id: 'old-installation' }]),
        updateMany: jest.fn().mockResolvedValue({ count: 1 }),
      },
      refreshSession: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
      device: { findMany: jest.fn().mockResolvedValue([]), updateMany: jest.fn().mockResolvedValue({ count: 0 }) },
      user: { update: jest.fn() },
      oneTimePreKey: { deleteMany: jest.fn().mockResolvedValue({ count: 0 }) },
    };
    prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));
    redis.publishInstallationRevoked.mockRejectedValue(new Error('Redis unavailable'));

    await expect(service.revokeOtherInstallations('user-1', 'current-installation'))
      .resolves.toEqual({ revoked: true, installationsRevoked: 1 });
    expect(tx.clientInstallation.updateMany).toHaveBeenCalledTimes(1);
  });
});
