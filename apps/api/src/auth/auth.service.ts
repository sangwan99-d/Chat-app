import {
  ConflictException,
  Injectable,
  UnauthorizedException,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { JwtService } from '@nestjs/jwt';
import * as argon2 from 'argon2';
import { Prisma } from '@prisma/client';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { PrismaService } from '../database/prisma.service';
import { LoginDto, RegisterDto } from './auth.dto';

const REFRESH_SESSION_DAYS = 30;
const REFRESH_SESSION_MS = REFRESH_SESSION_DAYS * 24 * 60 * 60 * 1000;

@Injectable()
export class AuthService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly jwt: JwtService,
    private readonly config: ConfigService,
  ) {}

  async register(dto: RegisterDto) {
    const passwordHash = await argon2.hash(dto.password, {
      type: argon2.argon2id,
      memoryCost: 19456,
      timeCost: 2,
      parallelism: 1,
    });

    try {
      // Account creation and the first installation/session are one unit:
      // never leave a registered account behind if session setup fails.
      return await this.prisma.$transaction(async (tx) => {
        const user = await tx.user.create({
          data: {
            username: dto.username.toLowerCase(),
            displayName: dto.displayName.trim(),
            email: dto.email?.toLowerCase(),
            passwordHash,
          },
          select: { id: true, username: true, displayName: true, createdAt: true },
        });
        const session = await this.createSession(
          user.id, user.username, dto.installationId, dto.installationLabel, undefined, tx,
        );
        return { user, ...session };
      }, { maxWait: 10_000, timeout: 20_000 });
    } catch (error) {
      if (error instanceof Prisma.PrismaClientKnownRequestError && error.code === 'P2002') {
        throw new ConflictException('Username or email is already in use');
      }
      throw error;
    }
  }

  async changePassword(userId: string, currentPassword: string, newPassword: string) {
    const user = await this.prisma.user.findUnique({
      where: { id: userId },
      select: { id: true, passwordHash: true },
    });
    if (!user?.passwordHash || !(await argon2.verify(user.passwordHash, currentPassword))) {
      throw new UnauthorizedException('Current password is incorrect');
    }
    if (currentPassword === newPassword) {
      throw new UnauthorizedException('Choose a password different from your current password');
    }
    const passwordHash = await argon2.hash(newPassword, {
      type: argon2.argon2id, memoryCost: 19456, timeCost: 2, parallelism: 1,
    });
    await this.prisma.$transaction(async (tx) => {
      // Serialize credential changes with login session creation. A login that
      // verified an old hash must not create a fresh session after revocation.
      await tx.$queryRaw`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
      const current = await tx.user.findUnique({
        where: { id: userId }, select: { passwordHash: true },
      });
      if (!current?.passwordHash || current.passwordHash !== user.passwordHash) {
        throw new UnauthorizedException('Password changed; sign in again before retrying');
      }
      await tx.user.update({ where: { id: userId }, data: { passwordHash } });
      await tx.refreshSession.updateMany({
        where: { userId, revokedAt: null }, data: { revokedAt: new Date() },
      });
    });
    return { changed: true, sessionsRevoked: true };
  }

  async getProfile(userId: string) {
    const user = await this.prisma.user.findUnique({
      where: { id: userId },
      select: { id: true, username: true, displayName: true, email: true, avatarKey: true, createdAt: true, readReceiptsEnabled: true, showOnlineStatus: true },
    });
    if (!user) throw new UnauthorizedException('Account no longer exists');
    return { user };
  }

  async login(dto: LoginDto) {
    const identifier = dto.identifier.trim().toLowerCase();
    const user = await this.prisma.user.findFirst({
      where: { OR: [{ username: identifier }, { email: identifier }] },
    });

    if (!user?.passwordHash || !(await argon2.verify(user.passwordHash, dto.password))) {
      throw new UnauthorizedException('Invalid credentials');
    }

    return {
      user: { id: user.id, username: user.username, displayName: user.displayName },
      ...(await this.createSession(user.id, user.username, dto.installationId, dto.installationLabel, user.passwordHash)),
    };
  }

  async refresh(rawToken: string) {
    const tokenHash = this.hashToken(rawToken);
    const existing = await this.prisma.refreshSession.findUnique({
      where: { tokenHash },
      include: { user: { select: { id: true, username: true, displayName: true } }, installation: true },
    });
    const now = new Date();
    if (!existing || !existing.installationId || !existing.installation || existing.installation.revokedAt) {
      throw new UnauthorizedException('Refresh token is invalid or expired');
    }
    if (existing.revokedAt) {
      // A previously rotated token is being replayed: revoke the whole token family.
      await this.revokeSessionFamily(existing.userId, existing.familyId, now);
      throw new UnauthorizedException('Refresh token reuse detected; sign in again');
    }
    if (existing.expiresAt <= now) {
      await this.prisma.refreshSession.updateMany({
        where: { id: existing.id, revokedAt: null },
        data: { revokedAt: now },
      });
      throw new UnauthorizedException('Refresh token is invalid or expired');
    }

    const nextToken = randomBytes(48).toString('base64url');
    const nextHash = this.hashToken(nextToken);
    const nextExpiry = new Date(now.getTime() + REFRESH_SESSION_MS);
    const installationId = existing.installationId;

    const rotated = await this.prisma.$transaction(async (tx) => {
      // Serialize refresh issuance with password changes, logout, and replay
      // revocation. No replacement session may be inserted after revocation.
      await tx.$queryRaw`SELECT "id" FROM "User" WHERE "id" = ${existing.userId}::uuid FOR UPDATE`;

      // Lock/touch the installation in the same transaction as token rotation.
      // This serializes refresh against remote installation revocation: either
      // rotation commits first and revocation then removes the replacement, or
      // revocation wins and no replacement token can be created.
      const activeInstallation = await tx.clientInstallation.updateMany({
        where: { id: installationId, userId: existing.userId, revokedAt: null },
        data: { lastSeenAt: now },
      });
      if (activeInstallation.count !== 1) return false;

      const claimed = await tx.refreshSession.updateMany({
        where: { id: existing.id, revokedAt: null, expiresAt: { gt: now }, installationId },
        data: { revokedAt: now },
      });
      if (claimed.count !== 1) return false;
      await tx.refreshSession.create({
        data: {
          userId: existing.userId,
          familyId: existing.familyId,
          installationId: existing.installationId,
          tokenHash: nextHash,
          expiresAt: nextExpiry,
        },
      });
      return true;
    });
    if (!rotated) {
      // A concurrent request consumed this token after our initial read. Treat it
      // as reuse and revoke the family, including any replacement it just created.
      await this.revokeSessionFamily(existing.userId, existing.familyId, now);
      throw new UnauthorizedException('Refresh token reuse detected; sign in again');
    }

    return {
      user: existing.user,
      ...(await this.issueAccessToken(existing.user.id, existing.user.username, existing.familyId, existing.installationId)),
      refreshToken: nextToken,
      refreshTokenExpiresAt: nextExpiry.toISOString(),
    };
  }

  async logout(rawToken: string) {
    const session = await this.prisma.refreshSession.findUnique({
      where: { tokenHash: this.hashToken(rawToken) },
      select: { userId: true, familyId: true },
    });
    if (session) {
      await this.revokeSessionFamily(session.userId, session.familyId, new Date());
    }
    return { revoked: true };
  }

  private async revokeSessionFamily(userId: string, familyId: string, revokedAt: Date) {
    await this.prisma.$transaction(async (tx) => {
      // Share the account lock used by login, refresh, and password changes.
      // This prevents a concurrent refresh from issuing a token after logout
      // or refresh-token replay has revoked the family.
      await tx.$queryRaw`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
      await tx.refreshSession.updateMany({
        where: { userId, familyId, revokedAt: null },
        data: { revokedAt },
      });
    });
  }

  private async createSession(
    userId: string,
    username: string,
    installationId: string,
    installationLabel?: string,
    expectedPasswordHash?: string,
    transaction?: Prisma.TransactionClient,
  ) {
    const refreshToken = randomBytes(48).toString('base64url');
    const expiresAt = new Date(Date.now() + REFRESH_SESSION_MS);
    const familyId = randomUUID();
    const persist = async (tx: Prisma.TransactionClient) => {
      // The same account-row lock is used by changePassword. If login's
      // password verification predates a password change, fail closed.
      await tx.$queryRaw`SELECT "id" FROM "User" WHERE "id" = ${userId}::uuid FOR UPDATE`;
      if (expectedPasswordHash !== undefined) {
        const currentUser = await tx.user.findUnique({
          where: { id: userId }, select: { passwordHash: true },
        });
        if (!currentUser?.passwordHash || currentUser.passwordHash !== expectedPasswordHash) {
          throw new UnauthorizedException('Credentials changed; sign in again');
        }
      }
      const existing = await tx.clientInstallation.findUnique({ where: { id: installationId } });
      if (existing && existing.userId !== userId) {
        throw new UnauthorizedException('Installation is already registered to another account');
      }
      if (existing?.revokedAt) {
        throw new UnauthorizedException('This installation has been revoked; clear app data to register again');
      }
      await tx.clientInstallation.upsert({
        where: { id: installationId },
        create: { id: installationId, userId, label: installationLabel?.trim() || 'Chat client' },
        update: { lastSeenAt: new Date(), ...(installationLabel?.trim() ? { label: installationLabel.trim() } : {}) },
      });
      await tx.refreshSession.create({
        data: {
          userId,
          familyId,
          installationId,
          tokenHash: this.hashToken(refreshToken),
          expiresAt,
        },
      });
    };
    if (transaction) await persist(transaction);
    else await this.prisma.$transaction(persist, { maxWait: 10_000, timeout: 20_000 });
    return {
      ...(await this.issueAccessToken(userId, username, familyId, installationId)),
      refreshToken,
      refreshTokenExpiresAt: expiresAt.toISOString(),
    };
  }

  private hashToken(token: string) {
    return createHash('sha256').update(token).digest('hex');
  }

  private async issueAccessToken(userId: string, username: string, familyId: string, installationId: string) {
    const secret = this.config.get<string>('JWT_ACCESS_SECRET');
    if (!secret || secret.length < 32) {
      throw new Error('JWT_ACCESS_SECRET must be configured with at least 32 characters');
    }
    const accessToken = await this.jwt.signAsync(
      { sub: userId, username, typ: 'access', sid: familyId, did: installationId },
      { secret, expiresIn: '15m', issuer: 'chat-api', audience: 'chat-clients' },
    );
    return { accessToken, tokenType: 'Bearer', expiresIn: 900 };
  }
}