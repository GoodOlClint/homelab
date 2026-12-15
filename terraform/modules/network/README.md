# Network module

Reads `network-data/vlans.yaml` and gives the VLAN details to the rest of Terraform. It also creates the guest networks on Proxmox (SDN zones and VNETs).

Apply it on its own with `make sdn-apply`.

## Inputs

| Name | Description | Default |
|------|-------------|---------|
| `vlans_file_path` | Path to `vlans.yaml` | (required) |
| `proxmox_nodes` | Every cluster node that should get the guest networks | `["pve"]` |

A new node must be in `proxmox_nodes` before guests can run on it.

## Outputs

See `outputs.tf`.

## Which VLANs become guest networks

Only a VLAN with both a `bridge` and an `sdn_zone`. Leave `sdn_zone: null` for any VLAN the hosts use themselves, such as storage and infrastructure. Giving one of those a zone removes the hosts' own addresses on it.
