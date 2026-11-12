#!/usr/bin/env bash
# tests/fm-classify-open-decisions-memo.test.sh - the memoized whole-file
# open-decisions fold (bin/fm-classify-lib.sh, FM_OPEN_DECISIONS_MEMO_DIR).
# Every case compares the memoized status_open_decisions against the plain
# whole-file fold over the same log, and uses the memo's read probe to prove a
# warm memo folds only new bytes. The invalidation cases rewrite, truncate, or
# reinterpret a log behind a warm memo, or corrupt the memo, and require the
# plain answer.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=bin/fm-classify-lib.sh
. "$ROOT/bin/fm-classify-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-classify-open-decisions-memo-tests)

plain_fold() {  # <status-file> [<kind>]
  (
    unset FM_OPEN_DECISIONS_MEMO_DIR
    status_open_decisions "$@"
  )
}

# Small pieces and no size floor, so tiny fixtures cross several checkpoints.
memo_fold() {  # <memo-dir> <probe> <status-file> [<kind>]
  local memo=$1 probe=$2
  shift 2
  (
    export FM_OPEN_DECISIONS_MEMO_DIR=$memo FM_OPEN_DECISIONS_MEMO_PROBE=$probe
    export FM_OPEN_DECISIONS_MEMO_MIN_BYTES=0 FM_OPEN_DECISIONS_MEMO_PIECE_LINES=2
    status_open_decisions "$@"
  )
}

last_probe_bytes() {  # <probe> <status-file>
  grep -F "$(printf '%s\t' "$2")" "$1" 2>/dev/null | tail -1 | cut -f2
}

assert_same_fold() {  # <memo-dir> <probe> <status-file> <msg>
  local expected actual
  expected=$(plain_fold "$3")
  actual=$(memo_fold "$1" "$2" "$3")
  assert_equals "$expected" "$actual" "$4"
}

file_bytes() {  # <file>
  LC_ALL=C wc -c < "$1" | tr -d '[:space:]'
}

# Filler past the 4096-byte memo key, so later rewrites keep the same key and
# only the recorded prefix hash can catch them.
write_filler() {  # <file> <count>
  local i=0
  while [ "$i" -lt "$2" ]; do
    printf 'working: routine progress line %04d that never moves a decision\n' "$i" >> "$1"
    i=$((i + 1))
  done
}

test_memo_matches_whole_file_fold_as_the_log_grows() {
  local dir memo probe kind status before
  dir="$TMP_ROOT/grow"; memo="$dir/memo"; probe="$dir/probe"
  mkdir -p "$dir"
  for kind in ship secondmate; do
    status="$dir/$kind.status"
    printf 'kind=%s\n' "$kind" > "$dir/$kind.meta"
    : > "$status"
    write_filler "$status" 80
    printf 'needs-decision [key=api]: REST or RPC\nworking: still going\n' >> "$status"
    assert_same_fold "$memo" "$probe" "$status" "$kind: first fold differs from the whole-file fold"
    before=$(file_bytes "$status")
    printf 'blocked [key=creds]: need a login\nneeds-decision: pick a name\n' >> "$status"
    assert_same_fold "$memo" "$probe" "$status" "$kind: appended opens differ"
    assert_equals "$(( $(file_bytes "$status") - before ))" "$(last_probe_bytes "$probe" "$status")" \
      "$kind: a warm memo must fold only the appended bytes"
    memo_fold "$memo" "$probe" "$status" >/dev/null
    assert_equals 0 "$(last_probe_bytes "$probe" "$status")" "$kind: an unchanged log must fold nothing"
    printf 'resolved [key=api]: RPC\ndone: shipped the first slice\n' >> "$status"
    assert_same_fold "$memo" "$probe" "$status" "$kind: a resolve and a done line differ"
    printf 'captain-held [key=creds]: moved to the backlog\nneeds-decision [key=late]: half' >> "$status"
    assert_same_fold "$memo" "$probe" "$status" "$kind: a trailing partial line differs"
    printf ' a question\nresolved: named it\n' >> "$status"
    assert_same_fold "$memo" "$probe" "$status" "$kind: completing the partial line differs"
  done
  pass "the memoized fold matches the whole-file fold while a log grows"
}

test_memo_is_found_from_a_copy_at_another_path() {
  local dir memo probe status copy
  dir="$TMP_ROOT/copy"; memo="$dir/memo"; probe="$dir/probe"
  mkdir -p "$dir/live" "$dir/captured"
  status="$dir/live/task.status"
  : > "$status"
  write_filler "$status" 80
  printf 'needs-decision [key=api]: REST or RPC\nblocked: no access\nworking: on it\n' >> "$status"
  memo_fold "$memo" "$probe" "$status" >/dev/null
  copy="$dir/captured/task.status"
  cp -p "$status" "$copy"
  assert_same_fold "$memo" "$probe" "$copy" "a captured copy folds differently"
  assert_equals 0 "$(last_probe_bytes "$probe" "$copy")" "a captured copy must reuse the live log's memo"
  pass "a captured copy of a log reuses the live log's memo"
}

