#!/usr/bin/env bash
# Spawn behavior for a forge=external project, whose review tool uploads its own
# snapshot so a worker never pushes a task branch (docs/external-review-forge.md).
# These drive the real spawn path with a fake terminal: every configured
# protection is validated before any endpoint exists, the per-task push guard
# is installed even when the home keeps AI trailers, and the task record carries
# what bin/fm-dod-lib.sh's ready-report gate reads. A ship on an Amazon gitfarm
# package, or on the crux-cr delivery target, gets the same guard whatever its
# registered forge, because `cr` uploads its own snapshot too.
set -u
unset GIT_SSH GIT_SSH_COMMAND

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TMP_ROOT=$(fm_test_tmproot fm-spawn-external-review)

# make_case <name> <id> [registry-tokens]: a home whose registry binds the
# project forge=external, a project with a bare origin, a pooled worktree, the
# review tool adapter, and a forge=external direct-PR brief. Sets CASE_DIR,
# HOME_DIR, PROJECT_DIR, POOL_DIR, ORIGIN_DIR, FAKEBIN_DIR.
make_case() {
  local name=$1 id=$2 tokens=${3:-direct-PR forge=external}
  CASE_DIR="$TMP_ROOT/$name"
  HOME_DIR="$CASE_DIR/home"
  PROJECT_DIR="$CASE_DIR/project"
  ORIGIN_DIR="$CASE_DIR/origin.git"
  POOL_DIR="$CASE_DIR/pool"
  FAKEBIN_DIR=$(make_spawn_fakebin "$CASE_DIR/fake")
  mkdir -p "$HOME_DIR/data/$id" "$HOME_DIR/projects" "$HOME_DIR/state" "$HOME_DIR/config"
  printf 'codex\n' > "$HOME_DIR/config/crew-harness"
  # shellcheck disable=SC2016 # Backticks are literal adapter text.
  printf '%s\n' 'Run `review-tool upload --draft`.' > "$HOME_DIR/config/external-review.md"
  printf -- '- project [%s] - fixture (added 2026-01-01)\n' "$tokens" > "$HOME_DIR/data/projects.md"
  touch "$HOME_DIR/state/.last-watcher-beat"
  git init --quiet -b main "$PROJECT_DIR"
  printf 'base\n' > "$PROJECT_DIR/README.md"
  git -C "$PROJECT_DIR" add README.md
  git -C "$PROJECT_DIR" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm initial
  git clone --quiet --bare "$PROJECT_DIR" "$ORIGIN_DIR"
  git -C "$PROJECT_DIR" remote add origin "file://$ORIGIN_DIR"
  git -C "$PROJECT_DIR" fetch --quiet origin
  git -C "$PROJECT_DIR" worktree add --quiet --detach "$POOL_DIR" "$(git -C "$PROJECT_DIR" rev-parse HEAD)"
  cat > "$HOME_DIR/data/$id/brief.md" <<EOF
# Task
## Captain's intent
Ship a change through the review tool.

## Firstmate spec
Exercise the external review spawn path.

# Definition of done
Delivery contract: mode=direct-PR forge=external
Ship branch: fm/$id
EOF
}

run_spawn() {  # <id> <args...>
  local id=$1
  shift
  fm_test_run_spawn "$HOME_DIR" "$POOL_DIR" "$FAKEBIN_DIR" "$id" "$PROJECT_DIR" "$@"
}

refused_before_launch() {  # <id> <label> <needle> <out> <status>
  [ "$5" -ne 0 ] || fail "$2 launched"$'\n'"$4"
  assert_contains "$4" "$3" "$2 was refused without its reason"
  [ ! -e "$HOME_DIR/state/$1.meta" ] || fail "$2 still published a task record"
}

