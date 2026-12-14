# Homelab Infrastructure-as-Code

This repository manages a Proxmox-based homelab, a Vultr VPS WireGuard relay, and network segmentation across 12 VLANs. The entire stack is automated with Terraform (infrastructure provisioning, DNS, VPS), Ansible (configuration management, 33 roles), Infisical (self-hosted secret vault with per-VM machine identities), SOPS/age (bootstrap secrets only), pre-commit hooks (security scanning), and Make (operational interface).

## Architecture

```mermaid
graph TD
    Internet((Internet))

    Internet --> CF[Cloudflare DNS<br/>A/AAAA records]
    Internet --> VPS[Vultr VPS - Dallas<br/>Alpine Linux, reserved IPv4<br/>nftables DNAT + filter]

    VPS -->|WireGuard tunnel<br/>UDP 51821| PF[pfSense<br/>gateway / firewall]

    PF --> MGMT[Management VLAN]
    PF --> SVC[Services VLAN]
    PF --> CORE[Core VLAN]
    PF --> STOR[Storage VLAN<br/>MTU 9000]
    PF --> MEDIA[Media VLAN]

    MGMT --- M1[dns<br/>adguard<br/>unifi<br/>proxmox-backup<br/>infisical]
    SVC --- S1[plex<br/>control<br/>authentik]
    CORE --- C1[Clients<br/>Work / IoT<br/>Sonos / Guest / Vivint]
    STOR --- ST1[Synology NAS<br/>NFS / iSCSI<br/>jumbo frames]
    MEDIA --- ME1[Plex / Media<br/>services]

    style VPS fill:#4a6fa5,color:#fff
    style PF fill:#c0392b,color:#fff
    style MGMT fill:#2ecc71,color:#fff
    style SVC fill:#2ecc71,color:#fff
    style CORE fill:#2ecc71,color:#fff
    style STOR fill:#e67e22,color:#fff
    style MEDIA fill:#2ecc71,color:#fff
```

