# Background push notifications: ntfy + UnifiedPush

## Selected provider

Chat will use **ntfy self-hosted as the UnifiedPush distributor backend**, with the open UnifiedPush protocol for Android delivery. This replaces Firebase Cloud Messaging in the design. The ntfy server can run on the laptop home server and is open-source; the ntfy Android app can act as the on-device distributor. No Firebase project, paid push provider, or API key is needed from family users.

Official references:
- ntfy phone / UnifiedPush: https://docs.ntfy.sh/subscribe/phone/
- UnifiedPush Android distributors: https://unifiedpush.org/users/distributors/
- UnifiedPush Flutter connector: https://pub.dev/packages/unifiedpush
- UnifiedPush Flutter integration: https://unifiedpush.org/developers/flutter/

## Important Android trade-off

UnifiedPush is not preinstalled on every Android device. Each Android device needs a compatible distributor, such as the ntfy Android app or Sunup. The user must choose/enable the distributor once. The Chat app can detect available distributors and register itself, but it cannot silently install a separate distributor app.

A self-hosted ntfy distributor uses a persistent connection on the device. Android battery management can delay or stop background delivery if the distributor is force-stopped, background data is restricted, or battery optimization is aggressive. This is a real trade-off versus FCM; do not promise guaranteed or instant delivery. Provide setup guidance for battery/background restrictions.

UnifiedPush is Android-focused. iOS does not support this same always-on distributor approach because iOS does not permit arbitrary third-party persistent background connections. iOS/macOS push remains out of scope.

## Target architecture

1. The Android Chat client initializes the official Flutter `unifiedpush` connector.
2. The client asks the system for its current/default distributor. If none exists, show an explanation and direct the user to install/configure a compatible distributor (ntfy or Sunup); do not silently fall back to Firebase.
3. UnifiedPush returns a per-installation endpoint and encryption key material. The client sends that registration to the authenticated Chat API, associated with the current user and installation.
4. The API stores the endpoint and public key material as secrets, scoped to that installation. Never log endpoints, tokens, or key material.
5. When a new message is committed, a durable outbox event is created in the same database transaction. A worker claims pending events and sends an encrypted Web Push message to each active recipient endpoint using the Web Push RFCs and VAPID where required by the distributor.
6. The push payload contains only opaque conversation/message IDs and a generic notification hint. It must not contain plaintext message content, phone numbers, or other sensitive data. The app fetches message data through the authenticated API.
7. Token refresh, logout, installation revocation, account deletion, and UnifiedPush unregistration deactivate the corresponding endpoint. Invalid/expired endpoint responses are removed.
8. Delivery is at-least-once. The app deduplicates by message ID; operating-system notification display is not guaranteed.

## Server requirements

- Run ntfy on the laptop home server behind the existing HTTPS ingress, with a persistent volume and an explicit version tag (avoid `latest` in production).
- Do not expose ntfy administration, metrics, or unrelated internal services publicly.
- Configure access controls and rate limits. UnifiedPush registration endpoints are not user authentication for the Chat API; Chat still requires authenticated installation-bound registration.
- The Chat API needs Web Push encryption and VAPID support, durable notification outbox delivery, endpoint CRUD, retry/backoff, and invalid-endpoint cleanup.
- Keep VAPID private keys and all endpoint encryption material on the API host. Never commit secrets or put them in the Flutter app.
- Do not send message plaintext in push payloads. Push is only a wake-up hint.

## Implementation status

The provider decision and deployment architecture are documented here. The repository does not yet have the complete UnifiedPush client registration, API endpoint persistence, Web Push encryption/VAPID sender, transactional push outbox, or Android notification display/tap handling. Those components must be implemented and tested before push notifications are described as active. The Flutter connector package is officially available and supports Android; the application still needs to integrate it.

## Free and self-hosted

The ntfy and UnifiedPush software is open-source and can be self-hosted without a paid push provider. Hosting still requires an internet-reachable HTTPS hostname and an always-on home server. If the laptop is asleep, offline, or disconnected, pushes cannot be delivered until it reconnects.