test_rewritten_or_truncated_prefix_refolds_from_the_start() {
  local dir memo probe status size
  dir="$TMP_ROOT/rewrite"; memo="$dir/memo"; probe="$dir/probe"
  mkdir -p "$dir"
  status="$dir/task.status"
  : > "$status"
  write_filler "$status" 80
  printf 'needs-decision [key=aaa]: first question\nresolved [key=aaa]: answered\n' >> "$status"
  printf 'blocked [key=bbb]: waiting\n' >> "$status"
  assert_same_fold "$memo" "$probe" "$status" "the large log folds differently"
  # Same size, same first 4096 bytes, but the resolve becomes an open.
  LC_ALL=C sed 's/^resolved \[key=aaa\]: answered$/blocked  [key=aaa]: answered/' "$status" > "$status.new"
  mv "$status.new" "$status"
  assert_contains "$(plain_fold "$status")" $'aaa\tblocked' "the fixture rewrite did not reopen the decision"
  assert_same_fold "$memo" "$probe" "$status" "a same-size rewrite under the memo was not detected"
  size=$(file_bytes "$status")
  assert_equals "$size" "$(last_probe_bytes "$probe" "$status")" "a rewritten prefix must refold the whole log"
  # Truncate below the memo's offset.
  head -n 81 "$status" > "$status.new"
  mv "$status.new" "$status"
  assert_same_fold "$memo" "$probe" "$status" "a truncated log was not refolded"
  pass "a rewritten or truncated prefix behind a warm memo refolds from byte 0"
}

test_fold_parameters_invalidate_the_memo() {
  local dir memo probe status expected actual
  dir="$TMP_ROOT/params"; memo="$dir/memo"; probe="$dir/probe"
  mkdir -p "$dir"
  status="$dir/task.status"
  printf 'blocked [key=access]: waiting\ndone: report saved\nsettled [key=access]: granted\n' > "$status"
  printf 'kind=secondmate\n' > "$dir/task.meta"
  assert_same_fold "$memo" "$probe" "$status" "the secondmate fold differs"
  printf 'kind=scout\n' > "$dir/task.meta"
  assert_same_fold "$memo" "$probe" "$status" "a kind change did not invalidate the memo"
  assert_equals '' "$(memo_fold "$memo" "$probe" "$status")" "a scout done line must close the decision"
  printf 'kind=secondmate\n' > "$dir/task.meta"
  expected=$(FM_CLASSIFY_RESOLVE_VERB=settled plain_fold "$status")
  actual=$(FM_CLASSIFY_RESOLVE_VERB=settled memo_fold "$memo" "$probe" "$status")
  assert_equals '' "$expected" "the fixture's custom resolve verb did not close the decision"
  assert_equals "$expected" "$actual" "a resolve-verb override did not invalidate the memo"
  assert_contains "$(memo_fold "$memo" "$probe" "$status")" $'access\tblocked' \
    "dropping the override must reopen the decision"
  pass "a kind or fold-verb change invalidates the memo"
}

test_unusable_memo_falls_back_to_the_plain_fold() {
  local dir memo probe status m expected
  dir="$TMP_ROOT/unusable"; memo="$dir/memo"; probe="$dir/probe"
  mkdir -p "$dir"
  status="$dir/task.status"
  printf 'needs-decision [key=api]: REST or RPC\nblocked: no access\n' > "$status"
  expected=$(plain_fold "$status")
  memo_fold "$memo" "$probe" "$status" >/dev/null
  for m in "$memo"/*.memo; do
    printf 'params=garbage\noffset=x\n' > "$m"
  done
  assert_equals "$expected" "$(memo_fold "$memo" "$probe" "$status")" "a corrupt memo changed the answer"
  : > "$dir/not-a-dir"
  assert_equals "$expected" "$(memo_fold "$dir/not-a-dir" "$probe" "$status")" "an unusable memo directory changed the answer"
  assert_equals "$expected" "$(cd "$dir" && memo_fold relative/memo "$probe" "$status")" \
    "a relative memo directory changed the answer"
  [ ! -e "$dir/relative" ] || fail "a relative memo directory was created"
  pass "a corrupt or unusable memo falls back to the plain fold"
}

test_logs_below_the_size_floor_skip_the_memo() {
  local dir status expected
  dir="$TMP_ROOT/floor"
  mkdir -p "$dir"
  status="$dir/task.status"
  printf 'needs-decision [key=api]: REST or RPC\n' > "$status"
  expected=$(plain_fold "$status")
  assert_equals "$expected" "$(FM_OPEN_DECISIONS_MEMO_DIR="$dir/memo" status_open_decisions "$status")" \
    "a small log folded differently with the memo enabled"
  [ ! -e "$dir/memo" ] || [ -z "$(ls -A "$dir/memo")" ] || fail "a log below the size floor wrote a memo"
  pass "a log below the size floor folds without a memo"
}

fm_test_run \
  test_memo_matches_whole_file_fold_as_the_log_grows \
  test_memo_is_found_from_a_copy_at_another_path \
  test_rewritten_or_truncated_prefix_refolds_from_the_start \
  test_fold_parameters_invalidate_the_memo \
  test_unusable_memo_falls_back_to_the_plain_fold \
  test_logs_below_the_size_floor_skip_the_memo
