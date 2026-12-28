CREATE TYPE "DeviceBackupCategory" AS ENUM ('PHOTO', 'VIDEO', 'AUDIO', 'DOCUMENT', 'LOCATION', 'CALL_LOG', 'OTHER');

CREATE TABLE "DeviceBackupConsent" (
  "id" UUID NOT NULL,
  "userId" UUID NOT NULL,
  "installationId" UUID NOT NULL,
  "scopes" JSONB NOT NULL,
  "consentVersion" VARCHAR(32) NOT NULL,
  "acceptedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "revokedAt" TIMESTAMP(3),
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "updatedAt" TIMESTAMP(3) NOT NULL,
  CONSTRAINT "DeviceBackupConsent_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "DeviceBackupObject" (
  "id" UUID NOT NULL,
  "userId" UUID NOT NULL,
  "installationId" UUID NOT NULL,
  "category" "DeviceBackupCategory" NOT NULL,
  "objectKey" VARCHAR(255) NOT NULL,
  "originalName" VARCHAR(255) NOT NULL,
  "mimeType" VARCHAR(128) NOT NULL,
  "sha256" CHAR(64) NOT NULL,
  "sizeBytes" BIGINT NOT NULL,
  "modifiedAt" TIMESTAMP(3),
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "deletedAt" TIMESTAMP(3),
  CONSTRAINT "DeviceBackupObject_pkey" PRIMARY KEY ("id")
);

CREATE UNIQUE INDEX "DeviceBackupConsent_userId_installationId_key" ON "DeviceBackupConsent"("userId", "installationId");
CREATE INDEX "DeviceBackupConsent_installationId_revokedAt_idx" ON "DeviceBackupConsent"("installationId", "revokedAt");
CREATE UNIQUE INDEX "DeviceBackupObject_objectKey_key" ON "DeviceBackupObject"("objectKey");
CREATE UNIQUE INDEX "DeviceBackupObject_installationId_category_sha256_key" ON "DeviceBackupObject"("installationId", "category", "sha256");
CREATE INDEX "DeviceBackupObject_userId_category_createdAt_idx" ON "DeviceBackupObject"("userId", "category", "createdAt");
CREATE INDEX "DeviceBackupObject_installationId_deletedAt_idx" ON "DeviceBackupObject"("installationId", "deletedAt");

ALTER TABLE "DeviceBackupConsent" ADD CONSTRAINT "DeviceBackupConsent_userId_fkey" FOREIGN KEY ("userId") REFERENCES "User"("id") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "DeviceBackupConsent" ADD CONSTRAINT "DeviceBackupConsent_installationId_fkey" FOREIGN KEY ("installationId") REFERENCES "ClientInstallation"("id") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "DeviceBackupObject" ADD CONSTRAINT "DeviceBackupObject_userId_fkey" FOREIGN KEY ("userId") REFERENCES "User"("id") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "DeviceBackupObject" ADD CONSTRAINT "DeviceBackupObject_installationId_fkey" FOREIGN KEY ("installationId") REFERENCES "ClientInstallation"("id") ON DELETE CASCADE ON UPDATE CASCADE;
