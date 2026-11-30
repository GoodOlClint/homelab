# ADR 0071 — Fleet VM and container backups are encrypted on the Proxmox node and the B2 push sends only those snapshots

- **Status:** Accepted
- **Date:** 2026-11-30
- **Deciders:** operator + agent
- **Context source:** operator, 2026-11-30, during the first B2 offsite pass

## Context

The fleet's PBS datastore held unencrypted snapshots, and the B2 push encrypted them on the fly with a PBS-side key. On-the-fly encryption reads and encrypts every chunk to learn its encrypted digest, so each new snapshot of the largest guest took about 70 minutes to push even when almost nothing had changed. A tenant's storage was already moved to node-side encryption (ADR 0070) and pushed in minutes. The first fleet pass had not yet re-pushed the largest guest, so switching now cost little extra upload.

## Decision

- The PVE storage `pbs` encrypts every backup on the node with a fleet key. The key is in Infisical `/pbs/pbs_encryption_key` with its fingerprint beside it, and on paper with the operator.
- The datastore's root namespace (every PVE-made VM and container snapshot) reaches B2 by a local pull job on the B2 datastore, `encrypted-only`, `max-depth 0`, with no remote and no on-the-fly key (operator, 2026-11-30, replacing the root push the same day). Its owner is the push token, which holds `DatastoreReader` on the fleet datastore, because it owns the groups the earlier push created on B2.
- The namespaces written by `proxmox-backup-client` inside guests and pods (`databases`, `services`, `plex`, `worklab`) keep one push job each with on-the-fly encryption, until each client carries its own key. Then that job becomes `encrypted-only` too.
- `worklab` is not pushed offsite at all (operator, 2026-11-30): its guests are lab scratch.
- Remove-vanished stays off on every push job.

## Rejected alternatives

- **Keep on-the-fly encryption for everything.** About 70 minutes a night for one guest, and the NAS copy stays unencrypted at rest.
- **One recursive `encrypted-only` push.** It would silently stop sending the namespaces, including the vault's database dump, until their clients have keys.

## Consequences

- Every guest's next backup is a full one, and the NAS datastore holds old unencrypted and new encrypted chunks until the unencrypted snapshots age out (up to three months under the monthly retention).
- B2 keeps the on-the-fly-encrypted root snapshots until a prune job on the B2 datastore ages them out.
- `backup-finalize.yml`'s recreate path (`pvesm remove` + `add`, taken only when the server or datastore changes) drops the key; re-run `pvesm set pbs --encryption-key` with the stored key afterwards.
- Losing the key and the paper copy makes every fleet VM and container backup unreadable.
