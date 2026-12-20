# Plan: AdGuard instance addresses as second and third resolvers

- **Status:** approved by the operator and rolled out 2026-12-20, all three stages
- **Decision record:** [ADR 0076](decisions/0076-fleet-resolvers-are-the-adguard-shared-address-first-and-then-the-two-adguard-instance-addresses.md) (Accepted)
- **Goal:** a short stall of the AdGuard shared-address holder no longer fails lookups on nodes, VMs or containers.

## Existing state

| Fleet part | Mechanism | Resolvers now |
|---|---|---|
| Proxmox nodes (ms-01a, ms-01b, ms-01c, msi, worklab) | `ansible/roles/proxmox_host/tasks/repos.yml`, `pvesh set /nodes/<node>/dns` from `network_data.dns_servers` | shared address, then a public resolver that pfSense blocks |
| VMs | `ansible/roles/dns_config` networkd drop-in (ADR 0012), rolled by `make update-dns` | shared address (IPv4 and IPv6) |
| Containers | `terraform/modules/proxmox-vm/containers.tf` `dns { servers }` (ADR 0029) | shared address; `resolver = true` guests get the full `dns_servers` list |

`dns_servers` also feeds every VM's cloud-init network data and the Talos machine config, so it is left alone.

## Changes

One new setting: `dns_server.instance_ipv4` (a list) in `network-data/vlans.yaml`, with a placeholder in `vlans.example.yaml`. It is read by Ansible as `network_data.dns_server.instance_ipv4` and by Terraform through a new `module.network` output.

The role asserts before any write that `dns_servers[0]` equals `dns_server.dns_ipv4` and that `instance_ipv4` holds distinct addresses, none of them the shared one. `vlans.example.yaml` lists a public resolver first today, which contradicts ADR 0012; its order is corrected in the same commit.

The C library resolver reads at most three nameservers, so the list is the shared address plus two instances and cannot grow.

### Failover check used by every stage

On the machine under test, drop the DNS **replies** (an `nft` input rule on source port 53) from the shared IPv4 address, the shared IPv6 address and the own address of the instance that holds the shared address at that moment. A blackhole route or an output-hook drop fails the send at once and proves nothing. Then time `getent ahosts <internal name>`, the `getaddrinfo` path that clients use. It passes when the name resolves. Remove the rule afterwards. Before the change the same check fails.

`instance_ipv4` lists first the instance that normally does not hold the shared address (the lower keepalived priority), so a stalled holder costs one 5 s timeout per lookup.

### Stage 1: Proxmox nodes

- The resolver tasks move out of `repos.yml` into `resolver.yml` in the same role, so the worklab play (which does not run `repos.yml`) can include them too.
- The list becomes the shared address plus `instance_ipv4`, passed as `--dns1`, `--dns2`, `--dns3`. The task runs when the nameserver lines of `/etc/resolv.conf` are not exactly that list, so a later change or a revert is applied and not skipped.
- An assert after it fails the play if the file does not hold exactly the expected list.
- Rollout: `make proxmox-hosts`.
- Done when: all five nodes show the three addresses and no public one, and the failover check passes on ms-01c. **Done 2026-12-20**: all five nodes changed; on ms-01c the check resolved in 5.0 s with the new list and failed after 80 s with the old one. (`getent hosts` takes 32 s under the same loss because it sends several queries in series; it is not the client path.)
- Rollback: `pvesh set /nodes/<node>/dns --dns1 <shared> --dns2 <old second> --delete dns3 --search <domain>` on each node, then revert the commit. Reverting alone is not enough only if the new guard is also reverted, so the command comes first.

### Stage 2: VMs

