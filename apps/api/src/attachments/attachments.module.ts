import { Module } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { S3Client } from '@aws-sdk/client-s3';
import { AttachmentsController } from './attachments.controller';
import { AttachmentsService, ATTACHMENT_PUBLIC_S3, ATTACHMENT_S3 } from './attachments.service';

@Module({
  controllers: [AttachmentsController],
  providers: [
    {
      provide: ATTACHMENT_S3,
      inject: [ConfigService],
      useFactory: (config: ConfigService) => new S3Client({
        region: config.get<string>('S3_REGION') ?? 'us-east-1',
        endpoint: config.get<string>('S3_ENDPOINT') ?? 'http://localhost:9000',
        forcePathStyle: true,
        credentials: {
          accessKeyId: config.get<string>('S3_ACCESS_KEY') ?? 'minioadmin',
          secretAccessKey: config.get<string>('S3_SECRET_KEY') ?? 'minioadmin',
        },
      }),
    },
    {
      provide: ATTACHMENT_PUBLIC_S3,
      inject: [ConfigService],
      useFactory: (config: ConfigService) => new S3Client({
        region: config.get<string>('S3_REGION') ?? 'us-east-1',
        endpoint: config.get<string>('S3_PUBLIC_ENDPOINT') ??
          config.get<string>('S3_ENDPOINT') ?? 'http://localhost:9000',
        forcePathStyle: true,
        credentials: {
          accessKeyId: config.get<string>('S3_ACCESS_KEY') ?? 'minioadmin',
          secretAccessKey: config.get<string>('S3_SECRET_KEY') ?? 'minioadmin',
        },
      }),
    },
    AttachmentsService,
  ],
  exports: [AttachmentsService, ATTACHMENT_S3],
})
export class AttachmentsModule {}
