# Friend gateway for oMLX: change plan

- **Status:** Built and exposed 2026-12-05
- **Decision record:** [ADR 0075](decisions/0075-friends-reach-omlx-through-a-litellm-gateway-on-the-services-cluster-behind-the-cloudflare-tunnel-and-their-requests-are-not-stored-in-the-omlx-cache-unless-the-model-name-asks.md)

## Goal

Friends of the operator call the M5 Mac Studio's oMLX server from the internet with an OpenAI-compatible base URL and a personal API key. The operator creates and revokes those keys. A friend's prompt is not stored in oMLX's cache unless the request asks for it.

## Interview answers (2026-12-05)

- Friends use their own tools with an API key. No hosted chat page.
- The gateway runs as a Flux tree on the services cluster.
- The operator mints keys. Friends never log in to anything.
- Cache intent is privacy by default, with a per-request way to opt in.

## Existing state this builds on

- oMLX runs on the M5 Studio (Core VLAN, port 8000, plain HTTP, hand-managed, upgraded through the Fleet script `omlx-upgrade.sh`). It has a main key and named sub keys. A sub key reaches the inference API and model load/unload, and nothing under `/admin`.
- oMLX keeps a two-tier prompt cache: memory, then SSD files that survive restarts. The request header `X-oMLX-Cache-Store: off` stops a request's prompt and output from being stored. The request can still reuse a prefix that is already cached. Source: `docs/admin-api.md` in `jundot/omlx` at `main`, read 2026-12-05; not yet exercised on the installed version.
- oMLX profiles are named bundles of sampling and chat-template settings, published as `<model>:<profile>`. No cache setting was found among the profile fields, so profiles are not the mechanism for the cache default. The header is.
- `cloudflared` already runs in the `plex-services` namespace with a token-authenticated tunnel. Its routes are dashboard-managed and target in-cluster Service names across namespaces (`auth.<media domain>` → `authentik-ext`). See [cloudflare-tunnel-setup.md](cloudflare-tunnel-setup.md).
- Trees with an in-tree Postgres include `kubernetes/pg-backup/`. Runtime secrets reach pods only through an `InfisicalSecret`. `k8s_apps` generates secrets with `generate_secret.yml`.
- VM 240's Caddy front door ([ADR 0051](decisions/0051-local-inference-on-vm-240-is-ollama-plus-nvidia-pair-behind-caddy-with-per-client-keys-pair-is-opt-in-and-the-macs-join-only-after-a-cross-vlan-enrollment-gate.md)) is LAN-only and is not touched. Its enrollment gate concerns PAIR membership and does not apply to a routed HTTP client of oMLX.

## Design

```
friend's tool ──HTTPS──> Cloudflare edge ──tunnel──> cloudflared (plex-services ns)
   ──> nginx :8080 "public" (3 allowed routes, 4 connections) ──> LiteLLM :4000 (keys, limits, usage)
   ──> nginx :8081 "upstream" (/nostore sets the cache header, /store removes it) ──HTTP + sub key──> oMLX on the Studio
operator ──kubectl port-forward──> LiteLLM :4000 (admin UI and key API)
```

1. **Tree `kubernetes/llm-gateway/`**, namespace `llm-gateway`: LiteLLM proxy (upstream container image pinned by tag and digest, pulled through `${REGISTRY}`), one nginx Deployment with two listeners, a Postgres StatefulSet on ceph-rbd, and the `../pg-backup` include. LiteLLM needs Postgres for per-user keys. CPU and memory requests on every container, `strategy: Recreate` on anything holding an RWO volume.
2. **The public listener (nginx :8080) is the only thing the tunnel targets.** It is a tracked ConfigMap that allows exactly `POST /v1/chat/completions`, `POST /v1/completions` and `GET /v1/models`, answers 404 to everything else, removes any client-sent `X-oMLX-*` header, and holds a total of 4 concurrent connections (`limit_conn`; the fifth gets 429). LiteLLM's admin UI, key API and SSO routes have no path from the internet even if the dashboard route is edited. The dashboard path filter stays as a second layer.
3. **The cache policy is applied after LiteLLM, by the upstream listener (nginx :8081).** `/nostore/` sets `X-oMLX-Cache-Store: off` on the request to oMLX; `/store/` removes the header. Each exposed model is listed twice in LiteLLM's `config.yaml`: `<name>` with `api_base` on `/nostore/`, and `<name>:cache` on `/store/`. The request chooses by model name. Nothing a client puts in a header or in the request body can change the header oMLX receives, whatever LiteLLM does with it.
4. **Upstream credential** is a dedicated oMLX sub key named `llm-gateway`, never the main key. Per oMLX's documentation a sub key can run inference and also load and import models; it cannot use the rest of the admin API. WP0 records what it can do on the installed version.
5. **No admin Ingress.** Traefik's listener is also reachable from the internet through the Jellyfin relay, so a hostname on it is not LAN-only. The operator reaches the admin UI with `make llm-gateway-admin` (a `kubectl port-forward` to LiteLLM) and creates one key per friend there, with a model allowlist, 30 requests per minute and 2 parallel requests. Deleting the key revokes the friend.
6. **LiteLLM stores no prompt text**: prompt storage in spend logs stays off, database error logging is disabled, no logging callback is configured. Per-key token counts are kept.
7. **Secrets**, new Infisical folder `/llm-gateway`, owner `k8s_apps`: generated `master_key` (must begin `sk-`), `salt_key`, `postgres_password`; operator-entered `omlx_sub_key`. The folder joins the `infisical_login.yml` loop and the ownership table in the same commit. Friend keys live in LiteLLM's Postgres, not in Infisical.
8. **Bindings**: `OMLX_URL` joins the gitignored `cluster-bindings` ConfigMap source. The Studio's address never appears in a tracked file.
9. **Restore rule.** A Postgres dump contains every key that was valid when it was taken, including ones revoked since. After any restore: scale the nginx Deployment to 0, delete every friend key, issue new ones, scale back. This goes in the tree's README section of the plan doc and in `docs/operator-hand-steps.md`.
10. **Exception to [cloudflare-tunnel-setup.md](cloudflare-tunnel-setup.md)'s Access rule**, recorded there: this hostname has no Cloudflare Access policy, because friends' tools send a bearer key and cannot complete an interactive login.

