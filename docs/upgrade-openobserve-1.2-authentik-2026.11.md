# Upgrade plan: OpenObserve 0.92 → 1.2.0, authentik 2026.8.7 → 2026.11

Status: both upgrades merged 2026-12-08 (commits 182e006 and fac709b). Kept as the record. Written 2026-12-03. Renovate PRs: #93 (OpenObserve `v1.2.0-amd64`), #85 (authentik internal realm `2026.11.0`); #81 (OpenObserve 0.92.2) is closed once #93 is verified.

Both upgrades migrate a database one way. Neither has a supported downgrade, so each one starts with a copy-test or a backup that is proven restorable, and each has a written rollback that restores that backup.

## OpenObserve 0.92.0-rc2 → 1.2.0

### What changes for us

- **Metadata migration (the main risk).** The metadata store is SQLite under `/data/db` on the `openobserve` PVC. 0.92.x records its schema only as `db_schema_version` in `meta`, not in `seaql_migrations`; 1.0.x replays the whole migration chain and panics on a non-idempotent step ("no such column created_at", openobserve/openobserve#14590). 1.1.0 made failed migrations safe to re-run and stop with a clear error (PR #15087). No public report shows 1.2.0 migrating a 0.92 SQLite store, so the copy-test below decides.
- **Path.** Straight to 1.2.0; no release requires an intermediate step. Do not stop at 1.0.x.
- **Data format.** 1.2.0 writes Prometheus staleness markers by default, which older versions cannot read; new data written by 1.2.0 is not readable after a rollback. Existing parquet files are not rewritten.
- **Settings.**
  - `ZO_TELEMETRY_ENABLED` is not a documented name; the documented one is `ZO_TELEMETRY`. Set `ZO_TELEMETRY=false` (telemetry may be on today).
  - 1.2.0 turns on synthetics, profiling and usage reporting by default. Set `ZO_SYNTHETICS_ENABLED=false`, `ZO_FEATURE_PROFILING_ENABLED=false`, `ZO_USAGE_REPORTING_ENABLED=false`.
  - `ZO_MEMORY_CACHE_MAX_SIZE` is not in the current docs; keep it, check the startup log for an unknown-variable warning.
  - Root password is capped at 128 characters; ours is generated shorter.
- **Behaviour.** PromQL results were realigned with Prometheus in 1.1.0, so dashboard and alert values may shift. Alert concurrency rises from 5 to 50. Ingestion (`_json`, `_multi`, basic auth) has no breaking change in the notes. Grafana plugin compatibility is not mentioned anywhere.
- **Edit to #93.** The PR changes only the image. The settings above go into the same commit on the PR branch, and the pin comment is updated (it still says schema 46).

### Steps

The SQLite store also indexes the Parquet files, and compaction and retention run on start. Restoring `/data/db` alone after 1.2.0 has compacted or deleted files can leave the old index pointing at files that are gone, so the recovery point is a whole-volume Ceph snapshot taken cold, never a copy of `/data/db` alone.

1. **Cold window (about 5 minutes of no log ingestion; axosyslog retries).**
   1. Suspend `flux-system/monitoring` (`flux suspend kustomization monitoring`), so Flux cannot scale the writer back up mid-window.
   2. Scale `openobserve` to 0 and wait until the pod is gone and the RBD image shows no watchers (`rbd status <pool>/<image>` on a Ceph node; the image name comes from the PV's `volumeAttributes.imageName`).
   3. `rbd snap create <pool>/<image>@pre-openobserve-1.2` and `rbd snap protect` it. This is the rollback point.
   4. Mount the PVC in a helper pod with the deployment's `subPath: data`, tar `db/` to the workstation (the test seed), delete the helper, confirm the volume is released.
   5. Scale `openobserve` back to 1 on the old image, resume the Kustomization, confirm ingestion.
2. **Copy-test (no production impact).** A scratch pod in `monitoring` without the `app: openobserve` label (so the production Service never selects it):
   - an init container extracts the step-1 `db/` tarball into an `emptyDir` before OpenObserve starts;
   - the OpenObserve container runs `v1.2.0-amd64` with the production env plus the new settings, `ZO_COMPACT_ENABLED=false`, and the production root credential from `monitoring-secrets` (the copied store authenticates against its own root hash);
   - `dnsPolicy: None` with no nameservers, so alerts cannot reach the ntfy destination.
   Pass: it starts, logs no migration error, and the API lists our streams, alerts, destinations and dashboards. Delete the pod. Fail: stop; nothing in production changed.
3. **Upgrade.** Merge #93 with the settings edit. Before the pod restarts, confirm Flux's GitRepository revision is the merge commit.
4. **Checks (about 15 minutes).**
   - Pod Ready, no migration error in the log.
   - A recorded historical query (a known syslog line from before the upgrade) returns the same result.
   - Syslog lines from a known host arrive within 2 minutes.
   - Grafana's OpenObserve datasource "Save & test" passes and the main dashboards render.
   - A test notification from the ntfy destination arrives.
   - `make flux-check` clean.
5. **Close #81.** Keep the snapshot for 7 days, then `rbd snap unprotect` + `rbd snap rm`.

### Rollback

1. Suspend `flux-system/monitoring`, scale `openobserve` to 0, wait for no watchers on the RBD image.
2. `rbd snap rollback <pool>/<image>@pre-openobserve-1.2`.
3. Revert #93 on `main`; confirm Flux's GitRepository revision is the revert commit, then resume the Kustomization. The pod starts `v0.92.0-rc2-amd64` on the pre-upgrade volume.
4. Re-run the recorded historical query. Everything logged while 1.2.0 was live is lost; the loss window is exactly the upgrade's live time.

## authentik 2026.8.7 → 2026.11

### What changes for us

- **Timing.** 2026.11.0 was released 2026-12-03; there is no patch release and no 2026.11 Helm chart yet (latest chart: 2026.8.7). Wait for 2026.11.1 **and** a 2026.11 chart, then upgrade both realms the same week. Hold #85 until then; Renovate will move it to the patch.
- **Path.** We are on the last 2026.8 release, so 2026.8.7 → 2026.11.x is one supported step.
- **No downgrade.** Rollback is a database restore from the dump taken just before.
- **Postgres.** No new minimum; postgres:17 stays. The database must be UTF8. Run `ANALYZE;` after the upgrade (2026.8 issues show unanalysed tables stalling flows).
- **Multi-tenancy removed.** The migration aborts if extra tenant schemas exist. Check both databases for schemas other than `public` and `template` before upgrading.
- **Event index rebuild.** The upgrade rebuilds event indexes and blocks event writes for seconds to about a minute depending on event count.
- **Refresh tokens are now hashed at rest.** Existing OIDC refresh tokens may not survive: expect each OIDC app (Grafana, MeshCentral, PDM, PVE, PBS, Synology, Home Assistant) to need one fresh login.
- **LDAP outpost** (external realm, Jellyfin) follows the server version automatically. `bind_mode: cached` can cache a transient failure; if Jellyfin logins fail after the upgrade, restart the outpost.
- **APIs we call** (`k8s_apps` blueprint list/apply) are unchanged. The internal role makes no API calls.
- `AUTHENTIK_WEB__BASE_URL`, now required, is already set in both realms.

### Steps (one realm per window, internal first)

The recovery point for each realm is a dump taken with that realm's server and worker stopped (no identity changes after it), restored once into a disposable Postgres before the upgrade proceeds.

**Per realm:**
1. **Pre-checks.** Independent admin access to what the realm protects (local root on PVE/PBS for the internal realm; cluster access for the external). On the database: no schemas besides `public`/`template` in `pg_namespace`; encoding UTF8.
2. **Stop writes.** Internal: stop only `authentik-server` and `authentik-worker` (`docker compose stop authentik-server authentik-worker`), leave `authentik-postgres` running. External: suspend `flux-system/authentik-ext` and the `authentik-ext/authentik` HelmRelease, scale server and worker to 0, wait for the pods to terminate.
3. **Dump.** `pg_dump -Fc` of the authentik database to the workstation; that file is the rollback artifact. The nightly PBS dump is not used: the external `pg-backup` job pipes `pg_dumpall` into `gzip` without `pipefail`, so a truncated dump can upload as success (tracked separately).
4. **Rehearse the restore.** `pg_restore --exit-on-error` into a disposable postgres:17 container; check a known user and provider row exist. Fail: stop, restart the 2026.8.7 server and worker, nothing changed.
5. **Upgrade.**
   - Internal: merge #85 (at the patch version), `make ansible authentik` (it starts server and worker on the new image).
   - External: merge the Renovate chart PR, confirm Flux's GitRepository revision, resume the Kustomization and HelmRelease.
6. `ANALYZE;` on the database.
7. **Checks.** Internal: admin UI; logins to Grafana, PVE and PBS through authentik. External: a user login; Jellyfin LDAP login; `make flux-check` clean.
8. Writes are open again from step 5. If a rollback happens later, identity changes made after the dump (password resets, disables, revocations) are lost and must be re-applied by hand; the window closes when step 7 passes. Do not start the external realm while any internal check fails.

### Rollback (per realm)

- **Internal.** Stop `authentik-server` and `authentik-worker` only. In `authentik-postgres`: drop and recreate the `authentik` database, `pg_restore --exit-on-error` the step-3 artifact. Revert #85 on `main`, confirm the checkout pins `2026.8.7`, `make ansible authentik`. Prove a fresh login to PVE through authentik.
- **External.** Suspend `flux-system/authentik-ext` and the HelmRelease; scale server and worker to 0 and wait for termination. In the `postgres` deployment: drop and recreate the database, `pg_restore --exit-on-error` the artifact. Revert the chart PR; confirm the GitRepository revision is the revert and `helm.yaml` pins `2026.8.7`; resume. Confirm server, worker and LDAP outpost run 2026.8.7 and a Jellyfin login works.

## Review disposition (Codex, 2026-12-03)

All seven findings accepted and folded in: whole-volume cold Ceph snapshot as the OpenObserve recovery point (the SQLite store indexes Parquet files); Flux suspended across every manual scale; the copy-test seeds the store before start, stays off the Service, uses the copied root credential and cannot reach alert destinations; authentik dumps are taken with writes stopped and restore-rehearsed, not taken on recency; internal rollback keeps Postgres running; external rollback restores into a clean database and verifies the chart pin before resuming.

## Not in scope

The AdGuard and authentik role follow-ups from the Renovate run (`~/.local/state/homelab-renovate/summary.md`) are separate fixes, as is `pipefail` in the `pg-backup` CronJob.
