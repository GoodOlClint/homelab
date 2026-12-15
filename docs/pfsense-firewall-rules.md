# pfSense rules for relay and VPN traffic

pfSense is set up by hand. This page describes the rules that let traffic from the cloud relay and from VPN devices reach services at home. If it disagrees with pfSense, pfSense is right, and this page needs fixing.

Last corrected against the code on 2026-12-15. The live pfSense rules were not checked at that time.

## Interfaces

| Interface | Carries |
|---|---|
| WG_VPS | The tunnel to the cloud relay |
| WG_VPN | Phones and laptops connected from outside |

## Port forwards on WG_VPS

The relay sends traffic to pfSense's tunnel address, so these services need a port forward as well as a pass rule. Destination is *WG_VPS address*.

| Protocol | Port | Send to |
|---|---|---|
| TCP | 32400 | Plex (the `plex` container, services VLAN) |
| TCP | 443 | Jellyfin, through Traefik (services offset 65) |
| UDP | 2456–2458 | Valheim (services offset 67) |

"Offset" is the last part of the address on that VLAN.

## Pass rules on WG_VPS

| Protocol | To | Port | Why |
|---|---|---|---|
| TCP | Plex | 32400 | Plex |
| TCP | Traefik | 443 | Jellyfin |
| UDP | Valheim | 2456–2458 | Valheim |
| UDP | WG_VPN address | 51820 | Personal VPN connections arriving through the relay |
| Any | VPN VLAN | Any | Replies to VPN devices |

Everything else is blocked by default.

## Pass rules on WG_VPN

| Protocol | To | Port | Why |
|---|---|---|---|
| TCP/UDP | AdGuard | 53 | DNS |
| Any | Internal networks | Any | Reach the homelab |
| Any | Anywhere | Any | Internet, when the device sends all its traffic through the VPN |

## Good to know

- The relay cannot read VPN traffic. That traffic is encrypted twice: once from the phone to pfSense, and again between the relay and pfSense.
- The second Valheim server (`valheim2`) has no forward. Players join it with a code.
- Setup and fault-finding for the tunnel are in [pfsense-wireguard-vps-peer.md](pfsense-wireguard-vps-peer.md).
