import { UsersService } from './users.service';

describe('UsersService', () => {
  let prisma: any;
  let service: UsersService;

  beforeEach(() => {
    prisma = { user: { findMany: jest.fn().mockResolvedValue([]), findUnique: jest.fn(), update: jest.fn() },
      membership: { findMany: jest.fn().mockResolvedValue([]) },
      message: { findMany: jest.fn().mockResolvedValue([]) },
      attachment: { findMany: jest.fn().mockResolvedValue([]) },
      clientInstallation: { findMany: jest.fn().mockResolvedValue([]) },
      device: { findMany: jest.fn().mockResolvedValue([]) },
      userBlock: { upsert: jest.fn(), deleteMany: jest.fn().mockResolvedValue({ count: 0 }), findMany: jest.fn().mockResolvedValue([]) },
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'me' }, { id: 'alice-id' }]),
      $transaction: jest.fn(async (callback: (tx: any) => unknown) => callback(prisma)) };
    service = new UsersService(prisma, { refreshUserPresence: jest.fn().mockResolvedValue(undefined) } as any);
  });

  it('exports readable MVP content and retains legacy payloads without authentication secrets', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'me', username: 'sahil', displayName: 'Sahil', email: null, phone: null, avatarKey: null, readReceiptsEnabled: true, showOnlineStatus: true, createdAt: new Date(0), updatedAt: new Date(0) });
    prisma.membership.findMany.mockResolvedValue([{ id: 'membership-1', conversationId: 'conversation-1', joinedAt: new Date('2026-12-01T00:00:00.000Z'), leftAt: null, pinnedAt: new Date(1), conversation: { id: 'conversation-1' } }]);
    prisma.attachment.findMany.mockResolvedValue([{ id: 'file-1', conversationId: 'conversation-1', uploaderId: 'me', sizeBytes: 1024n, state: 'READY', createdAt: new Date(2) }]);
    prisma.message.findMany.mockResolvedValue([
      { id: 'newest', createdAt: new Date('2026-12-06T10:00:00.000Z'), ciphertext: Buffer.alloc(0), content: 'Hello from Chat', protocolVersion: 0, receipts: [], reactions: [] },
      { id: 'older', createdAt: new Date('2026-12-05T10:00:00.000Z'), ciphertext: Buffer.from('older-ciphertext'), content: null, protocolVersion: 1, receipts: [], reactions: [] },
      { id: 'deleted-legacy', createdAt: new Date('2026-12-04T10:00:00.000Z'), deletedAt: new Date('2026-12-04T11:00:00.000Z'), ciphertext: Buffer.from('deleted-legacy-payload'), content: null, protocolVersion: 1, receipts: [], reactions: [] },
    ]);
    const result = await service.exportMyData('me');
    expect(prisma.$transaction).toHaveBeenCalledWith(expect.any(Function), {
      isolationLevel: 'RepeatableRead', maxWait: 5000, timeout: 15000,
    });
    expect(result.account).not.toHaveProperty('passwordHash');
    expect(result.memberships[0].pinnedAt).toEqual(new Date(1));
    expect(result).not.toHaveProperty('refreshSessions');
    expect(result.messages.map((message: any) => message.id)).toEqual(['deleted-legacy', 'older', 'newest']);
    expect(result.formatVersion).toBe(3);
    expect(result.attachments).toEqual([{ id: 'file-1', conversationId: 'conversation-1', uploaderId: 'me', sizeBytes: 1024, state: 'READY', createdAt: new Date(2) }]);
    expect(result.limits.attachmentsIncluded).toBe(1);
    expect(result.attachments[0]).not.toHaveProperty('objectKey');
    expect(result.messages[2].content).toBe('Hello from Chat');
    expect(result.messages[1].legacyPayloadBase64).toBe(Buffer.from('older-ciphertext').toString('base64'));
    expect(result.messages[0].content).toBe('');
    expect(result.messages[0]).not.toHaveProperty('legacyPayloadBase64');
    expect(result.messages[0]).not.toHaveProperty('ciphertext');
    expect(result.messages[2]).not.toHaveProperty('ciphertext');
    expect(result.limits).toEqual({ messagesIncluded: 3, messageLimit: 10000, messagesTruncated: false, attachmentsIncluded: 1, attachmentLimit: 10000, attachmentsTruncated: false });
    expect(prisma.message.findMany).toHaveBeenCalledWith(expect.objectContaining({
      orderBy: [{ createdAt: 'desc' }, { id: 'desc' }], take: 10001,
      where: { OR: [{ conversationId: 'conversation-1', createdAt: { gte: new Date('2026-12-01T00:00:00.000Z') } }] },
    }));
  });

  it('rejects export when the authenticated account no longer exists', async () => {
    prisma.user.findUnique.mockResolvedValue(null);
    await expect(service.exportMyData('missing')).rejects.toThrow('Account not found.');
    expect(prisma.message.findMany).not.toHaveBeenCalled();
  });

  it("updates the authenticated user's display name and returns only public profile fields", async () => {
    prisma.user.update.mockResolvedValue({ id: 'me', username: 'sahil', displayName: 'Sahil Sangwan', avatarKey: null });
    await expect(service.updateProfile('me', '  Sahil Sangwan  ')).resolves.toEqual({ user: { id: 'me', username: 'sahil', displayName: 'Sahil Sangwan', avatarKey: null } });
    expect(prisma.user.update).toHaveBeenCalledWith({ where: { id: 'me' }, data: { displayName: 'Sahil Sangwan' }, select: { id: true, username: true, displayName: true, avatarKey: true } });
  });

  it('updates the authenticated user read receipt privacy preference', async () => {
    prisma.user.update.mockResolvedValue({ id: 'me', readReceiptsEnabled: false, showOnlineStatus: false });

    await expect(service.updatePrivacySettings('me', false, false)).resolves.toEqual({
      settings: { readReceiptsEnabled: false, showOnlineStatus: false },
    });
    expect(prisma.user.update).toHaveBeenCalledWith({
      where: { id: 'me' },
      data: { readReceiptsEnabled: false, showOnlineStatus: false },
      select: { id: true, readReceiptsEnabled: true, showOnlineStatus: true },
    });
  });

  it('refreshes presence immediately when online visibility changes', async () => {
    const realtime = (service as any).realtime;
    prisma.user.update.mockResolvedValue({ id: 'me', readReceiptsEnabled: true, showOnlineStatus: false });
    await service.updatePrivacySettings('me', true, false);
    expect(realtime.refreshUserPresence).toHaveBeenCalledWith('me');
  });

  it('rejects an empty display name without writing', async () => {
    await expect(service.updateProfile('me', '   ')).rejects.toThrow('Display name must contain 1 to 80 characters.');
    expect(prisma.user.update).not.toHaveBeenCalled();
  });

  it('returns no results for a query shorter than three characters', async () => {
    await expect(service.search('me', ' ab ')).resolves.toEqual({ users: [] });
    expect(prisma.user.findMany).not.toHaveBeenCalled();
  });

  it('rejects oversized or non-string user searches before database access', async () => {
    await expect(service.search('me', 'a'.repeat(33))).rejects.toThrow('Search query must contain at most 32 characters.');
    await expect(service.search('me', null as any)).rejects.toThrow('Search query must contain at most 32 characters.');
    await expect(service.search('me', 42 as any)).rejects.toThrow('Search query must contain at most 32 characters.');
    expect(prisma.user.findMany).not.toHaveBeenCalled();
  });

  it('searches username prefixes and display names without exposing private fields', async () => {
    prisma.user.findMany.mockResolvedValue([{
      id: 'other-user',
      username: 'alice',
      displayName: 'Alice Example',
      avatarKey: null,
    }]);

    await expect(service.search('current-user', 'Ali')).resolves.toEqual({
      users: [{
        id: 'other-user',
        username: 'alice',
        displayName: 'Alice Example',
        avatarKey: null,
      }],
    });
    expect(prisma.user.findMany).toHaveBeenCalledWith({
      where: {
        id: { not: 'current-user' },
        blocksMade: { none: { blockedId: 'current-user' } },
        blocksReceived: { none: { blockerId: 'current-user' } },
        OR: [
          { username: { startsWith: 'ali' } },
          { displayName: { contains: 'Ali', mode: 'insensitive' } },
        ],
      },
      orderBy: [{ username: 'asc' }],
      take: 20,
      select: { id: true, username: true, displayName: true, avatarKey: true },
    });
  });

  it('creates an idempotent block and lists only the blocked user public profile', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'alice-id', username: 'alice' });
    await expect(service.block('me', ' Alice ')).resolves.toEqual({ blocked: true, user: { id: 'alice-id', username: 'alice' } });
    expect(prisma.$transaction).toHaveBeenCalledTimes(1);
    expect(prisma.userBlock.upsert).toHaveBeenCalledWith({
      where: { blockerId_blockedId: { blockerId: 'me', blockedId: 'alice-id' } },
      create: { blockerId: 'me', blockedId: 'alice-id' }, update: {},
    });
    expect((service as any).realtime.refreshUserPresence).toHaveBeenCalledWith('alice-id');
    prisma.userBlock.findMany.mockResolvedValue([{ createdAt: new Date(0), blocked: { id: 'alice-id', username: 'alice', displayName: 'Alice', avatarKey: null } }]);
    await expect(service.listBlocked('me')).resolves.toEqual({ users: [{ id: 'alice-id', username: 'alice', displayName: 'Alice', avatarKey: null, blockedAt: new Date(0) }] });
  });

  it('rejects malformed block and unblock usernames before database access', async () => {
    for (const username of ['ab', 'bad username', 'name!', 'a'.repeat(33), '   ', null, 42] as any[]) {
      await expect(service.block('me', username)).rejects.toThrow('Username must contain 3 to 32 letters, numbers, or underscores.');
      await expect(service.unblock('me', username)).rejects.toThrow('Username must contain 3 to 32 letters, numbers, or underscores.');
    }
    expect(prisma.user.findUnique).not.toHaveBeenCalled();
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('normalizes valid mixed-case usernames consistently for block and unblock', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'alice-id', username: 'alice' });
    await service.block('me', '  ALICE_1  ');
    expect(prisma.user.findUnique).toHaveBeenLastCalledWith({
      where: { username: 'alice_1' }, select: { id: true, username: true },
    });
    await service.unblock('me', '  ALICE_1  ');
    expect(prisma.user.findUnique).toHaveBeenLastCalledWith({
      where: { username: 'alice_1' }, select: { id: true, username: true },
    });
  });

  it('rejects self-blocking and unknown users', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'me', username: 'me_user' });
    await expect(service.block('me', 'me_user')).rejects.toThrow('You cannot block yourself.');
    prisma.user.findUnique.mockResolvedValue(null);
    await expect(service.block('me', 'missing')).rejects.toThrow('User not found.');
    expect(prisma.userBlock.upsert).not.toHaveBeenCalled();
  });

  it('serializes unblock with direct sends and remains idempotent', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'alice-id', username: 'alice' });
    prisma.userBlock.deleteMany.mockResolvedValueOnce({ count: 1 }).mockResolvedValueOnce({ count: 0 });
    const transactions = [0, 1].map(() => ({
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'me' }, { id: 'alice-id' }]),
      userBlock: { deleteMany: prisma.userBlock.deleteMany },
    }));
    prisma.$transaction
      .mockImplementationOnce(async (callback: (tx: any) => unknown) => callback(transactions[0]))
      .mockImplementationOnce(async (callback: (tx: any) => unknown) => callback(transactions[1]));

    await expect(service.unblock('me', 'ALICE')).resolves.toEqual({ unblocked: true, username: 'alice' });
    await expect(service.unblock('me', 'alice')).resolves.toEqual({ unblocked: false, username: 'alice' });

    expect(prisma.$transaction).toHaveBeenCalledTimes(2);
    expect(prisma.userBlock.deleteMany).toHaveBeenNthCalledWith(1, { where: { blockerId: 'me', blockedId: 'alice-id' } });
    expect(prisma.userBlock.deleteMany).toHaveBeenNthCalledWith(2, { where: { blockerId: 'me', blockedId: 'alice-id' } });
    for (const tx of transactions) {
      expect(tx.$queryRaw).toHaveBeenCalled();
      expect(tx.$queryRaw.mock.invocationCallOrder[0])
        .toBeLessThan(prisma.userBlock.deleteMany.mock.invocationCallOrder[transactions.indexOf(tx)]);
    }
    expect((service as any).realtime.refreshUserPresence).toHaveBeenCalledTimes(1);
    expect((service as any).realtime.refreshUserPresence).toHaveBeenCalledWith('alice-id');
  });

  it('limits results to twenty users', async () => {
    await service.search('me', 'alice');
    expect(prisma.user.findMany.mock.calls[0][0].take).toBe(20);
  });

  it('limits exports to the time windows when the account was a conversation member', async () => {
    const joinedAt = new Date('2026-12-01T00:00:00.000Z');
    const leftAt = new Date('2026-12-10T00:00:00.000Z');
    prisma.user.findUnique.mockResolvedValue({ id: 'me' });
    prisma.membership.findMany.mockResolvedValue([{
      id: 'old-membership', conversationId: 'conversation-1', joinedAt, leftAt,
      conversation: { id: 'conversation-1' },
    }]);

    await service.exportMyData('me');
    expect(prisma.$transaction).toHaveBeenCalledWith(expect.any(Function), {
      isolationLevel: 'RepeatableRead', maxWait: 5000, timeout: 15000,
    });

    const expectedWindow = {
      conversationId: 'conversation-1',
      createdAt: { gte: joinedAt, lt: leftAt },
    };
    expect(prisma.message.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: { OR: [expectedWindow] },
    }));
    expect(prisma.attachment.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: { AND: [{ OR: [expectedWindow] }, { OR: [
        { state: 'READY' }, { state: 'PENDING', expiresAt: { gt: expect.any(Date) } },
      ] }] },
    }));
  });

});
