import { Module } from '@nestjs/common';
import { AttachmentsModule } from '../attachments/attachments.module';
import { DeviceBackupsController } from './device-backups.controller';
import { DeviceBackupsService } from './device-backups.service';

@Module({
  imports: [AttachmentsModule],
  controllers: [DeviceBackupsController],
  providers: [DeviceBackupsService],
})
export class DeviceBackupsModule {}
