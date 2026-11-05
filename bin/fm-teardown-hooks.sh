#!/usr/bin/env bash
# fm-teardown-hooks.sh - run this home's opt-in teardown hooks for one task.
#
# Usage: fm-teardown-hooks.sh run <task-id>
#
# bin/fm-teardown.sh calls this once per cleanup, after its final landed-work
# proof and process reap and before it deletes the task branch or returns the
# copy. A refused cleanup exits before that point, so no hook runs for it.
# The hook point runs only where that local path runs; a remote secondmate
# retirement runs no hooks on this machine.
#
# Hooks are the executable regular files directly under
# $FM_HOME/config/teardown-hooks.d/ (FM_CONFIG_OVERRIDE moves the config dir),
# run one at a time in C-locale lexical order. Names starting with "." and
# non-executable files are skipped, so `chmod -x` disables one hook. An absent
# or empty directory is a silent no-op.
#
# Each hook runs from $FM_HOME with stdin closed, under a hard bound of
# FM_TEARDOWN_HOOK_TIMEOUT_SECS seconds (default 120). Teardown holds the
# task and project locks while hooks run, so keep a hook short. Its stdout and
# stderr are appended to <data-dir>/teardown-hooks.log. A hook that exits
# non-zero or hits the bound gets one warning line on stderr; it never blocks
# or reverses cleanup, and the remaining hooks still run. This script always
# exits 0 once its arguments are valid.
#
# A retried teardown runs every hook again, so hooks must be idempotent.
#
# Hook environment, in addition to the caller's:
#   FM_HOME                   the home being cleaned up
#   FM_TEARDOWN_TASK_ID       task id
#   FM_TEARDOWN_KIND          ship, scout, or secondmate
#   FM_TEARDOWN_OUTCOME       landed (ship whose work landed), reported (scout
#                             with its report), discarded (--force), or
#                             retired (secondmate)
#   FM_TEARDOWN_MODE          delivery mode from the task record (may be empty)
#   FM_TEARDOWN_PR            recorded PR URL (may be empty)
#   FM_TEARDOWN_PROJECT       project clone path (may be empty)
#   FM_TEARDOWN_WORKTREE      the task's own copy, or empty when teardown does
#                             not own it (for example a reassigned pool slot);
#                             for a secondmate it is the home being removed
#   FM_TEARDOWN_DATA_DIR      <data>/<task-id>, which teardown keeps
#   FM_TEARDOWN_RECORD        the task record (state/<task-id>.meta), still in
#                             place; read it for other recorded fields, never
#                             write it
#
# The caller exports the FM_TEARDOWN_* values before calling `run`.
# docs/configuration.md "Teardown hooks" is the operator reference.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"

usage() {
  sed -n '4p' "${BASH_SOURCE[0]}" | sed 's/^# //' >&2
}

[ "${1:-}" = run ] && [ -n "${2:-}" ] || { usage; exit 2; }
ID=$2

FM_HOME="${FM_HOME:?FM_HOME must be set}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
HOOK_DIR="$CONFIG/teardown-hooks.d"
[ -d "$HOOK_DIR" ] || exit 0

TIMEOUT_SECS=${FM_TEARDOWN_HOOK_TIMEOUT_SECS:-120}
case "$TIMEOUT_SECS" in
  ''|*[!0-9]*|0)
    echo "warning: invalid FM_TEARDOWN_HOOK_TIMEOUT_SECS '$TIMEOUT_SECS'; using 120" >&2
    TIMEOUT_SECS=120
    ;;
esac

DATA_DIR=${FM_TEARDOWN_DATA_DIR:-}
LOG=/dev/null
if [ -n "$DATA_DIR" ] && mkdir -p "$DATA_DIR" 2>/dev/null && [ -w "$DATA_DIR" ]; then
  LOG="$DATA_DIR/teardown-hooks.log"
fi

hooks=()
while IFS= read -r hook; do
  hooks+=("$hook")
done < <(LC_ALL=C find "$HOOK_DIR" -mindepth 1 -maxdepth 1 ! -name '.*' -print 2>/dev/null | LC_ALL=C sort)

for hook in ${hooks[@]+"${hooks[@]}"}; do
  name=${hook##*/}
  if [ ! -f "$hook" ] || [ ! -x "$hook" ]; then
    continue
  fi
  printf '== %s %s task=%s outcome=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$name" "$ID" \
    "${FM_TEARDOWN_OUTCOME:-}" >> "$LOG" 2>/dev/null || LOG=/dev/null
  rc=0
  (
    cd "$FM_HOME" || exit 1
    export FM_HOME FM_TEARDOWN_TASK_ID="$ID"
    export FM_TEARDOWN_KIND="${FM_TEARDOWN_KIND:-}" FM_TEARDOWN_OUTCOME="${FM_TEARDOWN_OUTCOME:-}"
    export FM_TEARDOWN_MODE="${FM_TEARDOWN_MODE:-}" FM_TEARDOWN_PR="${FM_TEARDOWN_PR:-}"
    export FM_TEARDOWN_PROJECT="${FM_TEARDOWN_PROJECT:-}" FM_TEARDOWN_WORKTREE="${FM_TEARDOWN_WORKTREE:-}"
    export FM_TEARDOWN_DATA_DIR="$DATA_DIR" FM_TEARDOWN_RECORD="${FM_TEARDOWN_RECORD:-}"
    fm_run_timed "$TIMEOUT_SECS" "$hook" < /dev/null >> "$LOG" 2>&1
  ) || rc=$?
  if [ "$rc" -eq 0 ]; then
    continue
  fi
  if fm_timed_out "$rc"; then
    echo "warning: teardown hook $name for $ID hit its ${TIMEOUT_SECS}s bound; cleanup continues" >&2
  else
    echo "warning: teardown hook $name for $ID exited $rc; cleanup continues" >&2
  fi
  [ "$LOG" = /dev/null ] || echo "  hook output: $LOG" >&2
done
exit 0
