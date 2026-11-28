# My Echo Server

> **Moved to Standalone Repository:** The Go / Docker / Unraid companion server is maintained exclusively in its own dedicated repository to keep a single source of truth:
>
> 👉 [**https://github.com/baardove/my-echo-server**](https://github.com/baardove/my-echo-server)

## Quick Links

- **Source Code & Issues:** [github.com/baardove/my-echo-server](https://github.com/baardove/my-echo-server)
- **Prebuilt Multi-Arch Docker Image:** `ghcr.io/baardove/my-echo-server:latest`
- **Unraid Template & Docker Compose:** See [`docker-compose.yml`](https://github.com/baardove/my-echo-server/blob/main/docker-compose.yml) and [`templates/`](https://github.com/baardove/my-echo-server/tree/main/templates) in `my-echo-server`
- **Echo–Radio Sync Protocol (`ERSP v1`):** See [`docs/ECHO_SYNC_PROTOCOL.md`](https://github.com/baardove/my-echo-server/blob/main/docs/ECHO_SYNC_PROTOCOL.md) in `my-echo-server`

## Connecting My Echo Clients

- **macOS (`My Echo`):** Open **Settings (`⌘,`) → My Echo Server (Unraid / Docker)**, enter your server URL (`http://<SERVER-IP>:48721` or your Cloudflare Tunnel domain) and 6-digit Pairing PIN.
- **iOS / iPadOS (`MyEchoiOS`) & Apple TV (`MyEchoTV`):** Enter the server URL + 6-digit Pairing PIN in **Servers** to browse, stream, and control Party Mode without a Mac running.
- **External Sync Clients (ERSP v1, e.g. RadioGC):** Handshake via `GET /api/v2/sync/protocol` and sync via `POST /api/v2/sync/radio` with header `X-Echo-Token: <6-digit PIN>`.
