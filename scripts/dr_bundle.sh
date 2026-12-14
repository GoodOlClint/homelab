#!/bin/bash
# Build an age-encrypted bundle of the files a total-loss rebuild needs that exist
# only on this workstation, and ship it to a write-only B2 bucket.
#
# The tar is streamed into age, so no plaintext archive is ever written; the
# only plaintext on disk is the name list and MANIFEST.txt in a mode-700 temp dir.
# The recipient is read from .sops.yaml at run time.
#
# Usage:
#   scripts/dr_bundle.sh [--no-infisical]
#   scripts/dr_bundle.sh --verify FILE [--identity KEYFILE]
#
# Upload runs only when ~/.config/homelab-dr/b2.env (mode 600) exists with
# B2_APPLICATION_KEY_ID, B2_APPLICATION_KEY and DR_BUCKET. See docs/disaster-recovery.md.
#
# Test hooks: DR_REPO_ROOT, DR_OUT_DIR, DR_B2_ENV.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${DR_REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
OUT_DIR="${DR_OUT_DIR:-$REPO_ROOT/dr-bundles}"
B2_ENV="${DR_B2_ENV:-$HOME/.config/homelab-dr/b2.env}"
KEEP=7

REQUIRED=(
    ansible/group_vars/bootstrap.sops.yml
    ansible/group_vars/secrets.sops.yml
    terraform/terraform.tfstate
)

