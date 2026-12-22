# Documentation

Start with the guides. The plans and reviews further down are records of past work: they were right on the day they were written and are not kept up to date.

## Guides

| Guide | Read it when you want to |
|---|---|
| [Getting started](getting-started.md) | Set up a workstation, or build from nothing |
| [What runs where](architecture.md) | Find a host, guest or app |
| [Network](network.md) | Understand VLANs, DNS and outside access |
| [Secrets](secrets.md) | Add or change a password or key |
| [Make targets](make-targets.md) | Look up a command and its side effects |
| [Disaster recovery](disaster-recovery.md) | Rebuild after losing everything |
| [Hand steps](operator-hand-steps.md) | See what still needs a person |
| [Lessons](LESSONS.md) | Learn why a rule exists |
| [Decisions](decisions/) | Learn why something was built this way |

## Setup and repair, by topic

**Router (pfSense)**
- [Firewall rules for the relay and VPN](pfsense-firewall-rules.md)
- [Tunnel to the cloud relay](pfsense-wireguard-vps-peer.md)
- [Adding a phone or laptop to the VPN](pfsense-wireguard-mobile-peers.md)
- [CI network rules](pfsense-ci-vlan.md)
- [Network install options](pfsense-netboot.md)
- [Power-failure shutdown (NUT)](pfsense-nut.md)
- [Configuration backup](pfsense-config-backup.md)

**Cloud relay and outside access**
- [Changing the relay's key](key-rotation-procedure.md)
- [Relay bandwidth](bandwidth-planning.md)
- [Cloudflare tunnel](cloudflare-tunnel-setup.md)
- [IPv6](ipv6.md)

**Login and certificates**
- [authentik single sign-on](authentik-setup.md)
- Certificates for [pfSense](pfsense-acme.md), [Synology](synology-acme.md) and [Home Assistant](homeassistant-acme.md)
- [Where each outside credential comes from](infisical-external-credentials.md)

**Monitoring**
- [Uptime Kuma checks](uptime-kuma-monitors.md)
- [UptimeRobot](uptimerobot-setup.md)

**Storage, hosts and apps**
- [Ceph network switch](ceph-switch.md)
- [Reattaching a Kubernetes volume](ceph-rbd-static-pv.md)
- [Proxmox Datacenter Manager connections](pdm-remotes.md)
- [Static page viewer](static-viewer.md)
- [Friend AI gateway: instructions to send to friends](llm-friend-gateway-handout.md)

**This repository**
- [GitHub identities for AI agents](github-agent-identity.md)
- [Branch protection](repo-deploy-gate.md): a recommendation from 2026-09-10

## Not finished

| Plan | State |
|---|---|
| [Ingress policy](ingress-policy-plan.md) | Waiting for approval |
| [Tenant edges](tenant-edges-plan.md) | First phase done; releasing the second graphics card waits for ms-01b |
| [Local AI](local-ai-plan.md) | Partly built |
| [Physical layout](physical-buildout-plan.md) | Last updated August 2026; later changes are in ADRs 0056 to 0058 |
| [Agent model placement](llm-agent-placement-proposal.md) | Proposal |
| [Firewall platform](firewall-platform-evaluation.md) | Open evaluation |

## Records

**Finished projects**
- Cluster move: [plan](ms01-cluster-iac-plan.md), [what was left in August](migration-remaining-2026-08-22.md), [rebuild design](rebuild-as-routine-design.md), [network installs](pxe-netboot-plan.md), [re-rack runbook](ms01-rerack-runbook.md)
- Kubernetes move: [cluster](talos-p3a-plan.md), [registry and runners](talos-p3b-plan.md), [Homepage](talos-p4a-homepage-plan.md), [monitoring](talos-p4b-openobserve-plan.md), [media tools](talos-p4c-plex-services-plan.md), [games](talos-p4d-games-plan.md), [Flux](kubernetes-iac-plan.md), [CI cluster](ci-cluster-plan.md)
- Names, login and certificates: [DNS, login and Jellyfin](p5-dns-sso-jellyfin-plan.md), [VM replacement](p6-vm-roll-plan.md), [host certificates](p7-per-host-pki-plan.md), [vault over HTTPS](p8-vault-https-plan.md), [AdGuard instance resolvers](dns-instance-resolvers-plan.md)
- AI server: [vLLM switch](llm-vllm-cutover-plan.md), [two-card plan](llm-dual-b70-plan.md), [two-card investigation](llm-dual-b70-investigation.md), [embedding container](llm-embedding-container-plan.md), [VM 240 audit](llm-vm240-configuration-audit.md), [friend gateway](llm-friend-gateway-plan.md)
- Other: [Fleet device management](fleetdm-plan.md), [off-site backups](pbs-offsite-iac-plan.md), [GitHub identity](github-identity-plan.md), [Libation](libation-audiobook-sync-plan.md), [update waiting](update-gating-and-status-page-plan.md), [OpenObserve and authentik upgrades](upgrade-openobserve-1.2-authentik-2026.11.md), [code search database](codeintel-pgvector-plan.md) (removed)

**Reviews and research**
- Repository reviews: [July 2026](audit-2026-07-07.md), [September 2026](audit-2026-09-09.md)
- [Ansible collections](ansible-collection-modernization-review.md), [Uptime Kuma collection](uptime-kuma-collection-gap-report.md), [bare-metal installs](research-baremetal-iac-2026-07-10.md), [Mac management](macos-fleet-management-research.md), [Plex assistant](plex-ai-assistant-research.md)
