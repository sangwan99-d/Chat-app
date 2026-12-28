import {
  Body, Controller, Delete, Get, Param, Post, Query, UploadedFile, UseGuards, UseInterceptors,
} from '@nestjs/common';
import { FileInterceptor } from '@nestjs/platform-express';
import { Throttle } from '@nestjs/throttler';
import { CurrentUser } from '../auth/current-user.decorator';
import { AuthenticatedUser, JwtAuthGuard } from '../auth/jwt-auth.guard';
import { DeviceBackupsService } from './device-backups.service';

const MAX_BACKUP_OBJECT_BYTES = 25 * 1024 * 1024;

type UploadedBackup = { buffer: Buffer; size: number; originalname: string; mimetype: string };

@Controller('backups')
@UseGuards(JwtAuthGuard)
export class DeviceBackupsController {
  constructor(private readonly backups: DeviceBackupsService) {}

  @Get('status')
  status(@CurrentUser() user: AuthenticatedUser) {
    return this.backups.status(user.id, user.installationId);
  }

  @Get('objects')
  listObjects(@CurrentUser() user: AuthenticatedUser, @Query('cursor') cursor?: string) {
    return this.backups.listObjects(user.id, user.installationId, cursor);
  }

  @Delete('objects/:id')
  @Throttle({ default: { limit: 10, ttl: 60_000 } })
  deleteObject(@CurrentUser() user: AuthenticatedUser, @Param('id') id: string) {
    return this.backups.deleteObject(user.id, user.installationId, id);
  }

  @Post('consent')
  @Throttle({ default: { limit: 3, ttl: 60_000 } })
  saveConsent(@CurrentUser() user: AuthenticatedUser, @Body() body: { scopes?: unknown; consentVersion?: unknown }) {
    return this.backups.saveConsent(user.id, user.installationId, body.scopes, body.consentVersion);
  }

  @Delete('consent')
  @Throttle({ default: { limit: 3, ttl: 60_000 } })
  revokeConsent(@CurrentUser() user: AuthenticatedUser) {
    return this.backups.revokeConsent(user.id, user.installationId);
  }

  @Post('multipart')
  @Throttle({ default: { limit: 10, ttl: 60_000 } })
  createMultipart(@CurrentUser() user: AuthenticatedUser, @Body() body: {
    category?: unknown; sizeBytes?: unknown; sha256?: unknown; modifiedAt?: unknown; fileName?: unknown;
  }) {
    return this.backups.createMultipartUpload(user.id, user.installationId, body);
  }

  @Post('multipart/:id/parts')
  @Throttle({ default: { limit: 30, ttl: 60_000 } })
  multipartParts(@CurrentUser() user: AuthenticatedUser, @Param('id') id: string) {
    return this.backups.multipartParts(user.id, user.installationId, id);
  }

  @Post('multipart/:id/complete')
  @Throttle({ default: { limit: 10, ttl: 60_000 } })
  completeMultipart(@CurrentUser() user: AuthenticatedUser, @Param('id') id: string) {
    return this.backups.completeMultipartUpload(user.id, user.installationId, id);
  }

  @Delete('multipart/:id')
  @Throttle({ default: { limit: 10, ttl: 60_000 } })
  abortMultipart(@CurrentUser() user: AuthenticatedUser, @Param('id') id: string) {
    return this.backups.abortMultipartUpload(user.id, user.installationId, id);
  }

  @Post('objects')
  @Throttle({ default: { limit: 10, ttl: 60_000 } })
  @UseInterceptors(FileInterceptor('file', { limits: { fileSize: MAX_BACKUP_OBJECT_BYTES, files: 1 } }))
  upload(
    @CurrentUser() user: AuthenticatedUser,
    @Body() body: { category?: unknown; sha256?: unknown; modifiedAt?: unknown },
    @UploadedFile() file?: UploadedBackup,
  ) {
    return this.backups.upload(user.id, user.installationId, body, file);
  }
}
