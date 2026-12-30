import { BadRequestException, ForbiddenException, Injectable, NotFoundException } from '@nestjs/common';
import { ConversationType, MemberRole, Prisma } from '@prisma/client';
import { PrismaService } from '../database/prisma.service';
import { AddGroupMembersDto, CreateConversationDto } from './conversation.dto';

@Injectable()
export class ConversationsService {
  constructor(private readonly prisma: PrismaService) {}

  private normalizeMemberUsername(rawUsername: string) {
    const username = rawUsername.trim().toLowerCase();
    if (!/^[a-z0-9_]{3,32}$/.test(username)) {
      throw new BadRequestException('Username must contain 3 to 32 letters, numbers or underscores.');
    }
    return username;
  }

  async create(userId: string, dto: CreateConversationDto) {
    const usernames = [...new Set(dto.participantUsernames.map((name) => name.toLowerCase()))];
    if (usernames.length !== dto.participantUsernames.length) {
      throw new BadRequestException('Participant usernames must be unique');
    }
    const users = await this.prisma.user.findMany({
      where: { username: { in: usernames } },
      select: { id: true, username: true },
    });
    if (users.length !== usernames.length) throw new NotFoundException('One or more participants were not found');
    if (users.some((user) => user.id === userId)) throw new BadRequestException('Do not include yourself as a participant');
    if (dto.type === ConversationType.DIRECT && users.length !== 1) {
      throw new BadRequestException('A direct conversation must have exactly one other participant');
    }
    if (dto.type === ConversationType.GROUP && users.length < 1) {
      throw new BadRequestException('A group must have at least one other participant');
    }

    const createConversation = (tx: any) => tx.conversation.create({
      data: {
        type: dto.type,
        title: dto.type === ConversationType.GROUP ? dto.title?.trim() || null : null,
        memberships: {
          create: [
            { userId, role: MemberRole.OWNER },
            ...users.map((user) => ({ userId: user.id, role: MemberRole.MEMBER })),
          ],
        },
      },
      select: { id: true, type: true, title: true, createdAt: true },
    });

    if (dto.type === ConversationType.DIRECT) {
      const peerId = users[0].id;
      return this.prisma.$transaction(async (tx) => {
        // Lock both user rows in a stable order. Concurrent direct-chat creates
        // for the same pair serialize, and a concurrent block insert must wait
        // for these locks before its foreign-key check can complete.
        await tx.$queryRaw`SELECT "id" FROM "User"
          WHERE "id" IN (${userId}::uuid, ${peerId}::uuid)
          ORDER BY "id" FOR UPDATE`;

        const blocked = await tx.userBlock.findFirst({
          where: { OR: [
            { blockerId: userId, blockedId: peerId },
            { blockerId: peerId, blockedId: userId },
          ] }, select: { id: true },
        });
        if (blocked) {
          throw new ForbiddenException('A direct conversation cannot be started because one user has blocked the other.');
        }

        const existing = await tx.conversation.findFirst({
          where: {
            type: ConversationType.DIRECT,
            AND: [
              { memberships: { some: { userId, leftAt: null } } },
              { memberships: { some: { userId: peerId, leftAt: null } } },
            ],
          },
          select: { id: true, type: true, createdAt: true },
        });
        if (existing) return { conversation: existing, created: false };
        const conversation = await createConversation(tx);
        return { conversation, created: true };
      });
    }

    const conversation = await createConversation(this.prisma);
    return { conversation, created: true };
  }

