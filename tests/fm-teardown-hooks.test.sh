#!/usr/bin/env bash
# Behavior tests for bin/fm-teardown-hooks.sh (the opt-in teardown hook runner)
# and the docs/examples/teardown-hooks.d/10-disk-cleanup example hook. The
# runner is driven through its `run` command; the example hook is run directly
# with the FM_TEARDOWN_* environment teardown gives it, against real git clones.
# tests/fm-teardown.test.sh covers the call site inside a full teardown.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_git_identity
TMP_ROOT=$(fm_test_tmproot fm-teardown-hooks)
HOOKS="$ROOT/bin/fm-teardown-hooks.sh"
DISK_HOOK="$ROOT/docs/examples/teardown-hooks.d/10-disk-cleanup"

run_hooks() {  # <home> <task-id> [env...]
  local home=$1 id=$2
  shift 2
  env FM_HOME="$home" FM_CONFIG_OVERRIDE="$home/config" FM_TEARDOWN_DATA_DIR="$home/data/$id" "$@" \
    "$HOOKS" run "$id"
}

test_runner_without_hooks_is_a_silent_noop() {
  local home=$TMP_ROOT/noop out rc=0
  mkdir -p "$home/config"
  out=$(run_hooks "$home" t1 2>&1) || rc=$?
  expect_code 0 "$rc" "absent hook dir"
  assert_equals "" "$out" "absent hook dir printed output"
  assert_absent "$home/data/t1" "absent hook dir created task data"
  pass "an absent hook directory is a silent no-op"
}

test_runner_bounds_a_hung_hook_and_continues() {
  local home=$TMP_ROOT/timeout err rc=0
  mkdir -p "$home/config/teardown-hooks.d"
  printf '#!/bin/sh\nsleep 30\n' > "$home/config/teardown-hooks.d/10-hang"
  printf '#!/bin/sh\necho second ran\n' > "$home/config/teardown-hooks.d/20-next"
  chmod +x "$home/config/teardown-hooks.d/10-hang" "$home/config/teardown-hooks.d/20-next"
  err=$(run_hooks "$home" t2 FM_TEARDOWN_HOOK_TIMEOUT_SECS=1 2>&1 >/dev/null) || rc=$?
  expect_code 0 "$rc" "hung hook"
  assert_contains "$err" "teardown hook 10-hang for t2 hit its 1s bound; cleanup continues" "hung hook not reported"
  assert_grep "second ran" "$home/data/t2/teardown-hooks.log" "the next hook did not run"
  pass "a hung hook is bounded, reported, and the next hook still runs"
}

test_runner_refuses_bad_arguments() {
  local rc=0
  FM_HOME=$TMP_ROOT "$HOOKS" bogus >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "bad arguments"
  pass "the runner refuses an unknown command"
}

# --- 10-disk-cleanup ---------------------------------------------------------

# make_upstream <dir>: a bare origin with one commit on main.
make_upstream() {
  local dir=$1
  fm_git_init_commit "$dir/seed"
  git clone -q --bare "$dir/seed" "$dir/origin.git"
  git -C "$dir/origin.git" symbolic-ref HEAD refs/heads/main
}

# clone_into <origin> <dest>: a clone with origin/HEAD set.
clone_into() {
  git clone -q "$1" "$2"
  git -C "$2" remote set-head origin main >/dev/null 2>&1 || true
}

commit_file() {  # <repo> <file> <content>
  printf '%s\n' "$3" > "$1/$2"
  git -C "$1" add -- "$2"
  git -C "$1" commit -qm "add $2"
}

run_disk_hook() {  # <data-dir> [worktree] [env...]
  local data=$1 wt=${2:-}
  shift
  [ "$#" -eq 0 ] || shift
  env FM_TEARDOWN_KIND=ship FM_TEARDOWN_OUTCOME=landed FM_TEARDOWN_DATA_DIR="$data" \
    FM_TEARDOWN_WORKTREE="$wt" DISK_CLEANUP_FETCH=0 "$@" "$DISK_HOOK"
}

test_disk_hook_removes_ignored_build_output_and_spares_records() {
  local base=$TMP_ROOT/build-output data wt out
  data=$base/data/task
  wt=$base/wt
  mkdir -p "$data/build/x" "$data/node_modules/y" "$data/App.app" "$data/screenshots/build" \
    "$data/retrace-captures/DerivedData" "$data/logs"
  ln -s /nonexistent "$data/bazel-out"
  printf 'report\n' > "$data/report.md"
  printf 'brief\n' > "$data/brief.md"
  printf 'log\n' > "$data/status.log"
  printf 'shot\n' > "$data/screenshots/build/a.png"
  fm_git_init_commit "$wt"
  printf 'build/\n.gradle/\nDerivedData/\n' > "$wt/.gitignore"
  mkdir -p "$wt/tracked-build"
  printf 'keep\n' > "$wt/tracked-build/file"
  git -C "$wt" add .gitignore tracked-build
  git -C "$wt" commit -qm ignore
  mkdir -p "$wt/build/out" "$wt/.gradle" "$wt/sub/node_modules"
  mkdir -p "$wt/DerivedData/Build/screenshots"

  out=$(run_disk_hook "$data" "$wt")

  assert_absent "$data/build" "data build dir survived"
  assert_absent "$data/node_modules" "data node_modules survived"
  assert_absent "$data/App.app" "app build artifact survived"
  assert_absent "$data/bazel-out" "bazel symlink survived"
  assert_present "$data/report.md" "report removed"
  assert_present "$data/brief.md" "brief removed"
  assert_present "$data/status.log" "log removed"
  assert_present "$data/logs" "logs dir removed"
  assert_present "$data/screenshots/build/a.png" "screenshot removed"
  assert_present "$data/retrace-captures/DerivedData" "Retrace capture removed"
  assert_absent "$wt/build" "ignored worktree build dir survived"
  assert_absent "$wt/.gradle" "ignored .gradle survived"
  assert_present "$wt/sub/node_modules" "unignored node_modules in the worktree was removed"
  assert_present "$wt/DerivedData" "a build dir holding screenshots was removed"
  assert_present "$wt/tracked-build/file" "tracked file removed"
  assert_contains "$out" "keeping $wt/DerivedData: it holds a screenshot or Retrace capture" "screenshot keep not reported"
  pass "ignored build output goes; reports, briefs, logs, screenshots, captures and tracked files stay"
}

