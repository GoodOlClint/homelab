# Cloud relay bandwidth

The relay is a Vultr `vc2-1c-1gb` server. Its plan includes 1 TB of traffic a month, according to the note in `terraform/variables.tf`. Check the Vultr billing page for the current limit and overage price.

Expected use, estimated in February 2026 and not measured since:

| Service | Per month |
|---|---|
| Plex | about 170 GB |
| Valheim | under 1 GB |
| Personal VPN | under 1 GB |

Two things were added later and are not in that estimate: Jellyfin, and the archive.org torrents the relay shares. Torrent uploads can be large. Look at the Vultr dashboard before adding a big one to `vps_seedbox_torrents`.
