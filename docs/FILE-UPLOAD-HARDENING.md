# File upload hardening and resumable transfers

## Current implementation

- Chat attachments use an authenticated upload-intent endpoint, a short-lived signed S3/MinIO PUT URL, a completion endpoint, and short-lived signed downloads.
- Attachment size is currently capped at 25 MiB. Per-user attachment quota is 500 MiB.
- Device backup uploads are separate authenticated multipart-form requests handled in API memory and are capped at 25 MiB per object. They use SHA-256 validation, duplicate suppression, per-user quota, and retry in the Android worker.
- The home-server deployment requires a reachable HTTPS transfer hostname for signed object URLs. A public API hostname alone does not make MinIO signed URLs reachable.

## Target implementation

Use S3-compatible multipart upload for large chat attachments; do not proxy large files through NestJS memory buffers.

1. **Create upload session:** authenticate the user, verify active conversation membership, validate the requested total size and configured per-user quota, reserve quota transactionally, and create a server-side upload-session record with a random object key, expected size, checksum, expiry, and S3 multipart upload ID.
2. **Issue part URLs:** return short-lived signed UploadPart URLs for bounded parts (target 8 MiB; the final part may be smaller). The API chooses part numbers and never accepts arbitrary object keys from clients.
3. **Transfer and resume:** the client streams file bytes from disk, uploads parts with bounded concurrency, records each completed part's ETag/checksum in a durable local transfer journal, and retries only failed parts. On app restart it asks the authenticated API for the session state and obtains fresh signed URLs for missing parts.
4. **Complete:** the client submits the ordered part-number/ETag list. The API validates ownership, conversation membership, part sequence, expected total size and expiry; asks S3 to complete the multipart upload; then HEAD-checks final object size and checksum metadata before marking the attachment READY.
5. **Abort and cleanup:** provide authenticated cancel, expire abandoned sessions, abort incomplete S3 multipart uploads, release quota only after successful abort/deletion, and reconcile orphaned multipart sessions on a scheduled job.
6. **Download:** keep short-lived signed GET URLs, safe content-disposition headers, membership checks, and the private MinIO network boundary. For very large downloads, use streaming/range-capable signed GETs rather than loading the whole file into memory.

## Required data and safeguards

- Add a dedicated upload-session model/table with owner, conversation, object key, S3 upload ID, expected size, checksum algorithm/value, expiry, state, and timestamps. Store completed part metadata server-side or validate submitted part metadata against ListParts.
- Enforce maximum object size, minimum non-final part size, maximum part count, per-user quota reservations, per-conversation authorization, rate limits, and short signed-URL TTLs.
- Never expose MinIO credentials, bucket listing, multipart upload IDs without authentication, or raw MinIO administration endpoints.
- Treat client-provided filenames and MIME types as untrusted. Keep opaque object keys and safe download headers.
- Avoid buffering large files in NestJS. Flutter should stream from a file path; web should use browser file streams where supported.
- Add tests for interrupted upload/resume, duplicate completion, expired sessions, quota races, revoked membership, malformed part lists, S3 failures, orphan cleanup, and signed URL host/path compatibility.

## Release acceptance

Do not raise the 25 MiB limits or call uploads resumable until the multipart API, database migration, Flutter transfer journal, API/client tests, and mobile-data end-to-end tests all pass. Device-backup large-file chunking is a separate follow-up; do not silently change its current 25 MiB memory-buffered endpoint.

## Home-server transfer gateway

The API's internal S3 endpoint must remain private. Configure a dedicated HTTPS transfer hostname that preserves the signed request host, path, query, and headers and routes only the required S3 object operations. Do not expose the MinIO console, administrative API, bucket listing, or database. If the selected tunnel/proxy cannot preserve S3 signature semantics, implement authenticated API streaming as a separate design rather than making MinIO directly public.

## Status

This document defines the implementation target. The current code is not yet resumable and remains limited to 25 MiB. The production home-server runbook is in PRODUCTION-HOME-SERVER.md.
