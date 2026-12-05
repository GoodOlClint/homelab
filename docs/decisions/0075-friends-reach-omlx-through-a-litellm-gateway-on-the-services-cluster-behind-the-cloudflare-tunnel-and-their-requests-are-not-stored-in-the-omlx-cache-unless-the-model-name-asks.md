# ADR 0075 — Friends reach oMLX through a LiteLLM gateway on the services cluster behind the Cloudflare tunnel, and their requests are not stored in the oMLX cache unless the model name asks

- **Status:** Accepted (operator, 2026-12-05)
- **Date:** 2026-12-05
- **Deciders:** operator + agent
- **Context source:** operator session 2026-12-05 ("a simple proxy interface to allow my friends to use oMLX on my network … exposed via cloudflare tunnel and support me provisioning accounts"); plan: [docs/llm-friend-gateway-plan.md](../llm-friend-gateway-plan.md); builds on [ADR 0031](0031-a-three-node-talos-kubernetes-cluster-becomes-the-services-plane-and-the-bootstrap-tier-stays-on-proxmox.md) (services plane), [ADR 0035](0035-p4a-traefik-ingress-on-one-lb-ip-with-a-wildcard-internal-cert-the-infisical-kubernetes-operator-is-the-secret-path-and-homepage-is-the-first-zot-templated-ref.md) (secret path), [ADR 0048](0048-flux-reconciles-the-kubernetes-services-plane-from-the-repo-replacing-the-kubernetes-shell-deploy-layer-in-app-configuration-is-ansible-and-the-talos-lifecycle-stays-on-talos-sh.md) (Flux)

## Context

The M5 Mac Studio serves oMLX to the operator's own apps on the LAN. The operator wants a few friends to use it from the internet with their own tools, wants to create and revoke their access himself, and wants a friend's prompts kept out of oMLX's prompt cache by default.

oMLX has named sub keys, but a sub key carries no rate limit and no model allowlist and may load and import models. oMLX's cache is shared by every caller of a model and its second tier is files on the Studio's SSD. One request header, `X-oMLX-Cache-Store: off`, stops a request from being stored; nothing found stops a request from reusing an already-cached prefix. oMLX profiles hold sampling and template settings and were not found to hold a cache setting.

The repo already has a token-authenticated Cloudflare tunnel on the cluster whose routes are dashboard-managed, and a pattern for trees with their own Postgres.

## Decision

1. **The gateway is LiteLLM in a new Flux tree `llm-gateway`** with its own Postgres and the `pg-backup` include. The image is the upstream container, pinned by tag and digest.
2. **Friends authenticate with LiteLLM keys that the operator mints**, one per friend, each with a model allowlist and rate limits. Friend keys live in LiteLLM's database. No SSO.
3. **The tunnel targets a tracked nginx listener, never LiteLLM itself.** That listener allows three inference routes, denies everything else and caps friends' total concurrent requests. The dashboard path filter is a second layer, not the control.
4. **LiteLLM's admin surface has no Ingress.** The operator reaches it by port-forward, because the shared Traefik listener is reachable from the internet through the Jellyfin relay.
5. **The gateway holds an oMLX sub key, never the main key.**
6. **The cache default is "do not store", the model name is the switch, and nginx applies it after LiteLLM.** Every exposed model is published twice: `<name>` reaches oMLX with `X-oMLX-Cache-Store: off`, `<name>:cache` without it. No client header or body field can change that.
7. **LiteLLM records token counts per key and no prompt text**, on the error path as well.
8. **After any database restore every friend key is deleted and reissued** before the public listener is scaled back up.

## Rejected alternatives

- **oMLX sub keys handed to friends directly through the tunnel.** No per-friend limits, no way to force the cache header, and a sub key can unload the operator's models.
- **A Caddy or nginx key map in front of oMLX with no LiteLLM.** No database and far less code exposed, but no per-friend rate limits or usage counts without log mining, and adding a friend would be a deploy. Revisit if LiteLLM's advisory rate becomes a maintenance burden.
- **A dedicated VM, the mcp gateway's shape (ADR 0052).** It would narrow the pfSense rule to one source address. The operator chose the cluster placement on 2026-12-05; the wider rule is recorded as a consequence.
- **Running the gateway on the Studio.** Puts an internet-facing process on a hand-managed machine outside this repo.
- **A LAN-only Traefik Ingress for the admin UI.** Not LAN-only: the relay forwards public 443 to that listener.
- **Setting the cache header in LiteLLM's model entry.** Depends on how each LiteLLM release merges client-supplied request options.
- **oMLX profiles as the cache switch.** Profiles were not found to carry a cache setting.
- **Letting the client send the cache header.** Works only in clients that can set custom headers; the model name works in all of them.
- **Cloudflare Access in front of the API.** Friends' tools send a bearer key and cannot complete an interactive login; service tokens would be a second credential per friend.

## Consequences

- A second class of internet-reachable app joins the cluster, and this one is reachable without Cloudflare Access. Its public surface is three routes on an nginx listener.
- The pfSense rule that lets the gateway reach oMLX opens the Studio's port 8000 to every pod on the services cluster, because pod egress leaves as the node address.
- A friend's request can still read a prefix cached by another caller; only storing is switched off. A friend who picks `<name>:cache` writes into the cache the operator's apps use.
- New Infisical folder `/llm-gateway` (owner `k8s_apps`), which must join the `infisical_login.yml` loop.
- LiteLLM upgrades become a standing duty: the project had two malicious PyPI releases and several high-severity proxy advisories in 2026.
- The tunnel route is a dashboard hand step, like the existing routes; a mistake there can expose only the nginx listener.
- [cloudflare-tunnel-setup.md](../cloudflare-tunnel-setup.md)'s rule that tunnelled apps sit behind Cloudflare Access gains a named exception.
- Friends' requests end at Cloudflare's 100-second idle limit unless they stream.
