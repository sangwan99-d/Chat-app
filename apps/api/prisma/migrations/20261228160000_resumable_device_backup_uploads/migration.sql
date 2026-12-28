CREATE TABLE "DeviceBackupUploadSession" (
  "id" UUID NOT NULL,
  "userId" UUID NOT NULL,
  "installationId" UUID NOT NULL,
  "category" "DeviceBackupCategory" NOT NULL,
  "objectKey" VARCHAR(255) NOT NULL,
  "uploadId" TEXT,
  "originalName" VARCHAR(255) NOT NULL,
  "mimeType" VARCHAR(128) NOT NULL,
  "sha256" CHAR(64) NOT NULL,
  "sizeBytes" BIGINT NOT NULL,
  "partSizeBytes" INTEGER NOT NULL,
  "partCount" INTEGER NOT NULL,
  "modifiedAt" TIMESTAMP(3),
  "expiresAt" TIMESTAMP(3) NOT NULL,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "DeviceBackupUploadSession_pkey" PRIMARY KEY ("id")
);
CREATE UNIQUE INDEX "DeviceBackupUploadSession_objectKey_key" ON "DeviceBackupUploadSession"("objectKey");
CREATE UNIQUE INDEX "DeviceBackupUploadSession_uploadId_key" ON "DeviceBackupUploadSession"("uploadId");
CREATE INDEX "DeviceBackupUploadSession_userId_expiresAt_idx" ON "DeviceBackupUploadSession"("userId", "expiresAt");
CREATE INDEX "DeviceBackupUploadSession_installationId_expiresAt_idx" ON "DeviceBackupUploadSession"("installationId", "expiresAt");
CREATE INDEX "DeviceBackupUploadSession_expiresAt_idx" ON "DeviceBackupUploadSession"("expiresAt");
ALTER TABLE "DeviceBackupUploadSession" ADD CONSTRAINT "DeviceBackupUploadSession_userId_fkey" FOREIGN KEY ("userId") REFERENCES "User"("id") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "DeviceBackupUploadSession" ADD CONSTRAINT "DeviceBackupUploadSession_installationId_fkey" FOREIGN KEY ("installationId") REFERENCES "ClientInstallation"("id") ON DELETE CASCADE ON UPDATE CASCADE;
