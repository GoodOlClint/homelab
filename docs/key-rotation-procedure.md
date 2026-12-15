# Changing the cloud relay's WireGuard key

Do this if the key may have leaked, or as routine maintenance. Plex, Jellyfin, Valheim and the personal VPN are unreachable from outside between steps 3 and 4, so do those back to back.

> **Do not use `make vps-rotate-keys`.** Found by reading the code on 2026-12-15:
> - It connects to the relay's public address, where SSH is closed after setup.
> - Its restart step uses shell syntax that Ansible's `command` module does not run, so the old key stays active until the next restart.
> - It never saves the new key to Infisical, so the next `make vps-ansible` puts the old key back.

The steps below use the normal deploy, which reads the key from Infisical. The order comes from reading the `vps_wireguard` role; it has not been rehearsed. Keep the Vultr web console open in case the tunnel does not come back.

1. **Make a new key pair** on your workstation:

   ```bash
   umask 077
   wg genkey > /tmp/vps.key
   wg pubkey < /tmp/vps.key > /tmp/vps.pub
   ```

2. **Save both in Infisical**, folder `/vps`: `vps_wg_private_key` and `vps_wg_public_key`. The private key there is the one every deploy uses. Changing `secrets.sops.yml` has no effect.

3. **Deploy it:** `make vps-ansible`. The relay restarts WireGuard with the new key, which cuts the connection Ansible is using. Expect the run to stop with a connection error near the end.

4. **Update pfSense.** In *VPN > WireGuard > Peers*, edit the VPS peer, paste the new public key, save, and press **Apply Changes**. Saving alone does not change the running tunnel.

5. **Check it.** *Status > WireGuard* should show a new handshake within about 25 seconds. Run `make vps-ansible` again; it should now finish. Then open Plex from a phone on mobile data.

6. **Delete the local copies:** `rm /tmp/vps.key /tmp/vps.pub`.

If there is no handshake, see "Tunnel dead after a VPS rebuild" in [pfsense-wireguard-vps-peer.md](pfsense-wireguard-vps-peer.md).

## If the relay itself was broken into

Do steps 1 and 2 first, then run `make vps-rebuild` instead of step 3. It replaces the server and keeps its public address. A rebuild alone does **not** change the key, because it reuses the one in Infisical. Finish with steps 4 to 6.

To change pfSense's own key as well, make a new pair in the pfSense tunnel settings, put its public key in `vps_wg_tunnel.pfsense_wg_public_key` in `ansible/group_vars/local/all.yml`, and run `make vps-ansible`.
