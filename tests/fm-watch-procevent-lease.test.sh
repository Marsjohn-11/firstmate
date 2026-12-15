#!/usr/bin/env bash
# tests/fm-watch-procevent-lease.test.sh - the watcher's liveness beacon keeps
# the process-event owner lease fresh.
#
# Every runner's guard stops its runner once the home's owner lease is older
# than FM_PROCEVENT_OWNER_LEASE_SECONDS, so the lease is how a live home tells
# its runners it is still there. A busy watcher cycle can spend longer than the
# lease before it reaches reconcile while its beats keep the beacon fresh; with
# the lease refreshed only by process-event commands it lapsed under a live
# watcher and every runner in the home stopped at once.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-watch-procevent-lease)
mkdir -p "$TMP_ROOT"
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
FM_ROOT_OVERRIDE="$(fm_test_tmproot fm-watch-procevent-lease-root)"
export FM_ROOT_OVERRIDE

HOME_DIR="$TMP_ROOT/home"
mkdir -p "$HOME_DIR/state" "$HOME_DIR/data" "$HOME_DIR/config"
export FM_STATE_OVERRIDE="$HOME_DIR/state"
export FM_HOME="$HOME_DIR"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-watch.sh"

lease_age() {  # <state>
  perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e '
    open my $in, "<", $ARGV[0] or exit 1;
    my $value = <$in>;
    defined($value) && $value =~ /\A([0-9]+(?:\.[0-9]+)?)\n?\z/ or exit 1;
    printf "%d\n", clock_gettime(CLOCK_MONOTONIC) - $1;
  ' "$1/procevent/.owner-lease" 2>/dev/null
}

# Write a lease that last refreshed <seconds> ago on the monotonic clock.
age_lease() {  # <state> <seconds>
  perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e \
    'printf "%.6f\n", clock_gettime(CLOCK_MONOTONIC) - $ARGV[0]' "$2" \
    > "$1/procevent/.owner-lease"
}

test_beat_refreshes_an_aging_lease() {
  local age
  STATE="$HOME_DIR/state"
  mkdir -p "$STATE/procevent"
  age_lease "$STATE" 500
  WATCHER_LEASE_AT=
  beat
  age=$(lease_age "$STATE") || fail "the lease is unreadable after a beat"
  [ "$age" -lt 5 ] || fail "a watcher beat left a ${age}s-old owner lease"
  pass "a watcher beat refreshes the process-event owner lease"
}

test_beat_rate_limits_the_refresh() {
  local age
  STATE="$HOME_DIR/state"
  age_lease "$STATE" 20
  # A refresh just happened, so the next beat inside 30s must not write again.
  WATCHER_LEASE_AT=$SECONDS
  beat
  age=$(lease_age "$STATE") || fail "the lease is unreadable after a beat"
  [ "$age" -ge 19 ] || fail "a beat inside the refresh interval rewrote the lease"
  pass "watcher beats refresh the lease at most once per interval"
}

test_beat_without_registry_creates_nothing() {
  local state="$TMP_ROOT/bare/state"
  mkdir -p "$state"
  STATE="$state"
  # shellcheck disable=SC2034 # Read by the sourced watcher's beat().
  WATCHER_LEASE_AT=
  beat
  [ ! -e "$state/procevent" ] || fail "a beat created process-event state in a home with none"
  pass "a beat in a home with no process-event state writes no lease"
}

test_beat_refreshes_an_aging_lease
test_beat_rate_limits_the_refresh
test_beat_without_registry_creates_nothing
printf 'ok - all watcher process-event lease tests passed\n'
