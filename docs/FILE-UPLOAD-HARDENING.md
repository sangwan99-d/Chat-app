# File upload hardening and resumable transfers

## Current implementation

- Chat attachments retain the original signed single-PUT endpoint for files up to 25 MiB. A new authenticated multipart API now supports resumable chat attachments up to 500 MiB, subject to the existing 500 MiB per-user quota.
- Multipart sessions use 8 MiB parts, short-lived signed UploadPart URLs, server-side ListParts reconciliation, retry by requesting fresh URLs for missing parts, exact part-size/count validation, and an hourly-independent 10-minute cleanup sweeper.
- Multipart API endpoints are documented below. The Flutter transfer journal/streaming integration is not yet implemented, so the existing Flutter client still uses the 25 MiB single-PUT flow.
- Device backup uploads are separate authenticated multipart-form requests handled in API memory and are capped at 25 MiB per object. They use SHA-256 validation, duplicate suppression, per-user quota, and retry in the Android worker.
- The home-server deployment requires a reachable HTTPS transfer hostname for signed object URLs. A public API hostname alone does not make MinIO signed URLs reachable.

## Implemented API

- `POST /conversations/:conversationId/attachments/multipart` reserves quota and creates a multipart S3 upload session. Body: `{ "sizeBytes": 12345678 }`. Maximum size: 500 MiB.
- `POST /conversations/:conversationId/attachments/multipart/:attachmentId/parts` accepts optional `{ "from": 1, "count": 100 }`, returns S3-confirmed completed parts and fresh short-lived URLs for missing parts. Maximum URL batch: 100.
- `POST /conversations/:conversationId/attachments/multipart/:attachmentId/complete` reads parts from S3 itself, validates contiguous numbering and exact reserved byte sizes, completes the object, verifies its final length, and creates the READY attachment record.
- `DELETE /conversations/:conversationId/attachments/multipart/:attachmentId` aborts the S3 multipart upload and releases its reservation.
- Sessions are bound to the authenticated uploader and active conversation membership. Active sessions count against quota. A scheduled cleanup aborts expired S3 sessions and removes abandoned pre-initialization reservations.

The existing `POST /conversations/:conversationId/attachments` single-PUT route remains compatible with the current Flutter client and retains its 25 MiB cap.

## Remaining client integration

Flutter must stream file bytes from disk, upload parts with bounded concurrency, persist attachment ID/part progress in a durable transfer journal, re-request missing part URLs after restart, and call the complete/abort endpoints. Until this is implemented and mobile integration tests pass, the user-facing client is still limited to 25 MiB. Device-backup uploads are a separate flow and remain capped at 25 MiB.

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
