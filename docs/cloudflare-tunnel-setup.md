# Cloudflare Tunnel — Application Mapping

`cloudflared` runs in the `plex-services` namespace on the cluster (ADR 0037); routes are hand-set in the dashboard and target in-cluster Service DNS.

## Through Cloudflare Tunnel

These services are HTTP-based dashboards, within Cloudflare ToS:

| Subdomain | Target | Port | Notes |
|-----------|--------|------|-------|
| `auth.<media domain>` | `authentik-server.authentik-ext.svc.cluster.local` | 80 | external authentik realm (ADR 0040 P5c, [authentik-setup.md](authentik-setup.md)) |
| `tautulli.<domain>` | plex-services VM | 8181 | Plex analytics |
| `requests.<domain>` | plex-services VM | 5055 | Jellyseerr media requests |
| `grafana.<domain>` | Monitoring VM | 3000 | Dashboards |
| `logs.<domain>` | Monitoring VM | 5080 | OpenObserve log viewer |
| `status.<domain>` | Monitoring VM | 3001 | Uptime Kuma status page |
| `litellm.<public zone>` | `llm-gateway-public.llm-gateway.svc.cluster.local` | 8080 | friend gateway for oMLX (ADR 0075, [plan](llm-friend-gateway-plan.md)); the target is the tracked nginx listener, never `litellm`; add a dashboard path filter on `/v1/` as a second layer; no Access policy (see below) |

Configure these routes in the Cloudflare Zero Trust dashboard under **Networks > Tunnels > <tunnel-name> > Public Hostname**.

## NOT Through Cloudflare Tunnel

These use the VPS WireGuard relay instead:

| Service | Why Not Tunnel | Access Method |
|---------|---------------|---------------|
| Plex media streaming | ToS violation for media traffic | `plex.<media domain>:32400` via VPS relay |
| Valheim game server | UDP, not HTTP | VPS relay UDP 2456-2458 |
| Mobile WireGuard | UDP relay | VPS relay UDP 51820 |

## Access Control

All tunneled applications should be protected with Cloudflare Access policies that authenticate against Authentik (see [authentik-setup.md](authentik-setup.md)).

**Exception: `litellm.<public zone>` has no Access policy** (ADR 0075). Friends' tools send a bearer key and cannot complete an interactive login. The controls instead are the tracked nginx listener behind the route (three inference routes, 404 for everything else, four concurrent connections in total), LiteLLM's per-friend keys, and one Cloudflare WAF rate-limit rule on the hostname. Never point this route at the `litellm` Service: it also serves the admin UI and key API.
