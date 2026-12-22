# PBS offsite IaC change plan

Status: approved by the operator 2026-11-30, after the Codex design review the same day. Decision record: [ADR 0073](decisions/0073-pbs-offsite-datastores-and-their-jobs-are-converged-by-the-proxmox-backup-role-and-a-tenant-s-b2-key-lives-in-the-tenant-s-admin-project.md).

## Goal

Every PBS object behind the B2 offsite copies (ADRs 0070, 0071) is converged from gitignored bindings, so a rebuilt PBS reopens the surviving buckets and resumes every job, and a tenant can restore from its bucket with its own admin project alone.

## Current state (read from PBS 2026-11-30)

- Two S3 endpoints (fleet, tenant), two S3 datastores, both hand-made. Datastores carry a daily GC (garbage collection) schedule and the `notification-system` mode; caches sat on the 20 GB root disk until the dedicated cache disk (issue #71, section "S3 cache disk").
- Fleet: one pull job and one prune job with generated IDs; push jobs `b2-ns-databases`, `b2-ns-services`, `b2-ns-plex` with the on-the-fly key `Backblaze`, through a loopback remote and a token, unscheduled.
- Tenant: one pull job and one prune job with generated IDs. Its exact settings are recorded in the tenant's private recovery record, not here (ADR 0067).
- Verify jobs: only the fleet's local datastore. None on the tenant's local datastore or on either B2 datastore.
- Role: `tasks/main.yml` creates the fleet datastore, ACLs, verify and prune jobs; `tasks/tenant.yml` the tenant datastore, user, token handoff, ACLs and prune job. Neither touches S3 or sync jobs.

## CLI facts (read on PBS 2026-11-30)

- `datastore create` takes `--backend`, `--reuse-datastore` and `--overwrite-in-use` (S3 only). PBS uses the datastore name as the object prefix in the bucket.
- `s3 endpoint update` takes `--endpoint`, `--region`, `--path-style`, `--provider-quirks`, `--access-key`, `--secret-key`, `--use-node-proxy`.
- `sync-job list` defaults to pull jobs; `--sync-direction all` lists both.
- `remote create` takes the token secret as a `--password` argument, which shows in the process list; secret-bearing writes therefore go through the PBS API with a JSON body.

## Design

### Bindings (gitignored)

- Fleet: `pbs_offsite` in `ansible/group_vars/local/all.yml`, one entry per B2 datastore: `datastore` (exact name = bucket prefix), `endpoint_id`, `endpoint_host`, `region`, `bucket`, `access_key_id`, `cache_path`, `gc_schedule`, `pull` (`id`, `source`, `owner`, `max_depth`), `prune` (`id`, keep values, schedule), `verify` (`id`, schedule, default monthly), `init` (default false).
- Fleet push: `pbs_offsite_push`: the key name and fingerprint, and `{id, ns, store, schedule, encrypted_only}` per job. `encrypted_only` (default false) is set per namespace once its clients encrypt at the source (issue #72, section "Client-side encryption").
- Tenant: `tenants.<t>.pbs.offsite` in `tenants.yaml`, same fields; `pull.source` must be the tenant's own datastore.
- Rules on the bindings: a fleet pull covers the root namespace only (`pull.max_depth` is forced to 0; child namespaces go through the push jobs). A fleet pull never runs as a tenant identity. A tenant pull runs as `<t>-backup@pbs`, one of its tokens, or `root@pam` or an account (or one of its tokens) holding the `Admin` role on `/`, which the preflight reads from the live ACL. An endpoint with no region set on PBS matches any bound region; a set region must match, and for a regional Backblaze endpoint host the bound region must equal the one in the host name.
- Fixed policy, not bindings: `remove-vanished false` on every offsite sync job; `encrypted-only true` on the pull jobs; on a namespace push job either `encrypted-only false` with `active-encryption-key` set to the bound key (the clients' snapshots are unencrypted at the source and are encrypted on the way out, ADR 0071) or, with `encrypted_only: true` in its binding, `encrypted-only true` with no active key (the clients encrypt at the source). The preflight accepts a live push job in either form, so flipping the binding converges by update, and rejects any other; it checks the key's fingerprint before any push job is written, whichever form the jobs use, because the key still decrypts what was pushed on the fly. An `encrypted_only` job is refused, on every run, while the newest snapshot of any group it covers holds an unencrypted archive, because PBS skips such a group without an error; the check is skipped while the source datastore is not yet registered.

### Secrets

- Fleet B2 key: a new folder `/pbs-offsite` (`b2_<datastore>_secret_key`), deliberately **not** in the `infisical_login.yml` loader loop, read by name only when the endpoint is created or rotated. Never in `secrets`.
- Sync encryption key `Backblaze`: already in `/pbs` (`pbs_b2_sync_encryption_key` + fingerprint). The role imports it under its name when PBS lacks it and asserts the fingerprint either way.
- Tenant B2 key: the tenant admin project. The **fleet run never opens the workstation identity.** A separate target, `make pbs-tenant-offsite TENANT=<t>`, run on its own, logs in with the workstation identity, reads the one key and writes it to PBS through the API. The fleet run only checks that the endpoint exists and fails with that command if it does not.
- Every secret-bearing write (endpoint create/rotate, remote create) is a PBS API call from localhost with a JSON body and `no_log`, never a command-line argument.

### Order of operations (new `tasks/offsite.yml`)

1. **Preflight, all bindings, before any write.** No two entries share a datastore, cache path or job ID; no cache path inside, or containing, another store's path or cache; each tenant pull's source is that tenant's datastore. Every existing endpoint, datastore and job named in a binding matches it: endpoint host, region and bucket; the datastore's backend (client, bucket) and name; each job's type, direction, source, destination, namespace, owner, `encrypted-only` and `remove-vanished`. Any mismatch fails the play with no change.
2. **Adoption evidence.** For a datastore not yet on PBS: unless `init: true`, the bucket must already hold the `<datastore>/` prefix, or the play fails. `init: true` is the only way to start an empty store. The role never passes `--overwrite-in-use`.
3. Endpoint: create (with the secret) if absent; otherwise only the non-secret fields that the preflight proved belong to it. Rotation (`PBS_OFFSITE_ROTATE=<endpoint_id>`) sets the new access key ID and secret together, then lists the bucket before reporting success.
4. Cache directory (owner `backup`, `0750`); datastore create with `--reuse-datastore true` when adopting; GC schedule and notification mode converged.
5. Sync encryption key import and fingerprint check; then the loopback token and remote, each checked on its own. The push user and its token get `DatastoreBackup` on the offsite stores, never `DatastoreAdmin` (its `Datastore.Modify` could delete any group or namespace in the offsite copy); the role creates a missing push target namespace as root, since `DatastoreBackup` cannot: a missing token with a present remote, or the reverse, are both handled; a newly minted token that fails to reach the remote is deleted in a rescue, and a token that existed before the run is never deleted. The remote's login is tested before any push job is scheduled.
6. Jobs: create if absent, update only after step 1 proved identity. Pull, prune, verify per store; `b2-ns-<ns>` push jobs; the tenant's local datastore gets `verify-<datastore>` weekly (in `tenant.yml`).

## Client-side encryption (issue #72)

The snapshots that `proxmox-backup-client` writes inside guests and pods into `databases`, `services` and `plex` are encrypted at the source with one key, `pbs_client_encryption_key` in Infisical `/pbs` (fingerprint beside it), hand-created like the other two PBS keys and kept on paper. `worklab` is out of scope.

| Client | Namespace | Key delivery |
|---|---|---|
| `infisical_pbs_backup.sh` (the vault's dump), `make infisical-restore` | `databases` | vault: `pbs_client` writes it from the `secrets` fact (no agent); restore: `secrets.sops.yml` |
| `authentik_pbs_backup.sh` (internal realm) | `databases` | agent template `pbs-client-key.tpl.j2` |
| `plex_config_pbs_backup.sh`, `plex_config_pbs_restore.sh` | `plex` | agent template `pbs-client-key.tpl.j2` |
| `pg-backup` / `mysql-backup` CronJobs (authentik-ext, fleetdm, llm-gateway, plex-services) | `databases` | InfisicalSecret `pbs-client-key` (`kubernetes/pbs-client-key/`), mounted read-only |

No client in the repo writes `services` today; a future client there takes the same key. Every client checks the key with `proxmox-backup-client key show` before it backs up and fails when the file is missing or unreadable; none falls back to an unencrypted backup. The key file path on guests is `pbs_client_keyfile`, exported as `PBS_KEYFILE` in `pbs-client.env`.

Rollout, in order:

1. Create the key on a guest that has the client installed (the PBS guest does not; `plex` does): `proxmox-backup-client key create --kdf none <file>`, read its fingerprint with `proxmox-backup-client key show <file>`, and enter both into Infisical `/pbs` as `pbs_client_encryption_key` (the file content) and `pbs_client_encryption_key_fingerprint`. Keep the file until step 2.
2. Make the paper copy before any client is switched: `proxmox-backup-client key paperkey <file> --output-format text`, then delete the file; check the fingerprint on paper against `/pbs`. Run `make infisical-backup` so `secrets.sops.yml` carries the key (`make infisical-restore` reads it from there), then `make dr-bundle`.
3. The vault first, from the branch checkout: `make ansible infisical`, then run `/usr/local/bin/infisical_pbs_backup.sh` on the vault. Test the restore on the vault into a scratch directory: `proxmox-backup-client restore <snapshot> infisical-backup.pxar <empty dir> --ns databases --keyfile "$PBS_KEYFILE"` after sourcing `/etc/proxmox-backup/pbs-client.env`, and confirm the dump and `encryption_material_*.env` are there. Never point `make infisical-restore` at the live vault for a test: it drops and recreates the vault's database.
4. The other guest clients: `make ansible authentik` and `make ansible plex`, then one run of each backup script, and for Plex one restore read (`proxmox-backup-client restore … --keyfile "$PBS_KEYFILE"` into a scratch directory, not the restore script, which overwrites the live library).
5. The pods: merge to `main` (Flux deploys the CronJobs and the `pbs-client-key` InfisicalSecrets). The key must already be in `/pbs`, or the InfisicalSecrets cannot render and the backup pods do not start. Run each CronJob once (`kubectl -n <ns> create job --from=cronjob/pg-backup <name>`, `mysql-backup` in `fleetdm`) and read the snapshot list at the end of its log.
6. Flip each push job only after that namespace's newest snapshot of every group shows encrypted (`proxmox-backup-client snapshot files <snapshot> --ns <ns>`: the `.didx` archives say `encrypt`): set `encrypted_only: true` on its `pbs_offsite_push` job in the gitignored binding and run `make ansible proxmox-backup TAGS=proxmox-backup`. The preflight refuses the flip, and every later run, while any covered group's newest snapshot is unencrypted; a group whose client is gone has to be removed from the namespace by hand first, or the job stays on the fly. Then run the push once and check the B2 side.

The on-the-fly snapshots already on B2 stay readable with the `Backblaze` key until prune ages them out.

## S3 cache disk (issue #71)

`proxmox-backup` has a second 64 GB virtio disk (`extra_disks` in `terraform/vm-configs.tf`) on the same Ceph storage as its root disk, so HA moves it with the guest. It is `backup = false`: a cache is rebuilt from the bucket. The `proxmox_backup` role formats it ext4 only when blank (label `pbs_s3_cache_label`) and mounts it at `pbs_s3_cache_mount` (default `/mnt/pbs-s3-cache`) before the offsite preflight. The device defaults to `/dev/vdb` (`pbs_s3_cache_device`): the guest has no data-volume holder, so the extra disk is the second virtio disk. Confirm with `lsblk` before the first run; an empty `pbs_s3_cache_device` turns the disk and the rule below off.

Rule, checked by the preflight (fleet run and `make pbs-tenant-offsite`) before anything is written: every S3 datastore `cache_path`, fleet or tenant, is a direct child directory of the mount (`/mnt/pbs-s3-cache/<datastore>`): one directory per datastore, never nested, never the mount point itself, no dot segments. The mount point must also be a mount of its own, so a missing disk can never fill the root filesystem. A binding that still points at an old path fails with the datastore's name and nothing changed.

### Moving an existing datastore

What the role does: the disk, the mount, the preflight, and on a run where the datastore is absent it creates the cache directory and runs `datastore create <name> <cache_path> --backend type=s3,... --reuse-datastore true` (without `--reuse-datastore` only when `init: true`) plus GC and notification mode. It never removes a datastore and never passes `--overwrite-in-use`. The preflight refuses a live datastore whose path differs from `cache_path`, so the old datastore has to be removed by hand first.

What the operator does, one datastore at a time:

1. Let running jobs on the datastore finish and unschedule its pull, prune, verify and push jobs (the push jobs that target it, for a fleet store). Jobs are not deleted: the role matches them again after the re-add.
2. Remove the S3 datastore from the PBS configuration without destroying data: `proxmox-backup-manager datastore remove <name>` with `--destroy-data` left at its default of false, and without `--keep-job-configs` unless the jobs should survive (the role recreates missing jobs from the bindings either way). Do not delete anything from the bucket.
3. Change `cache_path` in the binding to `/mnt/pbs-s3-cache/<datastore>`.
4. Rerun the role (`make ansible proxmox-backup TAGS=proxmox-backup`; a tenant store through `make pbs-tenant-offsite TENANT=<t>`). A fleet store whose endpoint exists and whose datastore is missing also needs `PBS_OFFSITE_ADOPT=<endpoint_id>` (the role reads the B2 key to prove the bucket prefix holds objects), unless `init: true`.
5. Re-add the job schedules if step 1 removed them, run one pull or push sync, and confirm the snapshot counts match what the bucket held.
6. Delete the old cache directory under `/mnt` once the new store reads cleanly.

Verified on the fleet store, 2026-12-14 (PBS 4): after `datastore remove <name> --keep-job-configs true`, `datastore create ... --reuse-datastore true` on the new path succeeds with no `--overwrite-in-use`, the kept sync, prune and verify jobs work unchanged, and a sync finds every group present. The cache refills on demand (about 370 MB after the re-add against 6.4 GB before).

The adopt path in step 4 needs the store's `b2_<datastore>_secret_key` in Infisical `/pbs-offsite`. When that key was never entered (a hand-made endpoint), create the cache directory (`backup:backup`, `0750`) and run the role's own create command by hand on the PBS host; the endpoint already holds the key. A plain role run afterwards reports no change.

The cache-path rule holds only the scope a run converges (the fleet run checks fleet stores, a tenant run checks that tenant), so a tenant store still on an old path does not block the fleet move.

## Cutover (live adoption)

1. **Record the old jobs privately:** fleet in a gitignored file, tenant in its private recovery record.
2. **Run once with the new jobs unscheduled** (bindings with `schedule: null`). Expected changes: new named jobs only; endpoints, datastores, remote, key unchanged. Second run: zero changes.
3. **Read each new prune job's dry-run** (`prune --dry-run` per group, or the GUI preview) and confirm it keeps what the old job keeps.
4. **Swap schedules with no job running:** clear the old jobs' schedules, set the new ones. The old jobs stay, disabled.
5. **After two clean nights** (every named job TASK OK, offsite snapshot counts as expected), the operator deletes the old jobs.
6. Tenant: the operator stores the key in the tenant admin project, runs `make pbs-tenant-offsite TENANT=<t>` (a no-op on the endpoint, which already exists), then the same steps 2–5.

## Test bar (scratch bucket and scratch PBS before any live step)

- **Fresh-server recovery:** a scratch bucket written by the current PBS (one encrypted pull snapshot and one namespace push); a fresh scratch PBS VM gets the bindings and keys; the old PBS is stopped without removing the store, so its in-use marker stays. The role refuses to adopt the in-use store; the operator takes it over by hand (`--overwrite-in-use`, runbook step) with the old writer fenced; the role then converges; a known file from the pull and one from the push both restore and decrypt.
- **Collision:** a prune job ID that already targets another scratch store fails the preflight and changes nothing on either store.
- **Partial token state:** a failure injected after minting the token leaves no stranded token, and a retry succeeds without deleting a token that worked before.
- **Rotation:** a new B2 key (ID and secret) rotated in; the bucket lists afterwards; the old key is revoked only after.
- **Secret scope:** with a sentinel key in `/pbs-offsite`, an unrelated fleet play and a no-change PBS run both skip the read and leave the value out of every fact (`hostvars` dump) and log.
- Second run after each live step: zero changes; `security_guardrails.sh` clean.

## Recovery runbook additions (issue #74)

- Takeover of an in-use S3 store on a new PBS is an operator step: fence the old writer, then `--overwrite-in-use`.
- The tenant's recovery record holds its datastore name (the bucket prefix), bucket, endpoint, access key ID, B2 key and encryption key; nothing else is needed to restore on any PBS.

## Rollback

Disable the new jobs' schedules first, then restore the old jobs' schedules from the private record, then remove the bindings. The role leaves objects it no longer has bindings for in place.

## Review disposition (Codex, 2026-11-30, verdict needs-attention)

| Finding | Severity | Disposition |
|---|---|---|
| Rehearsal skips loss of the server with the in-use marker still set | high | Accepted: fresh-server takeover drill; takeover stays an operator step; datastore name in tenant recovery material |
| Rebuilt PBS lacks the `Backblaze` key material | high | Accepted: role imports it from `/pbs` and checks the fingerprint; drill decrypts a pushed file |
| Fleet run would open the tenant's admin identity | high | Accepted: separate `make pbs-tenant-offsite` target; the fleet run only checks the endpoint exists |
| Fleet B2 key in `/pbs` loads into `secrets` on every run | high | Accepted: new `/pbs-offsite` folder outside the loader loop, read by name only on create/rotate; sentinel test |
| Endpoint mutation before datastore ownership is proven; wrong name selects a new prefix | high | Accepted: preflight before any write; adoption needs the existing prefix unless `init: true` |
| Matching job ID can apply retention to the wrong store; `remove-vanished` unchecked | high | Accepted: full job identity check before update; `encrypted-only` and `remove-vanished false` enforced; collision test |
| Failed remote creation strands the one-time token; password argument exposes it | high | Accepted: independent checks, rescue deletes only a newly minted token, API body not argv; injected-failure test |
| Cutover runs duplicate jobs and deletes the fallback too early | high | Accepted: stage unscheduled, swap schedules, delete old jobs after two clean nights; rollback disables new jobs first |
| Rotation omits the new access key ID | medium | Accepted: ID and secret set together, verified by a bucket listing |
| Rebuild drops the GC schedule | medium | Accepted: GC schedule and notification mode converged |
| Public plan carried the tenant's live backup policy | medium | Accepted: tenant specifics moved to its private record |