## Hand steps (operator)

| Step | Where | Why it is by hand |
|---|---|---|
| Static DHCP lease for the M5 Studio | pfSense | Its address already moved once; the binding needs a fixed target |
| Allow the three Talos node addresses → Studio TCP 8000 | pfSense | Hand-managed (ADR 0005). Pod egress leaves as the node address, so this opens the port to every pod on the cluster |
| Create sub key `llm-gateway`, store it as `/llm-gateway/omlx_sub_key` | oMLX admin, Infisical | oMLX is hand-managed |
| Public hostname + path filter → `http://llm-gateway-public.llm-gateway.svc.cluster.local:8080` | Cloudflare dashboard | Tunnel routes are dashboard-managed |
| One WAF rate-limit rule on the hostname | Cloudflare dashboard | Blunts key guessing before it reaches the cluster |

## Work packages

Each is one commit or small PR, built by a Sonnet worker under a brief with the check below as its definition of done. Every denial check has a positive control beside it, so a dead upstream cannot pass as a refusal.

1. **WP0, probe (no repo change).** From the workstation with a temporary sub key. Record the installed oMLX version. Checks: a unique 2,000-token prompt sent twice with `X-oMLX-Cache-Store: off` reports `cached_tokens` (prompt tokens served from cache, in the response's usage block) of 0 on the second call, and more than 0 without the header; a missing, a wrong and a deleted sub key are each refused inference while a valid one works; what the sub key can do under `/admin` is written into ADR 0075. If the header is not honoured, stop: the fallback is an oMLX upgrade, decided with the operator.
2. **WP1, secrets and tree, nothing exposed.** `k8s_apps` generation, loader loop, ownership table, tree, Flux `Kustomization`, `make flux-check` green, and the Renovate image matcher extended to read `tag@sha256:…`. Checks: second `make k8s-apps` reports 0 changed; LiteLLM answers liveness in-cluster; a Postgres dump lands in PBS; Renovate's dry run extracts image, tag and digest separately for the LiteLLM reference and reports a known newer tag when the pin is set one release back.
3. **WP2, cache policy.** Checks against a recording test upstream (a throwaway pod that logs request headers) with the pinned LiteLLM image: on both completion routes `<name>` arrives with exactly one `X-oMLX-Cache-Store: off` and `<name>:cache` with none, also when the client sends the header itself and when it sends `extra_headers` in the body. Then against oMLX: the WP0 test through the gateway gives 0 cached tokens on `<name>` and more than 0 on `<name>:cache`.
4. **WP3, public listener, limits, logging.** Checks, all in-cluster against nginx :8080: the three routes work with a test key; `/ui`, `/key/generate`, `/sso/key/generate`, `/health`, `/` and `GET /v1/chat/completions` get 404 and LiteLLM's log shows no such request; with 4 streams held open across two keys and both model names a fifth gets 429 and succeeds after one stream is cancelled; a key limited to one model is refused another; the 31st request in a minute gets 429; a prompt carrying a unique marker, once on success and once on a forced upstream error, leaves the marker absent from pod logs and from a fresh `pg_dump` while the key's token count is present; a Kuma row watches liveness.
5. **WP4, exposure (after the hand steps).** Checks from outside the LAN (phone tether): a friend key streams a reply; no key and a wrong key get 401; a deleted key gets 401; the WP3 denied paths fail; the admin UI is not reachable through the tunnel hostname or through the Jellyfin relay address with the gateway's Host header.
6. **WP5, docs.** README, `CLAUDE.md` kubernetes rules line, `docs/cloudflare-tunnel-setup.md` (route and Access exception), `docs/operator-hand-steps.md` (hand steps and the restore rule), a one-page friend handout (base URL, model names, "set `stream: true`"), ADR 0075 → Accepted.

Estimate: about a day and a half of agent time plus 30 minutes of operator hand steps.

## Risks and what holds them

- **LiteLLM's 2026 record**: two malicious PyPI releases (March, July) and several high-severity proxy advisories, among them SQL injection in key verification (April) and an authentication bypass through the Host header (June). Held by: the container image pinned by digest and never `pip install`; the nginx route allowlist in front of it; no SSO; no admin route from outside; the upstream credential being a revocable sub key; Renovate proposing bumps that the operator merges. Not held: a flaw in the three allowed paths themselves. A pod compromised that way holds the sub key, its own database and the cluster-internal network, since flannel enforces no NetworkPolicy.
- **Cache reads are shared.** The header stops storing, not reading. A friend's request can hit a prefix the operator's own apps cached, which shows up only as a faster first token. No prompt text crosses callers. A friend who uses `<name>:cache` stores into the same cache the operator uses.
- **Cloudflare sees plaintext** prompts and replies at its edge, as with every tunnelled service.
- **Cloudflare ends a request that sends no bytes for 100 seconds.** A long non-streaming generation fails with a 524. The handout tells friends to stream.
- **The oMLX hop is plain HTTP across VLANs** with a bearer key. Same exposure the operator's own apps have today.
- **A Studio restart or oMLX upgrade** drops friends' in-flight requests. Accepted; it is a favour, not a service.

## Not in scope

- A hosted chat page, friend self-service, SSO.
- Embeddings, the Anthropic-format and Responses routes. Each is one more path in the allowlist when someone asks.
- Moving the tunnel routes into Terraform (lever 5 in `operator-hand-steps.md`). Worth doing, separately.
- Any change to VM 240 or its Caddy.

## Decided at review (2026-12-05)

1. One model is published: `Qwen4-35B-A3B-oQ8e-mtp`, as itself and as `Qwen4-35B-A3B-oQ8e-mtp:cache`. No profile gets its own name yet.
2. The public hostname is the label `litellm` in the operator's `.cloud` public zone. The full name is a binding and stays out of tracked files.
3. Limits as proposed: 4 concurrent requests for all friends together, 30 requests per minute and 2 parallel requests per key.

## As built (2026-12-05)

- The published model is `Qwen4-35B-A3B-oQ8e-mtp`; the name first written in this plan did not exist in oMLX and every completion returned 404 until it was corrected.
- Postgres is a Deployment with `Recreate`, the repo's existing pattern, not a StatefulSet.
- Checks that passed in-cluster and again through the Cloudflare edge: the default name returns 0 cached tokens on a repeated 5,660-token prompt, also when the client sends the cache header in a header and in the body, and `:cache` returns 5,637 of 5,641; every admin, key, SSO and health route is 404; no key and a wrong key are 401; a fifth concurrent request is 429 at nginx; the per-key limit answers 429 at the 30th request in a minute; a marker in a successful and in a failed prompt appears in no pod log and not in a `pg_dump`; streaming delivers its first byte before the reply ends; Traefik answers 404 for the gateway's host names.
- The hostname resolves only on public resolvers. The internal BIND zone has no record for it, so a LAN client gets NXDOMAIN. Friends are unaffected.
- Open: plain `http://` reached the gateway with a key at the edge on the day of the build, so "Always Use HTTPS" must be on for the zone; the first nightly `pg-backup` run and oMLX's refusal of a wrong or deleted sub key were not observed.
- A friend key made in the UI has no limits unless they are typed in: set 30 requests per minute and 2 parallel requests on every key.

## Review disposition

Codex adversarial review, one pass, 2026-12-05. Eight findings; seven accepted, one accepted in part.

| Finding | Disposition |
|---|---|
| The "LAN-only" admin Ingress is reachable from the internet through the Jellyfin relay, which lands on the same Traefik listener | Accepted. No Ingress; admin by port-forward (Design 5). WP4 checks the relay path |
| A dashboard edit could publish all of LiteLLM, since the tunnel targeted the service that also serves key management | Accepted. The tunnel targets a tracked nginx listener with three allowed routes (Design 2); the dashboard filter is the second layer; the Access exception is documented (Design 10) |
| The cache test did not prove the header oMLX receives, and a client might override a LiteLLM-configured header through body options | Accepted, and the design changed: the header is set by nginx after LiteLLM (Design 3), with a recording-upstream check (WP2) |
| Per-deployment limits do not add up to one gateway-wide cap | Accepted. The cap is `limit_conn 4` on the public listener, tested with held streams (WP3). The claim is now a cap on friends, not priority for the operator |
| Restoring the database can bring back a revoked key | Accepted in part. The restore rule (Design 9) is added. The requested restore drill is not: for a handful of friends the rule "delete every key after a restore" does not depend on the drill's outcome |
| The plan understated what a sub key can do on oMLX | Accepted. Text corrected (Design 4); WP0 records the effective rights and tests refusal of missing, wrong and deleted keys |
| "No prompt text stored" did not cover LiteLLM's error path | Accepted. Database error logging off, marker test on success and failure (WP3) |
| Renovate's image matcher cannot read a `tag@sha256` pin | Accepted. WP1 extends the matcher and proves it finds an update |