test_spawn_refusals_before_launch() {
  local id out status
  id=ext-yolo-r1
  make_case yolo "$id"
  out=$(run_spawn "$id" --mode direct-PR --yolo on); status=$?
  refused_before_launch "$id" "a --yolo on spawn on forge=external" "--yolo on is refused" "$out" "$status"

  id=ext-noadapter-r1
  make_case noadapter "$id"
  rm -f "$HOME_DIR/config/external-review.md"
  out=$(run_spawn "$id" --mode direct-PR --yolo off); status=$?
  refused_before_launch "$id" "a spawn with no review tool adapter" "external-review.md" "$out" "$status"

  id=ext-nobackup-r1
  make_case nobackup "$id"
  printf 'backup\n' > "$HOME_DIR/config/external-review-backup"
  out=$(run_spawn "$id" --mode direct-PR --yolo off); status=$?
  refused_before_launch "$id" "a spawn naming an absent backup remote" "does not have" "$out" "$status"

  id=ext-alias-r1
  make_case alias "$id"
  printf 'backup\n' > "$HOME_DIR/config/external-review-backup"
  git -C "$PROJECT_DIR" remote add backup "file://$ORIGIN_DIR/"
  out=$(run_spawn "$id" --mode direct-PR --yolo off); status=$?
  refused_before_launch "$id" "a backup remote aliasing origin" "points at the project's shared origin" "$out" "$status"

  id=ext-prefix-r1
  make_case prefix "$id"
  printf 'backup\nprefix=fm/copies/\n' > "$HOME_DIR/config/external-review-backup"
  git init --quiet --bare "$CASE_DIR/backup.git"
  git -C "$PROJECT_DIR" remote add backup "file://$CASE_DIR/backup.git"
  out=$(run_spawn "$id" --mode direct-PR --yolo off); status=$?
  refused_before_launch "$id" "a backup prefix inside the task prefix" "starts with the task branch prefix" "$out" "$status"

  id=ext-mismatch-r1
  make_case mismatch "$id"
  sed -i.bak 's/^Delivery contract: mode=direct-PR forge=external$/Delivery contract: mode=direct-PR/' "$HOME_DIR/data/$id/brief.md"
  out=$(run_spawn "$id" --mode direct-PR --yolo off); status=$?
  refused_before_launch "$id" "a brief without forge=external" "forge mismatch" "$out" "$status"
  pass "forge=external spawn: yolo, a missing adapter, an absent or aliasing backup, an overlapping prefix, and a forge mismatch all refuse before launch"
}

test_spawn_installs_the_guard_and_records_the_task() {
  local id out status meta hooks
  id=ext-launch-r1
  make_case launch "$id"
  : > "$HOME_DIR/config/keep-ai-trailers"
  printf 'backup\n' > "$HOME_DIR/config/external-review-backup"
  git init --quiet --bare "$CASE_DIR/backup.git"
  git -C "$PROJECT_DIR" remote add backup "file://$CASE_DIR/backup.git"
  out=$(run_spawn "$id" --mode direct-PR --yolo off); status=$?
  expect_code 0 "$status" "a forge=external direct-PR spawn should launch"$'\n'"$out"
  meta="$HOME_DIR/state/$id.meta"
  assert_grep 'forge=external' "$meta" "the spawn did not record forge=external"
  assert_grep 'backup_remote=backup' "$meta" "the spawn did not record the backup remote"
  assert_grep 'backup_prefix=backup/' "$meta" "the spawn did not record the backup prefix"
  hooks=$(cd "$HOME_DIR/state" && pwd -P)/$id.git-hooks
  [ -x "$hooks/pre-push" ] || fail "keep-ai-trailers skipped the push guard hooks"
  out=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=$hooks \
    git -C "$POOL_DIR" push origin "HEAD:refs/heads/fm/$id" 2>&1) && fail "the installed guard let the task branch reach origin"
  assert_contains "$out" "fm-git-push-guard: refused:" "the task-branch push was not refused by the guard"
  git -C "$ORIGIN_DIR" rev-parse --verify --quiet "refs/heads/fm/$id" >/dev/null \
    && fail "the task branch reached the shared origin"
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=$hooks \
    git -C "$POOL_DIR" push --quiet backup "HEAD:refs/heads/backup/$id" \
    || fail "the installed guard refused the durable copy"
  pass "forge=external spawn: installs the push guard even under keep-ai-trailers and records forge and backup in the task record"
}

# make_gitfarm_case <name> <id> <origin-url> [delivery-target]: a home whose
# registry binds the project plain direct-PR, a project whose origin is
# <origin-url> served by a fake gitfarm ssh, a pooled worktree, and a direct-PR
# brief with an optional "Delivery target:" line. Sets the make_case globals
# plus FARM_DIR.
make_gitfarm_case() {
  local name=$1 id=$2 url=$3 target=${4:-}
  make_case "$name" "$id" direct-PR
  rm -f "$HOME_DIR/config/external-review.md"
  FARM_DIR="$CASE_DIR/farm"
  fm_test_fake_gitfarm_ssh "$FAKEBIN_DIR" "$FARM_DIR"
  case "$url" in
    ssh://*)
      mv "$ORIGIN_DIR" "$FARM_DIR/_pkg_Fixture"
      ORIGIN_DIR="$FARM_DIR/_pkg_Fixture"
      ;;
  esac
  git -C "$PROJECT_DIR" remote set-url origin "$url"
  {
    printf '# Task\n## Captain'"'"'s intent\nShip a change through a code review.\n\n'
    printf '## Firstmate spec\nExercise the gitfarm push guard.\n\n'
    [ -z "$target" ] || printf 'Delivery target: %s\n\n' "$target"
    printf '# Definition of done\nDelivery contract: mode=direct-PR\nShip branch: fm/%s\n' "$id"
  } > "$HOME_DIR/data/$id/brief.md"
}

