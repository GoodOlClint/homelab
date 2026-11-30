# ADR 0073 — PBS offsite datastores and their jobs are converged by the proxmox_backup role and a tenant's B2 key lives in the tenant's admin project

- **Status:** Accepted
- **Date:** 2026-11-30
- **Deciders:** operator + agent
- **Context source:** operator, 2026-11-30; plan: [docs/pbs-offsite-iac-plan.md](../pbs-offsite-iac-plan.md); builds on [ADR 0070](0070-tenant-backups-may-go-offsite-to-a-dedicated-tenant-only-bucket-in-the-homelab-s-b2-account-until-the-tenant-has-its-own.md) and [ADR 0071](0071-fleet-vm-and-container-backups-are-encrypted-on-the-proxmox-node-and-the-b2-push-sends-only-those-snapshots.md)

## Context

ADRs 0070 and 0071 put fleet and tenant backups on Backblaze B2. Everything behind them was made by hand in the PBS UI: two S3 endpoints, two S3 datastores, two pull jobs and two prune jobs with generated IDs, three namespace push jobs and the remote and token they use. No verify job covers the B2 datastores or the tenant's local datastore. A PBS rebuild (a routine guest rebuild, ADR 0016) would lose all of it, and nothing records what it was.

The tenant's bucket is in the homelab's B2 account, but its data belongs to the tenant. ADR 0067 keeps tenant secrets out of the homelab project, and the homelab identity is refused on the tenant's projects; the tenant's admin project is read only by the operator-workstation identity.

## Decision

- The `proxmox_backup` role converges every offsite object from gitignored bindings: the S3 endpoint, its local cache directory, the S3 datastore (adopting an existing bucket), a pull job `pull-<store>`, a prune job `prune-<store>` and a monthly verify job `verify-<store>`. The fleet entries come from the local `all.yml`, a tenant's from its `tenants.yaml` entry. Job IDs are fixed names, never generated.
- The fleet's namespace push jobs (`b2-ns-<ns>`), the loopback remote they push through, its token and that token's ACLs are converged too. The token's secret is generated and handed to the remote inside one task on PBS and is never written anywhere else.
- The fleet B2 secret key is an external secret in a folder the fleet loader does not read (`/pbs-offsite`), fetched by name only when the endpoint is created or rotated. A tenant's B2 secret key is in the tenant's admin project, entered by the operator, and only a separate tenant target run on its own reads it with the operator-workstation identity; the fleet run never opens that identity and only checks that the endpoint exists. Secret-bearing writes go through the PBS API, never a command-line argument.
- The role imports the sync encryption key `Backblaze` from `/pbs` when PBS lacks it and checks its fingerprint.
- The role adopts an existing store only when the bucket already holds its prefix, never passes `--overwrite-in-use`, and checks every existing endpoint, datastore and job against its binding before any write. Taking over a store another PBS still marks in use is an operator step in the recovery runbook.
- The tenant's local datastore gets a weekly verify job, like the fleet's.
- Creating a B2 bucket or application key stays a console step: it needs the account's master key, which no IaC holds.

## Rejected alternatives

- **A one-off script that creates the stores.** It records nothing a rebuild can rerun and drifts from the live state.
- **The tenant key in homelab `/pbs`.** The tenant could not restore from its bucket without the homelab, and it puts a tenant secret in the homelab project (ADR 0067).
- **A second, read-only B2 key for the tenant.** Two keys for one bucket with one owner's data; the tenant needs only the one it owns.
- **Weekly verify on the B2 datastores.** Each verify downloads the chunks it checks; monthly keeps the download inside B2's free egress, and restore drills cover the rest.

## Consequences

- A PBS rebuild recreates the whole offsite side from bindings and the stored keys; the cache disk (issue #71) and the in-use takeover are the hand steps left.
- The hand-made jobs with generated IDs are deleted by hand once the named jobs have run clean; the role does not delete jobs it did not create.
- The tenant can restore from its bucket on any PBS with its admin project alone: bucket binding, B2 key and encryption key.
- Creating or rotating a tenant's endpoint is its own command, run with the workstation identity file on the operator's Mac; a fleet run fails with that command when the endpoint is missing.
