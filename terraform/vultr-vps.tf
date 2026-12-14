# Vultr VPS — WireGuard Relay
# Dumb encrypted relay in Dallas. Forwards Plex, Valheim, and mobile WireGuard
# traffic through a WireGuard tunnel back to pfSense at home.

# ──────────────────────────────────────────────
# Vultr lists Alpine per release only; a rebuild installs this one
# ──────────────────────────────────────────────

data "vultr_os" "alpine" {
  filter {
    name   = "name"
    values = ["Alpine Linux 3.25 x64"]
  }
}

# ──────────────────────────────────────────────
# SSH Key (injected by Vultr before boot)
# ──────────────────────────────────────────────

resource "vultr_ssh_key" "deploy" {
  name    = "homelab-deploy"
  ssh_key = trimspace(file(pathexpand(var.ssh_public_key_path)))
}

# ──────────────────────────────────────────────
# Startup Script (runs on first boot only)
# ──────────────────────────────────────────────

resource "vultr_startup_script" "vps_bootstrap" {
  name = "vps-wireguard-relay-bootstrap"
  type = "boot"
  script = base64encode(<<-SCRIPT
    #!/bin/sh
    set -e

    # Install Python3 (required for Ansible)
    apk update
    apk add python3

    # Signal that bootstrap is complete
    touch /tmp/.bootstrap_complete
  SCRIPT
  )
}

# ──────────────────────────────────────────────
# Reserved IP (survives instance replacement)
# ──────────────────────────────────────────────

resource "vultr_reserved_ip" "vps" {
  label   = "${var.vps_label}-ip"
  region  = var.vps_region
  ip_type = "v4"
}

# ──────────────────────────────────────────────
# Firewall Group + Rules
# ──────────────────────────────────────────────

# NOTE: Vultr's cloud firewall runs its own stateful conntrack layer in front
# of the instance. UDP timeout behavior is uncontrollable and may independently
# drop long-lived WireGuard flows. Ensure pfSense WireGuard peer has
# PersistentKeepalive = 25 to keep both Vultr and host conntrack entries alive.
resource "vultr_firewall_group" "vps" {
  description = "WireGuard relay firewall — strict inbound"
}

# WireGuard tunnel from pfSense
resource "vultr_firewall_rule" "wg_tunnel" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "udp"
  ip_type           = "v4"
  subnet            = "0.0.0.0"
  subnet_size       = 0
  port              = "51821"
  notes             = "WireGuard tunnel (pfSense peer)"
}

# Plex media streaming
resource "vultr_firewall_rule" "plex" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "tcp"
  ip_type           = "v4"
  subnet            = "0.0.0.0"
  subnet_size       = 0
  port              = "32400"
  notes             = "Plex media streaming"
}

# Jellyfin over the relay (ADR 0040 P5d) — TLS terminates on Traefik behind pfSense
resource "vultr_firewall_rule" "jellyfin" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "tcp"
  ip_type           = "v4"
  subnet            = "0.0.0.0"
  subnet_size       = 0
  port              = "443"
  notes             = "Jellyfin via Traefik (HTTPS)"
}

# Valheim game server
resource "vultr_firewall_rule" "valheim" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "udp"
  ip_type           = "v4"
  subnet            = "0.0.0.0"
  subnet_size       = 0
  port              = "2456:2458"
  notes             = "Valheim game server"
}

# Transmission peer port — the VPS seeds public-domain archive.org bundles itself (vps_seedbox role)
resource "vultr_firewall_rule" "seedbox_tcp" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "tcp"
  ip_type           = "v4"
  subnet            = "0.0.0.0"
  subnet_size       = 0
  port              = "51413"
  notes             = "Transmission peers"
}

resource "vultr_firewall_rule" "seedbox_udp" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "udp"
  ip_type           = "v4"
  subnet            = "0.0.0.0"
  subnet_size       = 0
  port              = "51413"
  notes             = "Transmission peers"
}

# Mobile WireGuard relay (opaque UDP forwarded to pfSense)
resource "vultr_firewall_rule" "mobile_wg" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "udp"
  ip_type           = "v4"
  subnet            = "0.0.0.0"
  subnet_size       = 0
  port              = "51820"
  notes             = "Mobile WireGuard relay"
}

