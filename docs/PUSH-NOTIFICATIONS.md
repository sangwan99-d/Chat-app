# Background push notifications

## Current behavior

Chat currently provides authenticated Socket.IO realtime delivery while a client is connected. A socket connection is not a background push channel: Android and iOS may suspend the app, close its process, or disconnect the socket. The repository does not currently have a complete production push-token registration and delivery implementation.

## Provider decision

For dependable Android background delivery, use Firebase Cloud Messaging (FCM). FCM is free for standard message delivery, but the app operator must own/configure a Firebase project and register the Android application. The app users do not need Firebase accounts or API keys. The operator's server credential must remain on the API host and must never be bundled into Flutter, committed to Git, or sent to clients.

iOS background delivery additionally requires APNs configuration through the Apple Developer account and the iOS app's signing/provisioning setup. iOS/macOS builds are currently out of scope for this repository's CI, so this project should not claim iOS push support.

If the project must avoid all third-party push infrastructure, a self-hosted UnifiedPush-compatible path is possible only when each Android user installs/configures a compatible push distributor. That is not a transparent replacement for FCM and does not guarantee delivery on ordinary stock Android devices without an installed distributor.

## Intended delivery design

1. Flutter requests notification permission at a clear point in onboarding or settings.
2. The app obtains an FCM registration token and sends it to an authenticated API endpoint, scoped to the current user and installation.
3. The API stores only the token, platform, installation ID, timestamps and disabled/invalid state. Tokens are secrets and must never appear in logs or analytics.
4. When a new message is committed, the API creates a durable notification-outbox row in the same database transaction. This prevents a process crash between message commit and push scheduling from silently losing the notification.
5. A background worker claims outbox rows with bounded retries and sends a generic notification through FCM. The payload should contain only the conversation/message identifier and a generic preview policy; do not include sensitive message content unless a separate user-controlled preview setting explicitly permits it.
6. The client receives the push, validates the authenticated session, fetches the message through the normal API, and opens the relevant conversation. Push payloads are hints, not authoritative message data.
7. Logout, installation revocation, token rotation and permission revocation disable or replace the corresponding token. FCM invalid-token responses remove stale registrations.
8. Delivery is at-least-once; clients must deduplicate notifications by message ID. Do not promise exact-once delivery or guaranteed display by the operating system.

## Required operator configuration

- Firebase project with Android app package name matching the Flutter Android application ID.
- FCM enabled for that project.
- Server-side Firebase Admin service account credentials, mounted as a secret or supplied through workload identity. Do not put a service-account JSON file in the repository.
- Flutter Android Firebase configuration generated for that same project.
- Android notification channel, runtime notification permission handling, foreground notification behavior and token-refresh handling.
- Integration tests for token ownership, revoked installations, invalid tokens, outbox retries and duplicate delivery.

The repository does not currently contain an operator Firebase project ID, Android Firebase configuration, or service-account credential. Therefore FCM cannot be activated end-to-end until the operator provisions those project-specific values. No credential is required from family users.
