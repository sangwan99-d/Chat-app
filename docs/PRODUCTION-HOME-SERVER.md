# Production deployment: laptop home server

This runbook describes the intended topology for the Chat API and private file store. It is an operator deployment guide, not a claim that a live server has already been provisioned.

## Target topology

```text
Family phones / web clients
        | HTTPS (public)
        v
Public HTTPS ingress (Tailscale Funnel or Cloudflare Tunnel)
        | private tunnel; no inbound router port forwarding
        v
Laptop: reverse proxy -> Chat API (127.0.0.1:3000)
        | Docker private network
        +--> PostgreSQL (not public)
        +--> Redis (not public)
        +--> MinIO S3 API (not public)
        +--> encrypted persistent disk / backup volume

Realme X7 Pro + laptop: Tailscale private administration only
```

Clients must not be required to join the operator's Tailscale tailnet. A Tailscale-only API address works only for tailnet members. For family members outside that tailnet, publish only the HTTPS API ingress.

## Recommended first deployment

1. Keep the laptop on AC power, disable sleep while plugged in, enable automatic OS security updates, and use a dedicated non-admin service account.
2. Install Docker Engine/Desktop and Tailscale on the laptop. Keep the laptop and Realme X7 Pro in the private tailnet for administration.
3. Use a public HTTPS ingress. Tailscale Funnel is the lowest-friction option when enabled for the operator's tailnet; it publishes a selected local service through a Tailscale HTTPS hostname without opening a router port. If Funnel is unavailable or a custom domain is required, use Cloudflare Tunnel to a domain-controlled hostname. Do not expose the Docker host, SSH, database, Redis, MinIO, or MinIO console.
4. Bind the API to loopback on the host. The ingress should forward to `http://127.0.0.1:3000` on the laptop. If a reverse proxy is used, configure WebSocket upgrade support for Socket.IO at `/api/v1/realtime` (namespace path may be Socket.IO's default `/socket.io`; preserve the existing gateway path).
5. Set `NODE_ENV=production`, a unique JWT secret, unique PostgreSQL and MinIO credentials, and an exact HTTPS `CORS_ORIGINS` allowlist. Do not reuse the example values from `.env.example`.
6. Set the API's internal `S3_ENDPOINT` to the private MinIO service address. The `S3_PUBLIC_ENDPOINT` is only for signed URLs and must be reachable over HTTPS by clients. Do not return a private Docker hostname or a localhost URL to phones.
7. Use persistent Docker volumes on an encrypted disk. Back up PostgreSQL and MinIO data to a second independent destination; a second directory on the same laptop disk is not a disaster-recovery copy.
8. Start services, apply migrations, and verify readiness before inviting users.

## Production environment requirements

- `JWT_ACCESS_SECRET`: at least 32 random characters; unique per environment.
- `DATABASE_URL` / `COMPOSE_DATABASE_URL`: strong URL-encoded password and private Postgres hostname.
- `REDIS_URL`: private Redis endpoint and authentication.
- `MINIO_ROOT_USER` / `MINIO_ROOT_PASSWORD`: unique MinIO root credentials.
- `S3_ACCESS_KEY` / `S3_SECRET_KEY`: dedicated least-privilege application credentials, not MinIO root credentials where policy configuration is available.
- `S3_ENDPOINT`: private API-to-MinIO endpoint. Use TLS if it crosses a host or network boundary.
- `S3_PUBLIC_ENDPOINT`: public HTTPS hostname for signed object URLs, if direct signed transfer is enabled. It must resolve to the private storage ingress without exposing the MinIO console or management API.
- `CORS_ORIGINS`: exact HTTPS frontend origins; no wildcard.
- `ATTACHMENTS_ENABLED=true` only after private storage, quotas, backup and HTTPS checks pass.

Never commit production `.env` files, private keys, service-account JSON, or credentials to GitHub. Use the host's secret store or a permission-restricted environment file outside the repository.

## Network exposure checklist

| Service | Public internet | Private laptop / Docker |
|---|---|---|
| HTTPS API + realtime | Yes, through ingress only | API listens on loopback / private Docker network |
| Frontend static hosting | Yes, if used | Not required on the laptop |
| PostgreSQL 5432 | No | Docker network only |
| Redis 6379 | No | Docker network only |
| MinIO S3 9000 | No direct public listener | Docker network only; signed URLs only through a deliberate HTTPS transfer gateway |
| MinIO console 9001 | No | Loopback/admin-only |
| SSH / Docker socket | No | Admin-only; preferably Tailscale SSH or private LAN |

Do not set `API_BIND_ADDRESS=0.0.0.0` or `S3_BIND_ADDRESS=0.0.0.0` for a public deployment. Those are local trusted-LAN testing settings, not production ingress settings.

## File-transfer networking decision

The current attachment implementation creates signed URLs to the S3-compatible object store. A public API hostname alone is not sufficient: the signed URL's host must also be reachable by the client. For the laptop deployment, prefer a dedicated HTTPS transfer hostname that forwards only the required S3 object operations to MinIO, with no console route and no bucket listing. If the chosen tunnel cannot safely route the signed PUT/GET URLs and preserve host/path/signature semantics, proxy file bytes through an authenticated API upload/download gateway instead. Do not make the MinIO service itself internet-facing.

The current application still has a 25 MiB attachment cap and the device-backup endpoint also has a 25 MiB cap. Resumable multipart uploads, upload recovery across app restarts, and a production-safe transfer gateway must be completed and tested before treating large-file transfer as production-ready.

## Operations and recovery

- Configure health checks and alert on API readiness failure, disk usage, MinIO errors, PostgreSQL errors, Redis availability and repeated upload failures.
- Keep at least one encrypted backup copy off the laptop. Test restoration to a clean host on a schedule.
- Define storage quotas, retention, account deletion and backup deletion policies before adding family accounts.
- Document how to rotate JWT, database, Redis and object-store credentials.
- Keep the laptop's firewall enabled. The ingress should be the only public route to the API.
- Confirm the public hostname, TLS certificate, CORS, WebSocket connectivity, signed upload/download reachability and Android background behavior from a phone on mobile data (not only home Wi-Fi).
- Test power loss, router restart, laptop reboot, tunnel reconnect, low disk space and failed object-store writes.

## Deployment status

The repository includes a Docker Compose backend and health endpoints. This runbook does not deploy the laptop, create a public hostname, configure the operator's Tailscale/Cloudflare account, or provision production credentials. Those actions require access to the actual laptop and operator-controlled account settings.