test_disk_hook_removes_only_landed_clean_clones() {
  local base=$TMP_ROOT/clones data out squash
  base=$(mkdir -p "$base" && cd "$base" && pwd -P)
  data=$base/data/task
  make_upstream "$base"
  mkdir -p "$data"

  # Nothing local: landed.
  clone_into "$base/origin.git" "$data/plain"
  # Local commit cherry-picked upstream: landed by patch id.
  clone_into "$base/origin.git" "$data/picked"
  commit_file "$data/picked" a.txt one
  clone_into "$base/origin.git" "$base/up"
  commit_file "$base/up" upstream.txt moved-on
  git -C "$base/up" fetch -q "$data/picked" HEAD
  git -C "$base/up" cherry-pick FETCH_HEAD >/dev/null
  # Two local commits squashed upstream: landed by combined patch id.
  clone_into "$base/origin.git" "$data/squashed"
  commit_file "$data/squashed" s1.txt one
  commit_file "$data/squashed" s2.txt two
  squash=$(git -C "$data/squashed" rev-parse HEAD)
  git -C "$base/up" fetch -q "$data/squashed" "$squash"
  git -C "$base/up" merge -q --squash FETCH_HEAD >/dev/null 2>&1
  git -C "$base/up" commit -qm "squash s1 s2"
  git -C "$base/up" push -q origin HEAD:main
  # Unlanded commit, a stash, a dirty file, and an ignored non-build file all keep.
  clone_into "$base/origin.git" "$data/unlanded"
  commit_file "$data/unlanded" u.txt never
  clone_into "$base/origin.git" "$data/stashed"
  printf 'x\n' >> "$data/stashed/README.md"
  git -C "$data/stashed" stash -q
  clone_into "$base/origin.git" "$data/dirty"
  printf 'x\n' > "$data/dirty/new.txt"
  clone_into "$base/origin.git" "$data/notes"
  printf 'notes.txt\n' > "$data/notes/.git/info/exclude"
  printf 'mine\n' > "$data/notes/notes.txt"
  # A clone named like build output keeps its unlanded work.
  clone_into "$base/origin.git" "$data/build"
  commit_file "$data/build" b.txt never
  for c in plain picked squashed unlanded stashed dirty notes build; do
    git -C "$data/$c" fetch -q origin
  done

  out=$(run_disk_hook "$data")

  assert_absent "$data/plain" "clone with nothing local survived"
  assert_absent "$data/picked" "cherry-picked clone survived"
  assert_absent "$data/squashed" "squash-landed clone survived"
  assert_present "$data/unlanded/u.txt" "clone with unlanded work was removed"
  assert_present "$data/stashed/.git" "clone with a stash was removed"
  assert_present "$data/dirty/new.txt" "dirty clone was removed"
  assert_present "$data/notes/notes.txt" "clone with ignored notes was removed"
  assert_present "$data/build/b.txt" "a build dir holding a kept clone was removed"
  assert_contains "$out" "keeping clone $data/unlanded: main has commits not landed" "unlanded keep not reported"
  assert_contains "$out" "keeping clone $data/stashed: has a stash" "stash keep not reported"
  pass "only clean clones whose work landed by content are removed"
}

test_disk_hook_removes_landed_workspace_copies_whole() {
  local base=$TMP_ROOT/workspace data
  base=$(mkdir -p "$base" && cd "$base" && pwd -P)
  data=$base/data/task
  make_upstream "$base"
  mkdir -p "$data/ws-landed/src" "$data/ws-kept/src"
  : > "$data/ws-landed/packageInfo"
  : > "$data/ws-kept/packageInfo"
  clone_into "$base/origin.git" "$data/ws-landed/src/Pkg"
  clone_into "$base/origin.git" "$data/ws-kept/src/Pkg"
  commit_file "$data/ws-kept/src/Pkg" k.txt never
  run_disk_hook "$data" >/dev/null
  assert_absent "$data/ws-landed" "landed workspace survived"
  assert_present "$data/ws-kept/src/Pkg/k.txt" "workspace with unlanded work was removed"
  assert_present "$data/ws-kept/packageInfo" "kept workspace lost its metadata"
  pass "a workspace copy goes whole only when every clone in it landed"
}

test_disk_hook_dry_run_deletes_nothing() {
  local data=$TMP_ROOT/dry/data/task out
  mkdir -p "$data/build"
  out=$(run_disk_hook "$data" "" DISK_CLEANUP_DRY_RUN=1)
  assert_present "$data/build" "dry run deleted"
  assert_contains "$out" "would remove $(cd "$data" && pwd -P)/build" "dry run did not report"
  pass "a dry run reports and deletes nothing"
}

fm_test_run \
  test_runner_without_hooks_is_a_silent_noop \
  test_runner_bounds_a_hung_hook_and_continues \
  test_runner_refuses_bad_arguments \
  test_disk_hook_removes_ignored_build_output_and_spares_records \
  test_disk_hook_removes_only_landed_clean_clones \
  test_disk_hook_removes_landed_workspace_copies_whole \
  test_disk_hook_dry_run_deletes_nothing
