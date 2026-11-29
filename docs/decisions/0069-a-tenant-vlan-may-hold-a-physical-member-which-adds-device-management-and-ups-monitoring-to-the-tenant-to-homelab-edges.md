# ADR 0069 — A tenant VLAN may hold a physical member, which adds device management and UPS monitoring to the tenant-to-homelab edges

- **Status:** Accepted
- **Date:** 2026-11-29
- **Deciders:** operator + agent
- **Context source:** a tenant's own decision record (kept in the tenant's repository); amends [ADR 0067](0067-the-homelab-hosts-tenant-enclaves-through-a-fixed-set-of-interface-edges.md)

## Context

[ADR 0067](0067-the-homelab-hosts-tenant-enclaves-through-a-fixed-set-of-interface-edges.md) defines a tenant's edges for Proxmox guests only. A tenant may also own a physical machine that belongs on its VLAN. Such a machine can still depend on two homelab services that ADR 0067's Network edge does not allow: device management (Fleet, [ADR 0065](0065-fleet-mdm-runs-on-the-services-cluster-as-tree-fleetdm-on-the-free-tier-lan-only-with-its-own-mysql-and-saml-login.md)) until the tenant has its own, and UPS monitoring (NUT on pfSense, [docs/pfsense-nut.md](../pfsense-nut.md)).

## Decision

A tenant VLAN may hold physical members, each named in the tenant's flow table. ADR 0067 gains three edges:

| Edge | Homelab provides | Rule |
|---|---|---|
| Physical member | an access port profile on the tenant VLAN, generated from the bindings, and a reserved address outside the range the tenant's Terraform assigns | Outside the Proxmox pool, the VMID range and PBS. The tenant VLAN's rules apply to it as to a guest. |
| Device management | member → the Fleet server, TCP 443 | Only while the member is enrolled in the homelab's Fleet; removed when it re-enrols elsewhere. Fleet's root-level reach into the member is an accepted trust edge for that period. Fleet → member: nothing. |
| UPS monitoring | member → pfSense's NUT service, TCP 3493, above the tenant VLAN's block on the firewall itself | The monitor account reads status only. |

All other ADR 0067 rules stand. Homelab guests → tenant is still nothing.

## Rejected alternatives

- **Keep the member on a homelab VLAN with a tenant → member pass.** Tenant data then lives on a homelab segment, which fails ADR 0067's hand-over test.
- **Unenrol it from Fleet first.** That loses compliance checks and update control until the tenant has its own MDM.
- **No UPS monitoring.** A hard power loss costs more than one status-only pass.

## Consequences

- The pfSense passes are entered by hand from the private rule sheet.
- `terraform/unifi` gains access profiles for VLANs marked in the bindings, so no tenant name appears in a tracked file.
- A member has no homelab backup: homelab NAS shares are closed to tenant data under ADR 0067.
- The device-management pass is deleted when the member re-enrols.
