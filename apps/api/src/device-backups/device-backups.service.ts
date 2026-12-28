import {
  BadRequestException, ConflictException, ForbiddenException, GoneException, Inject,
  Injectable, NotFoundException, ServiceUnavailableException,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Cron } from '@nestjs/schedule';
import { AbortMultipartUploadCommand, CompleteMultipartUploadCommand, CreateMultipartUploadCommand, DeleteObjectCommand, HeadObjectCommand, ListPartsCommand, PutObjectCommand, S3Client, UploadPartCommand } from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';
import { createHash, randomUUID } from 'node:crypto';
import { basename } from 'node:path';
import { PrismaService } from '../database/prisma.service';
import { DEVICE_BACKUP_CATEGORIES, DeviceBackupCategory } from './device-backups.dto';
import { ATTACHMENT_S3 } from '../attachments/attachments.service';

const MAX_BACKUP_OBJECT_BYTES = 25 * 1024 * 1024;
const MAX_MULTIPART_BACKUP_BYTES = 500 * 1024 * 1024;
const BACKUP_PART_BYTES = 8 * 1024 * 1024;
const BACKUP_UPLOAD_TTL_MS = 24 * 60 * 60 * 1000;
const DEFAULT_USER_QUOTA_BYTES = 1024 * 1024 * 1024;