  async listMine(userId: string) {
    return this.prisma.$transaction(async (tx) => {
      // Keep every active membership stable until the conversation list,
      // participant previews, preferences and unread counts are assembled.
      const activeMemberships = await tx.$queryRaw<Array<{ id: string }>>`SELECT "id" FROM "Membership"
        WHERE "userId" = ${userId}::uuid AND "leftAt" IS NULL FOR SHARE`;
      if (activeMemberships.length === 0) return { conversations: [] };
    const conversations = await tx.conversation.findMany({
      where: { memberships: { some: { userId, leftAt: null } } },
      orderBy: { updatedAt: 'desc' },
      select: {
        id: true, type: true, title: true, createdAt: true, updatedAt: true,
        memberships: {
          where: { leftAt: null, userId: { not: userId } },
          select: { role: true, user: { select: { id: true, username: true, displayName: true, avatarKey: true } } },
        },
        messages: { take: 1, orderBy: { createdAt: 'desc' },
          select: { id: true, kind: true, senderId: true, createdAt: true, ciphertext: true, content: true, protocolVersion: true, deletedAt: true,
            receipts: { select: { userId: true, deliveredAt: true, readAt: true } } } },
      },
    });
    const conversationIds = conversations.map((item: any) => item.id);
    const [preferences, unreadRows] = await Promise.all([
      tx.membership.findMany({
        where: { userId, leftAt: null, conversationId: { in: conversationIds } },
        select: { conversationId: true, role: true, archivedAt: true, mutedUntil: true, pinnedAt: true },
      }),
      conversationIds.length === 0
        ? Promise.resolve([] as Array<{ conversationId: string; unreadCount: bigint }>)
        : tx.$queryRaw<Array<{ conversationId: string; unreadCount: bigint }>>`
          SELECT m."conversationId" AS "conversationId", COUNT(*)::bigint AS "unreadCount"
          FROM "Message" m
          INNER JOIN "Membership" member
            ON member."conversationId" = m."conversationId"
            AND member."userId" = ${userId}::uuid
            AND member."leftAt" IS NULL
          WHERE m."conversationId" IN (${Prisma.join(conversationIds)})
            AND m."senderId" <> ${userId}::uuid
            AND m."deletedAt" IS NULL
            AND m."createdAt" > GREATEST(COALESCE(member."lastReadAt", member."joinedAt"), member."joinedAt")
          GROUP BY m."conversationId"
        `,
    ]);
    const unreadByConversation = new Map(unreadRows.map((row) => [row.conversationId, Number(row.unreadCount)]));
    const byConversation = new Map(preferences.map((item: any) => [item.conversationId, item]));
    const result = conversations.map((item: any) => ({
      ...item,
      messages: item.messages.map((message: any) => {
        const { ciphertext, content, ...metadata } = message;
        return {
          ...metadata,
          isMine: message.senderId === userId,
          // Only the sender needs recipient-level receipt details. Other members
          // receive no per-user receipt data for someone else's message.
          receipts: message.senderId === userId && !message.deletedAt ? message.receipts : [],
          content: message.deletedAt ? '' : content ??
            (message.protocolVersion === 0 ? Buffer.from(ciphertext).toString('utf8') : ''),
        };
      }),
      myMembership: byConversation.has(item.id) ? { role: byConversation.get(item.id).role } : null,
      myPreferences: byConversation.get(item.id) ?? { archivedAt: null, mutedUntil: null, pinnedAt: null },
      unreadCount: unreadByConversation.get(item.id) ?? 0,
    }));
    result.sort((a: any, b: any) => {
      const aPinned = a.myPreferences.pinnedAt ? new Date(a.myPreferences.pinnedAt).getTime() : 0;
      const bPinned = b.myPreferences.pinnedAt ? new Date(b.myPreferences.pinnedAt).getTime() : 0;
      return bPinned - aPinned || new Date(b.updatedAt).getTime() - new Date(a.updatedAt).getTime();
    });
    return { conversations: result };
    });
  }

