# MVP release checklist

This checklist separates repository implementation from release evidence. A checked item means the feature has been implemented in code or documented; it does not imply a successful build, test run, deployment, or independent security review.

## Core product path

- [x] Account registration and sign-in with Argon2id password hashing; account creation and initial session issuance commit atomically.
- [x] Shared per-normalized-identifier/client-IP login throttling and per-IP registration throttling across API replicas; both fail closed if Redis protection is unavailable.
- [x] Short-lived access tokens and rotating refresh sessions, with individual and bulk remote installation revocation that also revokes associated sessions and cryptographic device registrations.
- [x] Flutter sign-out waits for an in-flight refresh rotation before revoking the current refresh session; concurrent sign-out callers share completion and realtime token retrieval rechecks sign-out state.
- [x] Direct and group conversations with membership/role enforcement.
- [x] Server-readable text message send and history APIs.
- [x] Message idempotency and transactional outbox events; Flutter persists and reuses secure retry IDs for unchanged text messages after uncertain sends, with per-conversation serialization across active thread views. Attachment sends retain a stable message ID and upload reservation for safe retries while the thread remains open.
- [x] Socket.IO delivery, reconnect history reconciliation, and presence.
- [x] Delivery/read receipts and private unread counters.
- [x] Typing indicators with server-side membership/session checks, shared account-level rate limiting, and expiry.
- [x] Reactions, message pins, deletion tombstones, 15-minute sender-only text editing, per-user conversation preferences, and scoped conversation text search.
- [x] Blocking and privacy controls, including membership-window-bounded account exports that redact deleted content and omit retained legacy payload bytes for deleted messages. Exports use a single repeatable-read database snapshot so concurrent membership changes cannot mix authorization windows and message data.
- [x] Private MinIO/S3-compatible attachment upload/download path with limits, signed URLs, safe-integer size validation, UUID route validation, recoverable expired-upload and user-requested deletion cleanup, and 24-hour orphaned READY-upload reconciliation.
- [x] Explicitly consented Android one-way device backup with category-scoped permissions, periodic WorkManager sync, per-installation quota and checksum validation, duplicate suppression, authenticated backup inventory, and per-object server-copy deletion.
- [x] Local Docker Compose backend stack for PostgreSQL, Redis, MinIO, and the API.
- [x] API container uses a non-root user, read-only root filesystem, dropped Linux capabilities, no-new-privileges, and a bounded temporary filesystem.
- [x] API validates security-sensitive runtime configuration before opening its listener, loads local environment files before validation, and supports graceful SIGTERM/SIGINT shutdown hooks.
- [x] Readiness probes bound PostgreSQL and Redis checks to three seconds so an unresponsive dependency cannot leave orchestrator probes hanging indefinitely. Regression coverage exercises both a stalled PostgreSQL probe and a stalled Redis probe.
- [x] API JSON request bodies are capped at 768 KiB (enough for the maximum valid 20-package MLS publication batch); API responses are private/no-store and include anti-sniffing, frame-denial, restrictive permissions, and data-only Content Security Policy headers. File bytes bypass the API and use the private object-storage transfer path.
- [x] API DTOs reject whitespace-only messages, edits, profile names, search queries, auth identifiers (trimmed and case-normalized for login and throttling), installation/device labels, and conversation/group titles; participant arrays validate each username and enforce uniqueness/size limits. User search enforces its 32-character bound at the service boundary, and block/unblock paths normalize and validate usernames before database access.
- [x] Flutter client code targets Android, iOS, Web, Windows, macOS, and Linux.
- [x] In-app privacy notice explains server-readable messages and files, server-operator access, private object storage, account exports, and the need for HTTPS.

## Explicitly not in this MVP

- [ ] End-to-end encryption for messages or attachments. The server can read content.
- [ ] Background push notifications; realtime delivery requires a connected client.
- [ ] Voice/video calls.
- [ ] Email verification and account recovery.
- [ ] Production-grade deployment automation, observability, and backup/restore drills.
- [ ] Independent security review and penetration testing.

## Required verification before calling the release complete

- [ ] Install dependencies from a clean checkout using documented commands.
- [ ] Apply Prisma migrations to a clean PostgreSQL database.
- [ ] Build the API and run API unit/integration tests.
- [ ] Run Flutter analyze and the mobile test suite.
- [ ] Verify registration, login, refresh rotation, logout, individual remote installation revocation, and bulk sign-out of all other installations while preserving the current device.
- [ ] Verify REST and Socket.IO reject malformed bearer headers, malformed access-token identity claims, and revoked sessions; verify database outages fail closed without misclassifying credentials.
- [ ] Verify direct and group message send, history pagination, realtime delivery, reconnect sync, and unread counts on two clients.
- [ ] Verify block behavior, group permissions, receipts, reactions, pins, deletion, 15-minute text editing (including realtime sync and expiry), typing expiry, and rejection of unsafe FILE metadata (path/control-character filenames, unknown fields, invalid captions).
- [ ] Verify attachment upload, exact-size completion with automatic cleanup of wrong-sized uploads, download authorization and forced `application/octet-stream` / attachment / private-no-store response headers, quota/size boundaries, expiry cleanup, orphaned READY-upload reconciliation after its grace period, failed-send cleanup, and app-restart attachment recovery.
- [ ] Verify Android emulator, physical Android device, web, and desktop platform configurations that are intended for the first release.
- [ ] Deploy behind HTTPS with non-example secrets, restricted CORS, private data services, backups, and monitoring.
- [ ] If attachments are enabled in production, verify both internal and client-facing S3 endpoints use HTTPS and non-default storage credentials.
- [ ] Confirm the user-facing privacy notice clearly states that message and file contents are server-readable.
- [ ] Verify the API container starts and completes Prisma migrations with its non-root user, read-only filesystem, and dropped capabilities.

## Release rule

Do not mark the MVP production-ready until the required verification items have evidence. Do not run CI automatically during the current implementation phase; the repository workflow is intentionally paused and must be re-enabled deliberately when the user is ready for validation.
