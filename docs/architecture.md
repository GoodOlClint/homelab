# What runs where

Checked against the live cluster on 2026-12-15. The code is the source of truth: guests are in `terraform/vm-configs.tf`, Kubernetes nodes in `terraform/talos-nodes.json`, and apps in `kubernetes/`.

## Hosts

Three Proxmox hosts form one cluster. They share storage through Ceph, which keeps three copies of the data, one on each host.

| Host | Hardware | Notes |
|---|---|---|
| `ms-01a` | Minisforum MS-01 | |
| `ms-01c` | Minisforum MS-01 | |
| `msi` | Desktop with two Intel Arc Pro B70 graphics cards | Runs the AI guests |

`ms-01b` was removed on 2026-11-18 with a failed board and is awaiting warranty work. Older documents still list it. `worklab` is a separate, standalone Proxmox machine and not part of the cluster.

## Guests on Proxmox

These are the things Kubernetes depends on, or that need direct access to hardware. They stay outside Kubernetes on purpose, so the basics still work when Kubernetes does not ([ADR 0031](decisions/0031-a-three-node-talos-kubernetes-cluster-becomes-the-services-plane-and-the-bootstrap-tier-stays-on-proxmox.md)).

| Guest | ID | Type | Host | Purpose |
|---|---|---|---|---|
| `adguard1`, `adguard2` | 251, 252 | container | ms-01a, ms-01c | DNS filtering; a pair sharing one address |
| `dns1`, `dns2` | 218, 219 | container | ms-01a, ms-01c | DNS for internal names; a pair sharing one address |
| `infisical` | 205 | VM | ms-01a | Secrets vault |
| `authentik` | 213 | container | msi | Single sign-on for internal services |
| `proxmox-backup` | 201 | VM | ms-01c | Backups |
| `unifi` | 200 | VM | ms-01a | Switch and Wi-Fi controller |
| `control` | 212 | container | ms-01c | MeshCentral, for remote access to machines |
| `pdm` | 220 | VM | ms-01c | Proxmox Datacenter Manager, one view of all Proxmox hosts |
| `apt-cache` | 216 | VM | msi | Local cache of operating system packages |
| `pxe` | 217 | VM | msi | Installs Proxmox on new hosts over the network |
| `plex` | 208 | container | ms-01c | Plex, using the host's Intel graphics for video conversion |
| `llm` | 240 | VM | msi | Local AI chat model on an Arc Pro B70 |
| `mcp` | 242 | VM | msi | Gateway that gives AI agents limited access to homelab tools |

Guests set to high availability (`ha = true` in `vm-configs.tf`) restart on another host if theirs fails, so the host column can change. VM 900 is never started: it only holds the data disks that outlive a guest rebuild ([ADR 0020](decisions/0020-detached-data-volumes-ride-a-single-never-started-holder-vm-not-a-holder-ct.md)).

VMs in the 5000s belong to CI and are temporary. IDs from 6000 up belong to separate projects that borrow space on the cluster ([ADR 0067](decisions/0067-the-homelab-hosts-tenant-enclaves-through-a-fixed-set-of-interface-edges.md)).

Another project that needs a short-lived machine can ask for one with the *Scratch device request* issue form ([ADR 0054](decisions/0054-scratch-guests-live-in-the-fleet-root-as-their-own-list-and-get-their-secrets-pushed-at-deploy-time-never-a-vault-credential.md)).

## Kubernetes: the services cluster

Three Talos Linux VMs, one per MS-01: `talos-cp-a` (ms-01a), `talos-cp-b` (ms-01b) and `talos-cp-c` (ms-01c). A member moves between nodes by migration with its local disk (`qm migrate <id> <node> --with-local-disks`, `--online` only between the MS-01s, which share a CPU model; from msi it goes offline after a drain), one member at a time, with the target node's hook script created first by a targeted `make talos-build`; the member keeps its etcd identity (2026-12-20).

Flux keeps the apps matching this repository. Each app has a folder in `kubernetes/` and an entry in `kubernetes/flux/apps/`.

| App | What it is |
|---|---|
| `homepage` | Start page with links to everything |
| `monitoring` | Grafana, Prometheus, OpenObserve (logs), Alertmanager, Uptime Kuma and their data collectors |
| `plex-services` | Sonarr, Radarr, Lidarr, Prowlarr, Bazarr, SABnzbd, Tautulli, Seerr, Recyclarr, Libation and the Cloudflare tunnel |
| `jellyfin` | Media server for family and friends |
| `games` | Two Valheim servers |
| `kiwix` | Offline Wikipedia and similar libraries |
| `authentik-ext` | Login for people outside the household |
| `fleetdm` | Device management for the Macs |
| `llm-gateway` | Lets friends use the AI model on the Mac Studio with their own keys ([plan](llm-friend-gateway-plan.md)) |
| `static-viewer` | Private static web pages ([guide](static-viewer.md)) |
| `headlamp` | Read-only Kubernetes dashboard |

The rest are plumbing: `traefik` (web traffic), `metallb` (addresses), `cert-manager` (certificates), `external-dns` (DNS records), `infisical` (secrets), `ceph-csi` (storage), `zot` (container image cache), `metrics`, and `ci-reaper` (deletes leftover CI machines).

## Kubernetes: the CI cluster

A second, separate cluster runs GitHub Actions jobs, so that test code never shares a cluster with the real services ([ADR 0062](decisions/0062-arc-moves-off-the-services-cluster-onto-a-dedicated-two-node-ci-cluster-with-the-github-app-key-kept-from-job-nodes.md)). It has one control node, `talos-ci-cp` on ms-01a, and one worker, `talos-ci-w1` on msi. Its apps are in `kubernetes/ci-arc/` and `kubernetes/flux-ci/`.

## Monitoring and alerts

Guests and hosts send logs to OpenObserve. Prometheus collects measurements. Grafana shows both. Alerts go to a phone by two routes ([ADR 0011](decisions/0011-two-alerting-lanes-uptime-kuma-for-reachability-alertmanager-for-metrics.md)):

- **Uptime Kuma** answers "can I reach it?" ([list of checks](uptime-kuma-monitors.md))
- **Alertmanager** answers "is it healthy?", such as a full disk or a hot network card

[UptimeRobot](uptimerobot-setup.md) watches from outside, in case the whole house is offline.

## Backups

Every night at 02:30, Proxmox backs up every guest except the backup server itself to `proxmox-backup`, which stores the data on the NAS. A separate weekly job saves the backup server straight to the NAS. Backups are encrypted before they leave the host, and encrypted copies also go to Backblaze B2 ([ADR 0071](decisions/0071-fleet-vm-and-container-backups-are-encrypted-on-the-proxmox-node-and-the-b2-push-sends-only-those-snapshots.md)).

Databases inside Kubernetes are dumped to the same backup server on their own schedule.
