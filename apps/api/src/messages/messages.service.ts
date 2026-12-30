import { BadRequestException, ConflictException, ForbiddenException, Injectable, NotFoundException } from '@nestjs/common';
import { Prisma } from '@prisma/client';
import { isUUID } from 'class-validator';
import { PrismaService } from '../database/prisma.service';
import { SendMessageDto } from './message.dto';
import { SetMessageReactionDto } from './reaction.dto';

@Injectable()
export class MessagesService {
  constructor(private readonly prisma: PrismaService) {}

  private async assertMember(userId: string, conversationId: string) {
    const membership = await this.prisma.membership.findFirst({
      where: { userId, conversationId, leftAt: null },
      select: { id: true, role: true, conversation: { select: { type: true } } },
    });
    if (!membership) throw new ForbiddenException('You are not an active member of this conversation');
    return membership;
  }

  async setPinned(userId: string, conversationId: string, messageId: string, pinned: boolean) {
    const membership = await this.assertMember(userId, conversationId);
    if (membership.conversation.type === 'GROUP' && membership.role !== 'OWNER' && membership.role !== 'ADMIN') {
      throw new ForbiddenException('Only group owners and admins can pin messages');
    }
    const existing = await this.prisma.message.findFirst({
      where: { id: messageId, conversationId, deletedAt: null },
      select: { id: true, pinnedAt: true, pinnedById: true },
    });
    if (!existing) throw new NotFoundException('Message not found');
    if (pinned && existing.pinnedAt) return { pinned: true, messageId, pinnedAt: existing.pinnedAt, pinnedById: existing.pinnedById };
    if (!pinned && !existing.pinnedAt) return { pinned: false, messageId, pinnedAt: null, pinnedById: null };
    const pinnedAt = pinned ? new Date() : null;
    const result = await this.prisma.$transaction(async (tx) => {
      // Revalidate membership and (for groups) manager privileges while
      // holding the membership row against concurrent leave/role changes.
      const activeMembership = await tx.$queryRaw<Array<{ id: string; role: string }>>`SELECT "id", "role" FROM "Membership"
        WHERE "conversationId" = ${conversationId}::uuid AND "userId" = ${userId}::uuid
          AND "leftAt" IS NULL FOR SHARE`;
      if (activeMembership.length === 0) {
        throw new ForbiddenException('You are not an active member of this conversation');
      }
      if (membership.conversation.type === 'GROUP'
        && activeMembership[0].role !== 'OWNER' && activeMembership[0].role !== 'ADMIN') {
        throw new ForbiddenException('Only group owners and admins can pin messages');
      }

      // Serialize pin changes with deletion so a pin cannot be applied to a
      // message after its tombstone transaction has already purged pin state.
      const activeMessage = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Message"
        WHERE "id" = ${messageId}::uuid AND "conversationId" = ${conversationId}::uuid
          AND "deletedAt" IS NULL FOR UPDATE`;
      if (activeMessage.length === 0) throw new NotFoundException('Message not found');

      const changed = await tx.message.updateMany({
        where: { id: messageId, conversationId, deletedAt: null, ...(pinned ? { pinnedAt: null } : { pinnedAt: { not: null } }) },
        data: { pinnedAt, pinnedById: pinned ? userId : null },
      });
      if (changed.count === 1) {
        await tx.outboxEvent.create({ data: {
          eventType: 'message:pinned', aggregateId: conversationId,
          payload: { messageId, conversationId, pinned, pinnedAt, pinnedById: pinned ? userId : null },
        } });
      }
      return changed.count;
    });
    if (result === 0) {
      const latest = await this.prisma.message.findFirst({ where: { id: messageId, conversationId }, select: { pinnedAt: true, pinnedById: true } });
      return { pinned: Boolean(latest?.pinnedAt), messageId, pinnedAt: latest?.pinnedAt ?? null, pinnedById: latest?.pinnedById ?? null };
    }
    return { pinned, messageId, pinnedAt, pinnedById: pinned ? userId : null };
  }

  private async lockMessageWriteAuthorization(
    tx: any,
    userId: string,
    conversationId: string,
    isDirect: boolean,
  ) {
    // Revalidate membership under a shared row lock so leave/removal cannot
    // race a reaction or receipt write after its preflight authorization.
    const active = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Membership"
      WHERE "conversationId" = ${conversationId}::uuid AND "userId" = ${userId}::uuid
        AND "leftAt" IS NULL FOR SHARE`;
    if (active.length === 0) {
      throw new ForbiddenException('You are not an active member of this conversation');
    }
    if (!isDirect) return;

    const peer = await tx.membership.findFirst({
      where: { conversationId, userId: { not: userId }, leftAt: null },
      select: { userId: true },
    });
    if (!peer) return;

    // Match block/send lock ordering: deterministic account locks, then check
    // the block row while the locks are held until this write commits.
    await tx.$queryRaw`SELECT "id" FROM "User"
      WHERE "id" IN (${userId}::uuid, ${peer.userId}::uuid)
      ORDER BY "id" FOR SHARE`;
    const block = await tx.userBlock.findFirst({
      where: { OR: [
        { blockerId: userId, blockedId: peer.userId },
        { blockerId: peer.userId, blockedId: userId },
      ] },
      select: { id: true },
    });
    if (block) {
      throw new ForbiddenException('Messaging is unavailable because one user has blocked the other.');
    }
  }

  private async assertNotBlockedInDirectConversation(userId: string, conversationId: string) {
    const peer = await this.prisma.membership.findFirst({
      where: { conversationId, userId: { not: userId }, leftAt: null },
      select: { userId: true, conversation: { select: { type: true } } },
    });
    if (!peer || peer.conversation.type !== 'DIRECT') return;
    const block = await this.prisma.userBlock.findFirst({
      where: { OR: [
        { blockerId: userId, blockedId: peer.userId },
        { blockerId: peer.userId, blockedId: userId },
      ] },
      select: { id: true },
    });
    if (block) {
      throw new ForbiddenException('Messaging is unavailable because one user has blocked the other.');
    }
  }

  async send(userId: string, conversationId: string, dto: SendMessageDto) {
    const content = dto.content.trim();
    if (!content || content.length > 4000) {
      throw new BadRequestException('Message must contain 1 to 4000 characters.');
    }
    const membership = await this.assertMember(userId, conversationId);
    await this.assertNotBlockedInDirectConversation(userId, conversationId);
    if (dto.kind === 'FILE') {
      let metadata: unknown;
      try { metadata = JSON.parse(content); } catch { throw new BadRequestException('Invalid file message metadata.'); }
      const file = metadata as Record<string, unknown> | null;
      const allowedFields = new Set(['attachmentId', 'name', 'sizeBytes', 'caption']);
      const hasUnknownFields = !!file && Object.keys(file).some((key) => !allowedFields.has(key));
      const fileName = file?.name;
      const unsafeFileName = typeof fileName !== 'string' ||
        !fileName.trim() || fileName.length > 255 ||
        /[\/\\\u0000-\u001f\u007f]/u.test(fileName);
      if (!file || typeof file !== 'object' || Array.isArray(file) || hasUnknownFields ||
          !isUUID(file.attachmentId) || unsafeFileName ||
          !Number.isSafeInteger(file.sizeBytes) ||
          (file.sizeBytes as number) < 1 || (file.sizeBytes as number) > 25 * 1024 * 1024 ||
          (file.caption != null &&
            (typeof file.caption !== 'string' || file.caption.length > 4000))) {
        throw new BadRequestException('Invalid file message metadata.');
      }
    }

    try {
      return await this.prisma.$transaction(async (tx) => {
        // Keep membership active for the duration of the insert.
        const active = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Membership"
          WHERE "conversationId" = ${conversationId}::uuid AND "userId" = ${userId}::uuid
            AND "leftAt" IS NULL FOR SHARE`;
        if (active.length === 0) {
          throw new ForbiddenException('You are not an active member of this conversation');
        }
        if (dto.replyToMessageId) {
          const replyTarget = await tx.message.findFirst({
            where: { id: dto.replyToMessageId, conversationId },
            select: { id: true, deletedAt: true },
          });
          if (!replyTarget || replyTarget.deletedAt) {
            throw new BadRequestException('Reply target must be an existing, non-deleted message in this conversation.');
          }
        }
        if (membership.conversation.type === 'DIRECT') {
          const peer = await tx.membership.findFirst({
            where: { conversationId, userId: { not: userId }, leftAt: null },
            select: { userId: true },
          });
          if (peer) {
            // Match block/unblock's deterministic account-row lock order.
            // The lock makes this authorization decision linearizable with a
            // concurrent block mutation; without it a send could slip between
            // the block preflight and the message insert.
            await tx.$queryRaw`SELECT "id" FROM "User"
              WHERE "id" IN (${userId}::uuid, ${peer.userId}::uuid)
              ORDER BY "id" FOR SHARE`;
            const block = await tx.userBlock.findFirst({
              where: { OR: [
                { blockerId: userId, blockedId: peer.userId },
                { blockerId: peer.userId, blockedId: userId },
              ] },
              select: { id: true },
            });
            if (block) throw new ForbiddenException('Messaging is unavailable because one user has blocked the other.');
          }
        }

        const existing = await tx.message.findUnique({
          where: { senderId_clientMessageId: { senderId: userId, clientMessageId: dto.clientMessageId } },
          select: { id: true, conversationId: true, senderId: true, kind: true, content: true, createdAt: true, replyToMessageId: true },
        });
        if (existing) {
          const same = existing.conversationId === conversationId &&
            existing.kind === dto.kind && existing.content === content &&
            existing.replyToMessageId === (dto.replyToMessageId ?? null);
          if (!same) throw new ConflictException('This message ID has already been used.');
          return { message: { ...existing, content }, duplicate: true };
        }

        if (dto.kind === 'FILE') {
          const metadata = JSON.parse(content) as { attachmentId: string; sizeBytes: number };
          // Hold a row-level share lock until the message transaction commits.
          // The orphan sweeper claims the same row FOR UPDATE, so an upload
          // cannot be deleted between READY validation and FILE-message insert.
          const ready = await tx.$queryRaw<Array<{ id: string }>>`
            SELECT "id" FROM "Attachment"
            WHERE "id" = ${metadata.attachmentId}::uuid
              AND "conversationId" = ${conversationId}::uuid
              AND "uploaderId" = ${userId}::uuid
              AND "state" = 'READY'
            FOR SHARE`;
          if (ready.length === 0) {
            throw new BadRequestException('Upload the file before sending it.');
          }
          const attachment = await tx.attachment.findFirst({
            where: { id: metadata.attachmentId, conversationId, uploaderId: userId, state: 'READY' },
            select: { id: true, sizeBytes: true },
          });
          if (!attachment || Number(attachment.sizeBytes) !== metadata.sizeBytes) {
            throw new BadRequestException('Upload the file before sending it.');
          }
        }

        const created = await tx.message.create({
          data: {
            conversationId,
            senderId: userId,
            clientMessageId: dto.clientMessageId,
            kind: dto.kind,
            // New MVP messages use the explicit server-readable content column.
            ciphertext: Buffer.alloc(0),
            content,
            protocolVersion: 0,
            replyToMessageId: dto.replyToMessageId ?? null,
          },
          select: { id: true, conversationId: true, senderId: true, kind: true, createdAt: true, replyToMessageId: true },
        });
        const replyTo = dto.replyToMessageId ? await tx.message.findUnique({
          where: { id: dto.replyToMessageId },
          select: { id: true, kind: true, content: true, protocolVersion: true, deletedAt: true,
            sender: { select: { username: true, displayName: true } } },
        }) : null;
        const replyPreview = replyTo ? {
          id: replyTo.id,
          kind: replyTo.kind,
          content: replyTo.deletedAt ? '' : replyTo.protocolVersion === 0
            ? replyTo.content ?? '' : '[Encrypted message]',
          deletedAt: replyTo.deletedAt,
          sender: replyTo.sender,
        } : null;
        await tx.conversation.update({ where: { id: conversationId }, data: { updatedAt: new Date() } });
        await tx.outboxEvent.create({
          data: {
            eventType: 'message:new',
            aggregateId: conversationId,
            payload: { ...created, clientMessageId: dto.clientMessageId, content, replyTo: replyPreview },
          },
        });
        return { message: { ...created, clientMessageId: dto.clientMessageId, content, replyTo: replyPreview }, duplicate: false };
      });
    } catch (error) {
      if (error instanceof Prisma.PrismaClientKnownRequestError && error.code === 'P2002') {
        const existing = await this.prisma.message.findUnique({
          where: { senderId_clientMessageId: { senderId: userId, clientMessageId: dto.clientMessageId } },
          select: { id: true, conversationId: true, senderId: true, kind: true, content: true, createdAt: true, replyToMessageId: true },
        });
        if (existing && existing.conversationId === conversationId &&
            existing.kind === dto.kind && existing.content === content &&
            existing.replyToMessageId === (dto.replyToMessageId ?? null)) {
          return { message: { ...existing, content }, duplicate: true };
        }
        throw new ConflictException('This message ID has already been used.');
      }
      throw error;
    }
  }


  async editMessage(userId: string, conversationId: string, messageId: string, rawContent: string) {
    const content = rawContent.trim();
    if (!content || content.length > 4000) {
      throw new BadRequestException('Message must contain 1 to 4000 characters.');
    }
    const membership = await this.assertMember(userId, conversationId);
    if (membership.conversation.type === 'DIRECT') {
      await this.assertNotBlockedInDirectConversation(userId, conversationId);
    }
    const updated = await this.prisma.$transaction(async (tx) => {
      await this.lockMessageWriteAuthorization(tx, userId, conversationId,
        membership.conversation.type === 'DIRECT');
      const rows = await tx.$queryRaw<Array<{ id: string; senderId: string; kind: string; protocolVersion: number; createdAt: Date; deletedAt: Date | null }>>`SELECT "id", "senderId", "kind", "protocolVersion", "createdAt", "deletedAt" FROM "Message"
        WHERE "id" = ${messageId}::uuid AND "conversationId" = ${conversationId}::uuid
          FOR UPDATE`;
      const message = rows[0];
      if (!message || message.deletedAt) throw new NotFoundException('Message not found');
      if (message.senderId !== userId) throw new ForbiddenException('Only the message sender can edit this message');
      if (message.kind !== 'TEXT' || message.protocolVersion !== 0) {
        throw new BadRequestException('Only current server-readable text messages can be edited.');
      }
      const messageAgeMs = Date.now() - message.createdAt.getTime();
      if (messageAgeMs < 0 || messageAgeMs > 15 * 60 * 1000) {
        throw new BadRequestException('Messages can only be edited within 15 minutes of sending.');
      }
      const editedAt = new Date();
      const result = await tx.message.updateMany({
        where: { id: messageId, conversationId, senderId: userId, deletedAt: null, kind: 'TEXT' },
        data: { content, editedAt },
      });
      if (result.count !== 1) throw new ConflictException('Message changed before the edit could be saved.');
      await tx.outboxEvent.create({ data: {
        eventType: 'message:edited', aggregateId: conversationId,
        payload: { id: messageId, conversationId, senderId: userId, content, editedAt },
      } });
      return { id: messageId, conversationId, senderId: userId, content, editedAt };
    });
    return { message: updated };
  }

  async deleteMessage(userId: string, conversationId: string, messageId: string) {
    await this.assertMember(userId, conversationId);
    const existing = await this.prisma.message.findFirst({
      where: { id: messageId, conversationId },
      select: { id: true, senderId: true, deletedAt: true },
    });
    if (!existing) throw new NotFoundException('Message not found');
    if (existing.senderId !== userId) throw new ForbiddenException('Only the message sender can delete this message');
    if (existing.deletedAt) return { deleted: true, messageId, deletedAt: existing.deletedAt };

    const deletedAt = new Date();
    const changed = await this.prisma.$transaction(async (tx) => {
      // Serialize deletion with membership departure and all message mutations.
      // The membership lock prevents a user who has just left from deleting;
      // the message lock ensures reactions/pins cannot race the tombstone.
      const activeMembership = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Membership"
        WHERE "conversationId" = ${conversationId}::uuid AND "userId" = ${userId}::uuid
          AND "leftAt" IS NULL FOR SHARE`;
      if (activeMembership.length === 0) {
        throw new ForbiddenException('You are not an active member of this conversation');
      }
      const activeMessage = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Message"
        WHERE "id" = ${messageId}::uuid AND "conversationId" = ${conversationId}::uuid
          AND "senderId" = ${userId}::uuid AND "deletedAt" IS NULL FOR UPDATE`;
      if (activeMessage.length === 0) return 0;

      const result = await tx.message.updateMany({
        where: { id: messageId, conversationId, senderId: userId, deletedAt: null },
        data: { deletedAt, ciphertext: Buffer.alloc(0), content: null, pinnedAt: null, pinnedById: null },
      });
      if (result.count === 1) {
        // A deleted message must not retain auxiliary account-level activity.
        // Keep the tombstone itself for history sync, but purge receipts/reactions.
        await tx.messageReceipt.deleteMany({ where: { messageId } });
        await tx.reaction.deleteMany({ where: { messageId } });
        await tx.outboxEvent.create({
          data: {
            eventType: 'message:deleted',
            aggregateId: conversationId,
            payload: { id: messageId, conversationId, senderId: userId, deletedAt },
          },
        });
      }
      return result.count;
    });
    if (changed === 0) {
      const latest = await this.prisma.message.findUnique({
        where: { id: messageId },
        select: { deletedAt: true },
      });
      return { deleted: true, messageId, deletedAt: latest?.deletedAt ?? deletedAt };
    }
    return { deleted: true, messageId, deletedAt };
  }

  async setReaction(userId: string, conversationId: string, messageId: string, dto: SetMessageReactionDto) {
    const membership = await this.assertMember(userId, conversationId);
    await this.assertNotBlockedInDirectConversation(userId, conversationId);
    const message = await this.prisma.message.findFirst({ where: { id: messageId, conversationId, deletedAt: null }, select: { id: true } });
    if (!message) throw new NotFoundException('Message not found');
    return this.prisma.$transaction(async (tx) => {
      await this.lockMessageWriteAuthorization(tx, userId, conversationId, membership.conversation.type === 'DIRECT');
      // Serialize reaction writes with deletion. If deletion won the row lock,
      // this predicate returns no row and no reaction can be recreated.
      const activeMessage = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Message"
        WHERE "id" = ${messageId}::uuid AND "conversationId" = ${conversationId}::uuid
          AND "deletedAt" IS NULL FOR UPDATE`;
      if (activeMessage.length === 0) throw new NotFoundException('Message not found');
      const reaction = await tx.reaction.upsert({
        where: { messageId_userId: { messageId, userId } },
        create: { messageId, userId, emoji: dto.emoji },
        update: { emoji: dto.emoji },
        select: { id: true, messageId: true, userId: true, emoji: true, createdAt: true },
      });
      await tx.outboxEvent.create({ data: { eventType: 'message:reaction', aggregateId: conversationId, payload: { ...reaction, conversationId, action: 'added' } } });
      return { reaction };
    });
  }
  async removeReaction(userId: string, conversationId: string, messageId: string) {
    const membership = await this.assertMember(userId, conversationId);
    await this.assertNotBlockedInDirectConversation(userId, conversationId);
    const message = await this.prisma.message.findFirst({ where: { id: messageId, conversationId, deletedAt: null }, select: { id: true } });
    if (!message) throw new NotFoundException('Message not found');
    return this.prisma.$transaction(async (tx) => {
      await this.lockMessageWriteAuthorization(tx, userId, conversationId, membership.conversation.type === 'DIRECT');
      const activeMessage = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Message"
        WHERE "id" = ${messageId}::uuid AND "conversationId" = ${conversationId}::uuid
          AND "deletedAt" IS NULL FOR UPDATE`;
      if (activeMessage.length === 0) throw new NotFoundException('Message not found');
      const result = await tx.reaction.deleteMany({ where: { messageId, userId } });
      if (result.count === 1) await tx.outboxEvent.create({ data: { eventType: 'message:reaction', aggregateId: conversationId, payload: { messageId, conversationId, userId, action: 'removed' } } });
      return { removed: result.count === 1 };
    });
  }
  async recordReceipt(userId: string, conversationId: string, messageId: string, status: 'delivered' | 'read') {
    const membership = await this.assertMember(userId, conversationId);
    await this.assertNotBlockedInDirectConversation(userId, conversationId);
    const message = await this.prisma.message.findFirst({
      where: { id: messageId, conversationId, deletedAt: null },
      select: { id: true, senderId: true, createdAt: true },
    });
    if (!message) throw new NotFoundException('Message not found');
    if (message.senderId === userId) throw new BadRequestException('You cannot receipt your own message');

    const privacy = await this.prisma.user.findUnique({
      where: { id: userId },
      select: { readReceiptsEnabled: true },
    });
    const maySendReadReceipt = privacy?.readReceiptsEnabled !== false;

    const now = new Date();
    const receipt = await this.prisma.$transaction(async (tx) => {
      await this.lockMessageWriteAuthorization(tx, userId, conversationId, membership.conversation.type === 'DIRECT');
      // Lock the live message row before receipt upsert. This prevents a
      // receipt racing after deletion has purged all existing receipt rows.
      const activeMessage = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Message"
        WHERE "id" = ${messageId}::uuid AND "conversationId" = ${conversationId}::uuid
          AND "deletedAt" IS NULL FOR UPDATE`;
      if (activeMessage.length === 0) throw new NotFoundException('Message not found');
      if (status === 'read') {
        // Keep the private unread cursor even when the user disables read
        // receipts; that preference controls peer-visible receipts only.
        await tx.$executeRaw`UPDATE "Membership"
          SET "lastReadAt" = GREATEST(COALESCE("lastReadAt", "joinedAt"), ${message.createdAt})
          WHERE "conversationId" = ${conversationId}::uuid
            AND "userId" = ${userId}::uuid AND "leftAt" IS NULL`;
      }
      const previous = await tx.messageReceipt.findUnique({
        where: { messageId_userId: { messageId, userId } },
        select: { deliveredAt: true, readAt: true },
      });
      const deliveredAt = previous?.deliveredAt ?? now;
      const readAt = status === 'read' && maySendReadReceipt ? (previous?.readAt ?? now) : previous?.readAt;
      const saved = await tx.messageReceipt.upsert({
        where: { messageId_userId: { messageId, userId } },
        create: {
          messageId,
          userId,
          deliveredAt,
          ...(readAt ? { readAt } : {}),
        },
        update: {
          deliveredAt,
          ...(readAt ? { readAt } : {}),
        },
        select: { messageId: true, userId: true, deliveredAt: true, readAt: true },
      });
      await tx.outboxEvent.create({
        data: { eventType: 'message:receipt', aggregateId: conversationId, payload: saved },
      });
      return saved;
    });
    return { receipt };
  }

  async listPinned(userId: string, conversationId: string) {
    return this.prisma.$transaction(async (tx) => {
      // Hold membership active for the entire read so a concurrent leave or
      // removal cannot pass authorization and then race the message query.
      const active = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Membership"
        WHERE "conversationId" = ${conversationId}::uuid AND "userId" = ${userId}::uuid
          AND "leftAt" IS NULL FOR SHARE`;
      if (active.length === 0) {
        throw new ForbiddenException('You are not an active member of this conversation');
      }
      const messages = await tx.message.findMany({
        where: { conversationId, pinnedAt: { not: null }, deletedAt: null },
        take: 100,
        orderBy: [{ pinnedAt: 'desc' }, { createdAt: 'desc' }],
        select: { id: true, senderId: true, senderDeviceId: true, kind: true, protocolVersion: true, createdAt: true, pinnedAt: true, pinnedById: true },
      });
      return { messages };
    });
  }


  async searchMessages(userId: string, conversationId: string, rawQuery: string) {
    const query = rawQuery.trim();
    if (query.length < 2 || query.length > 80) {
      throw new BadRequestException('Search must contain 2 to 80 characters.');
    }
    await this.assertNotBlockedInDirectConversation(userId, conversationId);
    return this.prisma.$transaction(async (tx) => {
      const active = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Membership"
        WHERE "conversationId" = ${conversationId}::uuid AND "userId" = ${userId}::uuid
          AND "leftAt" IS NULL FOR SHARE`;
      if (active.length === 0) {
        throw new ForbiddenException('You are not an active member of this conversation');
      }
      // Search current server-readable text only; never inspect legacy ciphertext,
      // deleted messages, or attachment metadata.
      const messages = await tx.message.findMany({
        where: {
          conversationId,
          // Keep the authorization predicate in the data query as defense in
          // depth alongside the transaction's membership row lock.
          conversation: { memberships: { some: { userId, leftAt: null } } },
          kind: 'TEXT',
          protocolVersion: 0,
          deletedAt: null,
          content: { contains: query, mode: 'insensitive' },
        },
        orderBy: [{ createdAt: 'desc' }, { id: 'desc' }],
        take: 50,
        select: { id: true, conversationId: true, senderId: true, kind: true,
          content: true, createdAt: true, editedAt: true,
          sender: { select: { username: true, displayName: true } } },
      });
      return { messages, query, hasMore: messages.length === 50 };
    });
  }

  async list(userId: string, conversationId: string, before?: string) {
    return this.prisma.$transaction(async (tx) => {
      const active = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Membership"
        WHERE "conversationId" = ${conversationId}::uuid AND "userId" = ${userId}::uuid
          AND "leftAt" IS NULL FOR SHARE`;
      if (active.length === 0) {
        throw new ForbiddenException('You are not an active member of this conversation');
      }
      let cursor: { id: string; createdAt: Date } | undefined;
      if (before) {
        const exists = await tx.message.findFirst({
          where: { id: before, conversationId },
          select: { id: true, createdAt: true },
        });
        if (!exists) throw new NotFoundException('Message cursor not found');
        cursor = { id: exists.id, createdAt: exists.createdAt };
      }
      const messages = await tx.message.findMany({
        where: {
          conversationId,
          ...(cursor ? {
            OR: [
              { createdAt: { lt: cursor.createdAt } },
              { createdAt: cursor.createdAt, id: { lt: cursor.id } },
            ],
          } : {}),
        },
        take: 51,
        orderBy: [{ createdAt: 'desc' }, { id: 'desc' }],
        select: {
          id: true,
          senderId: true,
          senderDeviceId: true,
          clientMessageId: true,
          kind: true,
          ciphertext: true,
          content: true,
          protocolVersion: true,
          createdAt: true,
          editedAt: true,
          deletedAt: true,
          pinnedAt: true,
          pinnedById: true,
          replyToMessageId: true,
          replyTo: { select: { id: true, kind: true, content: true, protocolVersion: true, deletedAt: true,
            sender: { select: { username: true, displayName: true } } } },
          receipts: { select: { userId: true, deliveredAt: true, readAt: true } },
          reactions: {
            select: { id: true, userId: true, emoji: true, createdAt: true },
            orderBy: { createdAt: 'asc' },
          },
        },
      });
      const hasMore = messages.length > 50;
      const page = hasMore ? messages.slice(0, 50) : messages;
      if (!before) {
        // Advance the private cursor in the same transaction as the authorized
        // history read; older-page pagination never moves it.
        const newestVisible = page.find((message) => message.deletedAt === null);
        if (newestVisible) {
          await tx.$executeRaw`UPDATE "Membership"
            SET "lastReadAt" = GREATEST(COALESCE("lastReadAt", "joinedAt"), ${newestVisible.createdAt})
            WHERE "conversationId" = ${conversationId}::uuid
              AND "userId" = ${userId}::uuid AND "leftAt" IS NULL`;
        }
      }
      return {
        messages: page.map((message) => {
          const { ciphertext, content, ...metadata } = message;
          return {
            ...metadata,
            // Only protocol-v0 rows are legacy plaintext. Never surface the
            // content column for versioned/encrypted envelopes, even if an
            // old or malformed row happens to contain a value there.
            content: message.deletedAt ? '' : message.protocolVersion === 0
              ? content ?? Buffer.from(ciphertext).toString('utf8')
              : '[Older encrypted message — content unavailable]',
            receipts: message.deletedAt ? [] : message.receipts,
            reactions: message.deletedAt ? [] : message.reactions,
            replyTo: message.replyTo ? {
              id: message.replyTo.id,
              kind: message.replyTo.kind,
              content: message.replyTo.deletedAt ? '' : message.replyTo.protocolVersion === 0
                ? message.replyTo.content ?? '' : '[Encrypted message]',
              deletedAt: message.replyTo.deletedAt,
              sender: message.replyTo.sender,
            } : null,
            pinnedAt: message.deletedAt ? null : message.pinnedAt,
            pinnedById: message.deletedAt ? null : message.pinnedById,
          };
        }),
        nextCursor: hasMore ? page[page.length - 1].id : null,
      };
    });
  }
}
