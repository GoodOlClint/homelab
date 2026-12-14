#!/usr/bin/env python3
"""Pins ansible/roles/proxmox_backup/tasks/offsite_cache_paths.yml: with a cache disk configured, an S3
datastore cache_path must be a direct child directory of the cache mount; any other path is a problem
that names the datastore. An empty device disables the rule."""
import json, os, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TASKS = os.path.join(ROOT, "ansible/roles/proxmox_backup/tasks/offsite_cache_paths.yml")
MOUNT = "/mnt/pbs-s3-cache"
CASES = [
    (MOUNT + "/a", True),
    (MOUNT, False),
    (MOUNT + "/a/b", False),
    ("/mnt/other", False),
    (MOUNT + "/../x", False),
    (MOUNT + "/..", False),
    (MOUNT + "/", False),
]

PLAY = """---
- hosts: localhost
  gather_facts: false
  vars:
    pbs_s3_cache_mount: {mount}
    pbs_s3_cache_device: "{device}"
    _pc_entries: {entries}
  tasks:
    - ansible.builtin.include_tasks: {tasks}
    - ansible.builtin.copy:
        content: "{{{{ _cc_problems | to_json }}}}"
        dest: {out}
"""


def run(entries, device="/dev/vdb"):
    d = tempfile.mkdtemp()
    try:
        out = os.path.join(d, "out.json")
        pb = os.path.join(d, "pb.yml")
        with open(pb, "w") as f:
            f.write(PLAY.format(mount=MOUNT, device=device, entries=json.dumps(entries), tasks=TASKS, out=out))
        r = subprocess.run(["ansible-playbook", pb], capture_output=True, text=True,
                           env={**os.environ, "ANSIBLE_LOCALHOST_WARNING": "False", "ANSIBLE_NOCOLOR": "1"})
        if r.returncode != 0:
            sys.exit(r.stdout + r.stderr)
        return json.load(open(out))
    finally:
        shutil.rmtree(d)


def main():
    entries = [{"datastore": f"ds{i}", "cache_path": p, "scope": "fleet"} for i, (p, _) in enumerate(CASES)]
    entries.append({"datastore": "other-scope", "cache_path": "/mnt/old", "scope": "tenant-x"})
    problems = run(entries)
    for i, (path, ok) in enumerate(CASES):
        hit = [m for m in problems if m.startswith(f"ds{i}: ")]
        assert bool(hit) != ok, f"{path}: expected {'accept' if ok else 'reject'}, got {hit}"
    assert len(problems) == sum(1 for _, ok in CASES if not ok), problems
    assert run(entries, device="") == [], "empty device must disable the rule"
    print("pbs cache paths: ok")


if __name__ == "__main__":
    main()
