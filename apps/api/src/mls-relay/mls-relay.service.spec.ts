import { BadRequestException, ForbiddenException, ServiceUnavailableException } from '@nestjs/common';
import { Prisma } from '@prisma/client';
import { createHash } from 'node:crypto';
import { MlsRelayService } from './mls-relay.service';

describe('MlsRelayService', () => {
  const tx = {
    $queryRaw: jest.fn(),
    mlsRelayEvent: { create: jest.fn(), findFirst: jest.fn(), findMany: jest.fn() },
  };
  const prisma = {
    $transaction: jest.fn(async (callback: (client: typeof tx) => unknown) => callback(tx)),
    mlsRelayEvent: { findFirst: jest.fn(), findMany: jest.fn(), deleteMany: jest.fn() },
  };
  const config = { get: jest.fn() };
  let service: MlsRelayService;

  const bytes = Buffer.from('opaque-serialized-mls-welcome');
  const dto = {
    senderDeviceId: '00000000-0000-4000-8000-000000000001',
    clientEventId: 'client_event_01',
    eventType: 'WELCOME' as const,
    epoch: 0,
    payloadSha256: createHash('sha256').update(bytes).digest('hex'),
    payload: bytes.toString('base64'),
  };

  beforeEach(() => {
    // Clear queued one-shot implementations as well as call history. A stale
    // findFirst result from a previous test can otherwise leak into cursor
    // validation and turn the expected 404 into an unrelated 503.
    jest.resetAllMocks();
    config.get.mockReturnValue('true');
    prisma.$transaction.mockImplementation(
      async (callback: (client: typeof tx) => unknown) => callback(tx),
    );
    service = new MlsRelayService(prisma as never, config as never);
    tx.$queryRaw
      .mockResolvedValueOnce([{ id: 'membership-1' }])
      .mockResolvedValueOnce([{ id: 'installation-1' }])
      .mockResolvedValueOnce([{ id: 'device-1' }]);
    tx.mlsRelayEvent.findFirst.mockResolvedValue(null);
    tx.mlsRelayEvent.findMany.mockResolvedValue([]);
    tx.mlsRelayEvent.create.mockResolvedValue({
      id: '00000000-0000-4000-8000-000000000010',
      conversationId: '00000000-0000-4000-8000-000000000020',
      senderId: '00000000-0000-4000-8000-000000000030',
      senderDeviceId: dto.senderDeviceId,
      clientEventId: dto.clientEventId,
      eventType: 'WELCOME',
      epoch: 0,
      payloadSha256: dto.payloadSha256,
      payload: bytes,
      createdAt: new Date('2026-12-25T00:00:00.000Z'),
    });
  });

  it('is disabled unless the explicit MLS relay feature flag is enabled', async () => {
    config.get.mockReturnValue('false');
    await expect(service.publish(
      'user-1', 'installation-1', '00000000-0000-4000-8000-000000000020', dto,
    )).rejects.toBeInstanceOf(ServiceUnavailableException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('rejects non-canonical Base64 before opening a transaction', async () => {
    await expect(service.publish(
      'user-1', 'installation-1', '00000000-0000-4000-8000-000000000020',
      { ...dto, payload: 'YQ' },
    )).rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('rejects payload digest mismatch before opening a transaction', async () => {
    await expect(service.publish(
      'user-1', 'installation-1', '00000000-0000-4000-8000-000000000020',
      { ...dto, payloadSha256: 'a'.repeat(64) },
    )).rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('rejects empty and oversized decoded event payloads before opening a transaction', async () => {
    const empty = Buffer.alloc(0);
    await expect(service.publish(
      'user-1', 'installation-1', '00000000-0000-4000-8000-000000000020',
      { ...dto, payload: empty.toString('base64'), payloadSha256: createHash('sha256').update(empty).digest('hex') },
    )).rejects.toBeInstanceOf(BadRequestException);

    const oversized = Buffer.alloc(256 * 1024 + 1, 7);
    await expect(service.publish(
      'user-1', 'installation-1', '00000000-0000-4000-8000-000000000020',
      { ...dto, payload: oversized.toString('base64'), payloadSha256: createHash('sha256').update(oversized).digest('hex') },
    )).rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('requires active membership, installation and device before storing opaque bytes', async () => {
    const result = await service.publish(
      'user-1', 'installation-1', '00000000-0000-4000-8000-000000000020', dto,
    );
    expect(tx.$queryRaw).toHaveBeenCalledTimes(3);
    // These shared row locks are the authorization boundary: device and
    // installation revocation must wait until this event transaction commits.
    const lockStatements = tx.$queryRaw.mock.calls.map(([parts]) => parts.join(' '));
    expect(lockStatements[0]).toContain('"Membership"');
    expect(lockStatements[0]).toContain('FOR SHARE');
    expect(lockStatements[1]).toContain('"ClientInstallation"');
    expect(lockStatements[1]).toContain('FOR SHARE');
    expect(lockStatements[2]).toContain('"Device"');
    expect(lockStatements[2]).toContain('FOR SHARE');
    expect(tx.mlsRelayEvent.create).toHaveBeenCalledWith(expect.objectContaining({
      data: expect.objectContaining({
        conversationId: '00000000-0000-4000-8000-000000000020',
        senderId: 'user-1',
        senderDeviceId: dto.senderDeviceId,
        payload: bytes,
        payloadSha256: dto.payloadSha256,
      }),
    }));
    expect(result.payload).toBe(bytes.toString('base64'));
  });

  it('returns the original event for an identical client-event retry', async () => {
    const original = {
      id: '00000000-0000-4000-8000-000000000010',
      conversationId: '00000000-0000-4000-8000-000000000020',
      senderId: 'user-1',
      senderDeviceId: dto.senderDeviceId,
      clientEventId: dto.clientEventId,
      eventType: dto.eventType,
      epoch: dto.epoch,
      payloadSha256: dto.payloadSha256,
      payload: bytes,
      createdAt: new Date('2026-12-25T00:00:00.000Z'),
    };
    tx.mlsRelayEvent.findFirst.mockResolvedValueOnce(original);
    const result = await service.publish(
      'user-1', 'installation-1', original.conversationId, dto,
    );
    expect(result.id).toBe(original.id);
    expect(tx.mlsRelayEvent.create).not.toHaveBeenCalled();
  });

  it('fails closed when an idempotent retry finds a corrupted stored event', async () => {
    tx.mlsRelayEvent.findFirst.mockResolvedValueOnce({
      id: 'event-corrupt-retry',
      conversationId: '00000000-0000-4000-8000-000000000020',
      senderId: 'user-1',
      senderDeviceId: dto.senderDeviceId,
      clientEventId: dto.clientEventId,
      eventType: dto.eventType,
      epoch: dto.epoch,
      payloadSha256: 'f'.repeat(64),
      payload: bytes,
      createdAt: new Date('2026-12-25T00:00:00.000Z'),
    });
    await expect(service.publish(
      'user-1', 'installation-1', '00000000-0000-4000-8000-000000000020', dto,
    )).rejects.toBeInstanceOf(ServiceUnavailableException);
    expect(tx.mlsRelayEvent.create).not.toHaveBeenCalled();
  });

  it('fails closed when an idempotent retry finds an oversized stored event', async () => {
    const oversized = Buffer.alloc(256 * 1024 + 1, 0x5a);
    tx.mlsRelayEvent.findFirst.mockResolvedValueOnce({
      id: 'event-oversized-retry',
      conversationId: '00000000-0000-4000-8000-000000000020',
      senderId: 'user-1',
      senderDeviceId: dto.senderDeviceId,
      clientEventId: dto.clientEventId,
      eventType: dto.eventType,
      epoch: dto.epoch,
      payloadSha256: createHash('sha256').update(oversized).digest('hex'),
      payload: oversized,
      createdAt: new Date('2026-12-25T00:00:00.000Z'),
    });
    await expect(service.publish(
      'user-1', 'installation-1', '00000000-0000-4000-8000-000000000020', dto,
    )).rejects.toBeInstanceOf(ServiceUnavailableException);
    expect(tx.mlsRelayEvent.create).not.toHaveBeenCalled();
  });

  it('rejects reuse of a client-event ID with different bytes', async () => {
    tx.mlsRelayEvent.findFirst.mockResolvedValueOnce({
      id: 'event-1', senderId: 'user-1', senderDeviceId: dto.senderDeviceId,
      clientEventId: dto.clientEventId, eventType: dto.eventType, epoch: dto.epoch,
      payloadSha256: createHash('sha256').update(Buffer.from('different')).digest('hex'), payload: Buffer.from('different'),
      conversationId: '00000000-0000-4000-8000-000000000020',
      createdAt: new Date(),
    });
    await expect(service.publish(
      'user-1', 'installation-1', '00000000-0000-4000-8000-000000000020', dto,
    )).rejects.toMatchObject({ status: 409 });
    expect(tx.mlsRelayEvent.create).not.toHaveBeenCalled();
  });


  it('fails closed on a corrupted event found during unique-key race recovery', async () => {
    const corrupt = {
      id: 'event-corrupt-race',
      conversationId: '00000000-0000-4000-8000-000000000020',
      senderId: 'user-1',
      senderDeviceId: dto.senderDeviceId,
      clientEventId: dto.clientEventId,
      eventType: dto.eventType,
      epoch: dto.epoch,
      payloadSha256: 'f'.repeat(64),
      payload: bytes,
      createdAt: new Date('2026-12-25T00:00:00.000Z'),
    };
    tx.$queryRaw.mockReset()
      .mockResolvedValueOnce([{ id: 'membership-1' }])
      .mockResolvedValueOnce([{ id: 'installation-1' }])
      .mockResolvedValueOnce([{ id: 'device-1' }])
      .mockResolvedValueOnce([{ id: 'membership-1' }])
      .mockResolvedValueOnce([{ id: 'installation-1' }])
      .mockResolvedValueOnce([{ id: 'device-1' }]);
    tx.mlsRelayEvent.findFirst
      .mockResolvedValueOnce(null)
      .mockResolvedValueOnce(corrupt);
    tx.mlsRelayEvent.create.mockRejectedValueOnce(new Prisma.PrismaClientKnownRequestError(
      'Unique constraint failed',
      { code: 'P2002', clientVersion: 'test' },
    ));

    await expect(service.publish(
      'user-1', 'installation-1', corrupt.conversationId, dto,
    )).rejects.toBeInstanceOf(ServiceUnavailableException);
    expect(tx.$queryRaw).toHaveBeenCalledTimes(6);
  });

  it('does not recover a concurrent event after the sender device is revoked', async () => {
    const original = {
      id: 'event-race-winner',
      conversationId: '00000000-0000-4000-8000-000000000020',
      senderId: 'user-1',
      senderDeviceId: dto.senderDeviceId,
      clientEventId: dto.clientEventId,
      eventType: dto.eventType,
      epoch: dto.epoch,
      payloadSha256: dto.payloadSha256,
      payload: bytes,
      createdAt: new Date('2026-12-25T00:00:00.000Z'),
    };
    tx.$queryRaw.mockReset()
      .mockResolvedValueOnce([{ id: 'membership-1' }])
      .mockResolvedValueOnce([{ id: 'installation-1' }])
      .mockResolvedValueOnce([{ id: 'device-1' }])
      .mockResolvedValueOnce([{ id: 'membership-1' }])
      .mockResolvedValueOnce([{ id: 'installation-1' }])
      .mockResolvedValueOnce([]);
    tx.mlsRelayEvent.findFirst
      .mockResolvedValueOnce(null)
      .mockResolvedValueOnce(original);
    tx.mlsRelayEvent.create.mockRejectedValueOnce(new Prisma.PrismaClientKnownRequestError(
      'Unique constraint failed',
      { code: 'P2002', clientVersion: 'test' },
    ));

    await expect(service.publish(
      'user-1', 'installation-1', original.conversationId, dto,
    )).rejects.toBeInstanceOf(ForbiddenException);
    expect(tx.$queryRaw).toHaveBeenCalledTimes(6);
  });

  it('rejects a sender who is not an active conversation member', async () => {
    tx.$queryRaw.mockReset().mockResolvedValueOnce([]);
    await expect(service.publish(
      'user-1', 'installation-1', '00000000-0000-4000-8000-000000000020', dto,
    )).rejects.toBeInstanceOf(ForbiddenException);
    expect(tx.mlsRelayEvent.create).not.toHaveBeenCalled();
  });

  it('lists events only for active members and returns opaque payloads', async () => {
    tx.$queryRaw.mockReset().mockResolvedValueOnce([{ id: 'membership-1' }]);
    tx.mlsRelayEvent.findMany.mockResolvedValue([{
      id: 'event-1',
      conversationId: 'conversation-1',
      senderId: 'user-1',
      senderDeviceId: 'device-1',
      clientEventId: 'client_event_01',
      eventType: 'COMMIT',
      epoch: 4,
      payloadSha256: dto.payloadSha256,
      payload: bytes,
      createdAt: new Date('2026-12-25T00:00:00.000Z'),
    }]);
    const result = await service.list('user-1', 'conversation-1');
    const membershipLock = tx.$queryRaw.mock.calls[0][0].join(' ');
    expect(membershipLock).toContain('"Membership"');
    expect(membershipLock).toContain('FOR SHARE');
    expect(result.events).toHaveLength(1);
    expect(result.events[0].payload).toBe(bytes.toString('base64'));
    expect(result.nextCursor).toBeNull();
  });

  it('returns a cursor only when an additional event exists', async () => {
    tx.$queryRaw.mockReset().mockResolvedValueOnce([{ id: 'membership-1' }]);
    const rows = Array.from({ length: 51 }, (_, index) => ({
      id: `event-${index}`,
      conversationId: 'conversation-1',
      senderId: 'user-1',
      senderDeviceId: 'device-1',
      clientEventId: `client_event_${String(index).padStart(2, '0')}`,
      eventType: 'COMMIT',
      epoch: index,
      payloadSha256: dto.payloadSha256,
      payload: bytes,
      createdAt: new Date(2026, 0, index + 1),
    }));
    tx.mlsRelayEvent.findMany.mockResolvedValue(rows);
    const result = await service.list('user-1', 'conversation-1');
    expect(tx.mlsRelayEvent.findMany).toHaveBeenCalledWith(expect.objectContaining({ take: 51 }));
    expect(result.events).toHaveLength(50);
    expect(result.nextCursor).toBe('event-49');
  });

  it('rejects event reads for users who are no longer members under the transaction lock', async () => {
    tx.$queryRaw.mockReset().mockResolvedValueOnce([]);
    await expect(service.list('user-1', 'conversation-1')).rejects.toBeInstanceOf(ForbiddenException);
    expect(tx.$queryRaw).toHaveBeenCalledTimes(1);
    expect(tx.mlsRelayEvent.findMany).not.toHaveBeenCalled();
  });

  it('rejects a corrupted persisted relay payload before returning it to a member', async () => {
    tx.$queryRaw.mockReset().mockResolvedValueOnce([{ id: 'membership-1' }]);
    tx.mlsRelayEvent.findMany.mockResolvedValue([{
      id: 'event-corrupt',
      conversationId: 'conversation-1',
      senderId: 'user-1',
      senderDeviceId: 'device-1',
      clientEventId: 'client_event_corrupt',
      eventType: 'COMMIT',
      epoch: 4,
      payloadSha256: 'a'.repeat(64),
      payload: bytes,
      createdAt: new Date('2026-12-25T00:00:00.000Z'),
    }]);
    await expect(service.list('user-1', 'conversation-1'))
      .rejects.toBeInstanceOf(ServiceUnavailableException);
  });

  it('rejects an oversized persisted relay payload before returning it', async () => {
    tx.$queryRaw.mockReset().mockResolvedValueOnce([{ id: 'membership-1' }]);
    tx.mlsRelayEvent.findMany.mockResolvedValue([{
      id: 'event-oversized',
      conversationId: 'conversation-1',
      senderId: 'user-1',
      senderDeviceId: 'device-1',
      clientEventId: 'client_event_oversized',
      eventType: 'COMMIT',
      epoch: 4,
      payloadSha256: createHash('sha256').update(Buffer.alloc(256 * 1024 + 1)).digest('hex'),
      payload: Buffer.alloc(256 * 1024 + 1),
      createdAt: new Date('2026-12-25T00:00:00.000Z'),
    }]);
    await expect(service.list('user-1', 'conversation-1'))
      .rejects.toBeInstanceOf(ServiceUnavailableException);
  });

  it('rejects an unknown pagination cursor without querying event pages', async () => {
    tx.$queryRaw.mockReset().mockResolvedValueOnce([{ id: 'membership-1' }]);
    tx.mlsRelayEvent.findFirst.mockReset().mockResolvedValueOnce(null);
    tx.mlsRelayEvent.findFirst.mockResolvedValueOnce(null);
    await expect(service.list('user-1', 'conversation-1', 'missing-cursor'))
      .rejects.toMatchObject({ status: 404 });
    expect(tx.mlsRelayEvent.findMany).not.toHaveBeenCalled();
  });

});
