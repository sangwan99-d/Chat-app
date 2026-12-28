import { BadRequestException, ConflictException, ForbiddenException, GoneException, NotFoundException, ServiceUnavailableException } from '@nestjs/common';
import { createHash } from 'node:crypto';

const packageHash = (value: string) => createHash('sha256').update(Buffer.from(value)).digest('hex');
import { MlsKeyPackagesService } from './mls-key-packages.service';

describe('MlsKeyPackagesService', () => {
  const tx = {
    $queryRaw: jest.fn(),
    mlsKeyPackage: {
      deleteMany: jest.fn(),
      createMany: jest.fn(),
      count: jest.fn(),
      findFirst: jest.fn(),
      updateMany: jest.fn(),
    },
  };
  const prisma = {
    user: { findUnique: jest.fn() },
    mlsKeyPackage: { findFirst: jest.fn(), findMany: jest.fn(), deleteMany: jest.fn() },
    $transaction: jest.fn(async (callback: (client: typeof tx) => unknown) => callback(tx)),
  };
  let service: MlsKeyPackagesService;

  beforeEach(() => {
    jest.clearAllMocks();
    service = new MlsKeyPackagesService(prisma as never);
    tx.$queryRaw.mockResolvedValue([{ id: 'device-1' }]);
    tx.mlsKeyPackage.deleteMany.mockResolvedValue({ count: 0 });
    tx.mlsKeyPackage.createMany.mockResolvedValue({ count: 1 });
    tx.mlsKeyPackage.count.mockResolvedValue(0);
    prisma.mlsKeyPackage.findFirst.mockResolvedValue(null);
    prisma.mlsKeyPackage.findMany.mockResolvedValue([]);
    prisma.mlsKeyPackage.deleteMany.mockResolvedValue({ count: 0 });
  });

  it('publishes only bounded canonical public KeyPackages for an active installation', async () => {
    const result = await service.publish('user-1', 'installation-1', 'device-1', {
      keyPackages: [Buffer.from('opaque-public-package').toString('base64')],
    });
    expect(tx.$queryRaw).toHaveBeenCalledTimes(1);
    const sourceLock = tx.$queryRaw.mock.calls[0][0].join(' ');
    expect(sourceLock).toContain('FROM "Device" d');
    expect(sourceLock).toContain('INNER JOIN "ClientInstallation" i');
    expect(sourceLock).toContain('FOR SHARE OF d, i');
    expect(tx.$queryRaw.mock.invocationCallOrder[0])
      .toBeLessThan(tx.mlsKeyPackage.createMany.mock.invocationCallOrder[0]);
    expect(tx.mlsKeyPackage.createMany).toHaveBeenCalledWith(expect.objectContaining({
      data: [expect.objectContaining({
        deviceId: 'device-1',
        serializedPackage: Buffer.from('opaque-public-package'),
      })],
      skipDuplicates: true,
    }));
    expect(result.published).toBe(1);
    expect(result.expiresAt).toBeInstanceOf(Date);
  });

  it('rejects non-canonical Base64 instead of accepting Node permissive decoding', async () => {
    await expect(service.publish('user-1', 'installation-1', 'device-1', {
      keyPackages: ['YQ'],
    })).rejects.toBeInstanceOf(BadRequestException);
    expect(tx.mlsKeyPackage.createMany).not.toHaveBeenCalled();
  });

  it('rejects duplicate KeyPackage bytes within one publication batch', async () => {
    const encoded = Buffer.from('same-public-package').toString('base64');
    await expect(service.publish('user-1', 'installation-1', 'device-1', {
      keyPackages: [encoded, encoded],
    })).rejects.toBeInstanceOf(ConflictException);
    expect(tx.mlsKeyPackage.createMany).not.toHaveBeenCalled();
  });

  it('stores a SHA-256 digest bound to the exact serialized KeyPackage bytes', async () => {
    const { createHash } = await import('node:crypto');
    const bytes = Buffer.from('opaque-public-package');
    await service.publish('user-1', 'installation-1', 'device-1', {
      keyPackages: [bytes.toString('base64')],
    });
    expect(tx.mlsKeyPackage.createMany).toHaveBeenCalledWith(expect.objectContaining({
      data: [expect.objectContaining({
        packageHash: createHash('sha256').update(bytes).digest('hex'),
        serializedPackage: bytes,
      })],
    }));
  });

  it('caps unclaimed packages per device while holding the device lock', async () => {
    tx.mlsKeyPackage.count.mockResolvedValue(95);
    await expect(service.publish('user-1', 'installation-1', 'device-1', {
      keyPackages: Array.from({ length: 6 }, (_, index) =>
        Buffer.from(`package-${index}`).toString('base64')),
    })).rejects.toBeInstanceOf(BadRequestException);
    expect(tx.mlsKeyPackage.count).toHaveBeenCalledWith({
      where: { deviceId: 'device-1', consumedAt: null, expiresAt: { gt: expect.any(Date) } },
    });
    expect(tx.mlsKeyPackage.createMany).not.toHaveBeenCalled();
  });

  it('rejects a package larger than the relay limit', async () => {
    await expect(service.publish('user-1', 'installation-1', 'device-1', {
      keyPackages: [Buffer.alloc(24 * 1024 + 1).toString('base64')],
    })).rejects.toBeInstanceOf(BadRequestException);
    expect(tx.mlsKeyPackage.createMany).not.toHaveBeenCalled();
  });

  it('does not publish from a revoked or foreign device or installation', async () => {
    tx.$queryRaw.mockResolvedValueOnce([]);
    await expect(service.publish('user-1', 'installation-1', 'device-1', {
      keyPackages: [Buffer.from('package').toString('base64')],
    })).rejects.toBeInstanceOf(ForbiddenException);
    expect(tx.mlsKeyPackage.deleteMany).not.toHaveBeenCalled();
    expect(tx.mlsKeyPackage.createMany).not.toHaveBeenCalled();
  });

  it('locks the exact device and installation before deleting expired packages', async () => {
    await service.publish('user-1', 'installation-1', 'device-1', {
      keyPackages: [Buffer.from('package').toString('base64')],
    });
    expect(tx.$queryRaw).toHaveBeenCalledTimes(1);
    expect(tx.$queryRaw.mock.invocationCallOrder[0])
      .toBeLessThan(tx.mlsKeyPackage.deleteMany.mock.invocationCallOrder[0]);
    expect(tx.mlsKeyPackage.deleteMany.mock.invocationCallOrder[0])
      .toBeLessThan(tx.mlsKeyPackage.createMany.mock.invocationCallOrder[0]);
  });

  it('rejects malformed claim IDs before looking up the recipient', async () => {
    await expect(service.claimForUser('peer', 'requester-1', 'bad/id'))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.user.findUnique).not.toHaveBeenCalled();
  });

  it('locks the winning device before returning a concurrently recovered claim', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst
      .mockResolvedValueOnce(null)
      .mockResolvedValueOnce({
        id: 'package-1', deviceId: 'peer-device',
        packageHash: packageHash('opaque-public-package'),
        serializedPackage: Buffer.from('opaque-public-package'),
      })
      .mockResolvedValueOnce({
        id: 'package-2', deviceId: 'other-device',
        packageHash: packageHash('opaque-public-package'),
        serializedPackage: Buffer.from('opaque-public-package'),
        expiresAt: new Date(Date.now() + 60_000),
        device: { userId: 'peer-user', revokedAt: null, installation: { revokedAt: null } },
      });
    tx.mlsKeyPackage.updateMany.mockResolvedValue({ count: 0 });

    const result = await service.claimForUser('peer', 'requester-1', 'claim_token_01');

    expect(result.packageId).toBe('package-2');
    expect(tx.$queryRaw).toHaveBeenCalledTimes(2);
    const lockStatements = tx.$queryRaw.mock.calls.map(([parts]) => parts.join(' '));
    expect(lockStatements.every((sql) =>
      sql.includes('FOR SHARE OF d, i') &&
      sql.includes('FROM "Device" d') &&
      sql.includes('INNER JOIN "ClientInstallation" i'),
    )).toBe(true);
  });

  it('does not return a concurrent claim if its source device cannot be locked active', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst
      .mockResolvedValueOnce(null)
      .mockResolvedValueOnce({
        id: 'package-1', deviceId: 'peer-device',
        packageHash: packageHash('opaque-public-package'),
        serializedPackage: Buffer.from('opaque-public-package'),
      })
      .mockResolvedValueOnce({
        id: 'package-2', deviceId: 'other-device',
        packageHash: packageHash('opaque-public-package'),
        serializedPackage: Buffer.from('opaque-public-package'),
        device: { userId: 'peer-user', revokedAt: null, installation: { revokedAt: null } },
      });
    tx.mlsKeyPackage.updateMany.mockResolvedValue({ count: 0 });
    tx.$queryRaw.mockResolvedValueOnce([{ id: 'peer-device' }]).mockResolvedValueOnce([]);

    await expect(service.claimForUser('peer', 'requester-1', 'claim_token_01'))
      .rejects.toBeInstanceOf(ForbiddenException);
  });

  it('claims an unexpired package once and returns opaque bytes', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst.mockResolvedValueOnce(null).mockResolvedValueOnce({
      id: 'package-1',
      deviceId: 'peer-device',
      packageHash: packageHash('opaque-public-package'),
      serializedPackage: Buffer.from('opaque-public-package'),
    });
    tx.mlsKeyPackage.updateMany.mockResolvedValue({ count: 1 });

    const result = await service.claimForUser('peer', 'requester-1', 'claim_token_01');
    expect(tx.mlsKeyPackage.updateMany).toHaveBeenCalledWith(expect.objectContaining({
      where: expect.objectContaining({ id: 'package-1', consumedAt: null }),
      data: expect.objectContaining({ consumedAt: expect.any(Date) }),
    }));
    expect(tx.mlsKeyPackage.updateMany).toHaveBeenCalledWith(expect.objectContaining({
      where: expect.objectContaining({
        device: { is: { revokedAt: null, installation: { is: { revokedAt: null } } } },
      }),
    }));
    expect(result.keyPackage).toBe(Buffer.from('opaque-public-package').toString('base64'));
    expect(result.deviceId).toBe('peer-device');
  });


  it('does not consume a KeyPackage if its device or installation cannot be locked active', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst.mockResolvedValueOnce(null).mockResolvedValueOnce({
      id: 'package-1',
      deviceId: 'peer-device',
      packageHash: packageHash('opaque-public-package'),
      serializedPackage: Buffer.from('opaque-public-package'),
    });
    tx.$queryRaw.mockResolvedValueOnce([]);
    await expect(service.claimForUser('peer', 'requester-1', 'claim_token_01'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(tx.mlsKeyPackage.updateMany).not.toHaveBeenCalled();
  });

  it('rejects a package already claimed concurrently', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst.mockResolvedValueOnce(null).mockResolvedValueOnce({
      id: 'package-1',
      deviceId: 'peer-device',
      packageHash: packageHash('package'),
      serializedPackage: Buffer.from('package'),
    });
    tx.mlsKeyPackage.updateMany.mockResolvedValue({ count: 0 });
    await expect(service.claimForUser('peer', 'requester-1', 'claim_token_01')).rejects.toBeInstanceOf(ConflictException);
  });




  it('recovers a concurrent claim when the competing request consumed the last package first', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst
      .mockResolvedValueOnce(null) // initial recovery lookup
      .mockResolvedValueOnce(null) // candidate disappeared after another claim
      .mockResolvedValueOnce({
        id: 'package-1',
        deviceId: 'peer-device',
        packageHash: packageHash('opaque-public-package'),
        serializedPackage: Buffer.from('opaque-public-package'),
        device: { userId: 'peer-user', revokedAt: null, installation: { revokedAt: null } },
      });
    tx.mlsKeyPackage.findFirst.mockResolvedValue(null);

    const result = await service.claimForUser('peer', 'requester-1', 'claim_token_01');
    expect(result.packageId).toBe('package-1');
    expect(tx.mlsKeyPackage.findFirst).toHaveBeenCalledTimes(3);
  });

  it('recovers the winner when identical claim IDs race for the same package', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst
      .mockResolvedValueOnce(null) // no previous claim
      .mockResolvedValueOnce({
        id: 'package-1',
        deviceId: 'peer-device',
        packageHash: packageHash('opaque-public-package'),
        serializedPackage: Buffer.from('opaque-public-package'),
      })
      .mockResolvedValueOnce({
        id: 'package-1',
        deviceId: 'peer-device',
        packageHash: packageHash('opaque-public-package'),
        serializedPackage: Buffer.from('opaque-public-package'),
        device: { userId: 'peer-user', revokedAt: null, installation: { revokedAt: null } },
      });
    tx.mlsKeyPackage.updateMany.mockResolvedValue({ count: 0 });

    const result = await service.claimForUser('peer', 'requester-1', 'claim_token_01');
    expect(result.packageId).toBe('package-1');
    expect(result.keyPackage).toBe(Buffer.from('opaque-public-package').toString('base64'));
  });

  it('recovers the same KeyPackage when a requester retries a completed claim', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst.mockResolvedValue({
      id: 'package-1',
      deviceId: 'peer-device',
      packageHash: packageHash('opaque-public-package'),
      serializedPackage: Buffer.from('opaque-public-package'),
      device: { userId: 'peer-user', revokedAt: null, installation: { revokedAt: null } },
    });
    const result = await service.claimForUser('peer', 'requester-1', 'claim_token_01');
    expect(result.packageId).toBe('package-1');
    expect(result.keyPackage).toBe(Buffer.from('opaque-public-package').toString('base64'));
    expect(prisma.$transaction).toHaveBeenCalled();
  });


  it('fails closed when a stored KeyPackage hash no longer matches its bytes', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst.mockResolvedValue({
      id: 'package-corrupt',
      deviceId: 'peer-device',
      packageHash: '0'.repeat(64),
      serializedPackage: Buffer.from('opaque-public-package'),
      expiresAt: new Date(Date.now() + 60_000),
      device: { userId: 'peer-user', revokedAt: null, installation: { revokedAt: null } },
    });
    await expect(service.claimForUser('peer', 'requester-1', 'claim_corrupt_01'))
      .rejects.toBeInstanceOf(ServiceUnavailableException);
  });

  it('does not return an expired KeyPackage when recovering a lost claim response', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst.mockResolvedValue({
      id: 'package-expired',
      deviceId: 'peer-device',
      packageHash: packageHash('expired-package'),
      serializedPackage: Buffer.from('expired-package'),
      expiresAt: new Date(Date.now() - 1),
      device: { userId: 'peer-user', revokedAt: null, installation: { revokedAt: null } },
    });
    await expect(service.claimForUser('peer', 'requester-1', 'claim_token_01'))
      .rejects.toBeInstanceOf(GoneException);
    expect(tx.$queryRaw).not.toHaveBeenCalled();
  });

  it('does not recover a previously claimed package after its device is revoked', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst.mockResolvedValue({
      id: 'package-1',
      deviceId: 'peer-device',
      packageHash: packageHash('opaque-public-package'),
      serializedPackage: Buffer.from('opaque-public-package'),
      device: { userId: 'peer-user', revokedAt: new Date(), installation: { revokedAt: null } },
    });
    await expect(service.claimForUser('peer', 'requester-1', 'claim_token_01'))
      .rejects.toBeInstanceOf(ForbiddenException);
  });


  it('does not recover a claim from a revoked installation', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst.mockResolvedValue({
      id: 'package-1',
      deviceId: 'peer-device',
      packageHash: packageHash('opaque-public-package'),
      serializedPackage: Buffer.from('opaque-public-package'),
      device: { userId: 'peer-user', revokedAt: null, installation: { revokedAt: new Date() } },
    });
    await expect(service.claimForUser('peer', 'requester-1', 'claim_token_01'))
      .rejects.toBeInstanceOf(ForbiddenException);
  });

  it('does not let a requester reuse a claim ID for a different recipient', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'another-user' });
    tx.mlsKeyPackage.findFirst.mockResolvedValue({
      id: 'package-1',
      deviceId: 'peer-device',
      packageHash: packageHash('opaque-public-package'),
      serializedPackage: Buffer.from('opaque-public-package'),
      device: { userId: 'peer-user' },
    });
    await expect(service.claimForUser('other', 'requester-1', 'claim_token_01'))
      .rejects.toBeInstanceOf(ConflictException);
  });

  it('retains recent consumed claims during cleanup for lost-response recovery', async () => {
    const now = new Date();
    await service.purgeExpiredPackages();
    expect(prisma.mlsKeyPackage.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: { OR: [
        { expiresAt: { lte: expect.any(Date) }, consumedAt: null },
        { consumedAt: { lt: expect.any(Date) } },
      ] },
    }));
    expect(prisma.mlsKeyPackage.deleteMany).not.toHaveBeenCalled();
    expect(now).toBeInstanceOf(Date);
  });

  it('returns not found when the user has no unclaimed package', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'peer-user' });
    tx.mlsKeyPackage.findFirst.mockResolvedValue(null);
    await expect(service.claimForUser('peer', 'requester-1', 'claim_token_01')).rejects.toBeInstanceOf(NotFoundException);
  });
});
