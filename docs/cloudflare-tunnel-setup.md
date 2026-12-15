# Cloudflare tunnel

The tunnel publishes a few web pages without opening a port at home. The `cloudflared` program runs in the `plex-services` app on Kubernetes ([ADR 0037](decisions/0037-p4c-plex-services-moves-to-the-cluster-media-rides-a-kubelet-mounted-nfs-pv-postgres-keeps-a-pbs-dump-lane-via-a-locally-built-client-image.md)).

Routes are set by hand in the Cloudflare dashboard, so the dashboard is the real list. This table was corrected from the repository on 2026-12-15 and not compared with the dashboard.

## Pages that use the tunnel

| Address | Sends to | Port | Notes |
|---|---|---|---|
| `auth.<media domain>` | `authentik-server.authentik-ext.svc.cluster.local` | 80 | Login for family ([guide](authentik-setup.md)) |
| `tautulli.<media domain>` | `tautulli.plex-services.svc.cluster.local` | 8181 | Plex statistics |
| `request.<media domain>` | `seerr.plex-services.svc.cluster.local` | 5055 | Media requests |
| `litellm.<public zone>` | `llm-gateway-public.llm-gateway.svc.cluster.local` | 8080 | friend gateway for oMLX (ADR 0075, [plan](llm-friend-gateway-plan.md)); the target is the tracked nginx listener, never `litellm`; add a dashboard path filter on `/v1/` as a second layer; no Access policy (see below) |

Grafana, OpenObserve and Uptime Kuma were listed here before, pointing at a guest that no longer exists. If the dashboard still has those routes, they are dead and can go.

Configure these routes in the Cloudflare Zero Trust dashboard under **Networks > Tunnels > <tunnel-name> > Public Hostname**.

## Services that use the cloud relay instead

| Service | Why Not Tunnel | Access Method |
|---------|---------------|---------------|
| Plex | Cloudflare's terms do not allow video streaming | `plex.<media domain>:32400` |
| Jellyfin | Same | `jellyfin.<media domain>`, port 443 |
| Valheim game server | UDP, not HTTP | VPS relay UDP 2456-2458 |
| Mobile WireGuard | UDP relay | VPS relay UDP 51820 |

## Access Control

All tunneled applications should be protected with Cloudflare Access policies that authenticate against Authentik (see [authentik-setup.md](authentik-setup.md)).

**Exception: `litellm.<public zone>` has no Access policy** (ADR 0075). Friends' tools send a bearer key and cannot complete an interactive login. The controls instead are the tracked nginx listener behind the route (three inference routes, 404 for everything else, four concurrent connections in total), LiteLLM's per-friend keys, and one Cloudflare WAF rate-limit rule on the hostname. Never point this route at the `litellm` Service: it also serves the admin UI and key API.