# ICMP ping (for UptimeRobot and Uptime Kuma monitoring)
resource "vultr_firewall_rule" "icmp" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "icmp"
  ip_type           = "v4"
  subnet            = "0.0.0.0"
  subnet_size       = 0
  notes             = "ICMP ping — external monitoring"
}

# SSH — only during provisioning (two-phase firewall)
resource "vultr_firewall_rule" "ssh_provisioning" {
  count             = var.vps_provisioning ? 1 : 0
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "tcp"
  ip_type           = "v4"
  subnet            = "0.0.0.0"
  subnet_size       = 0
  port              = "22"
  notes             = "SSH — provisioning only (remove after Ansible run)"
}

# ──────────────────────────────────────────────
# IPv6 Firewall Rules (mirrors IPv4 rules above)
# ──────────────────────────────────────────────

# WireGuard tunnel from pfSense (IPv6)
resource "vultr_firewall_rule" "wg_tunnel_v6" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "udp"
  ip_type           = "v6"
  subnet            = "::"
  subnet_size       = 0
  port              = "51821"
  notes             = "WireGuard tunnel (pfSense peer) — IPv6"
}

# Plex media streaming (IPv6)
resource "vultr_firewall_rule" "plex_v6" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "tcp"
  ip_type           = "v6"
  subnet            = "::"
  subnet_size       = 0
  port              = "32400"
  notes             = "Plex media streaming — IPv6"
}

# Jellyfin over the relay (IPv6)
resource "vultr_firewall_rule" "jellyfin_v6" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "tcp"
  ip_type           = "v6"
  subnet            = "::"
  subnet_size       = 0
  port              = "443"
  notes             = "Jellyfin via Traefik (HTTPS) — IPv6"
}

# Valheim game server (IPv6)
resource "vultr_firewall_rule" "valheim_v6" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "udp"
  ip_type           = "v6"
  subnet            = "::"
  subnet_size       = 0
  port              = "2456:2458"
  notes             = "Valheim game server — IPv6"
}

resource "vultr_firewall_rule" "seedbox_tcp_v6" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "tcp"
  ip_type           = "v6"
  subnet            = "::"
  subnet_size       = 0
  port              = "51413"
  notes             = "Transmission peers — IPv6"
}

resource "vultr_firewall_rule" "seedbox_udp_v6" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "udp"
  ip_type           = "v6"
  subnet            = "::"
  subnet_size       = 0
  port              = "51413"
  notes             = "Transmission peers — IPv6"
}

# Mobile WireGuard relay (IPv6)
resource "vultr_firewall_rule" "mobile_wg_v6" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "udp"
  ip_type           = "v6"
  subnet            = "::"
  subnet_size       = 0
  port              = "51820"
  notes             = "Mobile WireGuard relay — IPv6"
}

# ICMPv6 (required for IPv6 to function — NDP, path MTU discovery)
resource "vultr_firewall_rule" "icmpv6" {
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "icmp"
  ip_type           = "v6"
  subnet            = "::"
  subnet_size       = 0
  notes             = "ICMPv6 — required for NDP and path MTU discovery"
}

# SSH provisioning (IPv6)
resource "vultr_firewall_rule" "ssh_provisioning_v6" {
  count             = var.vps_provisioning ? 1 : 0
  firewall_group_id = vultr_firewall_group.vps.id
  protocol          = "tcp"
  ip_type           = "v6"
  subnet            = "::"
  subnet_size       = 0
  port              = "22"
  notes             = "SSH — provisioning only (remove after Ansible run) — IPv6"
}

# ──────────────────────────────────────────────
# VPS Instance
# ──────────────────────────────────────────────

resource "vultr_instance" "vps" {
  label             = var.vps_label
  region            = var.vps_region
  plan              = var.vps_plan
  os_id             = data.vultr_os.alpine.id
  firewall_group_id = vultr_firewall_group.vps.id
  script_id         = vultr_startup_script.vps_bootstrap.id
  reserved_ip_id    = vultr_reserved_ip.vps.id
  ssh_key_ids       = [vultr_ssh_key.deploy.id]
  enable_ipv6       = true
  backups           = "disabled"
  ddos_protection   = false # Set to true for ~$10/month Vultr DDoS mitigation (10 Gbps)
  activation_email  = false

  lifecycle {
    # os_id: a new release name must not reinstall the running VPS; make vps-rebuild applies it
    ignore_changes = [script_id, os_id]
  }
}
