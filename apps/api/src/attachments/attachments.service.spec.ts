import { BadRequestException, ServiceUnavailableException } from '@nestjs/common';
import { DeleteObjectCommand, GetObjectCommand } from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';
import { AttachmentsService } from './attachments.service';

jest.mock('@aws-sdk/s3-request-presigner', () => ({
  getSignedUrl: jest.fn().mockResolvedValue('https://storage.example/upload'),
}));

describe('AttachmentsService MVP transfer', () => {
  const config = { get: jest.fn() };
  const prisma = { $transaction: jest.fn(), $queryRaw: jest.fn(), $executeRaw: jest.fn(), attachment: { deleteMany: jest.fn() } };
  const storage = { send: jest.fn() };
  let service: AttachmentsService;

  beforeEach(() => {
    jest.clearAllMocks();
    config.get.mockImplementation((key: string) =>
      key === 'ATTACHMENTS_ENABLED' ? 'true' :
      key === 'S3_ENDPOINT' || key === 'S3_ACCESS_KEY' || key === 'S3_SECRET_KEY'
        ? 'configured' : undefined);
    service = new AttachmentsService(prisma as never, config as never, storage as never, {} as never);
  });

  it('requires the attachment feature switch', async () => {
    config.get.mockReturnValue(undefined);
    await expect(service.createUpload(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002', 128,
    )).rejects.toBeInstanceOf(ServiceUnavailableException);
  });

  it('requires private object storage configuration', async () => {
    config.get.mockImplementation((key: string) =>
      key === 'ATTACHMENTS_ENABLED' ? 'true' : undefined);
    await expect(service.createUpload(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002', 128,
    )).rejects.toBeInstanceOf(ServiceUnavailableException);
  });

  it('rejects files above the 25 MiB limit before database access', async () => {
    await expect(service.createUpload(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002', 25 * 1024 * 1024 + 1,
    )).rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('keeps DELETING objects inside the uploader quota until storage cleanup succeeds', async () => {
    const userId = '00000000-0000-4000-8000-000000000001';
    const conversationId = '00000000-0000-4000-8000-000000000002';
    const tx = {
      $queryRaw: jest.fn()
        .mockResolvedValueOnce([{ id: 'member' }])
        .mockResolvedValueOnce([{ id: userId }])
        .mockResolvedValueOnce([{ bytes: 0n }]),
      attachment: {
        aggregate: jest.fn().mockResolvedValue({ _sum: { sizeBytes: BigInt(500 * 1024 * 1024 - 128) } }),
        create: jest.fn().mockResolvedValue({
          id: 'new-attachment',
          sizeBytes: BigInt(128),
          expiresAt: new Date(Date.now() + 60_000),
        }),
      },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));

    await service.createUpload(userId, conversationId, 128);

    expect(tx.attachment.aggregate).toHaveBeenCalledWith({
      where: {
        uploaderId: userId,
        OR: [
          { state: 'READY' },
          { state: 'PENDING', expiresAt: { gt: expect.any(Date) } },
          { state: 'DELETING' },
        ],
      },
      _sum: { sizeBytes: true },
    });
    expect(getSignedUrl).toHaveBeenCalled();
  });

  it('rejects multipart files above the configured 500 MiB cap before database access', async () => {
    await expect(service.createMultipartUpload(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002', 500 * 1024 * 1024 + 1,
    )).rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('creates an authenticated multipart reservation and initializes S3', async () => {
    const userId = '00000000-0000-4000-8000-000000000001';
    const conversationId = '00000000-0000-4000-8000-000000000002';
    const tx = {
      $queryRaw: jest.fn()
        .mockResolvedValueOnce([{ id: 'member' }])
        .mockResolvedValueOnce([{ id: userId }])
        .mockResolvedValueOnce([{ bytes: 0n }]),
      $executeRaw: jest.fn().mockResolvedValue(1),
      attachment: { aggregate: jest.fn().mockResolvedValue({ _sum: { sizeBytes: 0n } }) },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));
    storage.send.mockResolvedValue({ UploadId: 's3-multipart-id' });
    prisma.$executeRaw = jest.fn().mockResolvedValue(1);

    const result = await service.createMultipartUpload(userId, conversationId, 9 * 1024 * 1024);

    expect(result.partSizeBytes).toBe(8 * 1024 * 1024);
    expect(result.partCount).toBe(2);
    expect(storage.send).toHaveBeenCalled();
    expect(prisma.$executeRaw).toHaveBeenCalled();
  });

  it('returns fresh URLs only for multipart parts not already uploaded', async () => {
    const userId = '00000000-0000-4000-8000-000000000001';
    const conversationId = '00000000-0000-4000-8000-000000000002';
    const attachmentId = '00000000-0000-4000-8000-000000000003';
    prisma.$queryRaw = jest.fn()
      .mockResolvedValueOnce([{ id: 'member' }])
      .mockResolvedValueOnce([{
        id: attachmentId, objectKey: 'objects/multipart', uploadId: 's3-multipart-id',
        sizeBytes: BigInt(9 * 1024 * 1024), partSizeBytes: 8 * 1024 * 1024,
        partCount: 2, expiresAt: new Date(Date.now() + 60_000),
      }]);
    storage.send.mockResolvedValue({
      Parts: [{ PartNumber: 1, ETag: '"part-one"', Size: 8 * 1024 * 1024 }],
      IsTruncated: false,
    });

    const result = await service.getMultipartParts(userId, conversationId, attachmentId);

    expect(result.completedParts).toHaveLength(1);
    expect(result.uploadParts.map((part) => part.partNumber)).toEqual([2]);
    expect(getSignedUrl).toHaveBeenCalledTimes(1);
  });

  it('checks active membership before probing storage during upload completion', async () => {
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([]),
      attachment: { findFirst: jest.fn() },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));

    await expect(service.completeUpload(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002',
      '00000000-0000-4000-8000-000000000003',
    )).rejects.toMatchObject({ status: 403 });

    expect(tx.attachment.findFirst).not.toHaveBeenCalled();
    expect(storage.send).not.toHaveBeenCalled();
  });

  it('deletes a completed object whose byte count differs from its reservation', async () => {
    const userId = '00000000-0000-4000-8000-000000000001';
    const conversationId = '00000000-0000-4000-8000-000000000002';
    const attachmentId = '00000000-0000-4000-8000-000000000003';
    const reservation = {
      id: attachmentId,
      objectKey: `objects/${attachmentId}`,
      sizeBytes: BigInt(128),
      expiresAt: new Date(Date.now() + 60_000),
    };
    const authorizationTx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'member' }]),
      attachment: { findFirst: jest.fn().mockResolvedValue(reservation) },
    };
    const cleanupTx = {
      attachment: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
    };
    prisma.$transaction
      .mockImplementationOnce(async (callback: (client: any) => unknown) => callback(authorizationTx))
      .mockImplementationOnce(async (callback: (client: any) => unknown) => callback(cleanupTx));
    storage.send.mockResolvedValueOnce({ ContentLength: 1024 }).mockResolvedValueOnce({});

    await expect(service.completeUpload(userId, conversationId, attachmentId))
      .rejects.toBeInstanceOf(BadRequestException);

    expect(cleanupTx.attachment.updateMany).toHaveBeenCalledWith({
      where: { id: attachmentId, conversationId, uploaderId: userId, state: 'PENDING' },
      data: { state: 'DELETING' },
    });
    expect(storage.send).toHaveBeenNthCalledWith(2, expect.any(DeleteObjectCommand));
    expect(prisma.attachment.deleteMany).toHaveBeenCalledWith({
      where: { id: attachmentId, state: 'DELETING' },
    });
  });

  it('retains a wrong-sized object in DELETING state when storage cleanup fails', async () => {
    const userId = '00000000-0000-4000-8000-000000000001';
    const conversationId = '00000000-0000-4000-8000-000000000002';
    const attachmentId = '00000000-0000-4000-8000-000000000003';
    const authorizationTx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'member' }]),
      attachment: { findFirst: jest.fn().mockResolvedValue({
        id: attachmentId, objectKey: `objects/${attachmentId}`,
        sizeBytes: BigInt(128), expiresAt: new Date(Date.now() + 60_000),
      }) },
    };
    const cleanupTx = {
      attachment: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
    };
    prisma.$transaction
      .mockImplementationOnce(async (callback: (client: any) => unknown) => callback(authorizationTx))
      .mockImplementationOnce(async (callback: (client: any) => unknown) => callback(cleanupTx));
    storage.send.mockResolvedValueOnce({ ContentLength: 1024 }).mockRejectedValueOnce(new Error('storage unavailable'));

    await expect(service.completeUpload(userId, conversationId, attachmentId))
      .rejects.toBeInstanceOf(BadRequestException);

    expect(cleanupTx.attachment.updateMany).toHaveBeenCalled();
    expect(prisma.attachment.deleteMany).not.toHaveBeenCalled();
  });

  it('claims old READY uploads with no FILE message for orphan cleanup', async () => {
    const row = { id: 'orphan-id', objectKey: 'objects/orphan-id' };
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([row]),
      attachment: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));
    storage.send.mockResolvedValue({});
    prisma.attachment.deleteMany.mockResolvedValue({ count: 1 });

    await service.purgeExpiredUploadSlots();

    expect(tx.$queryRaw).toHaveBeenCalled();
    expect(tx.attachment.updateMany).toHaveBeenCalledWith({
      where: {
        id: { in: ['orphan-id'] },
        OR: [
          { state: 'PENDING', expiresAt: { lte: expect.any(Date) } },
          { state: 'READY', readyAt: { lte: expect.any(Date) } },
        ],
      },
      data: { state: 'DELETING' },
    });
    expect(storage.send).toHaveBeenCalledWith(expect.any(DeleteObjectCommand));
    expect(prisma.attachment.deleteMany).toHaveBeenCalledWith({
      where: { id: 'orphan-id', state: 'DELETING' },
    });
  });

  it('claims expired upload slots before object deletion and keeps failed cleanup retryable', async () => {
    const row = { id: 'expired-id', objectKey: 'objects/expired-id' };
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([row]),
      attachment: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));
    storage.send.mockRejectedValue(new Error('temporary object storage failure'));

    await service.purgeExpiredUploadSlots();

    expect(tx.$queryRaw).toHaveBeenCalled();
    expect(tx.attachment.updateMany).toHaveBeenCalledWith({
      where: { id: { in: ['expired-id'] }, OR: [
        { state: 'PENDING', expiresAt: { lte: expect.any(Date) } },
        { state: 'READY', readyAt: { lte: expect.any(Date) } },
      ] },
      data: { state: 'DELETING' },
    });
    expect(storage.send).toHaveBeenCalledWith(expect.any(DeleteObjectCommand));
    expect(prisma.attachment.deleteMany).not.toHaveBeenCalled();
  });

  it('marks a user deletion before calling object storage and deletes the row after success', async () => {
    const order: string[] = [];
    const tx = {
      $queryRaw: jest.fn()
        .mockImplementationOnce(async () => { order.push('membership'); return [{ id: 'member' }]; })
        .mockResolvedValueOnce([{ id: 'file-id' }])
        .mockResolvedValueOnce([]),
      attachment: {
        findFirst: jest.fn().mockResolvedValue({ id: 'file-id', objectKey: 'objects/file-id', state: 'READY' }),
        updateMany: jest.fn().mockImplementation(async () => { order.push('claim'); return { count: 1 }; }),
      },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => {
      const result = await callback(tx);
      order.push('transaction-committed');
      return result;
    });
    storage.send.mockImplementation(async () => { order.push('object-deleted'); return {}; });
    prisma.attachment.deleteMany.mockImplementation(async () => { order.push('row-deleted'); return { count: 1 }; });

    await expect(service.remove(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002',
      '00000000-0000-4000-8000-000000000003',
    )).resolves.toEqual({ deleted: true, attachmentId: '00000000-0000-4000-8000-000000000003' });

    expect(order).toEqual(['membership', 'claim', 'transaction-committed', 'object-deleted', 'row-deleted']);
    expect(tx.attachment.updateMany).toHaveBeenCalledWith({
      where: {
        id: '00000000-0000-4000-8000-000000000003',
        conversationId: '00000000-0000-4000-8000-000000000002',
        uploaderId: '00000000-0000-4000-8000-000000000001',
        state: { in: ['PENDING', 'READY', 'DELETING'] },
      },
      data: { state: 'DELETING' },
    });
  });

  it('does not delete an attachment already referenced by a sent FILE message', async () => {
    const tx = {
      $queryRaw: jest.fn()
        .mockResolvedValueOnce([{ id: 'member' }])
        .mockResolvedValueOnce([{ id: 'file-id' }])
        .mockResolvedValueOnce([{ id: 'message-id' }]),
      attachment: {
        findFirst: jest.fn().mockResolvedValue({ id: 'file-id', objectKey: 'objects/file-id', state: 'READY' }),
        updateMany: jest.fn(),
      },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));

    await expect(service.remove(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002',
      '00000000-0000-4000-8000-000000000003',
    )).rejects.toMatchObject({ status: 409 });

    expect(tx.attachment.updateMany).not.toHaveBeenCalled();
    expect(storage.send).not.toHaveBeenCalled();
  });

  it('keeps a failed user deletion in DELETING state for the scheduled retry', async () => {
    const tx = {
      $queryRaw: jest.fn()
        .mockResolvedValueOnce([{ id: 'member' }])
        .mockResolvedValueOnce([{ id: 'file-id' }])
        .mockResolvedValueOnce([]),
      attachment: {
        findFirst: jest.fn().mockResolvedValue({ id: 'file-id', objectKey: 'objects/file-id', state: 'READY' }),
        updateMany: jest.fn().mockResolvedValue({ count: 1 }),
      },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));
    storage.send.mockRejectedValue(new Error('storage unavailable'));

    await expect(service.remove(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002',
      '00000000-0000-4000-8000-000000000003',
    )).rejects.toBeInstanceOf(ServiceUnavailableException);

    expect(prisma.attachment.deleteMany).not.toHaveBeenCalled();
    expect(tx.attachment.updateMany).toHaveBeenCalledWith(expect.objectContaining({
      data: { state: 'DELETING' },
    }));
  });

  it('rejects deletion when the caller is no longer an active conversation member', async () => {
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([]),
      attachment: { findFirst: jest.fn(), updateMany: jest.fn() },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));

    await expect(service.remove(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002',
      '00000000-0000-4000-8000-000000000003',
    )).rejects.toMatchObject({ status: 403 });

    expect(tx.attachment.findFirst).not.toHaveBeenCalled();
    expect(storage.send).not.toHaveBeenCalled();
  });

  it('removes a claimed upload slot after its object is deleted', async () => {
    const row = { id: 'expired-id', objectKey: 'objects/expired-id' };
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([row]),
      attachment: { updateMany: jest.fn().mockResolvedValue({ count: 1 }) },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));
    storage.send.mockResolvedValue({});
    prisma.attachment.deleteMany.mockResolvedValue({ count: 1 });

    await service.purgeExpiredUploadSlots();

    expect(prisma.attachment.deleteMany).toHaveBeenCalledWith({
      where: { id: 'expired-id', state: 'DELETING' },
    });
  });


  it('creates a download URL only for an active member and a READY attachment', async () => {
    const userId = '00000000-0000-4000-8000-000000000001';
    const conversationId = '00000000-0000-4000-8000-000000000002';
    const attachmentId = '00000000-0000-4000-8000-000000000003';
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'member' }]),
      attachment: {
        findFirst: jest.fn().mockResolvedValue({ objectKey: 'objects/private-file', sizeBytes: BigInt(512) }),
      },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));

    await expect(service.createDownload(userId, conversationId, attachmentId)).resolves.toMatchObject({
      method: 'GET',
      sizeBytes: 512,
      expiresInSeconds: 300,
    });
    expect(tx.attachment.findFirst).toHaveBeenCalledWith({
      where: { id: attachmentId, conversationId, state: 'READY' },
      select: { objectKey: true, sizeBytes: true },
    });
    expect(getSignedUrl).toHaveBeenCalled();
    const signedCommand = (getSignedUrl as jest.Mock).mock.calls[0][1] as GetObjectCommand;
    expect(signedCommand.input).toMatchObject({
      Bucket: 'chat-attachments',
      Key: 'objects/private-file',
      ResponseContentType: 'application/octet-stream',
      ResponseContentDisposition: 'attachment',
      ResponseCacheControl: 'private, no-store',
    });
  });

  it('does not sign an attachment download for a former conversation member', async () => {
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([]),
      attachment: { findFirst: jest.fn() },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));

    await expect(service.createDownload(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002',
      '00000000-0000-4000-8000-000000000003',
    )).rejects.toMatchObject({ status: 403 });

    expect(tx.attachment.findFirst).not.toHaveBeenCalled();
    expect(getSignedUrl).not.toHaveBeenCalled();
  });

  it('does not sign an attachment that is not READY', async () => {
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'member' }]),
      attachment: { findFirst: jest.fn().mockResolvedValue(null) },
    };
    prisma.$transaction.mockImplementation(async (callback: (client: any) => unknown) => callback(tx));

    await expect(service.createDownload(
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002',
      '00000000-0000-4000-8000-000000000003',
    )).rejects.toMatchObject({ status: 404 });

    expect(getSignedUrl).not.toHaveBeenCalled();
  });
});
