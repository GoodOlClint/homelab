# unifi role

Installs UniFi OS Server on the `unifi` guest, opens its firewall ports, and installs a certificate from the internal certificate authority.

Run it with `make ansible unifi`. The web page is `https://<guest address>:11443`.

## What it does not do

- **Network settings.** Networks and switch ports are in `terraform/unifi/` (`make unifi-plan`, `make unifi-apply`). Other controller settings are made in the web page.
- **Backups inside the guest.** The whole guest is in the nightly Proxmox backup.

## Installing on a new guest

1. Set `unifi_uos_installer_url` to the installer address from [the UniFi releases page](https://community.ui.com/releases/r/uosserver). The role stops with an error if the server is missing and this is empty.
2. Run `make ansible unifi`.
3. Open the web page and restore a `.unifi` backup in the setup wizard, or set up a new console.

Download a fresh `.unifi` backup **before** replacing the guest.

## Checking it

On the guest, `uosserver status` should report `healthy`. The server runs in a Podman container owned by the `uosserver` user. Settings are in `defaults/main.yml`.
