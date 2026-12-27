import { createHash } from 'node:crypto';
import { BadRequestException, ConflictException, Injectable, Logger, NotFoundException } from '@nestjs/common';
import { Prisma } from '@prisma/client';
import { PrismaService } from '../database/prisma.service';
import { RedisService } from '../redis/redis.service';
import { RegisterDeviceDto, RotateSignedPreKeyDto, UploadOneTimePreKeysDto } from './device.dto';

@Injectable()
export class DevicesService {
  private readonly logger = new Logger(DevicesService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly redis: RedisService,
  ) {}

  async register(userId: string, installationId: string, dto: RegisterDeviceDto) {
    const prekeyIds = dto.oneTimePreKeys.map((key) => key.keyId);
    if (new Set(prekeyIds).size !== prekeyIds.length) {
      throw new BadRequestException('One-time prekey IDs must be unique within a registration batch');
    }

    let device;
    try {
      device = await this.prisma.$transaction(async (tx) => {
        // Keep a consistent account -> installation -> device lock order with
        // installation revocation and device revocation. Without this lock,
        // concurrent registration can hold the installation while waiting
        // for the account row that a revoker holds while waiting for it.
        await tx.$queryRaw`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
        const active = await tx.clientInstallation.updateMany({
          where: { id: installationId, userId, revokedAt: null },
          data: { lastSeenAt: new Date() },
        });
        if (active.count !== 1) throw new NotFoundException('Active client installation not found');

        // One installation represents one cryptographic identity. Touching the
        // installation row above serializes concurrent registration attempts;
        // the partial unique index is the final database-level race guard.
        const existing = await tx.device.findFirst({
          where: { userId, installationId, revokedAt: null },
          select: { id: true },
        });
        if (existing) {
          throw new ConflictException(
            'This installation already has an active cryptographic device; reuse it or revoke it before re-enrolling',
          );
        }

        const created = await tx.device.create({
          data: {
            userId,
            installationId,
            deviceLabel: dto.deviceLabel,
            identityKey: dto.identityKey,
            signedPreKey: dto.signedPreKey,
            signedPreKeyId: dto.signedPreKeyId,
            signedPreKeySignature: dto.signedPreKeySignature,
            oneTimePreKeys: {
              create: dto.oneTimePreKeys.map((key) => ({ keyId: key.keyId, publicKey: key.publicKey })),
            },
          },
          select: {
            id: true,
            deviceLabel: true,
            identityKey: true,
            signedPreKey: true,
            signedPreKeyId: true,
            signedPreKeySignature: true,
            createdAt: true,
            _count: { select: { oneTimePreKeys: true } },
          },
        });
        await tx.user.update({ where: { id: userId }, data: { deviceRosterVersion: { increment: 1 } } });
        return created;
      });
    } catch (error) {
      // The partial unique index closes the concurrent-registration race.
      // Surface that database conflict as a client-correctable response.
      if (error instanceof Prisma.PrismaClientKnownRequestError && error.code === 'P2002') {
        throw new ConflictException(
          'This installation already has an active cryptographic device; reuse it or revoke it before re-enrolling',
        );
      }
      throw error;
    }
    return { device };
  }

  async rotateSignedPreKey(userId: string, deviceId: string, dto: RotateSignedPreKeyDto) {
    if (dto.signedPreKeyId === dto.expectedSignedPreKeyId) {
      throw new BadRequestException('A signed prekey rotation must use a new key ID');
    }

    // The identity key is deliberately immutable through this endpoint. The
    // caller supplies the identity it expects, and compare-and-swap prevents a
    // stale client from rotating a key after another update or re-enrolment.
    const updated = await this.prisma.$transaction(async (tx) => {
      // Signed-prekey changes alter the published device roster. Lock the
      // account before the device row, matching registration and revocation,
      // then advance the roster revision in the same transaction.
      await tx.$queryRaw`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
      const result = await tx.device.updateMany({
        where: {
          id: deviceId,
          userId,
          revokedAt: null,
          identityKey: dto.expectedIdentityKey,
          signedPreKeyId: dto.expectedSignedPreKeyId,
          installation: { is: { revokedAt: null } },
        },
        data: {
          signedPreKeyId: dto.signedPreKeyId,
          signedPreKey: dto.signedPreKey,
          signedPreKeySignature: dto.signedPreKeySignature,
          lastSeenAt: new Date(),
        },
      });
      if (result.count === 1) {
        await tx.user.update({ where: { id: userId }, data: { deviceRosterVersion: { increment: 1 } } });
      }
      return result;
    });

    if (updated.count !== 1) {
      throw new ConflictException('Device key state changed or device is inactive; refresh device keys before retrying');
    }

    return { rotated: true, signedPreKeyId: dto.signedPreKeyId };
  }

  async uploadOneTimePreKeys(userId: string, deviceId: string, dto: UploadOneTimePreKeysDto) {
    const keyIds = dto.oneTimePreKeys.map((key) => key.keyId);
    if (new Set(keyIds).size !== keyIds.length) {
      throw new BadRequestException('One-time prekey IDs must be unique within a batch');
    }

    try {
      return await this.prisma.$transaction(async (tx) => {
        // Touching the owned device row serializes concurrent replenishment and revocation.
        const active = await tx.device.updateMany({
          where: {
            id: deviceId,
            userId,
            revokedAt: null,
            installation: { is: { revokedAt: null } },
          },
          data: { lastSeenAt: new Date() },
        });
        if (active.count !== 1) throw new NotFoundException('Active device not found');

        const pendingCount = await tx.oneTimePreKey.count({
          where: { deviceId, consumedAt: null },
        });
        if (pendingCount + dto.oneTimePreKeys.length > 100) {
          throw new BadRequestException('At most 100 unconsumed one-time prekeys are allowed per device');
        }

        const inserted = await tx.oneTimePreKey.createMany({
          data: dto.oneTimePreKeys.map((key) => ({
            deviceId,
            keyId: key.keyId,
            publicKey: key.publicKey,
          })),
        });
        return { uploaded: inserted.count, remaining: pendingCount + inserted.count };
      });
    } catch (error) {
      if (error instanceof Prisma.PrismaClientKnownRequestError && error.code === 'P2002') {
        throw new ConflictException('A one-time prekey ID is already registered for this device');
      }
      throw error;
    }
  }

  private identityKeyFingerprint(identityKey: string) {
    // Hash the exact base64 text representation supplied at registration.
    return `sha256:${createHash('sha256').update(identityKey, 'utf8').digest('hex')}`;
  }

  async listMine(userId: string) {
    const devices = await this.prisma.device.findMany({
      where: {
        userId,
        revokedAt: null,
        installationId: { not: null },
        installation: { is: { revokedAt: null } },
        identityKey: { not: null },
        signedPreKey: { not: null },
        signedPreKeyId: { not: null },
        signedPreKeySignature: { not: null },
      },
      orderBy: { createdAt: 'asc' },
      select: {
        id: true,
        deviceLabel: true,
        lastSeenAt: true,
        createdAt: true,
        identityKey: true,
        signedPreKey: true,
        signedPreKeyId: true,
        signedPreKeySignature: true,
        _count: { select: { oneTimePreKeys: { where: { consumedAt: null } } } },
      },
    });
    return {
      devices: devices.map((device) => ({
        ...device,
        identityKeyFingerprint: device.identityKey
          ? this.identityKeyFingerprint(device.identityKey)
          : null,
      })),
    };
  }

  async revoke(userId: string, deviceId: string) {
    const now = new Date();
    await this.prisma.$transaction(async (tx) => {
      // Match installation revocation's account-first lock order so concurrent
      // device and installation revocations cannot deadlock on User/Device.
      await tx.$queryRaw`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
      const result = await tx.device.updateMany({
        where: { id: deviceId, userId, revokedAt: null },
        data: { revokedAt: now },
      });
      if (result.count !== 1) throw new NotFoundException('Active device not found');
      await tx.user.update({ where: { id: userId }, data: { deviceRosterVersion: { increment: 1 } } });
      await tx.oneTimePreKey.deleteMany({ where: { deviceId } });
    });
    return { revoked: true, accountSessionsRevoked: false };
  }

  async listInstallations(userId: string) {
    const installations = await this.prisma.clientInstallation.findMany({
      where: { userId, revokedAt: null },
      orderBy: { lastSeenAt: 'desc' },
      select: { id: true, label: true, createdAt: true, lastSeenAt: true },
    });
    return { installations };
  }

  async revokeInstallation(userId: string, installationId: string) {
    const now = new Date();
    await this.prisma.$transaction(async (tx) => {
      // Use the same account-first lock order as refresh and logout. This
      // prevents a refresh rotation from issuing a replacement after this
      // installation's sessions have been revoked.
      await tx.$queryRaw`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
      const revoked = await tx.clientInstallation.updateMany({
        where: { id: installationId, userId, revokedAt: null },
        data: { revokedAt: now },
      });
      if (revoked.count !== 1) throw new NotFoundException('Active installation not found');
      await tx.refreshSession.updateMany({ where: { userId, installationId, revokedAt: null }, data: { revokedAt: now } });
      const devices = await tx.device.findMany({ where: { userId, installationId, revokedAt: null }, select: { id: true } });
      await tx.device.updateMany({ where: { userId, installationId, revokedAt: null }, data: { revokedAt: now } });
      if (devices.length > 0) {
        await tx.user.update({ where: { id: userId }, data: { deviceRosterVersion: { increment: 1 } } });
      }
      await tx.oneTimePreKey.deleteMany({ where: { deviceId: { in: devices.map((device) => device.id) } } });
    });
    // Publish only after the database transaction commits. Every API replica
    // disconnects its own sockets for this installation immediately.
    try {
      await this.redis.publishInstallationRevoked(userId, installationId);
    } catch (error) {
      // The database revocation is authoritative and has already committed.
      // Keep the API result successful; periodic socket validation is fallback.
      this.logger.warn(`Installation revocation event could not be published: ${error instanceof Error ? error.message : 'unknown error'}`);
    }
    return { revoked: true, installationSessionsRevoked: true };
  }

  async revokeOtherInstallations(userId: string, currentInstallationId: string) {
    const now = new Date();
    const revokedInstallationIds = await this.prisma.$transaction(async (tx) => {
      // Serialize the bulk operation with login, refresh, and individual
      // installation revocation using the account-first lock order.
      await tx.$queryRaw`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
      const otherInstallations = await tx.clientInstallation.findMany({
        where: { userId, revokedAt: null, id: { not: currentInstallationId } },
        select: { id: true },
      });
      const installationIds = otherInstallations.map((item) => item.id);
      if (installationIds.length === 0) return [];

      await tx.clientInstallation.updateMany({
        where: { userId, id: { in: installationIds }, revokedAt: null },
        data: { revokedAt: now },
      });
      await tx.refreshSession.updateMany({
        where: { userId, installationId: { in: installationIds }, revokedAt: null },
        data: { revokedAt: now },
      });
      const devices = await tx.device.findMany({
        where: { userId, installationId: { in: installationIds }, revokedAt: null },
        select: { id: true },
      });
      await tx.device.updateMany({
        where: { userId, installationId: { in: installationIds }, revokedAt: null },
        data: { revokedAt: now },
      });
      if (devices.length > 0) {
        await tx.user.update({
          where: { id: userId },
          data: { deviceRosterVersion: { increment: 1 } },
        });
      }
      await tx.oneTimePreKey.deleteMany({
        where: { deviceId: { in: devices.map((device) => device.id) } },
      });
      return installationIds;
    });

    // The database revocation is authoritative. Publish only after commit;
    // each API replica disconnects its sockets for the affected installations.
    for (const installationId of revokedInstallationIds) {
      try {
        await this.redis.publishInstallationRevoked(userId, installationId);
      } catch (error) {
        this.logger.warn(`Bulk installation revocation event could not be published: ${error instanceof Error ? error.message : 'unknown error'}`);
      }
    }
    return { revoked: true, installationsRevoked: revokedInstallationIds.length };
  }

  private normalizeLookupUsername(rawUsername: unknown): string {
    if (typeof rawUsername !== 'string') {
      throw new BadRequestException('Username must contain 3 to 32 letters, numbers, or underscores.');
    }
    const username = rawUsername.trim().toLowerCase();
    if (!/^[a-z0-9_]{3,32}$/.test(username)) {
      throw new BadRequestException('Username must contain 3 to 32 letters, numbers, or underscores.');
    }
    return username;
  }

  async getKeyBundle(requesterId: string, rawUsername: string) {
    const username = this.normalizeLookupUsername(rawUsername);
    const user = await this.prisma.user.findUnique({
      where: { username },
      select: { id: true },
    });
    if (!user) throw new NotFoundException('User not found');

    // A blocked relationship must prevent key discovery and must not consume
    // one-time prekeys. Use the same response for either direction.
    const block = await this.prisma.userBlock.findFirst({
      where: { OR: [
        { blockerId: requesterId, blockedId: user.id },
        { blockerId: user.id, blockedId: requesterId },
      ] },
      select: { id: true },
    });
    if (block) throw new NotFoundException('Key bundle unavailable');

    // Capture the roster revision before reading any device rows. Every
    // registration, signed-prekey rotation, and revocation increments this
    // value in the same transaction as its mutation.
    const startingRoster = await this.prisma.user.findUnique({
      where: { id: user.id },
      select: { deviceRosterVersion: true },
    });
    if (!startingRoster) throw new NotFoundException('User not found');

    const devices = await this.prisma.device.findMany({
      where: {
        userId: user.id,
        revokedAt: null,
        installationId: { not: null },
        installation: { is: { revokedAt: null } },
        identityKey: { not: null },
        signedPreKey: { not: null },
        signedPreKeyId: { not: null },
        signedPreKeySignature: { not: null },
      },
      select: { id: true, identityKey: true, signedPreKey: true, signedPreKeyId: true, signedPreKeySignature: true },
    });

    const bundles = await Promise.all(devices.map(async (device) => {
      const oneTimePreKey = await this.prisma.$transaction(async (tx) => {
        // Re-check and write-touch the device inside the same transaction as
        // the prekey claim. This serializes bundle issuance with device revoke,
        // which also updates this row and deletes its remaining prekeys.
        const active = await tx.device.updateMany({
          where: {
            id: device.id,
            userId: user.id,
            revokedAt: null,
            installation: { is: { revokedAt: null } },
          },
          data: { lastSeenAt: new Date() },
        });
        if (active.count !== 1) return null;

        for (let attempt = 0; attempt < 5; attempt += 1) {
          const candidate = await tx.oneTimePreKey.findFirst({
            where: { deviceId: device.id, consumedAt: null },
            orderBy: { createdAt: 'asc' },
            select: { id: true, keyId: true, publicKey: true },
          });
          if (!candidate) return null;
          const claimed = await tx.oneTimePreKey.updateMany({
            where: { id: candidate.id, consumedAt: null },
            data: { consumedAt: new Date() },
          });
          if (claimed.count === 1) return { keyId: candidate.keyId, publicKey: candidate.publicKey };
        }
        return null;
      });
      return {
        ...device,
        identityKeyFingerprint: this.identityKeyFingerprint(device.identityKey!),
        oneTimePreKey,
      };
    }));

    // Re-check the active set after claiming prekeys. A device may have
    // been revoked after the initial candidate query; do not return its stale
    // public bundle as active in this response.
    const stillActive = await this.prisma.device.findMany({
      where: {
        id: { in: bundles.map((bundle) => bundle.id) },
        userId: user.id,
        revokedAt: null,
        installationId: { not: null },
        installation: { is: { revokedAt: null } },
        identityKey: { not: null },
        signedPreKey: { not: null },
        signedPreKeyId: { not: null },
        signedPreKeySignature: { not: null },
      },
      select: { id: true },
    });
    const activeIds = new Set(stillActive.map((device) => device.id));
    const activeBundles = bundles.filter((bundle) => activeIds.has(bundle.id));

    // Fetch tombstones after the active-set recheck so a revocation observed
    // during assembly is represented as revoked rather than silently absent.
    const revokedDevices = await this.prisma.device.findMany({
      where: {
        userId: user.id,
        revokedAt: { not: null },
        installationId: { not: null },
        identityKey: { not: null },
      },
      orderBy: { revokedAt: 'desc' },
      take: 50,
      select: { id: true, deviceLabel: true, identityKey: true, revokedAt: true },
    });

    // Hold shared account locks through the final block and roster checks.
    // Block/unblock and roster mutations take FOR UPDATE locks on these same
    // rows, so neither can commit between validation and returning key data.
    // Deterministic ordering matches the write paths and avoids lock inversion.
    const latestRoster = await this.prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT "id" FROM "User"
        WHERE "id" IN (${requesterId}::uuid, ${user.id}::uuid)
        ORDER BY "id" FOR SHARE`;
      const finalBlock = await tx.userBlock.findFirst({
        where: { OR: [
          { blockerId: requesterId, blockedId: user.id },
          { blockerId: user.id, blockedId: requesterId },
        ] },
        select: { id: true },
      });
      if (finalBlock) throw new NotFoundException('Key bundle unavailable');

      const roster = await tx.user.findUnique({
        where: { id: user.id },
        select: { deviceRosterVersion: true },
      });
      if (!roster) throw new NotFoundException('User not found');
      return roster;
    });
    if (latestRoster.deviceRosterVersion !== startingRoster.deviceRosterVersion) {
      // Do not label a mixed roster snapshot with a revision it never had.
      // The caller can safely retry; any claimed one-time prekeys remain
      // consumed rather than being re-issued to a potentially stale peer.
      throw new ConflictException('Device roster changed while assembling key bundle; retry the request');
    }

    return {
      username,
      // Stable for the complete assembly window; still not proof of identity.
      deviceRosterVersion: latestRoster.deviceRosterVersion,
      devices: activeBundles,
      // Public-key material is never returned for revoked devices. This
      // tombstone roster lets peers distinguish removal from an empty list.
      revokedDevices: revokedDevices
        .filter((device) => device.revokedAt != null)
        .map((device) => ({
          id: device.id,
          deviceLabel: device.deviceLabel,
          identityKeyFingerprint: identityKeyFingerprint: device.identityKey == null
            ? null
            : this.identityKeyFingerprint(device.identityKey),
          revokedAt: device.revokedAt,
        })),
    };
  }
}
