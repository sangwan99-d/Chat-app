# One-way device backup to the home server

## Data flow

Chat backup is a **one-way copy from each user's authorized device to the operator's private home-server storage**. It does not restore or copy backup content back to a user's device. PostgreSQL stores only per-installation consent and backup-object metadata; file bytes and serialized location/call-log exports are stored in the private S3-compatible object store on the home server.

The API exposes authenticated endpoints:

- `GET /api/v1/backups/status` — consent, usage and quota for the current installation.
- `POST /api/v1/backups/consent` — record explicit category scopes and a consent-policy version after the app has obtained the corresponding OS permissions.
- `DELETE /api/v1/backups/consent` — stop future backup uploads from this installation.
- `POST /api/v1/backups/objects` — legacy small JSON backup upload, capped at 25 MiB.\n- `POST /api/v1/backups/multipart` — create an authenticated 500 MiB maximum multipart session with category, size, SHA-256, modified time and filename metadata.\n- `POST /api/v1/backups/multipart/:id/parts` — reconcile S3 accepted parts and issue fresh short-lived signed URLs for missing 8 MiB parts.\n- `POST /api/v1/backups/multipart/:id/complete` — validate part count/order/sizes, complete the S3 object and commit metadata under the installation and quota checks.\n- `DELETE /api/v1/backups/multipart/:id` — abort an unfinished session and release reserved quota.
- `GET /api/v1/backups/objects` — list the current installation's stored object metadata, newest first, in pages of 50. The response never includes private object keys or storage URLs.
- `DELETE /api/v1/backups/objects/:id` — delete one object owned by the authenticated account and current installation from private object storage and remove its metadata. It never deletes the original file on the device.

Object bytes are written to private S3-compatible storage under a server-generated key. Clients never receive object-store credentials or public object URLs. PostgreSQL contains no raw backup file bytes. Android media/document backup files stream from disk in 8 MiB parts, support up to 500 MiB per object, and resume from a local session journal after a worker/app restart. S3 ListParts is authoritative when resuming. Small location and call-log JSON exports retain the 25 MiB legacy endpoint. The device backup screen lists the current installation's stored copies and allows an individual server copy to be deleted without touching the original device file.

## Home-server networking

The laptop is the primary home-server host and the Realme X7 Pro can be a Tailscale-connected management/monitoring node. Tailscale is suitable for private administration and laptop-to-phone connectivity, but ordinary Chat users cannot reach a Tailscale-only service unless they are explicitly members of that tailnet. For a multi-user public app, the API needs a public HTTPS gateway or relay that authenticates each Chat account and forwards uploads over a private Tailscale path to the laptop. Do not expose PostgreSQL, Redis, the MinIO console, or raw object-store credentials to the public internet.

Set the API's private `S3_ENDPOINT` to the home-server object store. If a reverse proxy is used, expose only the API upload route over HTTPS and keep the object store private. Monitor disk space, snapshots, off-site backups and restore procedures; a single home server is not itself a backup of its own data.

## Permission and platform limits

The mobile client must show a clear in-app explanation before asking for OS permissions. The current disclosure names location and call-history categories and explains their destination and purpose. The current automatic scanner is Android-only. The user must accept a disclosure covering media files, periodic location samples and call-history metadata before permissions are requested. The user grants permissions in the operating system; the app cannot silently bypass revocation or Android/iOS sandbox rules. Scanning is limited to categories and files the OS actually exposes. Android's all-files access is a special, policy-restricted permission and is not guaranteed to be accepted by Google Play. Other apps' private databases, protected app sandboxes, and a full device image are not available to an ordinary app.

Location and call history are separate sensitive categories and are never inferred from media/file permission. The app presents an explicit disclosure before requesting them. Location collection requires foreground and background location permission and records periodic samples only; it is not continuous tracking. Call-log collection uses Android READ_CALL_LOG through the call_log plugin, and is attempted only after the in-app consent flow. Android distribution policy restricts call-log permissions, so this private/sideloaded build must be tested on the target device; permission denial or OS restrictions cause that category to be skipped. iOS does not expose call history to ordinary apps.

The current Android client now shows the permission disclosure, requests Android storage/media permissions, scans accessible shared folders when backup is enabled and again when the app opens, and keeps a local file signature manifest so unchanged files are skipped. Android periodic backup is scheduled through the OS WorkManager hourly when network is connected and battery is not low; Android may delay execution under battery optimization, and users can revoke permissions at any time. Filesystem change notifications are not implemented. Large media/document uploads use resumable S3 multipart sessions; local progress is journaled after each accepted part. Location samples and call-log exports are serialized as bounded JSON backup objects and uploaded through the same authenticated, consent-scoped API. Location samples are collected by the periodic WorkManager task (Android may defer them); call-log exports are capped at the latest 5,000 entries per run. These records are sensitive: keep the object store private, encrypt its volume, restrict operator access and define retention/deletion policies. Background location requires the user to grant Android's separate 'Allow all the time' permission. The web, desktop and iOS clients use a no-op backup implementation because their storage APIs and permission models differ. Do not describe the feature as continuous or cross-platform backup until those platform-specific paths are completed and tested.

## Privacy and operations

- Consent is scoped to the authenticated installation and category list; revocation blocks subsequent uploads.
- Every object is scoped to the authenticated user and installation; object keys are generated by the server.
- The Android client computes SHA-256 in a streaming pass and verifies the same digest while uploading; S3 accepted-part metadata is reconciled by the API. Small legacy JSON uploads are checksum-verified by the API. Both paths deduplicate within an installation/category.
- Per-user quota defaults to 1 GiB and can be changed with `BACKUP_USER_QUOTA_BYTES`.
- Multipart backup objects are limited to 500 MiB each, use 8 MiB parts, and reserve per-user quota before transfer. Legacy small JSON uploads remain limited to 25 MiB. Multipart session expiry cleanup runs every 10 minutes.
- Serve the API only over HTTPS outside local development. Keep the home-server object-store volume encrypted at rest and protect it with filesystem permissions and regular backups.
- Provide a documented data-retention and account-deletion process before enabling backup for public users.
