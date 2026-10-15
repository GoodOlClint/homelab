#!/usr/bin/env bash
# Usage: with-maintenance.sh <command...>
# Runs the command between `make maintenance-on` and `make maintenance-off`.
# NO_MAINT=1 skips both. maintenance-off always runs; exit status is the command's.
set -u
MAKE_BIN="${MAKE_BIN:-make}"

if [ -z "${NO_MAINT:-}" ]; then
  "$MAKE_BIN" maintenance-on || echo 'WARNING: maintenance-on failed, alerts are NOT muted' >&2
fi

"$@"
rc=$?

if [ -z "${NO_MAINT:-}" ]; then
  "$MAKE_BIN" maintenance-off || echo 'WARNING: maintenance-off failed, run make maintenance-off' >&2
fi
exit "$rc"