  async updatePreferences(userId: string, conversationId: string, archived?: boolean, mutedUntil?: string | null, pinned?: boolean) {
    const membership = await this.prisma.membership.findFirst({
      where: { conversationId, userId, leftAt: null },
      select: { id: true, archivedAt: true, mutedUntil: true, pinnedAt: true },
    });
    if (!membership) throw new NotFoundException('Active conversation membership not found');
    const data: { archivedAt?: Date | null; mutedUntil?: Date | null; pinnedAt?: Date | null } = {};
    if (pinned !== undefined) data.pinnedAt = pinned ? new Date() : null;
    if (archived !== undefined) data.archivedAt = archived ? new Date() : null;
    if (mutedUntil !== undefined) {
      const parsed = mutedUntil === null ? null : new Date(mutedUntil);
      if (parsed && Number.isNaN(parsed.getTime())) throw new BadRequestException('Invalid mute expiry date');
      if (parsed && parsed.getTime() <= Date.now()) throw new BadRequestException('Mute expiry must be in the future');
      data.mutedUntil = parsed;
    }
    const updated = await this.prisma.$transaction(async (tx) => {
      // The active-membership predicate must be part of the write itself.
      // Otherwise a concurrent leave between the preflight read and update
      // could still mutate a departed member's conversation preferences.
      const result = await tx.membership.updateMany({
        where: { id: membership.id, conversationId, userId, leftAt: null },
        data,
      });
      if (result.count !== 1) throw new NotFoundException('Active conversation membership not found');
      return tx.membership.findFirst({
        where: { id: membership.id, conversationId, userId, leftAt: null },
        select: { archivedAt: true, mutedUntil: true, pinnedAt: true },
      });
    });
    if (!updated) throw new NotFoundException('Active conversation membership not found');
    return { preferences: { archived: updated.archivedAt !== null, archivedAt: updated.archivedAt, mutedUntil: updated.mutedUntil, pinned: updated.pinnedAt !== null, pinnedAt: updated.pinnedAt } };
  }

  private async requireGroupManager(userId: string, conversationId: string) {
    const conversation = await this.prisma.conversation.findUnique({
      where: { id: conversationId },
      select: { id: true, type: true, memberships: {
        where: { userId, leftAt: null }, select: { role: true },
      } },
    });
    if (!conversation) throw new NotFoundException('Conversation not found');
    if (conversation.type !== ConversationType.GROUP) throw new BadRequestException('This action is only available in groups');
    const role = conversation.memberships[0]?.role;
    if (role !== MemberRole.OWNER && role !== MemberRole.ADMIN) {
      throw new ForbiddenException('Only group owners and admins can manage members');
    }
    return role;
  }

  async updateGroup(userId: string, conversationId: string, title: string) {
    await this.requireGroupManager(userId, conversationId);
    const conversation = await this.prisma.$transaction(async (tx) => {
      // Serialize group metadata changes with roster changes, then recheck
      // manager privileges so a concurrent demotion cannot authorize a rename.
      await tx.$queryRaw`SELECT "id" FROM "Conversation" WHERE "id" = ${conversationId}::uuid FOR UPDATE`;
      const actor = await tx.membership.findFirst({
        where: { conversationId, userId, leftAt: null },
        select: { role: true },
      });
      if (actor?.role !== MemberRole.OWNER && actor?.role !== MemberRole.ADMIN) {
        throw new ForbiddenException('Only group owners and admins can manage members');
      }
      return tx.conversation.update({
        where: { id: conversationId }, data: { title: title.trim() || null },
        select: { id: true, type: true, title: true, updatedAt: true },
      });
    });
    return { conversation };
  }

