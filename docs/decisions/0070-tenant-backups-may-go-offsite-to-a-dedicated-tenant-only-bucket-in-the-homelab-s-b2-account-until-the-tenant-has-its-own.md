# ADR 0070 — Tenant backups may go offsite to a dedicated tenant-only bucket in the homelab's B2 account until the tenant has its own

- **Status:** Accepted
- **Date:** 2026-11-30
- **Deciders:** operator + agent
- **Context source:** operator, 2026-11-30, after a test pull of one encrypted tenant snapshot; amends [ADR 0067](0067-the-homelab-hosts-tenant-enclaves-through-a-fixed-set-of-interface-edges.md)

## Context

[ADR 0067](0067-the-homelab-hosts-tenant-enclaves-through-a-fixed-set-of-interface-edges.md) keeps tenant data out of the homelab's offsite buckets. A tenant's backups otherwise have no offsite copy until the tenant has its own B2 account, which waits on business decisions outside the homelab. The tenant's PVE storage now encrypts every backup on the node with the tenant's own key (held in the tenant's Infisical project and on paper), so PBS and anything downstream holds only ciphertext.

## Decision

Until a tenant has its own B2 account, its backups may go offsite to a bucket in the homelab's B2 account that holds only that tenant's data:

| Rule | Detail |
|---|---|
| Bucket | One bucket per tenant, its own PBS S3 datastore, its own B2 application key scoped to that bucket |
| Content | Pull sync from the tenant's PBS datastore with `encrypted-only`; never the fleet datastore, never on-the-fly encryption with a homelab key |
| Deletes | `remove-vanished` off; retention is a prune job on the tenant's offsite datastore |
| Exit | When the tenant has its own account, it re-uploads from its PBS datastore and the homelab deletes the bucket; B2 cannot move a bucket between accounts |

The fleet's offsite bucket still never holds tenant data.

## Rejected alternatives

- **A namespace in the fleet's bucket.** One application key and one prune scope would cover both, and the exit would mean deleting from the fleet's offsite copy.
- **No offsite copy until the tenant has its own account.** The tenant's only copy would sit on the same NAS as its primary data.

## Consequences

- The homelab bills for the tenant's offsite storage until the exit; B2 reports cost per bucket.
- The hand-over test gains a step: the tenant's first upload to its own account is a full upload.
- The test sync of one tenant snapshot into the fleet bucket's root (2026-11-30) is removed once the tenant bucket exists.
