import { BadRequestException, ForbiddenException, NotFoundException } from '@nestjs/common';
import { MessagesService } from './messages.service';

describe('MessagesService', () => {
  const userId = 'user-1';
  const conversationId = 'conversation-1';
  const deviceId = 'device-1';
  let prisma: any;
  let service: MessagesService;

  beforeEach(() => {
    prisma = {
      membership: { findFirst: jest.fn().mockResolvedValue({
        id: 'membership-1', userId: 'peer-1', role: 'MEMBER', conversation: { type: 'DIRECT' },
      }) },
      userBlock: { findFirst: jest.fn().mockResolvedValue(null) },
      user: { findUnique: jest.fn().mockResolvedValue({ readReceiptsEnabled: true }) },
      message: { create: jest.fn(), findUnique: jest.fn().mockResolvedValue(null), findFirst: jest.fn().mockResolvedValue({ id: 'message-1', senderId: 'peer-1', createdAt: new Date() }), findMany: jest.fn(), updateMany: jest.fn() },
      reaction: { upsert: jest.fn(), deleteMany: jest.fn() },
      messageReceipt: { findUnique: jest.fn().mockResolvedValue(null), upsert: jest.fn(), deleteMany: jest.fn().mockResolvedValue({ count: 0 }) },
      outboxEvent: { create: jest.fn().mockResolvedValue({}) },
      device: { findFirst: jest.fn().mockResolvedValue({ id: deviceId }) },
      attachment: { findFirst: jest.fn().mockResolvedValue({ id: '00000000-0000-4000-8000-000000000099', sizeBytes: 1234n }) },
      conversation: { update: jest.fn().mockResolvedValue({}) },
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'message-1' }]),
      $executeRaw: jest.fn().mockResolvedValue(1),
      $transaction: jest.fn(),
    };
    prisma.$transaction.mockImplementation((callback: (transaction: any) => unknown) => callback(prisma));
    service = new MessagesService(prisma);
  });

  it('stores a plain text message and emits a realtime outbox event', async () => {
    const saved = { id: 'message-1', conversationId, senderId: userId, kind: 'TEXT', createdAt: new Date() };
    prisma.message.create.mockResolvedValue(saved);
    const result = await service.send(userId, conversationId, {
      clientMessageId: 'client-message-123', kind: 'TEXT', content: 'Hello there',
    });
    expect(result).toMatchObject({ duplicate: false, message: { id: 'message-1', content: 'Hello there' } });
    expect(prisma.message.create).toHaveBeenCalledWith(expect.objectContaining({
      data: expect.objectContaining({ ciphertext: Buffer.alloc(0), content: 'Hello there', protocolVersion: 0 }),
    }));
    expect(prisma.outboxEvent.create).toHaveBeenCalledWith(expect.objectContaining({
      data: expect.objectContaining({ eventType: 'message:new', payload: expect.objectContaining({ content: 'Hello there' }) }),
    }));
  });

  it('stores a file message only after its upload is ready', async () => {
    const attachmentId = '00000000-0000-4000-8000-000000000099';
    const content = JSON.stringify({ attachmentId, name: 'notes.pdf', sizeBytes: 1234 });
    prisma.message.create.mockResolvedValue({
      id: 'file-message', conversationId, senderId: userId, kind: 'FILE', createdAt: new Date(),
    });
    const result = await service.send(userId, conversationId, {
      clientMessageId: 'file-message-123', kind: 'FILE', content,
    });
    expect(prisma.$queryRaw).toHaveBeenCalled();
    expect(prisma.attachment.findFirst).toHaveBeenCalledWith({
      where: { id: attachmentId, conversationId, uploaderId: userId, state: 'READY' },
      select: { id: true, sizeBytes: true },
    });
    expect(result).toMatchObject({ duplicate: false, message: { kind: 'FILE', content } });
  });

  it('rejects malformed file attachment metadata', async () => {
    await expect(service.send(userId, conversationId, {
      clientMessageId: 'file-message-123', kind: 'FILE',
      content: JSON.stringify({ attachmentId: 'not-a-uuid', name: 'notes.pdf', sizeBytes: 1234 }),
    })).rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it.each([
    ['path separators in filenames', { attachmentId: '00000000-0000-4000-8000-000000000099', name: '../notes.pdf', sizeBytes: 1234 }],
    ['control characters in filenames', { attachmentId: '00000000-0000-4000-8000-000000000099', name: 'notes\n.pdf', sizeBytes: 1234 }],
    ['unknown metadata fields', { attachmentId: '00000000-0000-4000-8000-000000000099', name: 'notes.pdf', sizeBytes: 1234, downloadUrl: 'https://untrusted.example' }],
    ['non-string captions', { attachmentId: '00000000-0000-4000-8000-000000000099', name: 'notes.pdf', sizeBytes: 1234, caption: { html: '<script>' } }],
  ])('rejects %s', async (_label, metadata) => {
    await expect(service.send(userId, conversationId, {
      clientMessageId: 'file-message-123', kind: 'FILE', content: JSON.stringify(metadata),
    })).rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('rejects empty message content before database access', async () => {
    await expect(service.send(userId, conversationId, {
      clientMessageId: 'client-message-123', kind: 'TEXT', content: '   ',
    })).rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.membership.findFirst).not.toHaveBeenCalled();
  });

  it('rejects messages from users outside a conversation', async () => {
    prisma.membership.findFirst.mockResolvedValue(null);
    await expect(service.send(userId, conversationId, {
      clientMessageId: 'client-message-123', kind: 'TEXT', content: 'Hello',
    })).rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.message.create).not.toHaveBeenCalled();
  });

  it('rejects direct messages when either participant has blocked the other', async () => {
    prisma.userBlock.findFirst.mockResolvedValue({ id: 'block-1' });
    await expect(service.send(userId, conversationId, {
      clientMessageId: 'client-message-123', kind: 'TEXT', content: 'Hello',
    })).rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.message.create).not.toHaveBeenCalled();
  });

  it('serializes direct message authorization with a concurrent block', async () => {
    prisma.userBlock.findFirst
      .mockResolvedValueOnce(null)
      .mockResolvedValueOnce({ id: 'block-created-before-send-lock' });

    await expect(service.send(userId, conversationId, {
      clientMessageId: 'client-message-456', kind: 'TEXT', content: 'Hello',
    })).rejects.toBeInstanceOf(ForbiddenException);

    // One lock is the membership row; the next locks both accounts in a
    // deterministic order before the transactional block recheck.
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(2);
    expect(prisma.message.create).not.toHaveBeenCalled();
  });

  it('rejects new reactions in a direct conversation after either participant blocks the other', async () => {
    prisma.userBlock.findFirst.mockResolvedValue({ id: 'block-1' });

    await expect(service.setReaction(userId, conversationId, 'message-1', { emoji: '👍' } as any))
      .rejects.toBeInstanceOf(ForbiddenException);

    expect(prisma.message.findFirst).not.toHaveBeenCalled();
    expect(prisma.reaction.upsert).not.toHaveBeenCalled();
    expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
  });

  it('rejects new delivery and read receipts in a blocked direct conversation', async () => {
    prisma.userBlock.findFirst.mockResolvedValue({ id: 'block-1' });

    await expect(service.recordReceipt(userId, conversationId, 'message-1', 'read'))
      .rejects.toBeInstanceOf(ForbiddenException);

    expect(prisma.message.findFirst).not.toHaveBeenCalled();
    expect(prisma.messageReceipt.upsert).not.toHaveBeenCalled();
    expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
  });

  it('rechecks a direct-chat block inside the reaction transaction', async () => {
    prisma.userBlock.findFirst
      .mockResolvedValueOnce(null)
      .mockResolvedValueOnce({ id: 'block-created-during-reaction' });

    await expect(service.setReaction(userId, conversationId, 'message-1', { emoji: '👍' } as any))
      .rejects.toBeInstanceOf(ForbiddenException);

    expect(prisma.reaction.upsert).not.toHaveBeenCalled();
    expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
  });

  it('rechecks membership inside the reaction transaction', async () => {
    prisma.$queryRaw.mockResolvedValueOnce([]);

    await expect(service.setReaction(userId, conversationId, 'message-1', { emoji: '👍' } as any))
      .rejects.toBeInstanceOf(ForbiddenException);

    expect(prisma.reaction.upsert).not.toHaveBeenCalled();
  });

  it('advances the private unread cursor when a message is read', async () => {
    const createdAt = new Date('2026-12-25T10:00:00.000Z');
    prisma.message.findFirst.mockResolvedValue({ id: 'message-1', senderId: 'peer-1', createdAt });
    prisma.messageReceipt.upsert.mockResolvedValue({
      messageId: 'message-1', userId, deliveredAt: createdAt, readAt: createdAt,
    });

    await service.recordReceipt(userId, conversationId, 'message-1', 'read');

    expect(prisma.$executeRaw).toHaveBeenCalled();
    expect(prisma.messageReceipt.upsert).toHaveBeenCalled();
  });

  it('keeps private unread tracking when peer-visible read receipts are disabled', async () => {
    const createdAt = new Date('2026-12-25T10:00:00.000Z');
    prisma.message.findFirst.mockResolvedValue({ id: 'message-1', senderId: 'peer-1', createdAt });
    prisma.user.findUnique.mockResolvedValue({ readReceiptsEnabled: false });
    prisma.messageReceipt.upsert.mockResolvedValue({
      messageId: 'message-1', userId, deliveredAt: createdAt, readAt: null,
    });

    await service.recordReceipt(userId, conversationId, 'message-1', 'read');

    expect(prisma.$executeRaw).toHaveBeenCalled();
    expect(prisma.messageReceipt.upsert).toHaveBeenCalledWith(expect.objectContaining({
      create: expect.not.objectContaining({ readAt: expect.anything() }),
    }));
  });

  it('rechecks a direct-chat block inside the receipt transaction', async () => {
    prisma.userBlock.findFirst
      .mockResolvedValueOnce(null)
      .mockResolvedValueOnce({ id: 'block-created-during-receipt' });

    await expect(service.recordReceipt(userId, conversationId, 'message-1', 'read'))
      .rejects.toBeInstanceOf(ForbiddenException);

    expect(prisma.messageReceipt.upsert).not.toHaveBeenCalled();
    expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
  });

  it('does not return history when membership ends before the read lock is acquired', async () => {
    prisma.$queryRaw.mockResolvedValueOnce([]);
    await expect(service.list(userId, conversationId)).rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.message.findMany).not.toHaveBeenCalled();
    expect(prisma.$executeRaw).not.toHaveBeenCalled();
  });

  it('does not return pinned messages after membership ends', async () => {
    prisma.$queryRaw.mockResolvedValueOnce([]);
    await expect(service.listPinned(userId, conversationId)).rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.message.findMany).not.toHaveBeenCalled();
  });

  it('does not search messages after membership ends', async () => {
    prisma.$queryRaw.mockResolvedValueOnce([]);
    await expect(service.searchMessages(userId, conversationId, 'hello'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.message.findMany).not.toHaveBeenCalled();
  });

  it('advances the private read cursor when loading the latest visible page', async () => {
    const createdAt = new Date('2026-12-25T10:00:00.000Z');
    prisma.message.findMany.mockResolvedValue([
      { id: 'message-1', senderId: userId, kind: 'TEXT', ciphertext: Buffer.alloc(0),
        content: 'Sent by me', protocolVersion: 0, createdAt, deletedAt: null,
        receipts: [], reactions: [], pinnedAt: null, pinnedById: null },
    ]);

    await service.list(userId, conversationId);

    expect(prisma.$executeRaw).toHaveBeenCalled();
  });

  describe('deleteMessage', () => {
    it('allows only the author to delete a message', async () => {
      prisma.message.findFirst.mockResolvedValue({
        id: 'message-1', senderId: 'another-user', deletedAt: null,
      });
      await expect(service.deleteMessage(userId, conversationId, 'message-1'))
        .rejects.toBeInstanceOf(ForbiddenException);
      expect(prisma.$transaction).not.toHaveBeenCalled();
    });

    it('returns not found for a message outside the conversation', async () => {
      prisma.message.findFirst.mockResolvedValue(null);
      await expect(service.deleteMessage(userId, conversationId, 'missing'))
        .rejects.toBeInstanceOf(NotFoundException);
      expect(prisma.$transaction).not.toHaveBeenCalled();
    });

    it('clears stored ciphertext and writes a realtime tombstone atomically', async () => {
      prisma.message.findFirst.mockResolvedValue({
        id: 'message-1', senderId: userId, deletedAt: null,
      });
      const tx = {
        $queryRaw: jest.fn()
          .mockResolvedValueOnce([{ id: 'membership-1' }])
          .mockResolvedValueOnce([{ id: 'message-1' }]),
        message: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
        messageReceipt: { deleteMany: jest.fn().mockResolvedValue({ count: 2 }) },
        reaction: { deleteMany: jest.fn().mockResolvedValue({ count: 3 }) },
        outboxEvent: { create: jest.fn().mockResolvedValue({}) },
      };
      prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

      const result = await service.deleteMessage(userId, conversationId, 'message-1');

      expect(result).toEqual({
        deleted: true, messageId: 'message-1', deletedAt: expect.any(Date),
      });
      expect(tx.message.updateMany).toHaveBeenCalledWith({
        where: { id: 'message-1', conversationId, senderId: userId, deletedAt: null },
        data: { deletedAt: expect.any(Date), ciphertext: Buffer.alloc(0), content: null, pinnedAt: null, pinnedById: null },
      });
      expect(tx.messageReceipt.deleteMany).toHaveBeenCalledWith({
        where: { messageId: 'message-1' },
      });
      expect(tx.reaction.deleteMany).toHaveBeenCalledWith({
        where: { messageId: 'message-1' },
      });
      expect(tx.outboxEvent.create).toHaveBeenCalledWith(expect.objectContaining({
        data: expect.objectContaining({
          eventType: 'message:deleted',
          aggregateId: conversationId,
          payload: expect.objectContaining({ id: 'message-1', conversationId, senderId: userId }),
        }),
      }));
    });


    it('rechecks active membership under lock before deleting', async () => {
      prisma.message.findFirst.mockResolvedValue({
        id: 'message-1', senderId: userId, deletedAt: null,
      });
      const tx = {
        $queryRaw: jest.fn().mockResolvedValueOnce([]),
        message: { updateMany: jest.fn() },
        messageReceipt: { deleteMany: jest.fn() },
        reaction: { deleteMany: jest.fn() },
        outboxEvent: { create: jest.fn() },
      };
      prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));

      await expect(service.deleteMessage(userId, conversationId, 'message-1'))
        .rejects.toBeInstanceOf(ForbiddenException);
      expect(tx.$queryRaw).toHaveBeenCalledTimes(1);
      expect(tx.message.updateMany).not.toHaveBeenCalled();
      expect(tx.outboxEvent.create).not.toHaveBeenCalled();
    });

    it('does not tombstone a message if its locked row is already gone or deleted', async () => {
      prisma.message.findFirst.mockResolvedValue({
        id: 'message-1', senderId: userId, deletedAt: null,
      });
      const tx = {
        $queryRaw: jest.fn()
          .mockResolvedValueOnce([{ id: 'membership-1' }])
          .mockResolvedValueOnce([]),
        message: { updateMany: jest.fn() },
        messageReceipt: { deleteMany: jest.fn() },
        reaction: { deleteMany: jest.fn() },
        outboxEvent: { create: jest.fn() },
      };
      prisma.$transaction.mockImplementation((callback: (transaction: typeof tx) => unknown) => callback(tx));
      prisma.message.findUnique.mockResolvedValue({ deletedAt: new Date('2026-12-25T00:00:00.000Z') });

      await expect(service.deleteMessage(userId, conversationId, 'message-1'))
        .resolves.toMatchObject({ deleted: true });
      expect(tx.message.updateMany).not.toHaveBeenCalled();
      expect(tx.outboxEvent.create).not.toHaveBeenCalled();
    });

    it('makes repeated deletion idempotent without publishing another event', async () => {
      const deletedAt = new Date('2026-12-02T10:00:00.000Z');
      prisma.message.findFirst.mockResolvedValue({
        id: 'message-1', senderId: userId, deletedAt,
      });

      await expect(service.deleteMessage(userId, conversationId, 'message-1'))
        .resolves.toEqual({ deleted: true, messageId: 'message-1', deletedAt });
      expect(prisma.$transaction).not.toHaveBeenCalled();
    });
  });

  describe('message reactions', () => {
    it('upserts one reaction per account and emits an outbox event', async () => {
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1' });
      const reaction = { id: 'reaction-1', messageId: 'message-1', userId, emoji: '👍', createdAt: new Date() };
      prisma.reaction.upsert.mockResolvedValue(reaction);
      await expect(service.setReaction(userId, conversationId, 'message-1', { emoji: '👍' })).resolves.toEqual({ reaction });
      expect(prisma.reaction.upsert).toHaveBeenCalledWith(expect.objectContaining({
        where: { messageId_userId: { messageId: 'message-1', userId } },
        create: { messageId: 'message-1', userId, emoji: '👍' }, update: { emoji: '👍' },
      }));
      expect(prisma.outboxEvent.create).toHaveBeenCalledWith(expect.objectContaining({
        data: expect.objectContaining({ eventType: 'message:reaction', aggregateId: conversationId, payload: expect.objectContaining({ action: 'added', emoji: '👍' }) }),
      }));
    });
    it('does not recreate a reaction if message deletion wins the row lock', async () => {
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1' });
      prisma.$queryRaw
        .mockResolvedValueOnce([{ id: 'membership-1' }])
        .mockResolvedValueOnce([{ id: 'peer-1' }])
        .mockResolvedValueOnce([]);
      await expect(service.setReaction(userId, conversationId, 'message-1', { emoji: '👍' }))
        .rejects.toBeInstanceOf(NotFoundException);
      expect(prisma.$queryRaw).toHaveBeenCalledTimes(3);
      expect(prisma.reaction.upsert).not.toHaveBeenCalled();
      expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
    });
    it('rejects reactions to missing or deleted messages', async () => {
      prisma.message.findFirst.mockResolvedValue(null);
      await expect(service.setReaction(userId, conversationId, 'missing', { emoji: '❤️' })).rejects.toBeInstanceOf(NotFoundException);
      expect(prisma.reaction.upsert).not.toHaveBeenCalled();
    });
    it('removes the current account reaction and publishes the change', async () => {
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1' });
      prisma.reaction.deleteMany.mockResolvedValue({ count: 1 });
      await expect(service.removeReaction(userId, conversationId, 'message-1')).resolves.toEqual({ removed: true });
      expect(prisma.reaction.deleteMany).toHaveBeenCalledWith({ where: { messageId: 'message-1', userId } });
      expect(prisma.outboxEvent.create).toHaveBeenCalledWith(expect.objectContaining({
        data: expect.objectContaining({ eventType: 'message:reaction', payload: expect.objectContaining({ action: 'removed' }) }),
      }));
    });
    it('does not publish when no reaction existed', async () => {
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1' });
      prisma.reaction.deleteMany.mockResolvedValue({ count: 0 });
      await expect(service.removeReaction(userId, conversationId, 'message-1')).resolves.toEqual({ removed: false });
      expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
    });
  });

  describe('message pinning', () => {
    it('allows direct-conversation members to pin and emits a transactional outbox event', async () => {
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', pinnedAt: null, pinnedById: null });
      prisma.message.updateMany.mockResolvedValue({ count: 1 });
      const result = await service.setPinned(userId, conversationId, 'message-1', true);
      expect(result).toMatchObject({ pinned: true, messageId: 'message-1', pinnedAt: expect.any(Date), pinnedById: userId });
      expect(prisma.message.updateMany).toHaveBeenCalledWith(expect.objectContaining({
        where: { id: 'message-1', conversationId, deletedAt: null, pinnedAt: null },
        data: { pinnedAt: expect.any(Date), pinnedById: userId },
      }));
      expect(prisma.outboxEvent.create).toHaveBeenCalledWith(expect.objectContaining({
        data: expect.objectContaining({ eventType: 'message:pinned', aggregateId: conversationId,
          payload: expect.objectContaining({ messageId: 'message-1', pinned: true, pinnedById: userId }) }),
      }));
    });
    it('restricts group pinning to owners and admins', async () => {
      prisma.membership.findFirst.mockResolvedValue({ id: 'membership-1', role: 'MEMBER', conversation: { type: 'GROUP' } });
      await expect(service.setPinned(userId, conversationId, 'message-1', true)).rejects.toBeInstanceOf(ForbiddenException);
      expect(prisma.message.findFirst).not.toHaveBeenCalled();
    });
    it('allows group admins to unpin and rejects missing or deleted messages', async () => {
      prisma.membership.findFirst.mockResolvedValue({ id: 'membership-1', role: 'ADMIN', conversation: { type: 'GROUP' } });
      prisma.$queryRaw.mockResolvedValueOnce([{ id: 'membership-1', role: 'ADMIN' }]).mockResolvedValueOnce([{ id: 'message-1' }]);
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', pinnedAt: new Date(), pinnedById: userId });
      prisma.message.updateMany.mockResolvedValue({ count: 1 });
      await expect(service.setPinned(userId, conversationId, 'message-1', false)).resolves.toEqual({
        pinned: false, messageId: 'message-1', pinnedAt: null, pinnedById: null,
      });
      prisma.message.findFirst.mockResolvedValue(null);
      await expect(service.setPinned(userId, conversationId, 'missing', true)).rejects.toBeInstanceOf(NotFoundException);
    });
    it('revalidates active membership under lock before pinning', async () => {
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', pinnedAt: null, pinnedById: null });
      prisma.$queryRaw.mockResolvedValueOnce([]);

      await expect(service.setPinned(userId, conversationId, 'message-1', true))
        .rejects.toBeInstanceOf(ForbiddenException);

      expect(prisma.message.updateMany).not.toHaveBeenCalled();
      expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
    });
    it('revalidates group manager role under lock before pinning', async () => {
      prisma.membership.findFirst.mockResolvedValue({ id: 'membership-1', role: 'ADMIN', conversation: { type: 'GROUP' } });
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', pinnedAt: null, pinnedById: null });
      prisma.$queryRaw.mockResolvedValueOnce([{ id: 'membership-1', role: 'MEMBER' }]);

      await expect(service.setPinned(userId, conversationId, 'message-1', true))
        .rejects.toBeInstanceOf(ForbiddenException);

      expect(prisma.message.updateMany).not.toHaveBeenCalled();
      expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
    });
    it('does not pin a message if deletion wins the transactional row lock', async () => {
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', pinnedAt: null, pinnedById: null });
      prisma.$queryRaw
        .mockResolvedValueOnce([{ id: 'membership-1', role: 'MEMBER' }])
        .mockResolvedValueOnce([]);

      await expect(service.setPinned(userId, conversationId, 'message-1', true))
        .rejects.toBeInstanceOf(NotFoundException);

      expect(prisma.message.updateMany).not.toHaveBeenCalled();
      expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
    });
    it('keeps repeated pin operations idempotent', async () => {
      const pinnedAt = new Date();
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', pinnedAt, pinnedById: userId });
      await expect(service.setPinned(userId, conversationId, 'message-1', true)).resolves.toEqual({
        pinned: true, messageId: 'message-1', pinnedAt, pinnedById: userId,
      });
      expect(prisma.message.updateMany).not.toHaveBeenCalled();
    });
  });

  describe('listPinned', () => {
    it('requires membership and returns only active pinned message metadata', async () => {
      const pinned = [{ id: 'message-1', pinnedAt: new Date(), kind: 'TEXT' }];
      prisma.message.findMany.mockResolvedValue(pinned);
      await expect(service.listPinned(userId, conversationId)).resolves.toEqual({ messages: pinned });
      expect(prisma.message.findMany).toHaveBeenCalledWith(expect.objectContaining({
        where: { conversationId, pinnedAt: { not: null }, deletedAt: null }, take: 100,
      }));
    });
    it('rejects non-members before querying pinned messages', async () => {
      prisma.$queryRaw.mockResolvedValueOnce([]);
      await expect(service.listPinned(userId, conversationId)).rejects.toBeInstanceOf(ForbiddenException);
      expect(prisma.message.findMany).not.toHaveBeenCalled();
    });
  });

  describe('list pagination', () => {
    const makeMessage = (id: string, createdAt: Date) => ({
      id, senderId: 'sender-1', senderDeviceId: 'device-1', clientMessageId: 'client-12345',
      kind: 'TEXT', ciphertext: Buffer.alloc(0), content: 'opaque', protocolVersion: 0,
      createdAt, editedAt: null, deletedAt: null, pinnedAt: null, pinnedById: null,
      receipts: [], reactions: [],
    });

    it('uses a stable compound cursor and fetches one extra row to determine has-more', async () => {
      const cursorDate = new Date('2026-12-01T10:00:00.000Z');
      prisma.message.findFirst.mockResolvedValue({ id: 'cursor-1', createdAt: cursorDate });
      const rows = Array.from({ length: 51 }, (_, index) =>
        makeMessage('message-' + (index + 1), new Date(cursorDate.getTime() - (index + 1) * 1000)));
      prisma.message.findMany.mockResolvedValue(rows);

      const result = await service.list(userId, conversationId, 'cursor-1');

      expect(prisma.message.findMany).toHaveBeenCalledWith(expect.objectContaining({
        where: {
          conversationId,
          OR: [
            { createdAt: { lt: cursorDate } },
            { createdAt: cursorDate, id: { lt: 'cursor-1' } },
          ],
        },
        take: 51,
        orderBy: [{ createdAt: 'desc' }, { id: 'desc' }],
      }));
      expect(result.messages).toHaveLength(50);
      expect(result.messages.map((message) => message.id)).not.toContain('message-51');
      expect(result.nextCursor).toBe('message-50');
      expect(result.messages[0].content).toBe('opaque');
      expect(result.messages[0]).not.toHaveProperty('ciphertext');
    });

    it('does not display legacy version-one envelopes as plaintext', async () => {
      prisma.message.findMany.mockResolvedValue([{
        ...makeMessage('legacy-message', new Date()),
        protocolVersion: 1,
      }]);
      const result = await service.list(userId, conversationId);
      expect(result.messages[0].content).toBe('[Older encrypted message — content unavailable]');
    });

    it('uses the message ID as a deterministic tie-breaker for equal timestamps', async () => {
      const cursorDate = new Date('2026-12-01T10:00:00.000Z');
      prisma.message.findFirst.mockResolvedValue({ id: '00000000-0000-4000-8000-000000000010', createdAt: cursorDate });
      prisma.message.findMany.mockResolvedValue([]);

      await service.list(userId, conversationId, '00000000-0000-4000-8000-000000000010');

      expect(prisma.message.findMany).toHaveBeenCalledWith(expect.objectContaining({
        where: {
          conversationId,
          OR: [
            { createdAt: { lt: cursorDate } },
            { createdAt: cursorDate, id: { lt: '00000000-0000-4000-8000-000000000010' } },
          ],
        },
      }));
    });

    it('keeps deletion tombstones metadata-only even if legacy rows retain content or activity', async () => {
      const deletedAt = new Date('2026-12-01T11:00:00.000Z');
      prisma.message.findMany.mockResolvedValue([{
        ...makeMessage('message-deleted', new Date('2026-12-01T10:00:00.000Z')),
        ciphertext: Buffer.from('legacy-plaintext-or-ciphertext'),
        content: 'old content that must be hidden',
        deletedAt,
        pinnedAt: new Date('2026-12-01T10:30:00.000Z'),
        pinnedById: 'user-pin',
        receipts: [{ userId: 'reader-1', deliveredAt: new Date(), readAt: new Date() }],
        reactions: [{ id: 'reaction-1', userId: 'reader-1', emoji: '👍', createdAt: new Date() }],
      }]);

      const result = await service.list(userId, conversationId);

      expect(result.messages).toHaveLength(1);
      expect(result.messages[0]).toMatchObject({
        id: 'message-deleted',
        content: '',
        deletedAt,
        pinnedAt: null,
        pinnedById: null,
        receipts: [],
        reactions: [],
      });
    });

    it('does not advertise another page when exactly 50 messages remain', async () => {
      prisma.message.findMany.mockResolvedValue(
        Array.from({ length: 50 }, (_, index) => makeMessage('message-' + (index + 1), new Date(2026, 11, 1, 10, 0, index))),
      );

      const result = await service.list(userId, conversationId);

      expect(result.messages).toHaveLength(50);
      expect(result.nextCursor).toBeNull();
      expect(prisma.message.findFirst).not.toHaveBeenCalled();
    });

    it('rejects a cursor that does not belong to the conversation', async () => {
      prisma.message.findFirst.mockResolvedValue(null);

      await expect(service.list(userId, conversationId, 'missing-cursor'))
        .rejects.toBeInstanceOf(NotFoundException);
      expect(prisma.message.findMany).not.toHaveBeenCalled();
    });
  });

  describe('recordReceipt', () => {
    it('requires active conversation membership', async () => {
      prisma.membership.findFirst.mockResolvedValue(null);
      await expect(service.recordReceipt(userId, conversationId, 'message-1', 'read'))
        .rejects.toBeInstanceOf(ForbiddenException);
      expect(prisma.messageReceipt.upsert).not.toHaveBeenCalled();
    });

    it('does not recreate a receipt if message deletion wins the row lock', async () => {
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', senderId: 'other-user' });
      prisma.$queryRaw.mockResolvedValueOnce([{ id: 'membership-1' }])
        .mockResolvedValueOnce([{ id: 'user-1' }, { id: 'peer-1' }])
        .mockResolvedValueOnce([]);
      await expect(service.recordReceipt(userId, conversationId, 'message-1', 'delivered'))
        .rejects.toBeInstanceOf(NotFoundException);
      expect(prisma.$queryRaw).toHaveBeenCalledTimes(3);
      expect(prisma.messageReceipt.upsert).not.toHaveBeenCalled();
      expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
    });
    it('records a read receipt and never exposes message content', async () => {
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', senderId: 'other-user' });
      const receipt = {
        messageId: 'message-1',
        userId,
        deliveredAt: new Date('2026-11-30T10:00:00.000Z'),
        readAt: new Date('2026-11-30T10:00:00.000Z'),
      };
      prisma.messageReceipt.upsert.mockResolvedValue(receipt);

      const result = await service.recordReceipt(userId, conversationId, 'message-1', 'read');

      expect(result).toEqual({ receipt });
      expect(prisma.messageReceipt.upsert).toHaveBeenCalledWith(expect.objectContaining({
        where: { messageId_userId: { messageId: 'message-1', userId } },
        create: expect.objectContaining({ messageId: 'message-1', userId, readAt: expect.any(Date) }),
        update: expect.objectContaining({ deliveredAt: expect.any(Date), readAt: expect.any(Date) }),
      }));
      expect(prisma.outboxEvent.create).toHaveBeenCalledWith(expect.objectContaining({
        data: expect.objectContaining({ eventType: 'message:receipt', aggregateId: conversationId, payload: receipt }),
      }));
    });

    it('records delivery but suppresses new read timestamps when the recipient disables read receipts', async () => {
      prisma.user.findUnique.mockResolvedValue({ readReceiptsEnabled: false });
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', senderId: 'other-user' });
      prisma.messageReceipt.upsert.mockImplementation(async (args: any) => ({
        messageId: 'message-1', userId,
        deliveredAt: args.create.deliveredAt,
        readAt: args.create.readAt ?? null,
      }));

      const result = await service.recordReceipt(userId, conversationId, 'message-1', 'read');

      expect(prisma.messageReceipt.upsert).toHaveBeenCalledWith(expect.objectContaining({
        create: { messageId: 'message-1', userId, deliveredAt: expect.any(Date) },
        update: { deliveredAt: expect.any(Date) },
      }));
      expect(result.receipt.readAt).toBeNull();
      expect(prisma.outboxEvent.create).toHaveBeenCalledWith(expect.objectContaining({
        data: expect.objectContaining({ eventType: 'message:receipt' }),
      }));
    });

    it('preserves the original delivery and read timestamps on repeated receipts', async () => {
      const firstDelivered = new Date('2026-11-30T09:00:00.000Z');
      const firstRead = new Date('2026-11-30T09:05:00.000Z');
      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', senderId: 'other-user' });
      prisma.messageReceipt.findUnique.mockResolvedValue({ deliveredAt: firstDelivered, readAt: firstRead });
      prisma.messageReceipt.upsert.mockImplementation(async (args: any) => ({
        messageId: 'message-1',
        userId,
        deliveredAt: args.update.deliveredAt,
        readAt: args.update.readAt,
      }));

      await service.recordReceipt(userId, conversationId, 'message-1', 'delivered');

      expect(prisma.messageReceipt.upsert).toHaveBeenCalledWith(expect.objectContaining({
        update: { deliveredAt: firstDelivered, readAt: firstRead },
      }));
    });

    it('rejects receipts for missing or deleted messages and messages sent by the current user', async () => {
      prisma.message.findFirst.mockResolvedValue(null);
      await expect(service.recordReceipt(userId, conversationId, 'missing', 'delivered'))
        .rejects.toThrow('Message not found');

      prisma.message.findFirst.mockResolvedValue(null);
      await expect(service.recordReceipt(userId, conversationId, 'deleted-message', 'read'))
        .rejects.toThrow('Message not found');
      expect(prisma.message.findFirst).toHaveBeenLastCalledWith({
        where: { id: 'deleted-message', conversationId, deletedAt: null },
        select: { id: true, senderId: true, createdAt: true },
      });

      prisma.message.findFirst.mockResolvedValue({ id: 'message-1', senderId: userId });
      await expect(service.recordReceipt(userId, conversationId, 'message-1', 'read'))
        .rejects.toThrow('You cannot receipt your own message');
      expect(prisma.messageReceipt.upsert).not.toHaveBeenCalled();
    });
  });

  it('edits own text messages within the allowed window and emits a realtime event', async () => {
    const createdAt = new Date(Date.now() - 60_000);
    prisma.membership.findFirst.mockResolvedValue({
      id: 'membership-1', userId, role: 'MEMBER', conversation: { type: 'GROUP' },
    });
    prisma.$queryRaw
      .mockResolvedValueOnce([{ id: 'membership-1' }])
      .mockResolvedValueOnce([{ id: 'message-1', senderId: userId, kind: 'TEXT', protocolVersion: 0, createdAt, deletedAt: null }]);
    prisma.message.updateMany.mockResolvedValue({ count: 1 });
    const result = await service.editMessage(userId, conversationId, 'message-1', '  revised text  ');
    expect(result.message).toMatchObject({ id: 'message-1', content: 'revised text' });
    expect(prisma.message.updateMany).toHaveBeenCalledWith({
      where: { id: 'message-1', conversationId, senderId: userId, deletedAt: null, kind: 'TEXT' },
      data: { content: 'revised text', editedAt: expect.any(Date) },
    });
    expect(prisma.outboxEvent.create).toHaveBeenCalledWith({
      data: expect.objectContaining({ eventType: 'message:edited', aggregateId: conversationId,
        payload: expect.objectContaining({ id: 'message-1', content: 'revised text' }) }),
    });
  });

  it('rejects editing another users message', async () => {
    prisma.membership.findFirst.mockResolvedValue({
      id: 'membership-1', userId, role: 'MEMBER', conversation: { type: 'GROUP' },
    });
    prisma.$queryRaw
      .mockResolvedValueOnce([{ id: 'membership-1' }])
      .mockResolvedValueOnce([{ id: 'message-1', senderId: 'someone-else', kind: 'TEXT', protocolVersion: 0, createdAt: new Date(), deletedAt: null }]);
    await expect(service.editMessage(userId, conversationId, 'message-1', 'revised'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.message.updateMany).not.toHaveBeenCalled();
  });

  it('rejects editing non-text and expired messages', async () => {
    prisma.membership.findFirst.mockResolvedValue({
      id: 'membership-1', userId, role: 'MEMBER', conversation: { type: 'GROUP' },
    });
    prisma.$queryRaw
      .mockResolvedValueOnce([{ id: 'membership-1' }])
      .mockResolvedValueOnce([{ id: 'message-1', senderId: userId, kind: 'FILE', protocolVersion: 0, createdAt: new Date(), deletedAt: null }]);
    await expect(service.editMessage(userId, conversationId, 'message-1', 'revised'))
      .rejects.toBeInstanceOf(BadRequestException);
    prisma.$queryRaw
      .mockResolvedValueOnce([{ id: 'membership-1' }])
      .mockResolvedValueOnce([{ id: 'message-1', senderId: userId, kind: 'TEXT', protocolVersion: 0, createdAt: new Date(Date.now() - 16 * 60 * 1000), deletedAt: null }]);
    await expect(service.editMessage(userId, conversationId, 'message-1', 'revised'))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.message.updateMany).not.toHaveBeenCalled();
  });

  it('rejects editing after the sender has left the conversation', async () => {
    prisma.membership.findFirst.mockResolvedValue({
      id: 'membership-1', userId, role: 'MEMBER', conversation: { type: 'GROUP' },
    });
    prisma.$queryRaw.mockResolvedValueOnce([]);
    await expect(service.editMessage(userId, conversationId, 'message-1', 'revised'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.message.updateMany).not.toHaveBeenCalled();
  });


  it('rejects editing a legacy encrypted text message', async () => {
    prisma.membership.findFirst.mockResolvedValue({
      id: 'membership-1', userId, role: 'MEMBER', conversation: { type: 'GROUP' },
    });
    prisma.$queryRaw
      .mockResolvedValueOnce([{ id: 'membership-1' }])
      .mockResolvedValueOnce([{ id: 'message-1', senderId: userId, kind: 'TEXT',
        protocolVersion: 1, createdAt: new Date(), deletedAt: null }]);
    await expect(service.editMessage(userId, conversationId, 'message-1', 'revised'))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.message.updateMany).not.toHaveBeenCalled();
  });


  it('searches only active server-readable text in the authorized conversation', async () => {
    const matches = [{ id: 'match-1', content: 'hello there', protocolVersion: 0 }];
    prisma.message.findMany.mockResolvedValue(matches);
    await expect(service.searchMessages(userId, conversationId, '  HELLO  '))
      .resolves.toEqual({ messages: matches, query: 'HELLO', hasMore: false });
    expect(prisma.message.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: expect.objectContaining({
        conversationId, conversation: { memberships: { some: { userId, leftAt: null } } }, kind: 'TEXT', protocolVersion: 0, deletedAt: null,
        content: { contains: 'HELLO', mode: 'insensitive' },
      }),
      take: 50,
    }));
  });

  it('rejects short message searches before querying messages', async () => {
    await expect(service.searchMessages(userId, conversationId, ' x '))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.message.findMany).not.toHaveBeenCalled();
  });

});
