import {
  BadRequestException, Body, Controller, Delete, Param, ParseUUIDPipe, Post, UseGuards,
} from '@nestjs/common';
import { Throttle } from '@nestjs/throttler';
import { CurrentUser } from '../auth/current-user.decorator';
import { AuthenticatedUser, JwtAuthGuard } from '../auth/jwt-auth.guard';
import { CreateAttachmentDto } from './create-attachment.dto';
import { AttachmentsService } from './attachments.service';

@Controller('conversations/:conversationId/attachments')
@UseGuards(JwtAuthGuard)
export class AttachmentsController {
  constructor(private readonly attachments: AttachmentsService) {}

  @Post()
  @Throttle({ default: { limit: 10, ttl: 60_000 } })
  create(
    @CurrentUser() user: AuthenticatedUser,
    @Param('conversationId', new ParseUUIDPipe()) conversationId: string,
    @Body() dto: CreateAttachmentDto,
  ) {
    return this.attachments.createUpload(user.id, conversationId, dto.sizeBytes);
  }

  @Post('multipart')
  @Throttle({ default: { limit: 5, ttl: 60_000 } })
  createMultipart(
    @CurrentUser() user: AuthenticatedUser,
    @Param('conversationId', new ParseUUIDPipe()) conversationId: string,
    @Body() body: { sizeBytes?: unknown },
  ) {
    if (typeof body.sizeBytes !== 'number' || !Number.isSafeInteger(body.sizeBytes)) {
      throw new BadRequestException('sizeBytes must be a safe integer.');
    }
    return this.attachments.createMultipartUpload(user.id, conversationId, body.sizeBytes);
  }

  @Post('multipart/:attachmentId/parts')
  @Throttle({ default: { limit: 30, ttl: 60_000 } })
  multipartParts(
    @CurrentUser() user: AuthenticatedUser,
    @Param('conversationId', new ParseUUIDPipe()) conversationId: string,
    @Param('attachmentId', new ParseUUIDPipe()) attachmentId: string,
    @Body() body: { from?: unknown; count?: unknown },
  ) {
    const from = body.from === undefined ? 1 : body.from;
    const count = body.count === undefined ? 100 : body.count;
    if (typeof from !== 'number' || typeof count !== 'number') {
      throw new BadRequestException('Part range must contain numeric from and count values.');
    }
    return this.attachments.getMultipartParts(user.id, conversationId, attachmentId, from, count);
  }

  @Post('multipart/:attachmentId/complete')
  @Throttle({ default: { limit: 10, ttl: 60_000 } })
  completeMultipart(
    @CurrentUser() user: AuthenticatedUser,
    @Param('conversationId', new ParseUUIDPipe()) conversationId: string,
    @Param('attachmentId', new ParseUUIDPipe()) attachmentId: string,
  ) {
    return this.attachments.completeMultipartUpload(user.id, conversationId, attachmentId);
  }

  @Delete('multipart/:attachmentId')
  @Throttle({ default: { limit: 10, ttl: 60_000 } })
  abortMultipart(
    @CurrentUser() user: AuthenticatedUser,
    @Param('conversationId', new ParseUUIDPipe()) conversationId: string,
    @Param('attachmentId', new ParseUUIDPipe()) attachmentId: string,
  ) {
    return this.attachments.abortMultipartUpload(user.id, conversationId, attachmentId);
  }

  @Post(':attachmentId/complete')
  @Throttle({ default: { limit: 20, ttl: 60_000 } })
  complete(
    @CurrentUser() user: AuthenticatedUser,
    @Param('conversationId', new ParseUUIDPipe()) conversationId: string,
    @Param('attachmentId', new ParseUUIDPipe()) attachmentId: string,
  ) {
    return this.attachments.completeUpload(user.id, conversationId, attachmentId);
  }

  @Post(':attachmentId/download')
  @Throttle({ default: { limit: 30, ttl: 60_000 } })
  download(
    @CurrentUser() user: AuthenticatedUser,
    @Param('conversationId', new ParseUUIDPipe()) conversationId: string,
    @Param('attachmentId', new ParseUUIDPipe()) attachmentId: string,
  ) {
    return this.attachments.createDownload(user.id, conversationId, attachmentId);
  }

  @Delete(':attachmentId')
  @Throttle({ default: { limit: 10, ttl: 60_000 } })
  remove(
    @CurrentUser() user: AuthenticatedUser,
    @Param('conversationId', new ParseUUIDPipe()) conversationId: string,
    @Param('attachmentId', new ParseUUIDPipe()) attachmentId: string,
  ) {
    return this.attachments.remove(user.id, conversationId, attachmentId);
  }
}