Additional VLANs not shown: infrastructure, vpn, work, iot, sonos, vivint, guest (see [VLAN table](#vlans) below).

### Key Services

- **DNS**: BIND9 (authoritative) + AdGuard Home (filtering) = split DNS
- **Monitoring**: OpenObserve + Grafana + Prometheus + 7 exporters + Uptime Kuma on the Talos cluster (`kubernetes/monitoring/`, ADR 0036)
- **Media**: Plex (GPU transcoding) + *arr stack + Synology NAS (NFS)
- **Games**: Valheim (+ PlayFab status sidecar) on a MetalLB UDP LB and Kiwix over NFS, on the Talos cluster (`kubernetes/games/`, ADR 0038)
- **Secrets**: Infisical (self-hosted vault) with per-VM machine identities; SOPS/age for bootstrap only (no runtime fallback)
- **Backup**: Proxmox Backup Server with nightly cron jobs
- **VPS Relay**: Encrypted WireGuard tunnel forwarding Plex, Valheim, mobile WireGuard; also seeds public-domain archive.org torrents (transmission, `vps_seedbox` role)

## Policy vs Binding Architecture

This repository separates **policy** (what the infrastructure should look like) from **bindings** (site-specific values). The repo is publishable as-is -- cloning it gives you the complete structure without any private data.

### Policy/Intent (git-tracked)

- `network-data/vlans.example.yaml` -- Schema template defining all 12 VLANs with `REPLACE` placeholders
- `ansible/group_vars/secrets.sops.example.yml` -- Secrets template with `REPLACE_ME` values
- `ansible/group_vars/bootstrap.sops.example.yml` -- Bootstrap secrets template (Infisical deployment parameters)
- All Terraform and Ansible code

### Bindings (gitignored)

- `network-data/vlans.yaml` -- Concrete VLAN IDs, subnets, bridges, DHCP ranges
- `ansible/group_vars/bootstrap.sops.yml` -- Bootstrap secrets for Infisical + Terraform (SOPS/age)
- `ansible/group_vars/secrets.sops.yml` -- SOPS fallback credentials (used when Infisical is unavailable)
- `terraform/vars.auto.tfvars` -- Terraform variable overrides

### How vlans.yaml Flows Through the Stack

`vlans.yaml` is the single source of truth for network configuration:

- **Terraform** reads it via `yamldecode(file(...))` in the network module to create SDN zones, VNETs, and assign VM interfaces
- **Ansible** loads it in playbook `pre_tasks` to compute VLAN prefix facts (`mgmt_vlan_prefix`, `services_vlan_prefix`, `storage_vlan_prefix`, `core_vlan_prefix`) used for cross-VLAN IP translation

## Network Architecture

### VLANs

All 12 VLANs defined in `network-data/vlans.example.yaml`:

| VLAN | Name | SDN Zone | MTU | Description | Managed By |
|------|------|----------|-----|-------------|------------|
| management | Management | Homelab | 1500 | SSH/Ansible access -- first NIC on every VM | pfSense, UniFi |
| storage | Storage | Storage | 9000 | NFS/iSCSI to NAS, jumbo frames | pfSense, UniFi |
| infrastructure | Infrastructure | Homelab | 1500 | Proxmox hosts | pfSense, UniFi |
| services | Services | Homelab | 1500 | DNS, monitoring, shared services | pfSense, UniFi |
| media | Media | Homelab | 1500 | Plex and media streaming services | pfSense, UniFi |
| vpn | VPN | -- | -- | WireGuard subnet on pfSense (not a switched VLAN) | pfSense |
| core | Core | Homelab | 1500 | Primary user devices, workstations | pfSense, UniFi |
| work | Work | Homelab | 1500 | Work server and work devices | pfSense, UniFi |
| iot | IoT | Homelab | 1500 | Smart home devices (client isolation) | pfSense, UniFi |
| sonos | Sonos | Homelab | 1500 | IoT without client isolation, mDNS/SSDP allowed | pfSense, UniFi |
| vivint | Vivint | Homelab | 1500 | PoE cameras | pfSense, UniFi |
| guest | Guest | Homelab | 1500 | Guest network (client isolation) | pfSense, UniFi |

**Key design decisions:**

- The **management VLAN** is always the first interface on every VM, providing SSH/Ansible access
- The **storage VLAN** uses jumbo frames (MTU 9000) for NFS/iSCSI performance
- The **VPN** entry is not a switched VLAN -- it is a pfSense-only WireGuard subnet
- Subnet derivation: `{ipv4_prefix}.{vlan_id}.0/24` (computed by consumers)
- DHCP, DNS zones, and domain prefixes are defined per-VLAN

### Proxmox SDN

Two SDN zones map physical bridges to VLAN groups:

| SDN Zone | Bridge | MTU | Purpose |
|----------|--------|-----|---------|
| Homelab | vmbr1 | 1500 | All general-purpose VLANs |
| Storage | vmbr2 | 9000 | Storage VLAN with jumbo frames |

VNETs use the VNET name as the bridge identifier (e.g., "Mgmt", "Core", "Services"). `vlan_id` is **not** set on SDN VNETs -- it is only set on physical bridges (`vmbr*`). SDN is managed by `terraform/modules/network/sdn.tf`.

### Firewall Policy

Zone-to-zone intent (pfSense stays hand-managed per ADR 0005; this table is the record):

| From | To | Service | Action | Notes |
|------|----|---------|--------|-------|
| management | infrastructure, services, media | SSH (TCP 22) | Allow | Administrative access |
| core, work, iot, sonos, guest, vivint | infrastructure | DNS (UDP+TCP 53) | Allow | All zones can resolve DNS |
| iot | infrastructure | NTP (UDP 123) | Allow | Time sync for IoT devices |
| work | sonos | mDNS (UDP 5353) | Allow | AirPlay/service discovery |
| work | media | AirPlay (TCP 7000,7100,5000,5001) | Allow | AirPlay control channels |
| services, media | infrastructure | PBS API (TCP 8007) | Allow | Backup clients to PBS |
| services, media | storage | NFS (TCP 2049) | Allow | NFS access to Synology NAS |
| iot, guest, vivint, sonos | management | Any | **Deny** | Untrusted zones blocked from management |

### DNS Architecture

Split DNS with filtering and dynamic registration:

```mermaid
graph TD
    Client([Client query]) --> AG[AdGuard Home<br/>filtering / ad-blocking]

    AG -->|Internal zones<br/>*.service_domain, *.media_domain, in-addr.arpa| BIND[BIND9<br/>authoritative pair behind a VIP]
    AG -->|External domain| UP[Upstream resolvers<br/>1.1.1.1, etc.]

    PF[pfSense DHCP] -->|RFC 2136<br/>TSIG-authenticated| BIND
    AN[Ansible dns-records<br/>+ external-dns] -->|RFC 2136| BIND

    style AG fill:#8e44ad,color:#fff
    style BIND fill:#2980b9,color:#fff
    style UP fill:#7f8c8d,color:#fff
    style PF fill:#c0392b,color:#fff
```

BIND9 is authoritative for a flat zone on the operator-owned service domain (every guest, node, VIP and cluster app is `name.<service domain>`), the media domain's internal copy, and one reverse zone per VLAN. Every record is a dynamic update: `make dns-records` (fleet, nsupdate), external-dns (Ingress hosts), pfSense DHCP (leases) — all with one TSIG key. AdGuard forwards those zones to the BIND VIP and holds no rewrites. See [ADR 0040](docs/decisions/0040-p5-real-dns-on-a-flat-public-domain-zone-bind-fed-by-nsupdate-external-dns-adguard-forwards-rewrites-retired-let-s-encrypt-dns-01-wildcards-as-traefik-s-default-cert-two-authentik-realms-split-by-audience-jellyfin-over-the-vps-relay-with-ldap-auth.md) and [docs/p5-dns-sso-jellyfin-plan.md](docs/p5-dns-sso-jellyfin-plan.md).

## VPS WireGuard Relay

The Vultr VPS in Dallas acts as a dumb encrypted relay -- it makes no routing decisions and runs no DNS. All forwarded traffic passes through a WireGuard tunnel to pfSense at home.

### Architecture

```mermaid
graph LR
    Internet((Internet)) --> VPS[Vultr VPS<br/>Alpine Linux<br/>reserved IPv4]

    VPS -->|nftables DNAT| WG[WireGuard tunnel<br/>UDP 51821]
    WG --> PF[pfSense] --> Internal[Internal services]

    subgraph Forwarded Ports
        P1[TCP 32400 - Plex]
        P2[UDP 2456-2458 - Valheim]
        P3[UDP 51820 - Mobile WireGuard]
    end

    VPS --> P1 & P2 & P3
    P1 & P2 & P3 --> WG

    SSH[SSH port 22] -.->|tunnel interface only| VPS

    style VPS fill:#4a6fa5,color:#fff
    style PF fill:#c0392b,color:#fff
    style WG fill:#27ae60,color:#fff
```

### Key Details

- **pfSense initiates** the WireGuard handshake (VPS has no `Endpoint` configured in its peer section)
- **Reserved IPv4** survives instance rebuilds; IPv6 changes on rebuild (AAAA records auto-update via Terraform)
- **Dual-stack**: IPv4 primary, IPv6 ULA on tunnel
- **nftables architecture**: `table inet filter` (dual-stack input/forward), `table ip nat` + `table ip6 nat` (separate DNAT per address family)
- **Rate limiting**: Plex connections rate-limited (10 new connections/min per source by default)
- **GeoIP filtering**: Optional MaxMind GeoLite2 integration
- **Hardening**: fail2ban, AIDE file integrity monitoring, sysctl hardening, LBU (Alpine local backup)
- **Three-phase deployment**: `make vps-deploy` opens SSH in Vultr firewall, runs Ansible, then closes SSH

### Traffic Flow (Plex Example)

```mermaid
graph LR
    C([Client]) -->|DNS lookup<br/>| VIP[Vultr reserved IP]
    VIP -->|accept TCP 32400| NFT[nftables DNAT]
    NFT -->|WireGuard<br/>UDP 51821| PF[pfSense decrypts]
    PF -->|routes to| Plex[Plex VM]
    Plex -.->|reverse path| C

    style VIP fill:#4a6fa5,color:#fff
    style NFT fill:#e67e22,color:#fff
    style PF fill:#c0392b,color:#fff
    style Plex fill:#27ae60,color:#fff
```

See also:
- [docs/pfsense-wireguard-vps-peer.md](docs/pfsense-wireguard-vps-peer.md) -- VPS tunnel peer setup on pfSense
- [docs/pfsense-wireguard-mobile-peers.md](docs/pfsense-wireguard-mobile-peers.md) -- Mobile WireGuard client configuration
- [docs/key-rotation-procedure.md](docs/key-rotation-procedure.md) -- WireGuard key rotation procedure

## Virtual Machines

All VMs are defined in `terraform/vm-configs.tf` and provisioned with cloud-init (no Packer for Linux):

| VM | VMID | VLANs | CPU | RAM | Disk | GPU | Purpose |
|----|------|-------|-----|-----|------|-----|---------|
| unifi | 100 | mgmt | 4 | 4 GB | 50 GB | -- | UniFi Controller |
| proxmox-backup | 101 | mgmt, services, storage | 4 | 4 GB | 20 GB | -- | Proxmox Backup Server |
| adguard1 / adguard2 | 251 / 252 | services | 2 | 2 GB | 10 GB | -- | AdGuard Home LXC pair, one per MS-01, keepalived VIP (ADR 0029) |
| infisical | 105 | mgmt, services | 4 | 4 GB | 30 GB | -- | Self-hosted secret vault |
| plex | 108 | mgmt, services, storage | 8 | 32 GB | 100 GB | NVIDIA | Plex Media Server (hardware transcoding) |
| dns1 / dns2 | 218 / 219 | services | 2 | 1 GB | 10 GB | -- | BIND9 authoritative LXC pair (primary + AXFR secondary), one per MS-01, keepalived VIP (ADR 0003/0029) |
| apt-cache | 116 | mgmt, services | 2 | 2 GB | 100 GB | -- | apt-cacher-ng fleet package cache (ADR 0021) |

**IP addressing:**

- `vm_id` determines the static management IP: VMID 109 maps to `{prefix}.{mgmt_vlan_id}.109`
- `ip_offset` determines the static IP on service/storage VLANs
- Management VLAN is always the first NIC
- PCI passthrough: a VM entry's `pci_devices = [{ id = "0000:01:00" }]` hands the host device (every function) to the guest with the driver in the guest; the `llm` VM takes the Quadro RTX 5000 on `msi` this way. Plex uses the node iGPU through an LXC `/dev/dri` device instead

**Scratch guests** (ADR 0054): other projects request a throwaway VM/LXC through the *Scratch device request* issue form. Each is an entry in `local.scratch_vms` (services VLAN, offsets 80–99, VMID = 200 + offset, no HA, no backups) plus a spec in `scratch_guests` (`ansible/roles/scratch/defaults/main.yml`: group, apt packages, users, dirs, secrets). Secrets are seeded by hand in Infisical `/scratch/<name>` and pushed at deploy time; no vault credential lands on the guest. `make build <name>` then `make dns-records`.

## Services

### Monitoring stack (Talos cluster, `kubernetes/monitoring/`)

One Deployment per service in the `monitoring` namespace (Flux tree `monitoring`, ADR 0036); UIs are `grafana|openobserve|prometheus|alertmanager|uptime-kuma.<domain>` through Traefik, syslog/netconsole ingestion is a MetalLB address at services offset 66:

| Service | Port | Purpose |
|-----------|------|---------|
| OpenObserve | 5080 | Log + metric aggregation |
| Grafana | 3000 | Dashboards and visualization |
| Prometheus | 9090 | Metric scraping and remote write to OpenObserve |
| Blackbox Exporter | 9115 | DNS/HTTP/ICMP/TLS probes |
| Proxmox VE Exporter | 9221 | Hypervisor metrics |
| Speedtest Exporter | 9798 | Internet speed tests |
| SNMP Exporter | 9116 | Synology NAS metrics |
| UniFi Poller | 9130 | Network infrastructure metrics |
| PBS Exporter | 10019 | Backup server metrics |
| AxoSyslog | 5514/6514, 5515 | Syslog receiver (UDP+TCP+TLS) + raw netconsole, on the offset-66 LoadBalancer |
| Uptime Kuma | 3001 | Status page and uptime monitoring |

```mermaid
graph LR
    T[All VMs<br/>telegraf :9273] --> Prom[Prometheus<br/>scrapes metrics]
    R[All VMs<br/>rsyslog] --> Axo[AxoSyslog] --> OO[OpenObserve]
    Prom -->|remote write| OO
    OO --> G[Grafana<br/>dashboards]

    style Prom fill:#e6522c,color:#fff
    style OO fill:#2980b9,color:#fff
    style G fill:#f39c12,color:#fff
    style Axo fill:#8e44ad,color:#fff
```

Prometheus also monitors DNS resolution across VLAN zones, HTTP endpoints, ICMP reachability, TLS certificates, Synology NAS via SNMP, Proxmox hypervisor, and PBS backup status.

### Plex Media Server (plex VM)

- NFS mount from Synology NAS (storage VLAN, jumbo frames)
- NVIDIA GPU for hardware transcoding
- Let's Encrypt TLS certificate via DNS-01 (Cloudflare)
  - certbot with cloudflare plugin, auto-renewal via systemd timer
  - PEM to PKCS#12 conversion, deployed to Plex Preferences.xml
- PBS backup (nightly at 2 AM via cron)
- External access via VPS WireGuard relay (see [docs/pfsense-wireguard-vps-peer.md](docs/pfsense-wireguard-vps-peer.md))

### Media Automation (Talos cluster, `kubernetes/plex-services/`)

One Deployment per service in the `plex-services` namespace (Flux-reconciled; the in-app tail is `make k8s-apps`, ADR 0037/0048); UIs are `sonarr|radarr|lidarr|prowlarr|bazarr|sabnzbd|tautulli|seerr.<domain>` through Traefik:

| Service | Purpose |
|-----------|---------|
| Sonarr | TV series management |
| Radarr | Movie management |
| Prowlarr | Indexer management |
| Bazarr | Subtitle management |
| Lidarr | Music management |
| SABnzbd | Usenet downloader (ceph-rbd unpack scratch) |
| Tautulli | Plex usage statistics |
| Seerr | Media request management |
| Recyclarr | *arr quality profile sync |
| Cloudflared | Cloudflare Tunnel |
| PostgreSQL 17 | Shared database for *arr services |

The NAS media tree reaches the pods through a kubelet-mounted NFS PersistentVolume; a nightly CronJob pushes `pg_dumpall` output to PBS (`databases` namespace) via the in-tree `proxmox-backup-client` image (`make plex-pbs-image`).

### Games (cluster namespace `games`)

Flux tree `games` (ADR 0038): one `valheim` pod — the crossplay dedicated server, the `valheim-status` PlayFab lobby sidecar (keyed by server name, serves `status.json` for Uptime Kuma) — with UDP 2456-2458 on a MetalLB LoadBalancer (services offset 67, `externalTrafficPolicy: Local`) that the VPS relay/pfSense forward targets; `kiwix.<domain>` serves the NAS ZIM library through a read-only NFS PV. The one-off migration from the retired guest is done; its state copy and Kuma repoint paths were removed 2026-09-09.

Flux tree `llm-gateway` (ADR 0075, [plan](docs/llm-friend-gateway-plan.md)): a LiteLLM proxy with its own Postgres that lets friends use the Mac Studio's oMLX with per-friend API keys. The Cloudflare tunnel reaches only an nginx listener (three inference routes, four concurrent connections); a second nginx listener decides whether oMLX may cache a request, by model name; the operator mints keys through `make llm-gateway-admin`.

Flux tree `static-viewer`: a private shared static-file viewer at `viewer.<domain>/<project>/…` (nginx over a read-only NAS NFS PV, authentik forward-auth, noindex, no public DNS); projects deploy by `rsync` to the NAS, see [docs/static-viewer.md](docs/static-viewer.md).

### Infisical Secret Vault (infisical VM)

Self-hosted secret management platform deployed via Docker Compose:

- **Stack**: Infisical server + PostgreSQL 16 + Redis 7, behind Caddy on 443 with a root-chained cert (ADR 0041)
- **Machine URL**: `bootstrap_config.infisical_url` = `https://infisical.<service domain>` (ADR 0042) — every consumer (Ansible, the fleet agents, the Kubernetes operator, `scripts/pki_hosts.sh`) derives from that one binding; 8080 is localhost-only once the binding is https (a greenfield `make bootstrap` writes the http URL and flips it after `make pki-hosts` + `make ansible infisical`). Python on the workstation trusts the root through `kubernetes/.secrets/ca-bundle.pem` (written by `make talos-certs`, exported by the Makefile), so run Ansible through `make`
- **Machine identities**: Each service VM gets a unique identity (`{hostname}-vm`) with Universal Auth credentials stored in `/etc/infisical/`
- **Infisical Agent**: Runs as a systemd service on each VM, authenticating with its machine identity and rendering secrets to environment files via Go templates
- **Polling interval**: 60 seconds -- secret updates propagate within one minute
- **No SOPS fallback**: If Infisical is unreachable, the deploy fails with a clear error. `secrets.sops.yml` is a DR artifact only (produced by `make infisical-backup`)
- **Protected**: Terraform `protected = true` prevents accidental deletion

### Other Services

- **UniFi Controller** (unifi VM) -- Network management for UniFi switches and APs; the console on 11443 serves a root-chained `fleet-hosts` cert (certbot via `cert_client`, deploy hook into the `uosserver` podman volume + `nginx -s reload`, ADR 0041)
- **Proxmox Backup Server** (proxmox-backup VM) -- VM backup with deduplication

### Talos Kubernetes services plane (`kubernetes/`)

Three control-plane VMs (ADR 0031/0033) run the cluster add-ons: MetalLB, cert-manager (`homelab-ca`, an intermediate signed by the Infisical root — ADR 0039; plus `letsencrypt` DNS-01 via Cloudflare for Traefik's default wildcard — ADR 0040), Zot pull-through registry, Traefik ingress + the Infisical Kubernetes operator + **homepage** (ADR 0035 — trees `traefik`, `infisical`, `homepage`), and the **monitoring stack** (ADR 0036 — tree `monitoring`, `make monitoring-users`) the **plex-services stack** (ADR 0037 — `make k8s-apps`, `make plex-pbs-image`), the **games stack** (ADR 0038 — tree `games`), **Jellyfin** (ADR 0040 P5d — Flux-reconciled, in-app tail via `make k8s-apps`: `jellyfin.<media domain>`, LDAP auth against the authentik external realm, media read-only over NFS, external path over the VPS relay on 443), **external-dns** (ADR 0040 — tree `external-dns`: Ingress hosts on `<service domain>` become BIND records; AdGuard rewrites are gone), and **authentik** (ADR 0040 P5c + ADR 0049 — the internal realm `auth.<service domain>` for Traefik forward-auth + OIDC is Proxmox LXC 213, `make ansible authentik`; the external realm `auth.<media domain>` through the tunnel with an LDAP outpost for Jellyfin is tree `authentik-ext`, tail `make k8s-apps`).

**Flux owns every workload** (ADR 0048): one `Kustomization` per tree in `kubernetes/flux/apps/`, charts as pinned `HelmRelease`s in `kubernetes/<tree>/helm.yaml`, `${VAR}` placeholders substituted from the `cluster-bindings` ConfigMap — a push to `main` is the deploy, `make flux-reconcile TREE=<tree>` skips the interval, `make flux-check` proves every placeholder has a binding. Ansible owns the seed objects and the in-app tail (`make k8s-seed`, `make k8s-apps`, `make k8s-smoke`, `make k8s-update`); `kubernetes/talos/talos.sh` owns the node lifecycle. Runtime secrets are `InfisicalSecret` CRDs; images pull through `registry.<domain>`. Flux output (`flux diff`, `flux logs`, `describe kustomization`) is post-substitution and carries the bindings — never paste it into a public PR or issue.

## Ansible Roles

33 roles in a single flat directory (`ansible/roles/`):

### Infrastructure

| Role | Description |
|------|-------------|
| bind9 | BIND9 authoritative DNS server with dynamic zone generation |
| adguard | AdGuard Home DNS filtering and ad-blocking |
| dns_config | Per-VM DNS resolver configuration (resolv.conf) |
| monitoring_users | Service account provisioning for monitoring |
| proxmox_backup | Proxmox Backup Server configuration |
| unifi | UniFi Controller deployment |
| infisical | Self-hosted Infisical secret vault deployment |
| pfsense | pfSense DHCP scopes and RFC 2136 DNS registration |
| apt_cacher_ng | apt-cacher-ng pull-through package cache for fleet apt + PVE repos |

### Services

| Role | Description |
|------|-------------|
| plex | Plex Media Server installation, NFS mounts, PBS backup |
| plex_certificate | Let's Encrypt TLS via DNS-01 (Cloudflare token from Infisical `/infrastructure`, account email = `all.yml` `acme_email`), PKCS#12 conversion |

### VPS

| Role | Description |
|------|-------------|
| vps_wireguard | WireGuard tunnel configuration (dual-stack) |
| vps_nftables | nftables firewall with DNAT forwarding rules |
| vps_hardening | SSH hardening, fail2ban, AIDE, sysctl, LBU |

### Cross-cutting

| Role | Description |
|------|-------------|
| hardening | UFW firewall configuration for internal VMs |
| infisical_client | Infisical agent, machine identity provisioning, secret templating |
| pbs_client | Proxmox Backup Server client and scheduled backup |
| rsyslog_client | Rsyslog forwarding to AxoSyslog/OpenObserve |
| telegraf | Telegraf metrics agent (Prometheus output) |
| expand_disk | Root filesystem expansion after disk resize |

### External (Ansible Galaxy)

| Role | Description |
|------|-------------|
| geerlingguy.docker | Docker CE installation |
| infisical.vault | Infisical login and secret reading modules |

## Playbooks

| Playbook | Targets | Purpose |
|----------|---------|---------|
| site.yml | All | Full deployment (imports infrastructure + services) |
| bootstrap.yml | AdGuard + Infisical | First-time deployment -- AdGuard DNS + Infisical vault + secret seeding |
| infrastructure.yml | DNS, AdGuard, PBS | Phase 1: core services, Phase 2: monitoring clients |
| services.yml | All service VMs | Media, Docker, Plex, NVIDIA licensing |
| pfsense.yml | pfSense | DHCP scopes + RFC 2136 DNS registration |
| vps.yml | VPS | WireGuard, nftables, hardening, monitoring agents |
| unifi.yml | UniFi VM | UniFi Controller deployment |
| update-all.yml | Guests + worklab + VPS (never the cluster nodes) | OS patching (apt/apk), reboots one host at a time |
| update-nodes.yml | proxmox | Serial node patching: kernel reboot only after Talos drain, HA maintenance, ceph noout (`make update-nodes`) |
| update-dns.yml | DNS VMs | DNS configuration updates |
| adguard-pause.yml | adguard group | Disable filtering on both AdGuard instances for n minutes (`make adguard-pause`) |
| dns-records.yml | localhost (both inventories) | Push every inventory-derived name into the flat service zone over RFC 2136 (`make dns-records`, ADR 0040) |
| data-volumes.yml | proxmox group | Format + chown new holder volumes, blkid-guarded (`make data-volumes`) |
| backup-clients.yml | Multiple | PBS client configuration |
| vps-rotate-keys.yml | VPS | WireGuard key rotation |
| refresh-identity.yml | Service VMs | Refresh Infisical machine identity credentials |
| expand-disk.yml | Service VMs | Root filesystem expansion |

## Secrets Management

Secrets use a two-tier architecture: Infisical as the primary runtime vault and SOPS/age as a bootstrap fallback.

### Tier 1: Bootstrap (SOPS)

`bootstrap.sops.yml` is encrypted with [SOPS](https://github.com/getsops/sops) using [age](https://github.com/FiloSottile/age) keys (configured in `.sops.yaml`). It contains only the minimum secrets needed before Infisical exists:

- Terraform provider credentials (Proxmox, Vultr, Cloudflare)
- Infisical deployment parameters (PostgreSQL password, encryption key, auth secret)
- Infisical admin machine identity credentials (written back by `make bootstrap`)

Decrypted at playbook runtime by the `community.sops` Ansible plugin.

### Tier 2: Runtime (Infisical)

All operational secrets are stored in the self-hosted Infisical vault. Each VM gets a unique machine identity with Universal Auth credentials.

Secrets are organized into per-VM paths:

| Path | Consumers | Examples |
|------|-----------|---------|
| `/shared` | All service VMs | PBS backup token, PBS fingerprint |
| `/monitoring` | k8s `monitoring` + `homepage` | OpenObserve root password, Grafana admin, Proxmox/UniFi/PBS monitoring tokens |
| `/plex` | plex | Plex token, TLS certificate password, SMB credentials, Cloudflare token |
| `/plex-services` | k8s `plex-services` namespace (InfisicalSecret) | PostgreSQL + arr DB passwords, arr API keys, Cloudflared tunnel token, usenet credentials |
| `/docker` | docker | Cloudflared tunnel token |
| `/infrastructure` | dns, proxmox-backup | BIND TSIG key, PBS admin password, UniFi credentials |
| `/vps` | VPS (via Ansible) | WireGuard keys, tunnel addresses |
| `/pfsense` | pfSense (via Ansible) | WireGuard keys, DHCP/DNS configuration |

The Infisical Agent runs on each service VM as a systemd service, rendering secrets to environment files via Go templates with a 60-second polling interval.

### No Fallback

If Infisical is unreachable, Ansible **fails with a clear error**. There is no SOPS fallback at runtime. `secrets.sops.yml` is a disaster recovery artifact only, produced by `make infisical-backup`.

**Secret categories:**

| Category | Tier | Examples |
|----------|------|---------|
| Terraform credentials | Bootstrap | Proxmox API tokens, Vultr API key, Cloudflare token |
| Infisical deployment | Bootstrap | PostgreSQL password, encryption key, auth secret |
| Infrastructure auth | Runtime | UniFi credentials, Synology password |
| WireGuard tunnel | Runtime | Private keys, tunnel addresses, peer allowed IPs |
| Monitoring | Runtime | OpenObserve root password, Grafana admin password |
| Backup | Runtime | PBS admin password, backup tokens, monitoring tokens |
| Service passwords | Runtime | PostgreSQL, Plex SMB, Valheim server password |
| API tokens | Runtime | Cloudflare DNS token, Cloudflared tunnel token |
| SSO | Runtime | authentik secret keys, Postgres passwords, bootstrap creds, per-app OIDC client secrets (`/authentik`, `/authentik-ext`) |
| TLS | Runtime | Plex PKCS#12 certificate password |
| DNS | Runtime | BIND9 TSIG key for RFC 2136 dynamic updates |
| GeoIP | Runtime | MaxMind license key (optional) |

## Getting Started

1. **Clone the repo**

   ```bash
   git clone <repo-url> && cd homelab
   ```

2. **Initialize dependencies**

   ```bash
   make init
   ```

   Creates a Python venv, installs pip dependencies, initializes Terraform, and pulls Ansible Galaxy roles.

3. **Bootstrap local config**

   ```bash
   make bootstrap-local
   ```

   Copies example files to their local (gitignored) counterparts:
   - `network-data/vlans.example.yaml` -> `network-data/vlans.yaml`
   - `ansible/group_vars/bootstrap.sops.example.yml` -> `ansible/group_vars/bootstrap.sops.yml`
   - `ansible/group_vars/secrets.sops.example.yml` -> `ansible/group_vars/secrets.sops.yml`
   - Terraform variable files

4. **Fill in site-specific values** in the gitignored files:
   - `network-data/vlans.yaml` -- VLAN IDs, subnets, bridges, DHCP ranges
   - `ansible/group_vars/bootstrap.sops.yml` -- Terraform credentials, Infisical deployment parameters
   - `ansible/group_vars/secrets.sops.yml` -- All operational credentials and keys
   - `terraform/vars.auto.tfvars` -- Provider credentials, region preferences

5. **Encrypt bootstrap secrets**

   ```bash
   sops --encrypt --in-place ansible/group_vars/bootstrap.sops.yml
   ```

6. **Bootstrap Infisical + AdGuard**

   ```bash
   make bootstrap
   ```

   Deploys AdGuard (DNS) and Infisical VMs, configures the vault, creates the admin account and machine identity, and seeds secrets from SOPS into Infisical.

7. **Deploy VPS relay**

   ```bash
   make vps-deploy
   ```

8. **Review Terraform plan**

   ```bash
   make plan
   ```

9. **Full deployment**

   ```bash
   make apply
   ```

   Runs Terraform apply, generates Ansible inventory from Terraform outputs, then runs the full Ansible site playbook. Each service VM receives an Infisical machine identity and agent.

10. **Install pre-commit hooks**

    ```bash
    make setup-hooks
    ```

## Makefile Reference

The Makefile is the primary operational interface.

### Core Operations

| Target | Description |
|--------|-------------|
| `apply` | Full deployment: Terraform apply, inventory generation, Ansible site playbook |
| `plan` | Terraform init + plan (review changes before applying) |
| `init` | Create Python venv, install deps, init Terraform, pull Galaxy roles |
| `bootstrap` | First-time deployment: AdGuard + Infisical guests + secret seeding. Guest type (VM/LXC) and numbered instances (`adguard1`/`adguard2`) resolve automatically via `scripts/guest-targets.sh` |
| `terraform-bootstrap` | Terraform apply for the bootstrap guests only (guest-aware targeting) |
| `terraform-apply` | Terraform init + apply (auto-approve) |
| `backup-jobs` | Apply only the PVE backup-job resources after editing `backup_jobs` in `vars.auto.tfvars` |
| `sdn-apply` | Apply only the SDN zones/VNETs derived from `vlans.yaml` (new guest VLAN) |
| `inventory` | Generate Ansible inventory from Terraform outputs |
| `adguard-pause MINUTES=n` | Pause AdGuard filtering on every resolver instance for n minutes (default 10) |
| `dns-records` | Push guests, nodes, VIPs, MetalLB names and the mirrored public records into `<service domain>` on BIND (nsupdate, TSIG); second run = 0 changed |
| `flux-reconcile TREE=<tree>` | Reconcile one Flux tree now (`kubernetes/flux/apps/<tree>.yaml`) instead of waiting for its interval |
| `k8s-seed` | The cluster's Ansible seed (ADR 0048): namespaces, Flux RBAC, bindings, generated ConfigMaps, root-CA ConfigMaps, bootstrap Secrets, the cert-manager intermediate; `CHECK=1` = `--check --diff`; second run = 0 changed |
| `k8s-apps` | The in-app tail (WP7): jellyfin wizard/LDAP plugin/libraries, arr external auth + SAB whitelist, authentik-ext secrets + blueprint apply — all through the pods' own APIs; second run = 0 changed |
| `k8s-smoke` | The fail-loud smokes: rbd, registry, nfs, infisical |
| `k8s-update` | Delete the pods of every `:latest` workload so they re-pull through Zot (`NS=` scopes it); never a rollout restart, which Flux would revert |
| `plex-pbs-image` | Build + push the pg-backup CronJob's `proxmox-backup-client` image (root from `make pki-hosts`, push password from Infisical) |
| `flux-check` | Pre-flight: every `${VAR}` a Flux tree emits has a binding |
| `talos-plan` / `talos-build` / `talos-secrets` / `talos-apply` / `talos-bootstrap` | The Talos node lifecycle (ADR 0033): plan / targeted-apply the three control-plane VMs; pull the cluster secrets from Infisical `/talos`; render + apply every machine config (also how nodes pick up a changed root CA); bootstrap etcd + fetch kubeconfig |

### Targeted Operations

| Target | Description |
|--------|-------------|
| `plan <vm>` | Targeted Terraform plan for one guest (VM or LXC — resolved by `scripts/guest-targets.sh`) |
| `build <vm>` | Targeted Terraform apply + inventory + Ansible for one guest |
| `rebuild <vm>` | Replace the guest in one atomic apply (`-replace`), clean SSH key, re-run Ansible. Also reconciles VM↔LXC conversions and HA registration changes |
| `data-volumes` | Apply the data-volume holder VM alone, then format+chown any new volume (ADR 0020). Run after adding a `data_volumes` entry and before `build` of its consumer |
| `ansible <vm>` | Run site.yml limited to a single host (supports `TAGS=`) |

### Ansible Playbooks

All `ansible-*` targets support `TAGS=<tag>` to filter by play-level tags (e.g., `make ansible-services TAGS=plex`).

| Target | Description |
|--------|-------------|
| `ansible-all` | Run full site playbook (infrastructure + services) |
| `ansible-infra` | Run infrastructure playbook only |
| `ansible-services` | Run services playbook only |
| `ansible-pfsense` | Run pfSense playbook (DHCP + DNS registration) |
| `update` | Fleet patch: `update-nodes` (cluster nodes, serial), then guests + worklab + VPS with one-at-a-time reboots, then `k8s-update`. Alertmanager is muted for the run (`NO_MAINT=1` skips it). `make update VM=<host>` patches one guest, unmuted |
| `maintenance-on` / `maintenance-off` | Add / expire the Alertmanager silence `make update` and `make update-nodes` use |
| `update-dns` | Update DNS configuration |
| `backup-finalize` | Register the PBS datastore as PVE storage (once, after PBS provisioning; prerequisite for `backup_jobs` terraform applies) |
| `expand-disk` | Expand root filesystem on service VMs |
| `uptime-kuma` | Converge Uptime Kuma monitors + the ntfy channel from `ansible/playbooks/uptime-kuma.yml` (`goodolclint.uptime_kuma` collection; `CHECK=1` for check mode) |
| `apt-proxy` | Point apt on every node and guest at the apt-cacher-ng cache via `Proxy-Auto-Detect` (falls back to `DIRECT` when the cache is down; `LIMIT=<host>`) |
| `pki-hosts` | ADR 0039 + 0041: the Infisical `homelab-pki` project + root (created when absent, root exported to `kubernetes/.secrets/`), then the `fleet-hosts` policy/profile/application + ACME (DNS-01) and API enrollment under the RSA intermediate `Homelab Hosts CA`; publishes the directory URL to `/infrastructure` |
| `ca-trust` | ADR 0041: install the Homelab Root CA into every node's, worklab's and guest's trust store (`LIMIT=<host>`) |
| `proxmox-hosts LIMIT=worklab` | ADR 0041: worklab's root-chained node cert (its own name only, no `pve` SAN) — the `proxmox.worklab` Terraform alias verifies it |
| `refresh` | Refresh Terraform state + outputs so `make plan` reads clean after a guest's interfaces change |
| `nut-clients` | Deploy NUT `upsmon` secondaries to the physical hosts (`nut_clients` inventory group; server is the pfSense NUT package — see `docs/pfsense-nut.md`) |

### Secrets

| Target | Description |
|--------|-------------|
| `infisical-seed` | Migrate secrets from SOPS to Infisical |
| `infisical-backup` | Export Infisical secrets to SOPS format |
| `dr-bundle` | Age-encrypted bundle of the workstation-only rebuild files, shipped to the off-site DR bucket (see `docs/disaster-recovery.md`) |
| `dr-bundle-verify` | Decrypt a bundle (`FILE=`) and check its manifest |
| `dr-bundle-schedule` | Install the nightly launchd job for `dr-bundle` |
| `infisical-restore` | Restore the vault from its newest PBS `databases/infisical` dump (ADR 0039; the dump also carries the vault's Caddy key + cert since ADR 0042, so a restored vault verifies at once); `HOST=`/`DIR=` point it at a throwaway stack for a rehearsal |
| `refresh-identity` | Refresh Infisical machine identity credentials |
| `plex-token` | Retrieve Plex authentication token |

### VPS Management

| Target | Description |
|--------|-------------|
| `vps-deploy` | Three-phase: open SSH, Ansible configure, close SSH (initial provisioning only — root SSH) |
| `vps-ansible` | Day-2: run the vps playbook over the WireGuard tunnel |
| `vps-close-ssh` | Day-2: close the provisioning SSH rule if a failed vps-deploy left it open |
| `vps-destroy` | Destroy VPS instance (keeps reserved IP) |
| `vps-rebuild` | Destroy + redeploy VPS from scratch |
| `vps-rotate-keys` | Rotate WireGuard keys on VPS |

### Setup and Security

| Target | Description |
|--------|-------------|
| `setup-hooks` | Install pre-commit hooks |
| `bootstrap-local` | Copy example files to local gitignored config |
| `validate` | What CI runs (`.github/workflows/validate.yml`): terraform fmt/validate on the three roots, ansible-lint (production profile, zero tolerated findings), syntax-check of every playbook, every Flux tree builds, the public-policy validator, the axosyslog routing test (Docker) |
| `security-check` | Run security guardrails on staged files |
| `security-check-range` | Run security guardrails on a commit range |

### Cleanup

| Target | Description |
|--------|-------------|
| `clean` | Destroy all Terraform resources + clean SSH known_hosts |
| `clean-ssh` | Remove all inventory IPs from SSH known_hosts |
| `clean-infisical-sops` | Reset Infisical fields in SOPS files |

## Security

### Pre-commit Hooks

Configured in `.pre-commit-config.yaml`:

- **check-merge-conflict** -- Prevents committing merge conflict markers
- **detect-private-key** -- Scans for accidentally committed private keys
- **trailing-whitespace** -- Enforces clean whitespace
- **end-of-file-fixer** -- Ensures files end with a newline
- **homelab-security-guardrails** -- Custom hook that blocks commits to protected paths (`all.yml`, `terraform.tfstate`, `vms.yaml`) and validates policy schema

### Defense in Depth

- **Infisical**: Per-VM machine identities with least-privilege RBAC, path-scoped secret access, automatic secret rotation via agent polling
- **SOPS encryption** for bootstrap secrets (age keys, no GPG)
- **SSH hardened**: key-only auth, tunnel-only listen address on VPS, fail2ban, MaxAuthTries 3
- **nftables default-deny** on VPS (only explicitly allowed ports pass)
- **UFW** on all internal VMs (hardening role)
- **Network segmentation**: 12 VLANs with zone-to-zone firewall policy
- **AIDE** file integrity monitoring on VPS
- **No secrets in git**: `.gitignore` covers all binding files (vlans.yaml, secrets.sops.yml, tfstate, tfvars)
- **Three-phase VPS deployment**: SSH only open during provisioning, then closed in Vultr firewall

## Directory Structure

```
homelab/
├── Makefile                        # Primary operational interface
├── .pre-commit-config.yaml         # Git hooks (security scanning)
├── .sops.yaml                      # SOPS encryption config (age)
├── terraform/
│   ├── main.tf, provider.tf        # Provider configuration
│   ├── variables.tf, outputs.tf    # Variables and inventory output
│   ├── vm-configs.tf               # All VM definitions
│   ├── vultr-vps.tf                # VPS instance, firewall, bootstrap
│   ├── cloudflare-dns.tf           # DNS A/AAAA records
│   └── modules/
│       ├── network/                # Reads vlans.yaml, manages SDN zones/VNETs
│       └── proxmox-vm/            # VM provisioning with cloud-init
├── ansible/
│   ├── ansible.cfg                 # Ansible configuration
│   ├── requirements.yml            # Galaxy role dependencies
│   ├── group_vars/                 # all.yml, secrets.sops.yml
│   ├── inventory/                  # vms.yaml (generated), static: pfsense, proxmox, vps
│   ├── playbooks/                  # 15 playbooks
│   └── roles/                      # 32 roles (flat directory)
├── network-data/
│   ├── vlans.example.yaml          # Schema template (tracked)
│   └── vlans.yaml                  # Site-specific bindings (gitignored)
├── scripts/
│   ├── bootstrap_local_config.sh   # Copy example files to local config
│   ├── seed_infisical.sh           # SOPS to Infisical secret migration
│   ├── infisical_to_sops.py        # Infisical to SOPS backup export
│   └── security_guardrails.sh      # Pre-commit security checks
└── docs/                           # Operational runbooks
```

## Further Reading

| Document | Description |
|----------|-------------|
| [docs/make-targets.md](docs/make-targets.md) | Every make target with its gotchas (moved out of CLAUDE.md) |
| [docs/LESSONS.md](docs/LESSONS.md) | The incident behind each CLAUDE.md and `.claude/rules/` rule |
| [docs/pfsense-wireguard-vps-peer.md](docs/pfsense-wireguard-vps-peer.md) | VPS tunnel peer setup on pfSense |
| [docs/pfsense-wireguard-mobile-peers.md](docs/pfsense-wireguard-mobile-peers.md) | Mobile WireGuard client configuration |
| [docs/pfsense-firewall-rules.md](docs/pfsense-firewall-rules.md) | pfSense firewall rules reference |
| [docs/authentik-setup.md](docs/authentik-setup.md) | authentik: both realms, tunnel route, PVE/PBS/PDM realm hand steps, family enrollment |
| [docs/operator-hand-steps.md](docs/operator-hand-steps.md) | Every remaining hand step (pending + standing), each with its probe and an automation verdict; the ranked levers for the next drain tranche |
| [docs/cloudflare-tunnel-setup.md](docs/cloudflare-tunnel-setup.md) | Cloudflare Tunnel integration |
| [docs/key-rotation-procedure.md](docs/key-rotation-procedure.md) | WireGuard key rotation procedure |
| [docs/uptime-kuma-monitors.md](docs/uptime-kuma-monitors.md) | Uptime Kuma monitors (Ansible-managed, `make uptime-kuma`) |
| [docs/uptimerobot-setup.md](docs/uptimerobot-setup.md) | UptimeRobot external monitoring |
| [docs/bandwidth-planning.md](docs/bandwidth-planning.md) | Network bandwidth planning |
