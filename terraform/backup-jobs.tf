# PVE backup jobs -> PBS (B3). The PBS storage entry the jobs reference is
# registered by `make backup-finalize` (ansible/playbooks/backup-finalize.yml),
# which must run once before the first apply that populates backup_jobs.
#
# proxmox-backup must NEVER be in a job whose storage is PBS itself: the
# guest-agent fs-freeze freezes the datastore the backup writes to and the
# backup connect times out (observed live 2026-08-11). Give it its own job to
# non-PBS storage (nas-nfs), or set freeze-fs-on-backup=0 on the guest.

locals {
  data_volume_holder_vmid = 900

  # Every guest Terraform defines with a static VMID: VM/LXC definitions, every
  # Talos node of every cluster, and the data-volume holder. DHCP guests (no vm_id) are skipped.
  fleet_vmids = toset(concat(
    [for v in local.vm_configurations : tostring(v.vm_id) if try(v.vm_id, null) != null],
    [for n in local.talos_nodes : tostring(n.vm_id)],
    length(local.data_volumes) > 0 ? [tostring(local.data_volume_holder_vmid)] : [],
  ))

  backup_job_vmids = {
    for k, j in var.backup_jobs : k => (
      j.fleet ? sort(tolist(setsubtract(local.fleet_vmids, toset(j.exclude)))) : j.vmids
    )
  }

  pbs_guest_vmid = tostring(one([for v in local.vm_configurations : v.vm_id if v.name == "proxmox-backup"]))
}

resource "proxmox_backup_job" "jobs" {
  for_each = var.backup_jobs

  id       = each.key
  schedule = each.value.schedule
  storage  = each.value.storage
  # bpg declares all/vmid as conflicting attributes regardless of value —
  # emit exactly one of them.
  vmid = each.value.all ? null : local.backup_job_vmids[each.key]
  all  = each.value.all ? true : null

  mode          = each.value.mode
  enabled       = true
  protected     = each.value.protected
  prune_backups = each.value.prune_backups
  repeat_missed = true
  # ASCII only: bpg round-trips non-ASCII in notes-template as mojibake and
  # fails the apply with "inconsistent result" (hit live with an em-dash).
  notes_template    = "{{guestname}} - IaC backup job '${each.key}'"
  mailnotification  = "failure"
  notification_mode = "notification-system"

  lifecycle {
    precondition {
      condition     = !(each.value.storage == "pbs" && (each.value.all || contains(coalesce(local.backup_job_vmids[each.key], []), local.pbs_guest_vmid)))
      error_message = "the proxmox-backup guest must not be in a backup job whose storage is pbs (fs-freeze deadlock); exclude it or use non-PBS storage."
    }
    precondition {
      condition     = !each.value.fleet || length(local.backup_job_vmids[each.key]) > 0
      error_message = "a fleet=true backup job generated an empty VMID list."
    }
  }
}

# Tenant nightly jobs (ADR 0067): one per tenant, selecting the tenant's pool.
# The fleet root owns them because creating a job needs Sys.Modify on /.
# The `<tenant>-pbs` storage entry comes from `make backup-finalize` (see
# docs/make-targets.md). Absent tenants.yaml = no jobs.
locals {
  tenants_file = "${path.root}/../network-data/local/tenants.yaml"

  # Absent file = no jobs. A present file that does not decode, or has no `tenants`
  # map, fails the plan instead of planning deletion of every tenant job.
  tenant_bindings = yamldecode(fileexists(local.tenants_file) ? file(local.tenants_file) : "tenants: {}").tenants
}

resource "proxmox_backup_job" "tenants" {
  for_each = local.tenant_bindings

  id        = "${each.key}-nightly"
  schedule  = each.value.backup.schedule
  storage   = "${each.key}-pbs"
  pool      = each.value.pool
  mode      = "snapshot"
  enabled   = true
  protected = false
  # keep-all: the tenant PBS token cannot prune; the PBS-side prune job (proxmox_backup tenant.yml) owns retention.
  prune_backups = {
    keep-all = "1"
  }
  repeat_missed    = true
  notes_template   = "{{guestname}} - IaC tenant backup job"
  mailnotification = "failure"
}
