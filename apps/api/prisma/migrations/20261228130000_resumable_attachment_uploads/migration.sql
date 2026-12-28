CREATE TABLE "AttachmentUploadSession" (
  "id" UUID NOT NULL,
  "conversationId" UUID NOT NULL,
  "uploaderId" UUID NOT NULL,
  "objectKey" VARCHAR(128) NOT NULL,
  "uploadId" TEXT,
  "sizeBytes" BIGINT NOT NULL,
  "partSizeBytes" INTEGER NOT NULL,
  "partCount" INTEGER NOT NULL,
  "expiresAt" TIMESTAMP(3) NOT NULL,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "AttachmentUploadSession_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "AttachmentUploadSession_objectKey_key" UNIQUE ("objectKey"),
  CONSTRAINT "AttachmentUploadSession_uploadId_key" UNIQUE ("uploadId"),
  CONSTRAINT "AttachmentUploadSession_conversationId_fkey"
    FOREIGN KEY ("conversationId") REFERENCES "Conversation"("id") ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT "AttachmentUploadSession_uploaderId_fkey"
    FOREIGN KEY ("uploaderId") REFERENCES "User"("id") ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT "AttachmentUploadSession_sizeBytes_check" CHECK ("sizeBytes" > 0),
  CONSTRAINT "AttachmentUploadSession_partSizeBytes_check" CHECK ("partSizeBytes" >= 5242880),
  CONSTRAINT "AttachmentUploadSession_partCount_check" CHECK ("partCount" BETWEEN 1 AND 10000)
);

CREATE INDEX "AttachmentUploadSession_uploaderId_expiresAt_idx"
  ON "AttachmentUploadSession"("uploaderId", "expiresAt");
CREATE INDEX "AttachmentUploadSession_expiresAt_idx"
  ON "AttachmentUploadSession"("expiresAt");
