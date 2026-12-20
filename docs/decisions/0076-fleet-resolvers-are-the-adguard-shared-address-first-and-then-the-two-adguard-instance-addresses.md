# ADR 0076 — Fleet resolvers are the AdGuard shared address first and then the two AdGuard instance addresses

- **Status:** Accepted
- **Date:** 2026-12-20
- **Deciders:** operator + agent
- **Amends:** [ADR 0012](0012-internal-dns-must-not-be-poisoned-by-public-resolvers-adguard-first-base-durable-networkd-drop-ins.md), [ADR 0029](0029-adguard-is-an-lxc-pair-behind-a-keepalived-vip-container-resolv-conf-is-terraform-owned-adguard-only-except-on-the-resolver-cts.md)
- **Context source:** nightly backup job 2026-12-20; plan in [dns-instance-resolvers-plan.md](../dns-instance-resolvers-plan.md)

## Context

On 2026-12-20 at 02:30 the nightly backup job failed container 212 on ms-01c and warned on VM 216 on msi with `Temporary failure in name resolution`. Both lookups fell in the 13 seconds in which adguard1, the holder of the shared AdGuard address (the keepalived address of ADR 0029), was itself being backed up with its filesystem frozen. keepalived did not move the address, because the instance was stalled, not down.

Every node, VM and container resolves through that one address. The Proxmox nodes also list a public resolver second, but pfSense blocks it from the node VLANs, so it is not a fallback. A stall of the address holder shorter than a keepalived failover therefore fails lookups fleet-wide.

## Decision

1. **Fleet members that this repo configures list three resolvers: the shared AdGuard address, then each AdGuard instance's own address.** This applies to the Proxmox nodes (`proxmox_host` role), VMs (the `dns_config` drop-in) and containers (Terraform `dns.servers`).
2. **The instance addresses are their own setting, `dns_server.instance_ipv4` in `vlans.yaml`.** `dns_servers` is not changed: it is baked into every VM's cloud-init network data, and a change there shows every VM for replacement (ADR 0016).
3. **The Proxmox nodes drop the public resolver.** All three of their resolvers are AdGuard.
4. **DHCP and router advertisements keep handing out the shared address only** (ADR 0029 point 2 stands).
5. **Guests flagged `resolver = true` keep the shared address plus the public failover** (ADR 0029 point 3 stands for them).

## Rejected alternatives

- **Append the instance addresses to `dns_servers`.** One list for everything, but it rewrites every VM's cloud-init snippet and puts every VM up for replacement.
- **Hand out the instance addresses by DHCP too.** Rejected in ADR 0029 and still rejected: client ordering is not controllable and every scope needs a hand edit.
- **Back up the AdGuard containers at a different time.** Removes this one trigger and leaves every other short stall of the address holder (a migration, a slow disk) failing lookups.
- **Lower the keepalived failover time.** The instance was stalled for seconds, and a failover fast enough to cover that would flap on ordinary load.
- **A public resolver as the fallback.** Poisons split-horizon internal zones (ADR 0012) and is blocked from the node VLANs.

## Consequences

- A lookup made while the address holder is stalled succeeds after one 5 s resolver timeout on nodes and containers (C library resolver), provided the instance that normally does not hold the shared address is listed second; `instance_ipv4` is ordered that way. Measured on ms-01c 2026-12-20 with replies from the shared address and its holder dropped: `getaddrinfo` 5 s with the new list, failure after 80 s with the old one. systemd-resolved on VMs switches server and stays on the working one.
- The C library resolver reads at most three nameservers, so the list is the shared address plus exactly two instances.
- A changed instance address is a `vlans.yaml` edit followed by `make proxmox-hosts`, a limited `make update-dns` and a `pct set` per container.
- A Proxmox node built before any AdGuard instance exists has no working resolver until one is set by hand. That was already true, because the public resolver is blocked there.
- The pinned Terraform provider reboots a running container when its resolver list changes, so a changed list is set with `pct set` first and Terraform only records it. `pct set` leaves the change pending on a running container, which reads it at its next start (measured 2026-12-20), so each container is then restarted one at a time. The BIND containers get the same three resolvers; only the AdGuard pair keeps its own list.
- `vlans.example.yaml` lists the shared address first, as ADR 0012 requires; it listed a public resolver first until now.
- Not covered: the Talos nodes (`talos.tf` still passes `dns_servers`), Proxmox Backup Server, the NAS and pfSense.
