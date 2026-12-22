#!/bin/bash
# Drives both PBS restore scripts up to their `restore` call against stubs; the stub restore
# records its arguments and fails, so nothing after that call runs.
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/repo/scripts" "$T/repo/.venv/bin" "$T/repo/ansible/group_vars"
export CALLS="$T/restore.calls" FIXTURE="$T/snapshots.json"

stub() { cat > "$1"; chmod +x "$1"; }
stub "$T/bin/proxmox-backup-client" <<'STUB'
#!/bin/bash
case "$1 $2" in
    "snapshot list") cat "$FIXTURE" ;;
    "key show") [ -s "$3" ] ;;
    restore*) echo "$*" >> "$CALLS"; exit 1 ;;
    *) exit 2 ;;
esac
STUB
stub "$T/bin/ssh" <<'STUB'
#!/bin/bash
exec bash -s
STUB
stub "$T/bin/sops" <<'STUB'
#!/bin/bash
case "$3" in
    *pbs_client_encryption_key*) [ -n "${NO_KEY:-}" ] && exit 1; echo '{"data":"key"}' ;;
    *) echo dummy ;;
esac
STUB
stub "$T/repo/.venv/bin/python3" <<'STUB'
#!/bin/bash
echo example.test
STUB
touch "$T/repo/ansible/group_vars/secrets.sops.yml"
cp "$REPO/scripts/infisical_pbs_restore.sh" "$T/repo/scripts/"

# fixture ID ARCHIVE_MODE...: one older snapshot in the other mode plus the newest one under test.
fixture() {
    python3 -c '
import json, sys
def snap(t, modes):
    files = [{"filename": "a%d.pxar.didx" % i, "crypt-mode": m} for i, m in enumerate(modes)]
    files.append({"filename": "index.json.blob", "crypt-mode": "sign-only"})
    return {"backup-type": "host", "backup-id": sys.argv[1], "backup-time": t, "files": files}
modes = sys.argv[2:]
other = ["none"] if modes[:1] == ["encrypt"] else ["encrypt"]
print(json.dumps([snap(1700000000, other), snap(1800000000, modes)]))' "$@" > "$FIXTURE"
}

printf 'export PBS_KEYFILE="%s"\n' "$T/plex-key.json" > "$T/pbs-client.env"
python3 -c '
import jinja2, re, sys
src, out, tmp = sys.argv[1:]
text = jinja2.Environment().from_string(open(src).read()).render(secrets={}, inventory_hostname="plex", ansible_facts={})
for name, value in (("PBS_ENV_FILE", "pbs-client.env"), ("LOG_FILE", "plex.log"), ("RESTORE_DIR", "plex-restore")):
    text, n = re.subn(r"(?m)^%s=.*$" % name, "%s=\"%s/%s\"" % (name, tmp, value), text)
    assert n == 1, name
open(out, "w").write(text)' "$REPO/ansible/roles/plex/templates/plex_config_pbs_restore.sh.j2" "$T/plex_restore.sh" "$T"

run_vault() {
    PATH="$T/bin:$PATH" HOST=vault NO_KEY="$1" SNAPSHOT="${2:-}" bash "$T/repo/scripts/infisical_pbs_restore.sh" > "$T/out" 2>&1 || true
}
run_plex() {
    rm -f "$T/plex-key.json"
    [ -n "$1" ] || echo key > "$T/plex-key.json"
    PATH="$T/bin:$PATH" bash "$T/plex_restore.sh" > "$T/out" 2>&1 || true
}

failed=0
# check LABEL keyfile|nokey|refused
check() {
    local got=refused
    if [ -f "$CALLS" ]; then
        got=nokey
        grep -q -- '--keyfile' "$CALLS" && got=keyfile
    fi
    [ "$got" = "$2" ] || { echo "FAIL: $1: expected $2, got $got"; sed 's/^/    /' "$T/out"; failed=1; }
    rm -f "$CALLS"
}

for script in vault plex; do
    id=$script
    [ "$script" = vault ] && id=infisical
    fixture "$id" encrypt encrypt
    "run_$script" ""; check "$script encrypted" keyfile
    "run_$script" 1; check "$script encrypted, no key" refused
    fixture "$id" none
    "run_$script" ""; check "$script plaintext" nokey
    "run_$script" 1; check "$script plaintext, no key" nokey
    fixture "$id" encrypt none
    "run_$script" ""; check "$script mixed modes" refused
    fixture "$id"
    "run_$script" ""; check "$script no archives" refused
done

# 1700000000 is the older, plaintext snapshot here: the mode must follow the named one.
fixture infisical encrypt
run_vault "" host/infisical/2023-11-14T22:13:20Z; check "vault named plaintext snapshot" nokey

[ "$failed" = 0 ] || exit 1
echo "pbs restore keyfile: ok"
