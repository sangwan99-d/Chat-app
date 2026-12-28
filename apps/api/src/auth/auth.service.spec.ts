import { UnauthorizedException } from '@nestjs/common';
import { AuthService } from './auth.service';

describe('AuthService refresh and logout', () => {
  let prisma: any;
  let jwt: any;
  let config: any;
  let service: AuthService;
  let transactionClient: any;

  const installation = { id: 'installation-1', userId: 'user-1', revokedAt: null };
  const activeSession = () => ({
    id: 'refresh-row-1',
    userId: 'user-1',
    familyId: 'family-1',
    installationId: 'installation-1',
    tokenHash: 'stored-hash',
    revokedAt: null,
    expiresAt: new Date(Date.now() + 60_000),
    user: { id: 'user-1', username: 'alice', displayName: 'Alice' },
    installation,
  });

  beforeEach(() => {
    prisma = {
      refreshSession: {
        findUnique: jest.fn().mockResolvedValue(activeSession()),
        updateMany: jest.fn().mockResolvedValue({ count: 1 }),
        create: jest.fn().mockResolvedValue({}),
      },
      $transaction: jest.fn(),
    };
    jwt = { signAsync: jest.fn().mockResolvedValue('signed-access-token') };
    config = { get: jest.fn().mockReturnValue('s'.repeat(48)) };
    transactionClient = undefined;
    prisma.$transaction.mockImplementation((callback: (tx: any) => unknown) => {
      const tx = {
        $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
        clientInstallation: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
        refreshSession: {
          updateMany: prisma.refreshSession.updateMany,
          create: prisma.refreshSession.create,
        },
      };
      transactionClient ??= tx;
      return callback(tx);
    });
    service = new AuthService(prisma, jwt, config);
  });

  it('rotates a valid refresh token and binds the replacement to the same family and installation', async () => {
    const result = await service.refresh('r'.repeat(64));

    expect(result.user).toEqual({ id: 'user-1', username: 'alice', displayName: 'Alice' });
    expect(result.accessToken).toBe('signed-access-token');
    expect(result.refreshToken).toMatch(/^[A-Za-z0-9_-]{64}$/);
    expect(result.refreshToken).not.toBe('r'.repeat(64));
    expect(result.refreshTokenExpiresAt).toBeTruthy();
    expect(prisma.$transaction).toHaveBeenCalledTimes(1);
    expect(transactionClient.$queryRaw).toHaveBeenCalled();
    // The account lock must be acquired before touching the installation or
    // claiming the old token; otherwise password changes/logout can interleave.
    expect(transactionClient.$queryRaw.mock.invocationCallOrder[0])
      .toBeLessThan(transactionClient.clientInstallation.updateMany.mock.invocationCallOrder[0]);
    expect(transactionClient.clientInstallation.updateMany).toHaveBeenCalledWith({
      where: { id: 'installation-1', userId: 'user-1', revokedAt: null },
      data: { lastSeenAt: expect.any(Date) },
    });
    expect(transactionClient.clientInstallation.updateMany.mock.invocationCallOrder[0])
      .toBeLessThan(prisma.refreshSession.updateMany.mock.invocationCallOrder[0]);
    expect(prisma.refreshSession.updateMany.mock.invocationCallOrder[0])
      .toBeLessThan(prisma.refreshSession.create.mock.invocationCallOrder[0]);
    expect(prisma.refreshSession.updateMany).toHaveBeenCalledWith({
      where: {
        id: 'refresh-row-1',
        revokedAt: null,
        expiresAt: { gt: expect.any(Date) },
        installationId: 'installation-1',
      },
      data: { revokedAt: expect.any(Date) },
    });
    expect(prisma.refreshSession.create).toHaveBeenCalledWith({
      data: expect.objectContaining({
        userId: 'user-1',
        familyId: 'family-1',
        installationId: 'installation-1',
        tokenHash: expect.any(String),
        expiresAt: expect.any(Date),
      }),
    });
    expect(jwt.signAsync).toHaveBeenCalledWith(
      { sub: 'user-1', username: 'alice', typ: 'access', sid: 'family-1', did: 'installation-1' },
      expect.objectContaining({ issuer: 'chat-api', audience: 'chat-clients' }),
    );
  });

  it('does not rotate a refresh token if installation revocation wins the race', async () => {
    const transactionClients: any[] = [];
    prisma.$transaction.mockImplementation((callback: (tx: any) => unknown) => {
      const transactionClient = {
        $queryRaw: jest.fn().mockResolvedValue([{ id: 'user-1' }]),
        clientInstallation: { updateMany: jest.fn().mockResolvedValue({ count: 0 }) },
        refreshSession: {
          updateMany: prisma.refreshSession.updateMany,
          create: prisma.refreshSession.create,
        },
      };
      transactionClients.push(transactionClient);
      return callback(transactionClient);
    });

    await expect(service.refresh('r'.repeat(64))).rejects.toBeInstanceOf(UnauthorizedException);

    expect(transactionClients[0].clientInstallation.updateMany).toHaveBeenCalledWith({
      where: { id: 'installation-1', userId: 'user-1', revokedAt: null },
      data: { lastSeenAt: expect.any(Date) },
    });
    expect(prisma.refreshSession.updateMany).toHaveBeenCalledWith({
      where: { userId: 'user-1', familyId: 'family-1', revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
    expect(prisma.refreshSession.create).not.toHaveBeenCalled();
  });

  it('revokes the remaining family when a previously rotated token is replayed', async () => {
    prisma.refreshSession.findUnique.mockResolvedValue({
      ...activeSession(),
      revokedAt: new Date(Date.now() - 1000),
    });

    await expect(service.refresh('r'.repeat(64))).rejects.toBeInstanceOf(UnauthorizedException);
    expect(prisma.refreshSession.updateMany).toHaveBeenCalledWith({
      where: { userId: 'user-1', familyId: 'family-1', revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
    expect(prisma.$transaction).toHaveBeenCalledTimes(1);
    expect(transactionClient.$queryRaw).toHaveBeenCalled();
  });

  it('rejects refresh tokens associated with a revoked installation', async () => {
    prisma.refreshSession.findUnique.mockResolvedValue({
      ...activeSession(),
      installation: { ...installation, revokedAt: new Date() },
    });

    await expect(service.refresh('r'.repeat(64))).rejects.toBeInstanceOf(UnauthorizedException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
    expect(prisma.refreshSession.updateMany).not.toHaveBeenCalled();
  });

  it('rejects unknown refresh tokens without changing session state', async () => {
    prisma.refreshSession.findUnique.mockResolvedValue(null);

    await expect(service.refresh('r'.repeat(64))).rejects.toBeInstanceOf(UnauthorizedException);
    expect(prisma.refreshSession.updateMany).not.toHaveBeenCalled();
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('rejects legacy refresh tokens that are not bound to an installation', async () => {
    prisma.refreshSession.findUnique.mockResolvedValue({
      ...activeSession(),
      installationId: null,
      installation: null,
    });

    await expect(service.refresh('r'.repeat(64))).rejects.toBeInstanceOf(UnauthorizedException);
    expect(prisma.refreshSession.updateMany).not.toHaveBeenCalled();
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('revokes an expired refresh token without issuing a replacement', async () => {
    prisma.refreshSession.findUnique.mockResolvedValue({
      ...activeSession(),
      expiresAt: new Date(Date.now() - 1000),
    });

    await expect(service.refresh('r'.repeat(64))).rejects.toBeInstanceOf(UnauthorizedException);
    expect(prisma.refreshSession.updateMany).toHaveBeenCalledWith({
      where: { id: 'refresh-row-1', revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('revokes the entire family when a concurrent request wins the refresh rotation race', async () => {
    prisma.refreshSession.updateMany
      .mockResolvedValueOnce({ count: 0 })
      .mockResolvedValueOnce({ count: 1 });

    await expect(service.refresh('r'.repeat(64))).rejects.toBeInstanceOf(UnauthorizedException);
    expect(prisma.refreshSession.create).not.toHaveBeenCalled();
    expect(prisma.refreshSession.updateMany).toHaveBeenNthCalledWith(1, {
      where: {
        id: 'refresh-row-1',
        revokedAt: null,
        expiresAt: { gt: expect.any(Date) },
        installationId: 'installation-1',
      },
      data: { revokedAt: expect.any(Date) },
    });
    expect(prisma.refreshSession.updateMany).toHaveBeenNthCalledWith(2, {
      where: { userId: 'user-1', familyId: 'family-1', revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
  });

  it('does not create a replacement when the rotation claim loses a race', async () => {
    prisma.refreshSession.updateMany
      .mockResolvedValueOnce({ count: 0 })
      .mockResolvedValueOnce({ count: 1 });

    await expect(service.refresh('r'.repeat(64))).rejects.toBeInstanceOf(UnauthorizedException);
    expect(prisma.refreshSession.create).not.toHaveBeenCalled();
  });

  it('rolls back a claimed token if replacement creation fails', async () => {
    prisma.refreshSession.create.mockRejectedValue(new Error('database unavailable'));

    await expect(service.refresh('r'.repeat(64))).rejects.toThrow('database unavailable');
    expect(prisma.$transaction).toHaveBeenCalledTimes(1);
    // The transaction must not run a family-revocation query after a DB failure.
    expect(prisma.refreshSession.updateMany).toHaveBeenCalledTimes(1);
  });

  it('stores only a SHA-256 digest of the opaque refresh token', async () => {
    const raw = 'r'.repeat(64);
    const result = await service.refresh(raw);
    const created = prisma.refreshSession.create.mock.calls[0][0].data;

    expect(created.tokenHash).not.toBe(raw);
    expect(created.tokenHash).toMatch(/^[a-f0-9]{64}$/);
    expect(result.refreshToken).not.toBe(created.tokenHash);
  });

  it('revokes all active refresh tokens in the presented token family on logout', async () => {
    prisma.refreshSession.findUnique.mockResolvedValue({ userId: 'user-1', familyId: 'family-1' });

    await expect(service.logout('r'.repeat(64))).resolves.toEqual({ revoked: true });
    expect(prisma.$transaction).toHaveBeenCalledTimes(1);
    expect(transactionClient.$queryRaw).toHaveBeenCalled();
    expect(transactionClient.$queryRaw.mock.invocationCallOrder[0])
      .toBeLessThan(prisma.refreshSession.updateMany.mock.invocationCallOrder[0]);
    expect(prisma.refreshSession.updateMany).toHaveBeenCalledWith({
      where: { userId: 'user-1', familyId: 'family-1', revokedAt: null },
      data: { revokedAt: expect.any(Date) },
    });
  });

  it('keeps logout idempotent when the refresh token is unknown', async () => {
    prisma.refreshSession.findUnique.mockResolvedValue(null);

    await expect(service.logout('r'.repeat(64))).resolves.toEqual({ revoked: true });
    expect(prisma.refreshSession.updateMany).not.toHaveBeenCalled();
  });
});
