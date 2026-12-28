export const DEVICE_BACKUP_CATEGORIES = [
  'PHOTO', 'VIDEO', 'AUDIO', 'DOCUMENT', 'LOCATION', 'CALL_LOG', 'OTHER',
] as const;

export type DeviceBackupCategory = typeof DEVICE_BACKUP_CATEGORIES[number];

export class SaveDeviceBackupConsentDto {
  scopes!: DeviceBackupCategory[];
  consentVersion!: string;
}

export class UploadDeviceBackupDto {
  category!: DeviceBackupCategory;
  sha256!: string;
  modifiedAt?: string;
}