  async addGroupMembers(userId: string, conversationId: string, dto: AddGroupMembersDto) {
    await this.requireGroupManager(userId, conversationId);
    const usernames = [...new Set(dto.usernames.map((name) => name.toLowerCase()))];
    if (usernames.length !== dto.usernames.length) throw new BadRequestException('Usernames must be unique');
    const users = await this.prisma.user.findMany({
      where: { username: { in: usernames } }, select: { id: true, username: true },
    });
    if (users.length !== usernames.length) throw new NotFoundException('One or more users were not found');
    if (users.some((user) => user.id === userId)) throw new BadRequestException('You are already a group member');
    const existing = await this.prisma.membership.findMany({
      where: { conversationId, userId: { in: users.map((user) => user.id) }, leftAt: null },
      select: { userId: true },
    });
    if (existing.length) throw new BadRequestException('One or more users are already group members');
    await this.prisma.$transaction(async (tx) => {
      // Serialize concurrent add-member requests for this group so they cannot
      // both pass the capacity check against the same stale roster.
      await tx.$queryRaw`SELECT "id" FROM "Conversation" WHERE "id" = ${conversationId}::uuid FOR UPDATE`;

      // Authorization and duplicate checks must use the roster protected by
      // the same lock as the capacity check, not the earlier preflight reads.
      const actorMembership = await tx.membership.findFirst({
        where: { conversationId, userId, leftAt: null },
        select: { role: true },
      });
      if (actorMembership?.role !== MemberRole.OWNER && actorMembership?.role !== MemberRole.ADMIN) {
        throw new ForbiddenException('Only group owners and admins can manage members');
      }
      const activeTargets = await tx.membership.findMany({
        where: { conversationId, userId: { in: users.map((user) => user.id) }, leftAt: null },
        select: { userId: true },
      });
      if (activeTargets.length) {
        throw new BadRequestException('One or more users are already group members');
      }

      const activeCount = await tx.membership.count({
        where: { conversationId, leftAt: null },
      });
      if (activeCount + users.length > 100) {
        throw new BadRequestException('A group can have at most 100 active members');
      }
      for (const user of users) {
        await tx.membership.upsert({
          where: { conversationId_userId: { conversationId, userId: user.id } },
          create: { conversationId, userId: user.id, role: MemberRole.MEMBER },
          update: { role: MemberRole.MEMBER, leftAt: null, joinedAt: new Date() },
        });
      }
    });
    return { added: users.map(({ id, username }) => ({ id, username })) };
  }

  async updateGroupMemberRole(actorId: string, conversationId: string, username: string,
    role: 'ADMIN' | 'MEMBER') {
    const normalizedUsername = this.normalizeMemberUsername(username);
    const conversation = await this.prisma.conversation.findUnique({
      where: { id: conversationId },
      select: { id: true, type: true, memberships: {
        where: { userId: actorId, leftAt: null }, select: { role: true },
      } },
    });
    if (!conversation) throw new NotFoundException('Conversation not found');
    if (conversation.type !== ConversationType.GROUP) throw new BadRequestException('This action is only available in groups');
    if (conversation.memberships[0]?.role !== MemberRole.OWNER) {
      throw new ForbiddenException('Only the group owner can change member roles');
    }

    const updated = await this.prisma.$transaction(async (tx) => {
      // Serialize role changes with member additions and other role changes.
      await tx.$queryRaw`SELECT "id" FROM "Conversation" WHERE "id" = ${conversationId}::uuid FOR UPDATE`;
      const actor = await tx.membership.findFirst({
        where: { conversationId, userId: actorId, leftAt: null },
        select: { role: true },
      });
      if (actor?.role !== MemberRole.OWNER) {
        throw new ForbiddenException('Only the group owner can change member roles');
      }

      const target = await tx.membership.findFirst({
        where: { conversationId, leftAt: null, user: { username: normalizedUsername } },
        select: { id: true, userId: true, role: true },
      });
      if (!target) throw new NotFoundException('Active group member not found');
      if (target.role === MemberRole.OWNER) {
        throw new ForbiddenException('The group owner role cannot be changed here');
      }
      if (target.role === role) return false;
      await tx.membership.update({ where: { id: target.id }, data: { role } });
      return true;
    });
    return { updated, username: normalizedUsername, role };
  }

