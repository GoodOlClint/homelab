# Secrets

Secrets live in two places, because the vault cannot hold the keys needed to build the vault.

| | Bootstrap file | Vault |
|---|---|---|
| What | `ansible/group_vars/bootstrap.sops.yml` | Infisical, on the `infisical` guest |
| Holds | Logins for Proxmox, Vultr and Cloudflare, the vault's own keys, and starting values for outside accounts | Everything a running service uses |
| Protected by | Encryption with the age key; git ignores it | Its own login, per-machine identities, and network rules |

Ansible needs the vault for every normal run. If the vault is down, the run stops with an error. There is no fallback.

`secrets.sops.yml` is an export of the vault for emergencies (`make infisical-backup`). Nothing reads it in normal use, so **changing a value there changes nothing**. Change it in Infisical.

## How a secret reaches a service

- **On a guest:** the Infisical agent checks the vault every minute, writes the values to `/etc/infisical/secrets/<name>.env`, and restarts the service when they change.
- **In Kubernetes:** an `InfisicalSecret` object copies values from one vault folder into a normal Kubernetes secret.
- **During setup only:** some guests and the cloud relay have no agent. Ansible reads the value and writes it while it runs.

## Folders

The vault is split into folders, such as `/plex` or `/monitoring`. Each folder has one owner that creates its values, and other services read from that folder instead of keeping copies. The full table of owners and readers is in [CLAUDE.md](../CLAUDE.md#infisical-folder-ownership).

## Adding a secret

1. Find the folder that fits. Use lowercase names with underscores, such as `grafana_admin_password`.
2. If the value can be random, let the role create it with `ansible/tasks/generate_secret.yml`. Existing values are kept.
3. If it comes from an outside account, enter it in Infisical and add it to [infisical-external-credentials.md](infisical-external-credentials.md), so a rebuild knows where to get it again.
4. If you created a new folder that Ansible reads, add it to the list in `ansible/tasks/infisical_login.yml`. A folder missing from that list looks empty, and its passwords are then regenerated on every run.

## What stops a leak

Checks run before each commit and again in CI. They reject private keys, known secret formats, private network addresses, and edits to files that hold real values. If one fires, fix the cause. Do not skip it with `--no-verify`.

Flux command output contains real addresses and names, because it is printed after the values are filled in. Do not paste it into a public issue or pull request.

## If the vault is lost

Run `make rebuild-infisical`. It replaces the guest and restores the newest backup, which keeps every password, machine identity and certificate. Do not run `make bootstrap` again: that creates an empty vault. See [disaster-recovery.md](disaster-recovery.md).
