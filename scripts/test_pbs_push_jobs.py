#!/usr/bin/env python3
"""Pins the push-job encryption field of ansible/roles/proxmox_backup: offsite_bindings.yml renders a job as
on-the-fly (`encrypted_only` false or absent: active key = the bound key) or source-encrypted (true: no active
key) and rejects a non-boolean; offsite_push_checks.yml accepts a live job in either form, rejects any other,
and refuses an encrypted-only job while the newest snapshot of a covered group is unencrypted."""
import json, os, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TASKS = os.path.join(ROOT, "ansible/roles/proxmox_backup/tasks")
KEY = "Backblaze"

PLAY = """---
- hosts: localhost
  gather_facts: false
  vars: {vars}
  tasks:
    - ansible.builtin.include_tasks: {tasks}
    - ansible.builtin.copy:
        content: "{{{{ {out_var} | to_json }}}}"
        dest: {out}
"""


def play(tasks, out_var, vars_):
    d = tempfile.mkdtemp()
    try:
        out = os.path.join(d, "out.json")
        pb = os.path.join(d, "pb.yml")
        with open(pb, "w") as f:
            f.write(PLAY.format(vars=json.dumps(vars_), tasks=os.path.join(TASKS, tasks), out_var=out_var, out=out))
        r = subprocess.run(["ansible-playbook", pb], capture_output=True, text=True,
                           env={**os.environ, "ANSIBLE_LOCALHOST_WARNING": "False", "ANSIBLE_NOCOLOR": "1"})
        if r.returncode != 0:
            return None, r.stdout + r.stderr
        return json.load(open(out)), ""
    finally:
        shutil.rmtree(d)


def normalize(jobs):
    return play("offsite_bindings.yml", "_off_push", {
        "pbs_storage_backend": "nfs", "pbs_offsite": [], "pbs_datastores": [{"name": "src"}], "pbs_fqdn": "pbs.example",
        "secrets": {"pbs": {"pbs_b2_sync_encryption_key": "k", "pbs_b2_sync_encryption_key_fingerprint": "f"}},
        "pbs_offsite_push": {"key": KEY, "jobs": jobs}})


def live_job(job, eo, key):
    j = {"id": job["id"], "sync-direction": "push", "store": "src", "remote": "b2-loopback", "remote-store": job["store"],
         "ns": job["ns"], "remote-ns": job["remote_ns"], "remove-vanished": False, "encrypted-only": eo}
    if key:
        j["active-encryption-key"] = key
    return j


def snap(group, t, mode):
    return {"backup-type": "host", "backup-id": group, "backup-time": t,
            "files": [{"filename": "index.json.blob", "crypt-mode": "none"},
                      {"filename": "dump.pxar.didx", "crypt-mode": mode}]}


def checks(push, live, snaps):
    out, err = play("offsite_push_checks.yml", "_off_push_problems",
                    {"_off_push": push, "_off_live": {"sync": live}, "_off_src_snaps": snaps})
    if out is None:
        sys.exit(err)
    return out


def main():
    push, err = normalize([{"id": "b2-ns-a", "ns": "a", "store": "off"},
                           {"id": "b2-ns-b", "ns": "b", "store": "off", "encrypted_only": True}])
    assert push is not None, err
    a, b = push["jobs"]
    assert (a["encrypted_only"], a["active_key"]) == (False, KEY), a
    assert (b["encrypted_only"], b["active_key"]) == (True, None), b

    bad, err = normalize([{"id": "b2-ns-c", "ns": "c", "store": "off", "encrypted_only": "yes"}])
    assert bad is None and "encrypted_only must be true or false" in err, err

    on_fly = live_job(b, False, KEY)
    source = live_job(b, True, None)
    assert checks(push, [live_job(a, False, KEY), source], {}) == []
    assert checks(push, [live_job(a, True, None)], {}) == [], "a live job in the other form must converge by update"
    for wrong in (live_job(a, True, KEY), live_job(a, False, None), live_job(a, False, "Other")):
        p = checks(push, [wrong], {})
        assert len(p) == 1 and p[0].startswith("b2-ns-a: existing sync job"), p

    enc = {"b": [snap("g1", 1, "none"), snap("g1", 2, "encrypt")], "b/child": [snap("g2", 5, "encrypt")], "other": [snap("g3", 1, "none")]}
    assert checks(push, [], enc) == [], "newest snapshots encrypted: the flip is allowed"
    assert checks(push, [on_fly], enc) == []
    stale = {"b": [snap("g1", 3, "none"), snap("g1", 2, "encrypt")]}
    for live in ([], [on_fly]):
        p = checks(push, live, stale)
        assert len(p) == 1 and "b2-ns-b: newest snapshot of b host/g1 is not encrypted" in p[0], p
    p = checks(push, [source], stale)
    assert len(p) == 1 and "b2-ns-b: newest snapshot of b host/g1 is not encrypted" in p[0], p
    p = checks(push, [], {"b/child": [snap("g2", 1, "none")]})
    assert len(p) == 1 and "b/child host/g2" in p[0], p
    print("pbs push jobs: ok")


if __name__ == "__main__":
    main()