  async removeGroupMember(actorId: string, conversationId: string, username: string) {
    const normalizedUsername = this.normalizeMemberUsername(username);
    const conversation = await this.prisma.conversation.findUnique({
      where: { id: conversationId },
      select: { id: true, type: true },
    });
    if (!conversation) throw new NotFoundException('Conversation not found');
    if (conversation.type !== ConversationType.GROUP) throw new BadRequestException('This action is only available in groups');

    await this.prisma.$transaction(async (tx) => {
      // Serialize removals/leaves with additions and role changes so the
      // actor's authority and the target's role are checked against one roster.
      await tx.$queryRaw`SELECT "id" FROM "Conversation" WHERE "id" = ${conversationId}::uuid FOR UPDATE`;

      const actor = await tx.membership.findFirst({
        where: { conversationId, userId: actorId, leftAt: null },
        select: { id: true, role: true },
      });
      if (!actor) throw new ForbiddenException('You are not an active member of this group');

      const target = await tx.membership.findFirst({
        where: { conversationId, leftAt: null, user: { username: normalizedUsername } },
        select: { id: true, userId: true, role: true },
      });
      if (!target) throw new NotFoundException('Active group member not found');

      const isSelf = target.userId === actorId;
      const isManager = actor.role === MemberRole.OWNER || actor.role === MemberRole.ADMIN;
      if (!isSelf && !isManager) {
        throw new ForbiddenException('Only group owners and admins can remove members');
      }
      if (target.role === MemberRole.OWNER) {
        throw new ForbiddenException('The group owner cannot be removed');
      }
      if (!isSelf && actor.role === MemberRole.ADMIN && target.role === MemberRole.ADMIN) {
        throw new ForbiddenException('Admins cannot remove another admin');
      }

      await tx.membership.update({ where: { id: target.id }, data: { leftAt: new Date() } });
    });
    return { removed: true, username: normalizedUsername };
  }

  async leaveGroup(userId: string, conversationId: string) {
    await this.prisma.$transaction(async (tx) => {
      // Serialize departures with ownership transfers and roster changes.
      await tx.$queryRaw`SELECT "id" FROM "Conversation" WHERE "id" = ${conversationId}::uuid FOR UPDATE`;
      const conversation = await tx.conversation.findUnique({
        where: { id: conversationId }, select: { type: true },
      });
      if (!conversation) throw new NotFoundException('Conversation not found');
      if (conversation.type !== ConversationType.GROUP) {
        throw new BadRequestException('Only group members can leave a group');
      }
      const member = await tx.membership.findFirst({
        where: { conversationId, userId, leftAt: null },
        select: { id: true, role: true },
      });
      if (!member) throw new NotFoundException('Active group membership not found');
      if (member.role === MemberRole.OWNER) {
        throw new BadRequestException('Transfer group ownership before leaving');
      }
      await tx.membership.update({
        where: { id: member.id }, data: { leftAt: new Date() },
      });
    });
    return { left: true, conversationId };
  }

  async transferGroupOwnership(ownerId: string, conversationId: string, username: string) {
    const normalizedUsername = this.normalizeMemberUsername(username);
    await this.prisma.$transaction(async (tx) => {
      // A conversation row lock makes ownership transfer atomic with all
      // other group roster and role mutations.
      await tx.$queryRaw`SELECT "id" FROM "Conversation" WHERE "id" = ${conversationId}::uuid FOR UPDATE`;
      const conversation = await tx.conversation.findUnique({
        where: { id: conversationId }, select: { type: true },
      });
      if (!conversation) throw new NotFoundException('Conversation not found');
      if (conversation.type !== ConversationType.GROUP) {
        throw new BadRequestException('Ownership can only be transferred for groups');
      }
      const owner = await tx.membership.findFirst({
        where: { conversationId, userId: ownerId, leftAt: null },
        select: { id: true, role: true },
      });
      if (owner?.role !== MemberRole.OWNER) {
        throw new ForbiddenException('Only the current group owner can transfer ownership');
      }
      const target = await tx.membership.findFirst({
        where: { conversationId, leftAt: null, user: { username: normalizedUsername } },
        select: { id: true, userId: true, role: true },
      });
      if (!target) throw new NotFoundException('Active group member not found');
      if (target.userId === ownerId) throw new BadRequestException('You are already the group owner');
      await tx.membership.update({ where: { id: target.id }, data: { role: MemberRole.OWNER } });
      await tx.membership.update({ where: { id: owner.id }, data: { role: MemberRole.ADMIN } });
    });
    return { transferred: true, username: normalizedUsername };
  }
}
