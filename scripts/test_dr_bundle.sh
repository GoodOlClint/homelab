#!/bin/bash
# Round-trip test for dr_bundle.sh against a fixture tree and a throwaway age key.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

if ! command -v age >/dev/null || ! command -v age-keygen >/dev/null; then
    echo "dr_bundle: age not installed, skipped"
    exit 0
fi

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
FIX="$T/repo"
mkdir -p "$FIX/ansible/group_vars" "$FIX/terraform" "$FIX/network-data/local"
age-keygen -o "$T/key.txt" 2>/dev/null
RECIP=$(age-keygen -y "$T/key.txt")
printf 'creation_rules:\n  - age: >-\n      %s\n' "$RECIP" > "$FIX/.sops.yaml"
printf 'a: 1\n' > "$FIX/ansible/group_vars/bootstrap.sops.yml"
printf 'b: 2\n' > "$FIX/ansible/group_vars/secrets.sops.yml"
printf '{}\n' > "$FIX/terraform/terraform.tfstate"
printf 'x: y\n' > "$FIX/network-data/local/one.yaml"

export DR_REPO_ROOT="$FIX" DR_OUT_DIR="$T/out" DR_B2_ENV="$T/absent.env"
bash "$SCRIPT_DIR/dr_bundle.sh" --no-infisical > "$T/build.log"
BUNDLE=$(ls "$T/out"/dr-bundle-*.tar.age)
bash "$SCRIPT_DIR/dr_bundle.sh" --verify "$BUNDLE" --identity "$T/key.txt" | grep -q '^PASS: 4 files verified'

printf 'tampered\n' > "$T/other.txt"
age -r "$RECIP" -o "$T/bad.tar.age" "$T/other.txt"
if bash "$SCRIPT_DIR/dr_bundle.sh" --verify "$T/bad.tar.age" --identity "$T/key.txt" >/dev/null 2>&1; then
    echo "dr_bundle: verify accepted a bundle without a manifest"
    exit 1
fi

rm "$FIX/terraform/terraform.tfstate"
if bash "$SCRIPT_DIR/dr_bundle.sh" --no-infisical >/dev/null 2>&1; then
    echo "dr_bundle: build accepted a missing fleet tfstate"
    exit 1
fi
echo "dr_bundle: round-trip ok"
