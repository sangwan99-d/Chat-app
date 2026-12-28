# File upload hardening and resumable transfers

## Current implementation

- Chat attachments retain the original signed single-PUT endpoint for files up to 25 MiB. A new authenticated multipart API now supports resumable chat attachments up to 500 MiB, subject to the existing 500 MiB per-user quota.
- Multipart sessions use 8 MiB parts, short-lived signed UploadPart URLs, server-side ListParts reconciliation, retry by requesting fresh URLs for missing parts, exact part-size/count validation, and an hourly-independent 10-minute cleanup sweeper.
- Flutter uses `PlatformFile.readStream` and buffers only one 8 MiB part at a time; the entire file is never loaded into memory. Chat attachments now support up to 500 MiB.
- Device backup files use a separate authenticated S3 multipart API with 8 MiB parts and a 500 MiB per-object limit. Android hashes files in a streaming pass, uploads directly to signed storage URLs, journals session/part progress locally, retries missing parts, and reconciles progress against S3 after restart. Small location and call-log JSON exports retain the legacy 25 MiB API path.
- The home-server deployment requires a reachable HTTPS transfer hostname for signed object URLs. A public API hostname alone does not make MinIO signed URLs reachable.

## Implemented API

- `POST /conversations/:conversationId/attachments/multipart` reserves quota and creates a multipart S3 upload session. Body: `{ "sizeBytes": 12345678 }`. Maximum size: 500 MiB.
- `POST /conversations/:conversationId/attachments/multipart/:attachmentId/parts` accepts optional `{ "from": 1, "count": 100 }`, returns S3-confirmed completed parts and fresh short-lived URLs for missing parts. Maximum URL batch: 100.
- `POST /conversations/:conversationId/attachments/multipart/:attachmentId/complete` reads parts from S3 itself, validates contiguous numbering and exact reserved byte sizes, completes the object, verifies its final length, and creates the READY attachment record.
- `DELETE /conversations/:conversationId/attachments/multipart/:attachmentId` aborts the S3 multipart upload and releases its reservation.
- Sessions are bound to the authenticated uploader and active conversation membership. Active sessions count against quota. A scheduled cleanup aborts expired S3 sessions and removes abandoned pre-initialization reservations.

The legacy `POST /conversations/:conversationId/attachments` single-PUT route remains available for older clients and retains its 25 MiB cap. The multipart API is the path for new 500 MiB chat uploads.

## Flutter client integration

- The composer uses the file picker's read stream, assembles at most one 8 MiB part in memory, and sends each part directly to its signed S3/MinIO URL. No whole-file byte array or API-server proxy is used.
- The client creates multipart sessions, uploads sequentially with bounded memory, retries transient failures up to four attempts with backoff, and requests a fresh signed URL for each retry.
- A secure local journal persists the attachment/session ID, file identity metadata, message idempotency key, caption, completed part numbers, and submission state. It never stores file bytes, signed URLs, or credentials.
- S3 ListParts is reconciled when a transfer resumes, so the server—not a possibly stale local journal—is authoritative for accepted parts. After an app restart, the user re-selects the same file; its streaming SHA-256 is verified before a completed attachment is reused.
- The UI shows unfinished uploads and confirmed-part progress. Users can remove an unsubmitted transfer; the client aborts its multipart session or deletes an already-completed unattached object.
- A file picker stream is single-use. If a transfer is interrupted or the app restarts, re-select the same file to provide a fresh stream and resume missing parts.
- Android device-backup media/documents use a separate multipart flow up to 500 MiB per object. Location and call-log JSON payloads remain small single-request uploads.

## Required data and safeguards

- The API persists upload-session ownership, conversation, opaque object key, S3 upload ID, expected size, part sizing/count, and expiry. S3 ListParts remains authoritative for accepted part metadata.
- Enforce maximum object size, minimum non-final part size, maximum part count, per-user quota reservations, per-conversation authorization, rate limits, and short signed-URL TTLs.
- Never expose MinIO credentials, bucket listing, multipart upload IDs without authentication, or raw MinIO administration endpoints.
- Treat client-provided filenames and MIME types as untrusted. Keep opaque object keys and safe download headers.
- Avoid buffering large files in NestJS or Flutter. The client consumes the file picker's streaming read handle and only holds one bounded part at a time.
- Add tests for interrupted upload/resume, duplicate completion, expired sessions, quota races, revoked membership, malformed part lists, S3 failures, orphan cleanup, and signed URL host/path compatibility.

## Release acceptance

Chat attachment uploads/downloads and Android device-backup media/document uploads now use bounded streaming. Native attachment downloads resume from persistent partial files with HTTP Range requests; web downloads use the browser's native download manager. Backup uploads use server-owned multipart sessions and a local journal. Release acceptance still requires the CI matrix and real MinIO/home-server interrupted-transfer tests.

## Large-file downloads\n\n- Android and desktop download to a persistent app-support `Chat Downloads` directory using streamed HTTP response chunks; partial files survive app restarts. Each retry obtains a fresh signed URL and requests the remaining byte range. The completed file is offered to the platform save dialog when available.\n- Web uses a direct browser download link to the signed URL so the browser streams the response without creating a large Dart byte array. Browser-managed retry/resume behavior is controlled by the browser.\n- The native client currently enforces a 500 MiB download cap and validates the final size against message metadata.\n\n## Home-server transfer gateway

The API's internal S3 endpoint must remain private. Configure a dedicated HTTPS transfer hostname that preserves the signed request host, path, query, and headers and routes only the required S3 object operations. Do not expose the MinIO console, administrative API, bucket listing, or database. If the selected tunnel/proxy cannot preserve S3 signature semantics, implement authenticated API streaming as a separate design rather than making MinIO directly public.

## Status

The API and Flutter client now implement resumable 500 MiB chat attachments and Android backup objects with 8 MiB streaming parts. Native chat downloads are also streamed and resumable. CI and real object-storage end-to-end validation are still required before production readiness. The production home-server runbook is in PRODUCTION-HOME-SERVER.md.
