# Getting started

There are two starting points. Most of the time you want the first.

## Set up a workstation for the existing homelab

You need Terraform, `sops`, `age`, `kubectl`, `flux`, `talosctl`, `pre-commit`, Python 3 and the repository's age key.

1. Clone the repository and run `make init`. It creates a Python environment and downloads the Terraform and Ansible dependencies.
2. Run `make setup-hooks`. The hooks stop secrets and private addresses from being committed.
3. Put the files that git ignores in place. The easiest source is the encrypted recovery bundle; [disaster-recovery.md](disaster-recovery.md) lists what is in it and how to open it.
4. Run `make plan`. It should report few or no changes. If it wants to create the whole fleet, the Terraform state file is missing: stop and fix that first.

Always run Ansible through `make`. The Makefile sets the certificate bundle that Python needs, and without it a healthy vault looks unreachable.

## Build from nothing

This is the order of work. Each step depends on the one before it.

1. **Create the local files.** `make bootstrap-local` copies the tracked examples into place for you to fill in. It does not create the bootstrap secrets file, so copy that one yourself:

   ```bash
   cp ansible/group_vars/bootstrap.sops.example.yml ansible/group_vars/bootstrap.sops.yml
   ```

2. **Fill them in.** The main ones are `network-data/vlans.yaml` (networks), `network-data/local/host-bindings.yaml` (hosts; copy it from `network-data/host-bindings.example.yaml`), `terraform/vars.auto.tfvars`, and the bootstrap secrets. Replace the age key in `.sops.yaml` with your own, then encrypt:

   ```bash
   sops --encrypt --in-place ansible/group_vars/bootstrap.sops.yml
   ```

3. **Install the Proxmox hosts and form the cluster.** Follow [terraform/hosts/README.md](../terraform/hosts/README.md).
4. **Create the first guests.** `make bootstrap` builds DNS filtering and the secrets vault, then loads the vault from the bootstrap file.
5. **Set up the internal certificate authority.** `make pki-hosts`, then `make ansible infisical`. Change `infisical_url` in the bootstrap file to the `https://` address afterwards; the comments in the example file show how.
6. **Build the remaining guests** one at a time with `make build <guest>`, then `make dns-records`.
7. **Register backups.** `make backup-finalize` once, after the backup server exists, then `make backup-jobs`.
8. **Build the Kubernetes cluster.** `make talos-build`, `make talos-secrets`, `make talos-apply`, `make talos-bootstrap`, then `make k8s-seed`. Install Flux (see [kubernetes-iac-plan.md](kubernetes-iac-plan.md)), then run `make k8s-apps` and `make k8s-smoke`.
9. **Deploy the cloud relay.** `make vps-deploy`, then set up the pfSense side with [pfsense-wireguard-vps-peer.md](pfsense-wireguard-vps-peer.md).

Some steps have no automation, such as pfSense rules and application logins. They are listed in [operator-hand-steps.md](operator-hand-steps.md).

If you are rebuilding after a loss rather than starting fresh, use [disaster-recovery.md](disaster-recovery.md) instead. It restores the vault from backup, which keeps every existing password and certificate.