- `dns-override.conf.j2`: one `DNS=` line per instance address after the shared IPv4 and IPv6 lines.
- `Makefile`: `update-dns` takes `LIMIT=<pattern>` like `proxmox-hosts` does.
- `make update-dns` runs against `all:!dns` with the Proxmox inventory loaded, which also reaches the Proxmox nodes, `pbs`, `pxe` and `pdm`. This rollout does not use the unrestricted form. Before it, the eligible set is listed from the inventory (VMs that have an `eth_vlan*` interface and a netplan-generated networkd file) and each run is limited to it. A guest outside the set is named in the result as not covered, not silently skipped.
- Rollout: one VM, then the rest of the eligible set.
- Done when: `resolvectl dns` on each eligible VM lists the three IPv4 addresses, and the failover check passes on the first VM. **Done 2026-12-20**: eligible set `apt-cache`, `infisical`, `llm`, `mcp`, `proxmox-backup`, `unifi` (each already had the drop-in). On `mcp`, with replies from the shared address and its current server dropped, the lookup resolved in 5.0 s and systemd-resolved moved to the other instance. Not covered: `pdm` and `pxe`, which have never had the drop-in and still list the shared address plus a public resolver.
- Rollback: revert the commit and re-run the same limited rollout.

### Stage 3: Containers

The pinned provider (bpg/proxmox 0.126) reboots a running container when `initialization.dns` changes. So Terraform does not make this change; it is made live first and Terraform is brought to match.

1. Rehearsal on one low-value container: `pct set <id> --nameserver "<shared> <instance 1> <instance 2>"`, then check that `/etc/resolv.conf` inside changed without a restart and that the container's uptime did not reset.
2. Code: `module.network` output `dns_instance_servers`, a module variable of the same name, and `containers.tf` sets `servers` to the shared address plus the instance addresses for guests without `resolver = true`.
3. `make plan` must then show **no change** for the rehearsal container. That proves the live setting and the code agree.
4. The other containers follow one at a time with `pct set`, the two BIND containers (`dns1`, `dns2`) last and never together, each followed by a lookup against it.
5. Final `make plan`: zero container changes from this work. Nothing is applied through Terraform.

Stop and ask the operator for a restart window if the rehearsal shows `pct set` does not reach a running container, or if the plan still shows a change after it.

- The AdGuard pair (`resolver = true`) is not touched. The BIND pair is included: it has no `resolver` flag, lists the shared address only today, and gets the same three.
- Done when: `pct config <id>` shows the three nameservers on every container except the AdGuard pair, `make plan` shows no container change, and the failover check passes on one container.
- **Done 2026-12-20.** The rehearsal on `control` (212) showed `pct set --nameserver` does not reach a running container: Proxmox stores it as pending and writes `/etc/resolv.conf` at the next start. Operator ruling: restart each container. `control`, `plex`, `authentik`, `dns1` and `dns2` were set and rebooted one at a time (`pct reboot`), `dns1` answering before `dns2` was touched; each lists three nameservers with nothing pending, and inside `control` the failover check resolved in 5 s. The full `make plan` shows no resource change (only unrelated Talos output drift), and nothing was applied through Terraform.
- Rollback: `pct set <id> --nameserver "<shared>"` per container and a restart of it, then revert the commit.

## Not in scope

Talos nodes, Proxmox Backup Server, the NAS, pfSense, DHCP and router advertisements, the AdGuard containers, and any guest Stage 2 finds outside its eligible set.

## Review disposition

Codex adversarial review, 2026-12-20, verdict needs-attention, seven findings. Full text is in the session log; each is answered here.

| Finding | Disposition |
|---|---|
| Critical: the provider reboots running containers on a DNS change | Accepted; checked against the pin (`~> 0.126`). Stage 3 no longer applies through Terraform. |
| High: the container selector includes both BIND servers | Accepted as fact. They are now included on purpose, last, one at a time, with no restart. The reviewer's advice to keep their list unchanged is rejected: they resolve through AdGuard like any other container. |
| High: the failover check could pass without the fix, and the 5 s claim is wrong | Accepted. The check now drops packets to both shared addresses and the holder's own address; the stated wait is about 10 s. |
| High: `make update-dns` reaches nodes, `pbs`, `pxe`, `pdm` | Accepted for the rollout: limited to an eligible set listed beforehand. Rejected as new scope: this plan does not add those hosts to the role or change what the unrestricted target selects. |
| High: reverting Stage 1 leaves the new list installed | Accepted. The guard compares the exact list, and rollback is an explicit command. |
| Medium: worklab never gets the resolver tasks | Accepted; verified (`proxmox-hosts.yml` gives it a separate play). The tasks move to a file both plays include. |
| Medium: the example file puts a public resolver first | Accepted. Order corrected, and the role asserts the first base address is the shared one. |