# Files and directories (directories expand to their files). Missing entries are skipped.
OPTIONAL=(
    terraform/terraform.tfstate.backup
    terraform/vars.auto.tfvars
    terraform/hosts/terraform.tfstate
    terraform/hosts/terraform.tfstate.backup
    terraform/hosts/*.auto.tfvars
    terraform/unifi/terraform.tfstate
    terraform/unifi/terraform.tfstate.backup
    terraform/unifi/vars.auto.tfvars
    network-data/vlans.yaml
    network-data/private_bindings.yaml
    network-data/local
    ansible/group_vars/all.yml
    ansible/group_vars/local
    ansible/inventory/pfsense.yaml
    ansible/inventory/proxmox.yaml
    ansible/inventory/vps.yaml
    kubernetes/.secrets
    kubernetes/talos/.secrets
)

sha256_of() { shasum -a 256 "$1" | cut -d' ' -f1; }
size_of() { wc -c < "$1" | tr -d ' '; }

verify() {
    local file="$1" identity="${2:-${SOPS_AGE_KEY_FILE:-$HOME/Library/Application Support/sops/age/keys.txt}}"
    [ -f "$file" ] || { echo "ERROR: $file not found"; return 1; }
    [ -n "$identity" ] && [ -f "$identity" ] || { echo "ERROR: no age identity (set SOPS_AGE_KEY_FILE or pass --identity)"; return 1; }
    command -v age >/dev/null || { echo "ERROR: age not installed"; return 1; }
    vtmp=$(mktemp -d)
    chmod 700 "$vtmp"
    trap 'rm -rf "${vtmp:-}"' EXIT
    age -d -i "$identity" "$file" | tar -x -C "$vtmp"
    [ -f "$vtmp/MANIFEST.txt" ] || { echo "FAIL: no MANIFEST.txt in bundle"; return 1; }
    local ok=0 bad=0 sum size path
    while IFS=$'\t' read -r sum size path; do
        case "$sum" in '#'*|'') continue ;; esac
        if [ -f "$vtmp/$path" ] && [ "$(sha256_of "$vtmp/$path")" = "$sum" ]; then
            ok=$((ok + 1))
        else
            bad=$((bad + 1))
            echo "MISMATCH: $path"
        fi
    done < "$vtmp/MANIFEST.txt"
    grep -m1 '^# bundle-time' "$vtmp/MANIFEST.txt" || true
    if [ "$bad" -eq 0 ] && [ "$ok" -gt 0 ]; then
        echo "PASS: $ok files verified"
    else
        echo "FAIL: $ok ok, $bad bad"
        return 1
    fi
}

if [ "${1:-}" = "--verify" ]; then
    [ $# -ge 2 ] || { echo "usage: $0 --verify FILE [--identity KEYFILE]"; exit 2; }
    file="$2"
    identity=""
    if [ "${3:-}" = "--identity" ]; then
        identity="${4:-}"
    fi
    verify "$file" "$identity"
    exit $?
fi

DO_INFISICAL=1
case "${1:-}" in
    --no-infisical) DO_INFISICAL=0 ;;
    '') ;;
    *) echo "usage: $0 [--no-infisical] | --verify FILE [--identity KEYFILE]"; exit 2 ;;
esac

command -v age >/dev/null || { echo "ERROR: age not installed"; exit 1; }

RECIPIENT=$(grep -m1 -oE 'age1[0-9a-z]+' "$REPO_ROOT/.sops.yaml" || true)
[ -n "$RECIPIENT" ] || { echo "ERROR: no age recipient found in .sops.yaml"; exit 1; }

STATUS=0

if [ "$DO_INFISICAL" -eq 1 ]; then
    if ! bash "$SCRIPT_DIR/infisical_backup.sh"; then
        echo "WARNING: infisical export failed; bundling the stale secrets.sops.yml"
        STATUS=1
    fi
fi

TMP=$(mktemp -d)
chmod 700 "$TMP"
trap 'rm -rf "$TMP"' EXIT

cd "$REPO_ROOT"

for f in "${REQUIRED[@]}"; do
    if [ ! -f "$f" ]; then
        echo "ERROR: required file missing: $f"
        exit 1
    fi
done

: > "$TMP/files.raw"
for f in "${REQUIRED[@]}"; do printf '%s\n' "$f" >> "$TMP/files.raw"; done
for entry in "${OPTIONAL[@]}"; do
    matched=0
    for p in $entry; do
        if [ -d "$p" ]; then
            find "$p" -type f ! -name '.DS_Store' ! -name '*.log' >> "$TMP/files.raw"
            matched=1
        elif [ -f "$p" ]; then
            printf '%s\n' "$p" >> "$TMP/files.raw"
            matched=1
        fi
    done
    [ "$matched" -eq 1 ] || echo "skip (absent): $entry"
done
sort -u "$TMP/files.raw" > "$TMP/files.txt"

BUNDLE_TIME=$(date -u +%Y%m%dT%H%M%SZ)
{
    printf '# bundle-time\t%s\n' "$BUNDLE_TIME"
    printf '# sha256\tbytes\tpath\n'
    while IFS= read -r f; do
        printf '%s\t%s\t%s\n' "$(sha256_of "$f")" "$(size_of "$f")" "$f"
    done < "$TMP/files.txt"
} > "$TMP/MANIFEST.txt"

umask 077
mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR"
OUT="$OUT_DIR/dr-bundle-$BUNDLE_TIME.tar.age"

tar -cf "$TMP/manifest.tar" -C "$TMP" MANIFEST.txt
tar -cf - -T "$TMP/files.txt" "@$TMP/manifest.tar" | age -r "$RECIPIENT" -o "$OUT.partial"
mv "$OUT.partial" "$OUT"
COUNT=$(wc -l < "$TMP/files.txt" | tr -d ' ')
echo "Bundle: $OUT ($COUNT files, $(size_of "$OUT") bytes)"

ls -1t "$OUT_DIR"/dr-bundle-*.tar.age 2>/dev/null | tail -n +$((KEEP + 1)) | while IFS= read -r old; do
    rm -f "$old"
done

if [ ! -f "$B2_ENV" ]; then
    echo "Upload not configured ($B2_ENV absent); bundle kept locally only"
else
    mode=$(stat -f %Lp "$B2_ENV" 2>/dev/null || stat -c %a "$B2_ENV")
    if [ "$mode" != "600" ]; then
        echo "ERROR: $B2_ENV must be mode 600 (is $mode); not uploading"
        exit 1
    fi
    command -v b2 >/dev/null || { echo "ERROR: b2 CLI not installed; not uploading"; exit 1; }
    # shellcheck disable=SC1090
    . "$B2_ENV"
    : "${B2_APPLICATION_KEY_ID:?missing in $B2_ENV}" "${B2_APPLICATION_KEY:?missing in $B2_ENV}" "${DR_BUCKET:?missing in $B2_ENV}"
    export B2_APPLICATION_KEY_ID B2_APPLICATION_KEY
    export B2_ACCOUNT_INFO="$TMP/b2_account_info"
    if b2 file upload --no-progress "$DR_BUCKET" "$OUT" "$(basename "$OUT")" > "$TMP/b2.log" 2>&1; then
        echo "Uploaded $(basename "$OUT") to the DR bucket"
    else
        echo "ERROR: upload failed (b2 output below, no credentials in it)"
        tail -n 5 "$TMP/b2.log"
        STATUS=1
    fi
fi

if [ "$STATUS" -ne 0 ]; then
    echo "FINISHED WITH ERRORS (see above)"
fi
exit "$STATUS"
