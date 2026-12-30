import { BadRequestException, ForbiddenException, NotFoundException } from '@nestjs/common';
import { ConversationType, MemberRole } from '@prisma/client';
import { ConversationsService } from './conversations.service';

describe('ConversationsService group management', () => {
  const ownerId = 'owner-1';
  const conversationId = 'group-1';
  let prisma: any;
  let service: ConversationsService;

  beforeEach(() => {
    prisma = {
      user: { findMany: jest.fn().mockResolvedValue([{ id: 'user-2', username: 'alice' }]) },
      userBlock: { findFirst: jest.fn().mockResolvedValue(null) },
      conversation: {
        findMany: jest.fn().mockResolvedValue([]),
        findFirst: jest.fn().mockResolvedValue(null),
        create: jest.fn().mockResolvedValue({
          id: 'direct-1', type: ConversationType.DIRECT, title: null, createdAt: new Date(),
        }),
        findUnique: jest.fn().mockResolvedValue({
          id: conversationId, type: ConversationType.GROUP,
          memberships: [{ role: MemberRole.OWNER }],
        }),
        update: jest.fn().mockResolvedValue({ id: conversationId, title: 'Updated', type: ConversationType.GROUP }),
      },
      membership: {
        count: jest.fn().mockResolvedValue(2),
        findMany: jest.fn().mockResolvedValue([]),
        findFirst: jest.fn().mockResolvedValue({
          id: 'membership-2', userId: 'user-2', role: MemberRole.MEMBER,
        }),
        update: jest.fn().mockResolvedValue({}),
        updateMany: jest.fn().mockResolvedValue({ count: 1 }),
        upsert: jest.fn().mockResolvedValue({}),
      },
      $queryRaw: jest.fn().mockResolvedValue([]),
      $transaction: jest.fn().mockImplementation((callback: (transaction: any) => unknown) => callback(prisma)),
    };
    service = new ConversationsService(prisma);
  });


  it('returns per-conversation unread counts for messages after the private read cursor', async () => {
    const timestamp = new Date('2026-12-25T10:00:00.000Z');
    prisma.conversation.findMany = jest.fn().mockResolvedValue([
      { id: 'conversation-a', type: ConversationType.DIRECT, title: null, createdAt: timestamp, updatedAt: timestamp, memberships: [], messages: [] },
      { id: 'conversation-b', type: ConversationType.GROUP, title: 'Team', createdAt: timestamp, updatedAt: timestamp, memberships: [], messages: [] },
    ]);
    prisma.membership.findMany.mockResolvedValue([]);
    prisma.$queryRaw
      .mockResolvedValueOnce([{ id: 'membership-owner' }, { id: 'membership-owner-2' }])
      .mockResolvedValueOnce([{ conversationId: 'conversation-a', unreadCount: 4n }]);

    const result = await service.listMine(ownerId);

    expect(result.conversations.map((item: any) => item.unreadCount)).toEqual([4, 0]);
    expect(prisma.$queryRaw).toHaveBeenCalled();
  });

  it('returns receipt progress only for the caller\'s latest messages', async () => {
    const timestamp = new Date('2026-12-30T10:00:00.000Z');
    const receipt = { userId: 'peer-1', deliveredAt: timestamp, readAt: timestamp };
    prisma.conversation.findMany.mockResolvedValue([
      {
        id: 'sent-conversation', type: ConversationType.DIRECT, title: null,
        createdAt: timestamp, updatedAt: timestamp,
        memberships: [{ role: MemberRole.MEMBER, user: {
          id: 'peer-1', username: 'alice', displayName: 'Alice', avatarKey: null,
        } }],
        messages: [{
          id: 'sent-message', kind: 'TEXT', senderId: ownerId, createdAt: timestamp,
          ciphertext: Buffer.from('hello'), content: 'hello', protocolVersion: 0,
          deletedAt: null, receipts: [receipt],
        }],
      },
      {
        id: 'received-conversation', type: ConversationType.DIRECT, title: null,
        createdAt: timestamp, updatedAt: timestamp,
        memberships: [{ role: MemberRole.MEMBER, user: {
          id: 'peer-2', username: 'bob', displayName: 'Bob', avatarKey: null,
        } }],
        messages: [{
          id: 'received-message', kind: 'TEXT', senderId: 'peer-2', createdAt: timestamp,
          ciphertext: Buffer.from('hi'), content: 'hi', protocolVersion: 0,
          deletedAt: null, receipts: [receipt],
        }],
      },
    ]);
    prisma.membership.findMany.mockResolvedValue([]);
    prisma.$queryRaw
      .mockResolvedValueOnce([{ id: 'active-membership' }])
      .mockResolvedValueOnce([]);

    const result = await service.listMine(ownerId);
    const sent = result.conversations.find((item: any) => item.id === 'sent-conversation');
    const received = result.conversations.find((item: any) => item.id === 'received-conversation');

    expect(sent.messages[0]).toMatchObject({ isMine: true, receipts: [receipt], content: 'hello' });
    expect(received.messages[0]).toMatchObject({ isMine: false, receipts: [], content: 'hi' });
  });

  it('does not list conversations after all active memberships have ended', async () => {
    prisma.$queryRaw.mockResolvedValueOnce([]);
    await expect(service.listMine(ownerId)).resolves.toEqual({ conversations: [] });
    expect(prisma.$queryRaw).toHaveBeenCalled();
    expect(prisma.membership.findMany).not.toHaveBeenCalled();
  });

  it('updates archive and mute preferences only for the caller active membership', async () => {
    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'membership-2', archivedAt: null, mutedUntil: null, pinnedAt: null })
      .mockResolvedValueOnce({ archivedAt: new Date('2026-12-28T12:00:00.000Z'), mutedUntil: new Date('2027-12-28T20:00:00.000Z'), pinnedAt: null });
    await expect(service.updatePreferences(ownerId, conversationId, true, '2027-12-28T20:00:00.000Z')).resolves.toMatchObject({ preferences: { archived: true } });
    expect(prisma.membership.findFirst).toHaveBeenCalledWith({ where: { conversationId, userId: ownerId, leftAt: null }, select: { id: true, archivedAt: true, mutedUntil: true, pinnedAt: true } });
    expect(prisma.membership.updateMany).toHaveBeenCalledWith({ where: { id: 'membership-2', conversationId, userId: ownerId, leftAt: null }, data: { archivedAt: expect.any(Date), mutedUntil: expect.any(Date) } });
  });

  it('pins and unpins only the caller active membership', async () => {
    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'membership-2', archivedAt: null, mutedUntil: null, pinnedAt: null })
      .mockResolvedValueOnce({ archivedAt: null, mutedUntil: null, pinnedAt: new Date('2026-12-06T12:00:00.000Z') });
    await expect(service.updatePreferences(ownerId, conversationId, undefined, undefined, true)).resolves.toMatchObject({ preferences: { pinned: true } });
    expect(prisma.membership.updateMany).toHaveBeenCalledWith({ where: { id: 'membership-2', conversationId, userId: ownerId, leftAt: null }, data: { pinnedAt: expect.any(Date) } });
    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'membership-2', archivedAt: null, mutedUntil: null, pinnedAt: new Date('2026-12-06T12:00:00.000Z') })
      .mockResolvedValueOnce({ archivedAt: null, mutedUntil: null, pinnedAt: null });
    await expect(service.updatePreferences(ownerId, conversationId, undefined, undefined, false)).resolves.toMatchObject({ preferences: { pinned: false } });
  });

  it('rejects preferences for a conversation the user has left', async () => {
    prisma.membership.findFirst.mockResolvedValue(null);
    await expect(service.updatePreferences(ownerId, conversationId, true)).rejects.toBeInstanceOf(NotFoundException);
    expect(prisma.membership.updateMany).not.toHaveBeenCalled();
  });

  it('does not update preferences if the membership was left after the preflight read', async () => {
    prisma.membership.updateMany.mockResolvedValue({ count: 0 });
    await expect(service.updatePreferences(ownerId, conversationId, true))
      .rejects.toBeInstanceOf(NotFoundException);
    expect(prisma.membership.updateMany).toHaveBeenCalledWith({
      where: { id: 'membership-2', conversationId, userId: ownerId, leftAt: null },
      data: { archivedAt: expect.any(Date) },
    });
  });

  it('rejects a mute expiry that is not in the future', async () => {
    await expect(service.updatePreferences(ownerId, conversationId, undefined, '2000-01-01T00:00:00.000Z')).rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.membership.updateMany).not.toHaveBeenCalled();
  });

  it('rejects a direct conversation when either participant has blocked the other', async () => {
    prisma.userBlock.findFirst.mockResolvedValue({ id: 'block-1' });
    await expect(service.create(ownerId, {
      type: ConversationType.DIRECT,
      participantUsernames: ['alice'],
    })).rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.userBlock.findFirst).toHaveBeenCalledWith({
      where: { OR: [
        { blockerId: ownerId, blockedId: 'user-2' },
        { blockerId: 'user-2', blockedId: ownerId },
      ] },
      select: { id: true },
    });
    expect(prisma.conversation.findFirst).not.toHaveBeenCalled();
    expect(prisma.conversation.create).not.toHaveBeenCalled();
  });

  it('creates a direct conversation after locking both users and rechecking blocks', async () => {
    prisma.conversation.findFirst.mockResolvedValue(null);
    await expect(service.create(ownerId, {
      type: ConversationType.DIRECT,
      participantUsernames: ['alice'],
    })).resolves.toMatchObject({ created: true, conversation: { id: 'direct-1' } });
    expect(prisma.$transaction).toHaveBeenCalledTimes(1);
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.userBlock.findFirst).toHaveBeenCalledWith({
      where: { OR: [
        { blockerId: ownerId, blockedId: 'user-2' },
        { blockerId: 'user-2', blockedId: ownerId },
      ] },
      select: { id: true },
    });
    expect(prisma.conversation.findFirst).toHaveBeenCalledTimes(1);
    expect(prisma.conversation.create).toHaveBeenCalledTimes(1);
  });

  it('returns the existing direct conversation instead of creating a duplicate', async () => {
    prisma.conversation.findFirst.mockResolvedValue({
      id: 'existing-direct', type: ConversationType.DIRECT, createdAt: new Date(),
    });
    await expect(service.create(ownerId, {
      type: ConversationType.DIRECT,
      participantUsernames: ['alice'],
    })).resolves.toMatchObject({ created: false, conversation: { id: 'existing-direct' } });
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.conversation.create).not.toHaveBeenCalled();
  });

  it('rejects group management when the conversation does not exist', async () => {
    prisma.conversation.findUnique.mockResolvedValue(null);
    await expect(service.updateGroup(ownerId, conversationId, 'Updated'))
      .rejects.toBeInstanceOf(NotFoundException);
    expect(prisma.conversation.update).not.toHaveBeenCalled();
  });

  it('rejects group management on a direct conversation', async () => {
    prisma.conversation.findUnique.mockResolvedValue({
      id: conversationId, type: ConversationType.DIRECT, memberships: [{ role: MemberRole.OWNER }],
    });
    await expect(service.updateGroup(ownerId, conversationId, 'Updated'))
      .rejects.toBeInstanceOf(BadRequestException);
  });

  it('requires an active owner or admin to rename a group', async () => {
    prisma.conversation.findUnique.mockResolvedValue({
      id: conversationId, type: ConversationType.GROUP, memberships: [],
    });
    await expect(service.updateGroup(ownerId, conversationId, 'Updated'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.conversation.update).not.toHaveBeenCalled();
  });

  it('trims and persists the group title after rechecking manager authority under lock', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce({ role: MemberRole.ADMIN });
    await service.updateGroup(ownerId, conversationId, '  Updated  ');
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.findFirst).toHaveBeenCalledWith({
      where: { conversationId, userId: ownerId, leftAt: null },
      select: { role: true },
    });
    expect(prisma.conversation.update).toHaveBeenCalledWith({
      where: { id: conversationId },
      data: { title: 'Updated' },
      select: { id: true, type: true, title: true, updatedAt: true },
    });
  });

  it('rejects a group rename if manager privileges were lost before the roster lock', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce({ role: MemberRole.MEMBER });
    await expect(service.updateGroup(ownerId, conversationId, 'Updated'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.conversation.update).not.toHaveBeenCalled();
  });

  it('rejects duplicate usernames before querying or writing memberships', async () => {
    await expect(service.addGroupMembers(ownerId, conversationId, { usernames: ['alice', 'ALICE'] }))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.user.findMany).not.toHaveBeenCalled();
    expect(prisma.membership.upsert).not.toHaveBeenCalled();
  });

  it('rejects unknown users without changing membership', async () => {
    prisma.user.findMany.mockResolvedValue([]);
    await expect(service.addGroupMembers(ownerId, conversationId, { usernames: ['missing'] }))
      .rejects.toBeInstanceOf(NotFoundException);
    expect(prisma.membership.upsert).not.toHaveBeenCalled();
  });

  it('rejects adding the acting owner as a participant', async () => {
    prisma.user.findMany.mockResolvedValue([{ id: ownerId, username: 'owner' }]);
    await expect(service.addGroupMembers(ownerId, conversationId, { usernames: ['owner'] }))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.membership.upsert).not.toHaveBeenCalled();
  });

  it('rejects users who are already active members', async () => {
    prisma.membership.findMany.mockResolvedValue([{ userId: 'user-2' }]);
    await expect(service.addGroupMembers(ownerId, conversationId, { usernames: ['alice'] }))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.membership.upsert).not.toHaveBeenCalled();
  });

  it('rejects additions that would exceed the 100-member group limit', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce({ role: MemberRole.OWNER });
    prisma.membership.count.mockResolvedValue(100);
    await expect(service.addGroupMembers(ownerId, conversationId, { usernames: ['alice'] }))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.count).toHaveBeenCalledWith({
      where: { conversationId, leftAt: null },
    });
    expect(prisma.membership.upsert).not.toHaveBeenCalled();
  });

  it('rechecks manager authority after acquiring the group roster lock', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce(null);
    await expect(service.addGroupMembers(ownerId, conversationId, { usernames: ['alice'] }))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.count).not.toHaveBeenCalled();
    expect(prisma.membership.upsert).not.toHaveBeenCalled();
  });

  it('rechecks active target memberships under the roster lock', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce({ role: MemberRole.OWNER });
    prisma.membership.findMany
      .mockResolvedValueOnce([])
      .mockResolvedValueOnce([{ userId: 'user-2' }]);
    await expect(service.addGroupMembers(ownerId, conversationId, { usernames: ['alice'] }))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.count).not.toHaveBeenCalled();
    expect(prisma.membership.upsert).not.toHaveBeenCalled();
  });

  it('adds validated users in a transaction and restores previously left memberships', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce({ role: MemberRole.OWNER });
    await expect(service.addGroupMembers(ownerId, conversationId, { usernames: ['alice'] }))
      .resolves.toEqual({ added: [{ id: 'user-2', username: 'alice' }] });
    expect(prisma.membership.upsert).toHaveBeenCalledWith({
      where: { conversationId_userId: { conversationId, userId: 'user-2' } },
      create: { conversationId, userId: 'user-2', role: MemberRole.MEMBER },
      update: { role: MemberRole.MEMBER, leftAt: null, joinedAt: expect.any(Date) },
    });
    expect(prisma.$transaction).toHaveBeenCalledTimes(1);
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.count).toHaveBeenCalledWith({ where: { conversationId, leftAt: null } });
  });

  it('rejects malformed member usernames before database access', async () => {
    await expect(service.removeGroupMember(ownerId, conversationId, 'x'))
      .rejects.toBeInstanceOf(BadRequestException);
    await expect(service.updateGroupMemberRole(ownerId, conversationId, 'bad name', MemberRole.ADMIN))
      .rejects.toBeInstanceOf(BadRequestException);
    await expect(service.transferGroupOwnership(ownerId, conversationId, 'a'.repeat(33)))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.conversation.findUnique).not.toHaveBeenCalled();
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('rechecks active actor membership under the roster lock before removal', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce(null);
    await expect(service.removeGroupMember(ownerId, conversationId, 'alice'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.findFirst).toHaveBeenCalledTimes(1);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('allows a regular member to leave but not remove someone else', async () => {
    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'actor-membership', role: MemberRole.MEMBER })
      .mockResolvedValueOnce({ id: 'other-membership', userId: 'user-2', role: MemberRole.MEMBER });
    await expect(service.removeGroupMember(ownerId, conversationId, 'alice'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.membership.update).not.toHaveBeenCalled();

    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'actor-membership', role: MemberRole.MEMBER })
      .mockResolvedValueOnce({ id: 'self-membership', userId: ownerId, role: MemberRole.MEMBER });
    await expect(service.removeGroupMember(ownerId, conversationId, 'owner'))
      .resolves.toEqual({ removed: true, username: 'owner' });
    expect(prisma.membership.update).toHaveBeenCalledWith({
      where: { id: 'self-membership' }, data: { leftAt: expect.any(Date) },
    });
  });

  it('prevents admins from removing another admin and protects the owner', async () => {
    prisma.conversation.findUnique.mockResolvedValue({
      id: conversationId, type: ConversationType.GROUP, memberships: [{ role: MemberRole.ADMIN }],
    });
    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'actor-membership', role: MemberRole.ADMIN })
      .mockResolvedValueOnce({ id: 'admin-membership', userId: 'admin-2', role: MemberRole.ADMIN });
    await expect(service.removeGroupMember(ownerId, conversationId, 'admin'))
      .rejects.toBeInstanceOf(ForbiddenException);

    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'actor-membership', role: MemberRole.ADMIN })
      .mockResolvedValueOnce({ id: 'owner-membership', userId: 'owner-2', role: MemberRole.OWNER });
    await expect(service.removeGroupMember(ownerId, conversationId, 'owner'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('allows only the owner to promote or demote active group members', async () => {
    prisma.membership.findFirst
      .mockResolvedValueOnce({ role: MemberRole.OWNER })
      .mockResolvedValueOnce({ id: 'membership-2', userId: 'user-2', role: MemberRole.MEMBER });
    await expect(service.updateGroupMemberRole(ownerId, conversationId, 'alice', MemberRole.ADMIN))
      .resolves.toEqual({ updated: true, username: 'alice', role: MemberRole.ADMIN });
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.update).toHaveBeenCalledWith({
      where: { id: 'membership-2' }, data: { role: MemberRole.ADMIN },
    });
    prisma.conversation.findUnique.mockResolvedValue({
      id: conversationId, type: ConversationType.GROUP, memberships: [{ role: MemberRole.ADMIN }],
    });
    await expect(service.updateGroupMemberRole('admin-1', conversationId, 'alice', MemberRole.MEMBER))
      .rejects.toBeInstanceOf(ForbiddenException);
  });

  it('rechecks owner authority under the group lock before changing a role', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce({ role: MemberRole.ADMIN });
    await expect(service.updateGroupMemberRole(ownerId, conversationId, 'alice', MemberRole.ADMIN))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('does not allow changing the owner role or modifying a missing member', async () => {
    prisma.membership.findFirst.mockResolvedValue({ id: 'owner-membership', userId: ownerId, role: MemberRole.OWNER });
    await expect(service.updateGroupMemberRole(ownerId, conversationId, 'owner', MemberRole.ADMIN))
      .rejects.toBeInstanceOf(ForbiddenException);
    prisma.membership.findFirst.mockResolvedValueOnce({ role: MemberRole.OWNER }).mockResolvedValueOnce(null);
    await expect(service.updateGroupMemberRole(ownerId, conversationId, 'missing', MemberRole.ADMIN))
      .rejects.toBeInstanceOf(NotFoundException);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('returns without writing when a member already has the requested role', async () => {
    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'actor-membership', role: MemberRole.OWNER })
      .mockResolvedValueOnce({ id: 'target-membership', userId: 'user-2', role: MemberRole.MEMBER });
    await expect(service.updateGroupMemberRole(ownerId, conversationId, 'alice', MemberRole.MEMBER))
      .resolves.toEqual({ updated: false, username: 'alice', role: MemberRole.MEMBER });
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('returns not found when the target is not an active member', async () => {
    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'actor-membership', role: MemberRole.OWNER })
      .mockResolvedValueOnce(null);
    await expect(service.removeGroupMember(ownerId, conversationId, 'unknown'))
      .rejects.toBeInstanceOf(NotFoundException);
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('allows a non-owner to leave a group under the roster lock', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce({
      id: 'member-membership', role: MemberRole.MEMBER,
    });
    await expect(service.leaveGroup('member-1', conversationId))
      .resolves.toEqual({ left: true, conversationId });
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.update).toHaveBeenCalledWith({
      where: { id: 'member-membership' }, data: { leftAt: expect.any(Date) },
    });
  });

  it('prevents a group owner from leaving before transferring ownership', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce({
      id: 'owner-membership', role: MemberRole.OWNER,
    });
    await expect(service.leaveGroup(ownerId, conversationId))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('transfers group ownership and demotes the previous owner to admin atomically', async () => {
    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'owner-membership', role: MemberRole.OWNER })
      .mockResolvedValueOnce({ id: 'target-membership', userId: 'user-2', role: MemberRole.MEMBER });
    await expect(service.transferGroupOwnership(ownerId, conversationId, 'ALICE'))
      .resolves.toEqual({ transferred: true, username: 'alice' });
    expect(prisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(prisma.membership.update).toHaveBeenNthCalledWith(1, {
      where: { id: 'target-membership' }, data: { role: MemberRole.OWNER },
    });
    expect(prisma.membership.update).toHaveBeenNthCalledWith(2, {
      where: { id: 'owner-membership' }, data: { role: MemberRole.ADMIN },
    });
  });

  it('rejects ownership transfer by a non-owner', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce({
      id: 'admin-membership', role: MemberRole.ADMIN,
    });
    await expect(service.transferGroupOwnership('admin-1', conversationId, 'alice'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('rejects transferring ownership to a user who is not an active member', async () => {
    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'owner-membership', role: MemberRole.OWNER })
      .mockResolvedValueOnce(null);
    await expect(service.transferGroupOwnership(ownerId, conversationId, 'missing'))
      .rejects.toBeInstanceOf(NotFoundException);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('rejects leaving a direct conversation through the group leave endpoint', async () => {
    prisma.conversation.findUnique.mockResolvedValueOnce({
      id: conversationId, type: ConversationType.DIRECT,
    });
    await expect(service.leaveGroup('member-1', conversationId))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('rejects transferring ownership to the current owner', async () => {
    prisma.membership.findFirst
      .mockResolvedValueOnce({ id: 'owner-membership', role: MemberRole.OWNER })
      .mockResolvedValueOnce({ id: 'owner-membership', userId: ownerId, role: MemberRole.OWNER });
    await expect(service.transferGroupOwnership(ownerId, conversationId, 'owner'))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

  it('rejects ownership transfer when the caller is no longer an active owner', async () => {
    prisma.membership.findFirst.mockResolvedValueOnce(null);
    await expect(service.transferGroupOwnership(ownerId, conversationId, 'alice'))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.membership.update).not.toHaveBeenCalled();
  });

});
