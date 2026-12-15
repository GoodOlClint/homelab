# Network

Real addresses and VLAN numbers are not in this repository. They are in `network-data/vlans.yaml`, which git ignores; [`vlans.example.yaml`](../network-data/vlans.example.yaml) shows its shape. Terraform and Ansible both read that one file.

## VLANs

A VLAN is a separate network on the same cables. Traffic between VLANs goes through pfSense, which decides what is allowed.

| VLAN | What is on it |
|---|---|
| management | Switches, remote-console hardware, UniFi controller, MeshCentral |
| infrastructure | Proxmox hosts, backup server, package cache, network installer |
| services | Almost every guest, and the Kubernetes services cluster |
| storage | NAS and Ceph client traffic; large packets (MTU 9000) |
| ceph | Copies between Ceph disks only; no route out |
| corosync, corosync_ring1 | Proxmox cluster heartbeats, on two networks; no route out |
| ci | Temporary test machines |
| ci_runner | The CI cluster's own nodes |
| core | Personal computers and phones |
| work, media, iot, sonos, vivint, guest | Household devices, split by how far they are trusted |
| vpn | Phones and laptops connected from outside |

Guests normally have one address, on the services VLAN, and Ansible connects to them there. The exceptions need another network to do their job: `unifi` and `control` are on management; `apt-cache`, `pdm`, `pxe` and `proxmox-backup` are on infrastructure, and the backup server also has a storage address. The reasons are in [ADR 0017](decisions/0017-guests-are-single-homed-on-the-services-vlan-storage-reaches-containers-via-host-bind-mounts.md) and [ADR 0030](decisions/0030-three-management-planes-vlan10-out-of-band-vlan30-hypervisor-with-pdm-pbs-apt-cache-pxe-vlan40-services.md).

Terraform creates the guest networks on Proxmox. After adding a VLAN, run `make sdn-apply`. A VLAN that the hosts themselves use (storage, infrastructure) must have `sdn_zone: null`; giving it a zone removes the hosts' own addresses.

## Firewall

pfSense is set up by hand, so pfSense itself is the only full record of its rules. The intent is:

- Household and guest devices can reach DNS, and not the management network.
- Guest, camera and IoT networks cannot start connections to trusted networks.
- CI machines can reach the internet and the few things they need, and nothing else on the home network.
- Traffic from the cloud relay can reach only the forwarded services.

Related guides: [relay rules](pfsense-firewall-rules.md), [CI rules](pfsense-ci-vlan.md), [backing up the pfSense configuration](pfsense-config-backup.md).

## DNS

1. Devices ask **AdGuard**, which blocks ads and trackers.
2. AdGuard sends internal names to **BIND**, which holds the records for this network, and everything else to public DNS servers.

Both are pairs of containers sharing one address, so one can be down without anyone noticing.

Every internal name is `<name>.<service domain>`. Nobody edits the zone by hand. Records come from three places:

- `make dns-records` adds guests, hosts and shared addresses
- `external-dns` adds Kubernetes web addresses
- pfSense adds devices that get their address by DHCP

Never list a public DNS server ahead of AdGuard on a guest: it would answer "no such name" for internal names ([ADR 0012](decisions/0012-internal-dns-must-not-be-poisoned-by-public-resolvers-adguard-first-base-durable-networkd-drop-ins.md)).

## Getting in from outside

There are two ways in. The home address is never published.

**Cloudflare tunnel**, for ordinary web pages. The current list is in [cloudflare-tunnel-setup.md](cloudflare-tunnel-setup.md).

**The cloud relay**, for everything that does not suit the tunnel. It is a small Vultr server that passes traffic through a WireGuard tunnel to pfSense:

| Port | Service |
|---|---|
| TCP 32400 | Plex |
| TCP 443 | Jellyfin |
| UDP 2456–2458 | Valheim |
| UDP 51820 | Personal VPN |

pfSense starts the tunnel, so the relay never needs the home address. The relay also shares public-domain archive.org torrents, which use its own bandwidth and not the home connection. After setup, SSH to the relay works only through the tunnel.

The forwarded ports are in `ansible/roles/vps_nftables/defaults/main.yml`, and the matching cloud firewall rules are in `terraform/vultr-vps.tf`. A new port needs both, plus a pfSense forward.

Related guides: [tunnel setup](pfsense-wireguard-vps-peer.md), [adding a phone or laptop](pfsense-wireguard-mobile-peers.md), [changing the relay's key](key-rotation-procedure.md), [IPv6](ipv6.md).