@Injectable()
export class DeviceBackupsService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly config: ConfigService,
    @Inject(ATTACHMENT_S3) private readonly storage: S3Client,
  ) {}

  private get bucket(): string {
    return this.config.get<string>('S3_BACKUP_BUCKET') ?? this.config.get<string>('S3_BUCKET') ?? 'chat-attachments';
  }

  private assertStorageConfigured(): void {
    if (this.config.get<string>('ATTACHMENTS_ENABLED') !== 'true' ||
      !this.config.get<string>('S3_ENDPOINT') || !this.config.get<string>('S3_ACCESS_KEY') ||
      !this.config.get<string>('S3_SECRET_KEY')) {
      throw new ServiceUnavailableException('Private home-server backup storage is not configured.');
    }
  }

  async saveConsent(userId: string, installationId: string, scopes: unknown, consentVersion: unknown) {
    if (!Array.isArray(scopes) || scopes.length === 0 ||
      scopes.some((scope) => typeof scope !== 'string' || !DEVICE_BACKUP_CATEGORIES.includes(scope as DeviceBackupCategory)) ||
      new Set(scopes).size !== scopes.length) {
      throw new BadRequestException('Choose one or more supported backup categories after granting the matching device permissions.');
    }
    if (typeof consentVersion !== 'string' || !/^[a-zA-Z0-9._-]{1,32}$/.test(consentVersion)) {
      throw new BadRequestException('A valid backup consent version is required.');
    }
    const now = new Date();
    const consent = await this.prisma.deviceBackupConsent.upsert({
      where: { userId_installationId: { userId, installationId } },
      create: { userId, installationId, scopes, consentVersion, acceptedAt: now, revokedAt: null },
      update: { scopes, consentVersion, acceptedAt: now, revokedAt: null },
      select: { scopes: true, consentVersion: true, acceptedAt: true, revokedAt: true },
    });
    return { status: 'enabled' as const, ...consent };
  }

  async revokeConsent(userId: string, installationId: string) {
    const result = await this.prisma.deviceBackupConsent.updateMany({
      where: { userId, installationId, revokedAt: null },
      data: { revokedAt: new Date() },
    });
    const sessions = await this.prisma.deviceBackupUploadSession.findMany({
      where: { userId, installationId }, select: { id: true, objectKey: true, uploadId: true },
    });
    for (const session of sessions) {
      if (session.uploadId) await this.storage.send(new AbortMultipartUploadCommand({
        Bucket: this.bucket, Key: session.objectKey, UploadId: session.uploadId,
      })).catch(() => undefined);
    }
    if (sessions.length) await this.prisma.deviceBackupUploadSession.deleteMany({
      where: { userId, installationId },
    });
    return { status: result.count ? 'revoked' as const : 'already_disabled' as const };
  }

  async status(userId: string, installationId: string) {
    const [consent, usage, count, reservations] = await Promise.all([
      this.prisma.deviceBackupConsent.findUnique({
        where: { userId_installationId: { userId, installationId } },
        select: { scopes: true, consentVersion: true, acceptedAt: true, revokedAt: true },
      }),
      this.prisma.deviceBackupObject.aggregate({
        where: { userId, deletedAt: null }, _sum: { sizeBytes: true },
      }),
      this.prisma.deviceBackupObject.count({ where: { userId, deletedAt: null } }),
      this.prisma.deviceBackupUploadSession.aggregate({
        where: { userId, expiresAt: { gt: new Date() } }, _sum: { sizeBytes: true },
      }),
    ]);
    const quota = Number(this.config.get<string>('BACKUP_USER_QUOTA_BYTES') ?? DEFAULT_USER_QUOTA_BYTES);
    return {
      enabled: Boolean(consent && !consent.revokedAt),
      scopes: consent && !consent.revokedAt ? consent.scopes : [],
      consentVersion: consent?.consentVersion ?? null,
      acceptedAt: consent?.acceptedAt ?? null,
      objectCount: count,
      usedBytes: Number(usage._sum.sizeBytes ?? 0n),
      reservedBytes: Number(reservations._sum.sizeBytes ?? 0n),
      quotaBytes: Number.isSafeInteger(quota) && quota > 0 ? quota : DEFAULT_USER_QUOTA_BYTES,
      direction: 'device_to_home_server_only',
      restoreAvailable: false,
    };
  }

  async listObjects(userId: string, installationId: string, cursor?: unknown) {
    const where = { userId, installationId, deletedAt: null };
    let cursorId: string | undefined;
    if (cursor !== undefined && cursor !== null && cursor !== '') {
      if (typeof cursor !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(cursor)) {
        throw new BadRequestException('Backup cursor must be a valid object ID.');
      }
      const owned = await this.prisma.deviceBackupObject.findFirst({
        where: { ...where, id: cursor }, select: { id: true },
      });
      if (!owned) throw new BadRequestException('Backup cursor is not available for this installation.');
      cursorId = owned.id;
    }
    const rows = await this.prisma.deviceBackupObject.findMany({
      where,
      ...(cursorId ? { cursor: { id: cursorId }, skip: 1 } : {}),
      orderBy: [{ createdAt: 'desc' }, { id: 'desc' }],
      take: 51,
      select: { id: true, category: true, originalName: true, mimeType: true,
        sizeBytes: true, modifiedAt: true, createdAt: true },
    });
    const hasMore = rows.length > 50;
    const objects = rows.slice(0, 50).map((row) => ({ ...row, sizeBytes: Number(row.sizeBytes) }));
    return { objects, nextCursor: hasMore ? objects[objects.length - 1]?.id ?? null : null };
  }

  async deleteObject(userId: string, installationId: string, id: unknown) {
    if (typeof id !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(id)) {
      throw new BadRequestException('Backup object ID must be a valid UUID.');
    }
    this.assertStorageConfigured();
    const object = await this.prisma.deviceBackupObject.findFirst({
      where: { id, userId, installationId, deletedAt: null },
      select: { id: true, objectKey: true },
    });
    if (!object) throw new NotFoundException('Backup object not found.');
    try {
      await this.storage.send(new DeleteObjectCommand({ Bucket: this.bucket, Key: object.objectKey }));
    } catch {
      throw new ServiceUnavailableException('Backup storage could not delete this object. Please retry.');
    }
    await this.prisma.deviceBackupObject.deleteMany({
      where: { id: object.id, userId, installationId },
    });
    return { status: 'deleted' as const, id: object.id };
  }

  @Cron('0 */10 * * * *')
  async cleanupExpiredMultipartSessions() {
    const expired = await this.prisma.deviceBackupUploadSession.findMany({
      where: { expiresAt: { lte: new Date() } },
      take: 100,
      select: { id: true, objectKey: true, uploadId: true },
    });
    for (const session of expired) {
      if (session.uploadId) {
        await this.storage.send(new AbortMultipartUploadCommand({
          Bucket: this.bucket, Key: session.objectKey, UploadId: session.uploadId,
        })).catch(() => undefined);
      }
      await this.prisma.deviceBackupUploadSession.deleteMany({
        where: { id: session.id, expiresAt: { lte: new Date() } },
      });
    }
  }

  async createMultipartUpload(userId: string, installationId: string, dto: {
    category?: unknown; sizeBytes?: unknown; sha256?: unknown; modifiedAt?: unknown; fileName?: unknown;
  }) {
    this.assertStorageConfigured();
    if (typeof dto.sizeBytes !== 'number' || !Number.isSafeInteger(dto.sizeBytes) || dto.sizeBytes < 1 ||
        (dto.sizeBytes as number) > MAX_MULTIPART_BACKUP_BYTES) {
      throw new BadRequestException('Backup object must be between 1 byte and 500 MiB.');
    }
    if (typeof dto.category !== 'string' ||
        !DEVICE_BACKUP_CATEGORIES.includes(dto.category as DeviceBackupCategory)) {
      throw new BadRequestException('Unsupported backup category.');
    }
    if (typeof dto.sha256 !== 'string' || !/^[a-f0-9]{64}$/i.test(dto.sha256)) {
      throw new BadRequestException('A SHA-256 checksum is required.');
    }
    const category = dto.category as DeviceBackupCategory;
    const sizeBytes = dto.sizeBytes as number;
    const originalName = basename(typeof dto.fileName === 'string' ? dto.fileName : 'backup.bin')
      .replace(/[\x00-\x1f\x7f]/g, '_').slice(0, 255) || 'backup.bin';
    let modifiedAt: Date | null = null;
    if (dto.modifiedAt !== undefined && dto.modifiedAt !== '') {
      if (typeof dto.modifiedAt !== 'string' || !Number.isFinite(Date.parse(dto.modifiedAt))) {
        throw new BadRequestException('modifiedAt must be a valid ISO date.');
      }
      modifiedAt = new Date(dto.modifiedAt);
    }
    const consent = await this.prisma.deviceBackupConsent.findUnique({
      where: { userId_installationId: { userId, installationId } },
      select: { scopes: true, revokedAt: true },
    });
    if (!consent || consent.revokedAt || !Array.isArray(consent.scopes) || !consent.scopes.includes(category)) {
      throw new ForbiddenException('This device has not granted backup permission for that category.');
    }
    const digest = dto.sha256.toLowerCase();
    const duplicate = await this.prisma.deviceBackupObject.findUnique({
      where: { installationId_category_sha256: { installationId, category, sha256: digest } },
      select: { id: true, sizeBytes: true, createdAt: true },
    });
    if (duplicate) return { status: 'already_synced' as const, ...duplicate, sizeBytes: Number(duplicate.sizeBytes) };

    const id = randomUUID();
    const objectKey = `device-backups/${userId}/${installationId}/${id}`;
    const partCount = Math.ceil(sizeBytes / BACKUP_PART_BYTES);
    const expiresAt = new Date(Date.now() + BACKUP_UPLOAD_TTL_MS);
    const mimeType = 'application/octet-stream';
    await this.prisma.$transaction(async (tx) => {
      const locked = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
      if (!locked.length) throw new NotFoundException('Account not found.');
      const currentConsent = await tx.deviceBackupConsent.findUnique({
        where: { userId_installationId: { userId, installationId } },
        select: { scopes: true, revokedAt: true },
      });
      if (!currentConsent || currentConsent.revokedAt || !Array.isArray(currentConsent.scopes) || !currentConsent.scopes.includes(category)) {
        throw new ForbiddenException('Backup permission was revoked.');
      }
      const [usage, reserved] = await Promise.all([
        tx.deviceBackupObject.aggregate({ where: { userId, deletedAt: null }, _sum: { sizeBytes: true } }),
        tx.deviceBackupUploadSession.aggregate({ where: { userId, expiresAt: { gt: new Date() } }, _sum: { sizeBytes: true } }),
      ]);
      const configuredQuota = Number(this.config.get<string>('BACKUP_USER_QUOTA_BYTES') ?? DEFAULT_USER_QUOTA_BYTES);
      const quota = Number.isSafeInteger(configuredQuota) && configuredQuota > 0 ? configuredQuota : DEFAULT_USER_QUOTA_BYTES;
      if (Number(usage._sum.sizeBytes ?? 0n) + Number(reserved._sum.sizeBytes ?? 0n) + sizeBytes > quota) {
        throw new ConflictException('Home-server backup quota reached.');
      }
      await tx.deviceBackupUploadSession.create({ data: {
        id, userId, installationId, category, objectKey, originalName, mimeType,
        sha256: digest, sizeBytes: BigInt(sizeBytes), partSizeBytes: BACKUP_PART_BYTES,
        partCount, modifiedAt, expiresAt,
      } });
    });
    try {
      const created = await this.storage.send(new CreateMultipartUploadCommand({
        Bucket: this.bucket, Key: objectKey, ContentType: mimeType,
        Metadata: { category: category.toLowerCase(), sha256: digest },
      }));
      if (!created.UploadId) throw new Error('Storage did not return an upload ID.');
      await this.prisma.deviceBackupUploadSession.update({ where: { id }, data: { uploadId: created.UploadId } });
    } catch {
      await this.prisma.deviceBackupUploadSession.deleteMany({ where: { id, userId, installationId } });
      throw new ServiceUnavailableException('Could not initialize the private backup upload.');
    }
    return { status: 'created' as const, sessionId: id, partSizeBytes: BACKUP_PART_BYTES, partCount, expiresAt };
  }

  async multipartParts(userId: string, installationId: string, id: unknown) {
    if (typeof id !== 'string' || !/^[0-9a-f-]{36}$/i.test(id)) throw new BadRequestException('Invalid backup upload session.');
    const session = await this.prisma.deviceBackupUploadSession.findFirst({
      where: { id, userId, installationId },
    });
    if (!session) throw new NotFoundException('Backup upload session not found.');
    if (session.expiresAt <= new Date() || !session.uploadId) throw new GoneException('Backup upload session expired.');
    const consent = await this.prisma.deviceBackupConsent.findUnique({
      where: { userId_installationId: { userId, installationId } },
      select: { scopes: true, revokedAt: true },
    });
    if (!consent || consent.revokedAt || !Array.isArray(consent.scopes) || !consent.scopes.includes(session.category)) {
      throw new ForbiddenException('Backup permission was revoked.');
    }
    const listed = await this.storage.send(new ListPartsCommand({
      Bucket: this.bucket, Key: session.objectKey, UploadId: session.uploadId, MaxParts: 1000,
    }));
    const completedParts = (listed.Parts ?? []).filter((part) => part.PartNumber && part.ETag)
      .map((part) => ({ partNumber: part.PartNumber!, etag: part.ETag!, sizeBytes: part.Size ?? 0 }));
    const completed = new Set(completedParts.map((part) => part.partNumber));
    const uploadParts: Array<{ partNumber: number; uploadUrl: string; headers: Record<string, string> }> = [];
    for (let partNumber = 1; partNumber <= session.partCount; partNumber++) {
      if (completed.has(partNumber)) continue;
      const command = new UploadPartCommand({
        Bucket: this.bucket, Key: session.objectKey, UploadId: session.uploadId,
        PartNumber: partNumber,
      });
      uploadParts.push({
        partNumber,
        uploadUrl: await getSignedUrl(this.storage, command, { expiresIn: 900 }),
        headers: {},
      });
    }
    return { sessionId: session.id, partSizeBytes: session.partSizeBytes,
      partCount: session.partCount, completedParts, uploadParts, expiresAt: session.expiresAt };
  }

  async completeMultipartUpload(userId: string, installationId: string, id: unknown) {
    if (typeof id !== 'string' || !/^[0-9a-f-]{36}$/i.test(id)) throw new BadRequestException('Invalid backup upload session.');
    const session = await this.prisma.deviceBackupUploadSession.findFirst({ where: { id, userId, installationId } });
    if (!session) throw new NotFoundException('Backup upload session not found.');
    if (!session.uploadId || session.expiresAt <= new Date()) throw new GoneException('Backup upload session expired.');
    try {
      // A previous completion may have succeeded in S3 while the API process
      // exited before committing the metadata transaction. Detect that state
      // and make completion idempotent rather than asking ListParts for a
      // multipart upload that no longer exists.
      let head = await this.storage.send(new HeadObjectCommand({
        Bucket: this.bucket, Key: session.objectKey,
      })).catch(() => null);
      const alreadyCompleted = Boolean(head &&
        Number(head.ContentLength) === Number(session.sizeBytes) &&
        head.Metadata?.sha256 === session.sha256);
      if (!alreadyCompleted) {
        const listed = await this.storage.send(new ListPartsCommand({
          Bucket: this.bucket, Key: session.objectKey, UploadId: session.uploadId, MaxParts: 1000,
        }));
        const parts = (listed.Parts ?? []).filter((part) => part.PartNumber && part.ETag)
          .sort((a, b) => (a.PartNumber ?? 0) - (b.PartNumber ?? 0));
        if (parts.length !== session.partCount ||
            parts.some((part, index) => part.PartNumber !== index + 1 ||
              part.Size !== Math.min(session.partSizeBytes, Number(session.sizeBytes) - index * session.partSizeBytes))) {
          throw new ConflictException('Backup upload is incomplete. Upload all missing parts before completing.');
        }
        await this.storage.send(new CompleteMultipartUploadCommand({
          Bucket: this.bucket, Key: session.objectKey, UploadId: session.uploadId,
          MultipartUpload: { Parts: parts.map((part) => ({ PartNumber: part.PartNumber!, ETag: part.ETag! })) },
        }));
        head = await this.storage.send(new HeadObjectCommand({
          Bucket: this.bucket, Key: session.objectKey,
        }));
      }
      if (!head) throw new ServiceUnavailableException('Backup object could not be verified in storage.');
      if (Number(head.ContentLength) !== Number(session.sizeBytes)) {
        await this.storage.send(new DeleteObjectCommand({ Bucket: this.bucket, Key: session.objectKey })).catch(() => undefined);
        throw new ConflictException('Stored backup size does not match the upload session.');
      }
      const record = await this.prisma.$transaction(async (tx) => {
        const locked = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
        if (!locked.length) throw new NotFoundException('Account not found.');
        const currentConsent = await tx.deviceBackupConsent.findUnique({
          where: { userId_installationId: { userId, installationId } },
          select: { scopes: true, revokedAt: true },
        });
        if (!currentConsent || currentConsent.revokedAt || !Array.isArray(currentConsent.scopes) || !currentConsent.scopes.includes(session.category)) {
          throw new ForbiddenException('Backup permission was revoked before upload completion.');
        }
        const duplicate = await tx.deviceBackupObject.findUnique({
          where: { installationId_category_sha256: { installationId, category: session.category, sha256: session.sha256 } },
          select: { id: true, sizeBytes: true, createdAt: true },
        });
        if (duplicate) {
          await tx.deviceBackupUploadSession.deleteMany({ where: { id: session.id } });
          return duplicate;
        }
        const [usage, reserved] = await Promise.all([
          tx.deviceBackupObject.aggregate({
            where: { userId, deletedAt: null }, _sum: { sizeBytes: true },
          }),
          tx.deviceBackupUploadSession.aggregate({
            where: { userId, id: { not: session.id }, expiresAt: { gt: new Date() } },
            _sum: { sizeBytes: true },
          }),
        ]);
        const quotaValue = Number(this.config.get<string>('BACKUP_USER_QUOTA_BYTES') ?? DEFAULT_USER_QUOTA_BYTES);
        const quota = Number.isSafeInteger(quotaValue) && quotaValue > 0 ? quotaValue : DEFAULT_USER_QUOTA_BYTES;
        if (Number(usage._sum.sizeBytes ?? 0n) +
            Number(reserved._sum.sizeBytes ?? 0n) + Number(session.sizeBytes) > quota) {
          throw new ConflictException('Home-server backup quota reached.');
        }
        const created = await tx.deviceBackupObject.create({
          data: { id: session.id, userId, installationId, category: session.category,
            objectKey: session.objectKey, originalName: session.originalName, mimeType: session.mimeType,
            sha256: session.sha256, sizeBytes: session.sizeBytes, modifiedAt: session.modifiedAt },
          select: { id: true, category: true, originalName: true, sizeBytes: true, createdAt: true },
        });
        await tx.deviceBackupUploadSession.deleteMany({ where: { id: session.id } });
        return created;
      });
      if (record.id !== session.id) {
        await this.storage.send(new DeleteObjectCommand({ Bucket: this.bucket, Key: session.objectKey })).catch(() => undefined);
      }
      return { status: 'stored' as const, ...record, sizeBytes: Number(record.sizeBytes) };
    } catch (error) {
      if (error instanceof ConflictException || error instanceof ForbiddenException) throw error;
      throw new ServiceUnavailableException('Could not finalize the private backup upload. Retry completion.');
    }
  }

  async abortMultipartUpload(userId: string, installationId: string, id: unknown) {
    if (typeof id !== 'string' || !/^[0-9a-f-]{36}$/i.test(id)) throw new BadRequestException('Invalid backup upload session.');
    const session = await this.prisma.deviceBackupUploadSession.findFirst({ where: { id, userId, installationId } });
    if (!session) return { status: 'already_absent' as const };
    if (session.uploadId) await this.storage.send(new AbortMultipartUploadCommand({
      Bucket: this.bucket, Key: session.objectKey, UploadId: session.uploadId,
    })).catch(() => undefined);
    await this.prisma.deviceBackupUploadSession.deleteMany({ where: { id, userId, installationId } });
    return { status: 'aborted' as const };
  }

  async upload(
    userId: string,
    installationId: string,
    dto: { category?: unknown; sha256?: unknown; modifiedAt?: unknown },
    file?: { buffer: Buffer; size: number; originalname: string; mimetype: string },
  ) {
    this.assertStorageConfigured();
    if (!file || !Buffer.isBuffer(file.buffer) || file.size < 1 || file.size > MAX_BACKUP_OBJECT_BYTES) {
      throw new BadRequestException('A backup file between 1 byte and 25 MiB is required.');
    }
    if (typeof dto.category !== 'string' || !DEVICE_BACKUP_CATEGORIES.includes(dto.category as DeviceBackupCategory)) {
      throw new BadRequestException('Unsupported backup category.');
    }
    const category = dto.category as DeviceBackupCategory;
    const digest = createHash('sha256').update(file.buffer).digest('hex');
    if (typeof dto.sha256 !== 'string' || !/^[a-f0-9]{64}$/i.test(dto.sha256) || digest !== dto.sha256.toLowerCase()) {
      throw new BadRequestException('Backup checksum does not match the uploaded file.');
    }
    let modifiedAt: Date | null = null;
    if (dto.modifiedAt !== undefined && dto.modifiedAt !== '') {
      if (typeof dto.modifiedAt !== 'string' || !Number.isFinite(Date.parse(dto.modifiedAt))) {
        throw new BadRequestException('modifiedAt must be a valid ISO date.');
      }
      modifiedAt = new Date(dto.modifiedAt);
    }
    const consent = await this.prisma.deviceBackupConsent.findUnique({
      where: { userId_installationId: { userId, installationId } },
      select: { scopes: true, revokedAt: true },
    });
    if (!consent || consent.revokedAt || !Array.isArray(consent.scopes) || !consent.scopes.includes(category)) {
      throw new ForbiddenException('This device has not granted backup permission for that category.');
    }
    const duplicate = await this.prisma.deviceBackupObject.findUnique({
      where: { installationId_category_sha256: { installationId, category, sha256: digest } },
      select: { id: true, sizeBytes: true, createdAt: true },
    });
    if (duplicate) return { status: 'already_synced' as const, ...duplicate, sizeBytes: Number(duplicate.sizeBytes) };

    const id = randomUUID();
    const objectKey = `device-backups/${userId}/${installationId}/${id}`;
    const originalName = basename(file.originalname || 'backup.bin').replace(/[\x00-\x1f\x7f]/g, '_').slice(0, 255) || 'backup.bin';
    const mimeType = (file.mimetype || 'application/octet-stream').slice(0, 128);
    await this.storage.send(new PutObjectCommand({
      Bucket: this.bucket, Key: objectKey, Body: file.buffer,
      ContentLength: file.size, ContentType: 'application/octet-stream',
      Metadata: { category: category.toLowerCase(), sha256: digest },
    }));
    try {
      const record = await this.prisma.$transaction(async (tx) => {
        // Serialize each user's quota check to prevent parallel uploads from
        // exceeding the configured home-server storage allowance.
        const locked = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
        if (!locked.length) throw new NotFoundException('Account not found.');
        const currentConsent = await tx.deviceBackupConsent.findUnique({
          where: { userId_installationId: { userId, installationId } },
          select: { scopes: true, revokedAt: true },
        });
        if (!currentConsent || currentConsent.revokedAt || !Array.isArray(currentConsent.scopes) || !currentConsent.scopes.includes(category)) {
          throw new ForbiddenException('Backup permission was revoked before this upload completed.');
        }
        const usage = await tx.deviceBackupObject.aggregate({
          where: { userId, deletedAt: null }, _sum: { sizeBytes: true },
        });
        const configuredQuota = Number(this.config.get<string>('BACKUP_USER_QUOTA_BYTES') ?? DEFAULT_USER_QUOTA_BYTES);
        const quota = Number.isSafeInteger(configuredQuota) && configuredQuota > 0 ? configuredQuota : DEFAULT_USER_QUOTA_BYTES;
        if (Number(usage._sum.sizeBytes ?? 0n) + file.size > quota) {
          throw new ConflictException('Home-server backup quota reached.');
        }
        return tx.deviceBackupObject.create({
          data: { id, userId, installationId, category, objectKey, originalName, mimeType,
            sha256: digest, sizeBytes: BigInt(file.size), modifiedAt },
          select: { id: true, category: true, originalName: true, sizeBytes: true, createdAt: true },
        });
      });
      return { status: 'stored' as const, ...record, sizeBytes: Number(record.sizeBytes) };
    } catch (error) {
      await this.storage.send(new DeleteObjectCommand({ Bucket: this.bucket, Key: objectKey })).catch(() => undefined);
      if ((error as { code?: string }).code === 'P2002') {
        const existing = await this.prisma.deviceBackupObject.findUnique({
          where: { installationId_category_sha256: { installationId, category, sha256: digest } },
          select: { id: true, sizeBytes: true, createdAt: true },
        });
        if (existing) return { status: 'already_synced' as const, ...existing, sizeBytes: Number(existing.sizeBytes) };
      }
      throw error;
    }
  }
}
