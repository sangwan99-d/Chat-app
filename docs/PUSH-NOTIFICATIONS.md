# Background push notifications — deferred

## Release decision

Background push notifications are intentionally **out of scope for the current release** and are planned for a later release. Do not add Firebase Cloud Messaging, ntfy, UnifiedPush, APNs, push-token registration, notification workers, or push credentials to the current release.

The current application continues to use authenticated Socket.IO realtime delivery while the client is connected. Socket.IO is not background push: messages may not arrive as OS notifications while the app is suspended, terminated, or disconnected.

## Later-release requirements

When this feature is scheduled, evaluate a free/self-hosted Android option against delivery reliability on ordinary Android devices. Any provider choice must document distributor installation requirements, battery restrictions, operational availability, and platform limitations. Keep notification payloads generic and free of message plaintext; fetch content through the authenticated API.

iOS/macOS background push is outside the current platform scope.

## Current status

Deferred by product decision on 2026-12-28. No push provider is selected or integrated. Do not describe background push notifications as implemented or available.
