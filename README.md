# Homelab

This repository builds and runs a home server setup from code: the Proxmox hosts, the virtual machines and containers on them, a Kubernetes cluster, DNS, backups, monitoring, and a small cloud server that lets a few services be reached from outside.

The repository is public. Real addresses, domain names and passwords are kept out of it: they live in files that git ignores, or in a secrets vault.

## How it fits together

```mermaid
graph TD
    Internet((Internet)) --> VPS[Cloud relay<br/>Vultr VPS]
    Internet --> CF[Cloudflare<br/>public DNS + tunnel]
    VPS -->|WireGuard tunnel| PF[pfSense<br/>router + firewall]
    CF -->|tunnel| K8S
    PF --> PVE

    subgraph PVE[Proxmox cluster: ms-01a, ms-01c, msi]
        BOOT[Core guests<br/>DNS, secrets vault, login, backups,<br/>Plex, UniFi, local AI]
        K8S[Kubernetes services cluster<br/>monitoring, media tools, games,<br/>Jellyfin, dashboards]
        CI[Kubernetes CI cluster<br/>GitHub Actions runners]
    end

    PVE --- NAS[Synology NAS<br/>media + backup storage]
```

Each tool has one job:

| Tool | What it does | Where |
|---|---|---|
| Terraform | Creates virtual machines, containers, networks, the cloud relay and public DNS records | `terraform/` |
| Ansible | Configures the hosts and guests | `ansible/` |
| Flux | Keeps the Kubernetes apps matching this repository | `kubernetes/` |
| Infisical | Stores the secrets everything uses while running | [docs/secrets.md](docs/secrets.md) |
| Make | The commands you type | [docs/make-targets.md](docs/make-targets.md) |

> **A push to `main` is a live deploy.** Flux reads this repository and applies `kubernetes/` to the cluster within minutes.

## Common commands

| I want to | Run |
|---|---|
| See what Terraform would change | `make plan` or `make plan <guest>` |
| Create or update one guest | `make build <guest>` |
| Replace one guest from scratch | `make rebuild <guest>` |
| Re-run configuration on one guest | `make ansible <guest>` |
| Patch everything | `make update` |
| Deploy a Kubernetes app now instead of waiting | `make flux-reconcile TREE=<app>` |
| Run the same checks as CI | `make validate` |

Avoid a bare `make apply` on a running system. It applies every pending change to every guest at once; use `make build <guest>`.

## Where to read next

- **[Getting started](docs/getting-started.md)**: set up a workstation, or build from nothing
- **[What runs where](docs/architecture.md)**: hosts, guests and Kubernetes apps
- **[Network](docs/network.md)**: VLANs, DNS, and how outside traffic gets in
- **[Secrets](docs/secrets.md)**: where passwords and keys live, and how they reach a service
- **[Disaster recovery](docs/disaster-recovery.md)**: what to do if everything is lost
- **[All documentation](docs/README.md)**: the full list, sorted into current guides and historical records

Working on the code, as a person or an AI agent? Read [CLAUDE.md](CLAUDE.md) for the conventions and [docs/LESSONS.md](docs/LESSONS.md) for the incidents behind them. Decisions and their reasons are in [docs/decisions/](docs/decisions/).

## Directory layout

```
terraform/            guests, guest networks, cloud relay, public DNS
terraform/hosts/      the Proxmox hosts themselves (separate state)
terraform/unifi/      switches and Wi-Fi (separate state)
ansible/              playbooks, roles and inventory
kubernetes/           one folder per app, plus Talos and Flux setup
network-data/         VLAN and host definitions (examples tracked, real values ignored)
scripts/              helpers that the make commands call
docs/                 guides, plans and decision records
```