guarded_push() {  # <hooks-dir> <git push args...>
  local hooks=$1
  shift
  PATH="$FAKEBIN_DIR:$PATH" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=$hooks \
    git -C "$POOL_DIR" push "$@" 2>&1
}

test_gitfarm_spawn_installs_the_guard() {
  local id out status meta hooks
  id=gf-launch-r1
  make_gitfarm_case gitfarm "$id" ssh://git.amazon.com:2222/pkg/Fixture
  printf 'backup\nprefix=backup/alias/\n' > "$HOME_DIR/config/external-review-backup"
  git init --quiet --bare "$FARM_DIR/_pkg_Fixture_backup_alias"
  git -C "$PROJECT_DIR" remote add backup ssh://git.amazon.com:2222/pkg/Fixture/backup/alias
  out=$(run_spawn "$id" --mode direct-PR --yolo off); status=$?
  expect_code 0 "$status" "a direct-PR spawn on a gitfarm package should launch"$'\n'"$out"
  meta="$HOME_DIR/state/$id.meta"
  assert_no_grep 'forge=external' "$meta" "a gitfarm spawn recorded forge=external"
  assert_no_grep 'backup_remote=' "$meta" "a gitfarm spawn armed the external review ready gate"
  hooks=$(cd "$HOME_DIR/state" && pwd -P)/$id.git-hooks
  [ -x "$hooks/pre-push" ] || fail "a gitfarm spawn installed no pre-push guard"
  out=$(guarded_push "$hooks" origin "HEAD:refs/heads/fm/$id") && fail "the guard let the task branch reach the gitfarm origin"
  assert_contains "$out" "fm-git-push-guard: refused:" "the gitfarm origin push was not refused by the guard"
  git -C "$ORIGIN_DIR" rev-parse --verify --quiet "refs/heads/fm/$id" >/dev/null \
    && fail "the task branch reached the gitfarm origin"
  out=$(guarded_push "$hooks" backup "HEAD:refs/heads/backup/alias/$id") \
    || fail "the guard refused the backup/alias/ copy: $out"
  git -C "$FARM_DIR/_pkg_Fixture_backup_alias" rev-parse --verify --quiet "refs/heads/backup/alias/$id" >/dev/null \
    || fail "the backup/alias/ copy did not land on the personal fork"
  pass "gitfarm spawn: installs the push guard, refuses origin, and allows the backup/alias/ copy"
}

test_crux_cr_target_spawn_installs_the_guard() {
  local id out status hooks
  id=gf-crux-r1
  make_gitfarm_case crux "$id" "file://$TMP_ROOT/crux/origin.git" crux-cr
  out=$(run_spawn "$id" --mode direct-PR --yolo off); status=$?
  expect_code 0 "$status" "a crux-cr spawn should launch"$'\n'"$out"
  hooks=$(cd "$HOME_DIR/state" && pwd -P)/$id.git-hooks
  [ -e "$HOME_DIR/state/$id.push-guard" ] || fail "a crux-cr spawn wrote no push guard record"
  out=$(guarded_push "$hooks" origin "HEAD:refs/heads/fm/$id") && fail "the guard let a crux-cr task branch reach origin"
  assert_contains "$out" "fm-git-push-guard: refused:" "the crux-cr origin push was not refused by the guard"
  pass "crux-cr spawn: the brief's delivery target installs the push guard"
}

test_forge_spawn_keeps_no_guard() {
  local id out status
  id=gf-forge-r1
  make_gitfarm_case forge "$id" "file://$TMP_ROOT/forge/origin.git"
  out=$(run_spawn "$id" --mode direct-PR --yolo off); status=$?
  expect_code 0 "$status" "a plain forge spawn should launch"$'\n'"$out"
  [ ! -e "$HOME_DIR/state/$id.push-guard" ] || fail "a forge project outside gitfarm got a push guard"
  pass "forge spawn: a project outside gitfarm and crux-cr gets no push guard"
}

test_spawn_refusals_before_launch
test_spawn_installs_the_guard_and_records_the_task
test_gitfarm_spawn_installs_the_guard
test_crux_cr_target_spawn_installs_the_guard
test_forge_spawn_keeps_no_guard

echo "# all fm-spawn-external-review tests passed"
