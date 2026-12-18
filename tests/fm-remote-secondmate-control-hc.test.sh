#!/usr/bin/env bash
# tests/fm-remote-secondmate-control-hc.test.sh - the host-local remote second
# mate control (bin/fm-remote-secondmate-control.sh) reading an endpoint that
# runs on the host's hc `default` session, against a fake hc.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }

TMP=$(fm_test_tmproot fm-remote-secondmate-control-hc)
HOME_DIR="$TMP/mate"
FB=$(fm_fakebin "$TMP/fake")
mkdir -p "$HOME_DIR/bin" "$HOME_DIR/state/parent-route" "$TMP/hc"
printf 'ios\n' > "$HOME_DIR/.fm-secondmate-home"
printf '# home\n' > "$HOME_DIR/AGENTS.md"
cat > "$FB/hc" <<SH
#!/usr/bin/env bash
D='$TMP/hc'
SH
cat >> "$FB/hc" <<'SH'
last=; for a in "$@"; do last=$a; done
case "${1:-}" in
  get) [ -f "$D/$last.json" ] || exit 3; cat "$D/$last.json" ;;
  send) printf '%s\n' "$*" >> "$D/send.log"; printf '{"started":true}\n' ;;
  read) printf '\n' ;;
  server) printf '{"core":{"id":"c0ffee"}}\n' ;;
  *) printf '{}\n' ;;
esac
SH
chmod +x "$FB/hc"
printf '{"address":"t1","state":"live","labels":{},"foreground":{"name":"codex","argv":["codex"],"cwd":"/x","pid":1}}\n' > "$TMP/hc/t1.json"

write_route() {  # <hc-session>
  fm_write_meta "$HOME_DIR/state/parent-route/ios.meta" \
    "window=$1:t1" "endpoint_task_id=ios" "worktree=$HOME_DIR" "project=$HOME_DIR" \
    "harness=codex" "kind=secondmate" "mode=secondmate" "yolo=off" "model=" "effort=" \
    "backend=hc" "hc_session=$1" "hc_terminal=t1" "home=$HOME_DIR" "projects="
}

# FM_HC_BIN pins the stub so an installed herdr-core never wins.
control() {  # <args...>
  env PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME="$HOME_DIR" "$ROOT/bin/fm-remote-secondmate-control.sh" "$@" 2>&1
}

test_hc_route_and_state_read_the_default_session() {
  local out
  write_route default
  out=$(control route ios) || fail "route of an hc endpoint should succeed: $out"
  assert_contains "$out" "backend=hc" "the route names the hc backend"
  assert_contains "$out" "target=default:t1" "the route names the hc terminal"
  assert_contains "$out" "hc_session=default" "the route names the hc session"
  assert_not_contains "$out" "herdr_session=" "an hc route carries no Herdr session"
  out=$(control state ios)
  assert_equals "$out" alive "a live agent in the hc terminal reads alive"
  pass "remote control: an hc endpoint on the default session routes and reads its state"
}

test_hc_route_outside_the_default_session_is_refused() {
  local out rc=0
  write_route private
  out=$(control route ios) || rc=$?
  [ "$rc" -ne 0 ] || fail "an hc endpoint outside the default session must be refused"
  assert_contains "$out" "expected 'default'" "the refusal names the expected session"
  out=$(control launch ios codex - - tmux) && fail "a launch on an unsupported backend must refuse"
  assert_contains "$out" "runs only on the herdr, rex, or hc backend" "the launch refusal names the supported backends"
  pass "remote control: an hc endpoint elsewhere, or an unsupported backend, is refused"
}

# The terminal carries the labels the host-local spawn gave it: its home tag is
# derived from the code root (FM_HOME=FM_ROOT at launch), not from the mate's
# own home that this control runs under, so the doorbell must ring under it.
test_hc_send_rings_the_doorbell_through_hc_send() {
  local tag out
  tag=$(FM_ROOT="$ROOT" FM_HOME="$ROOT" bash -c '. "$FM_ROOT/bin/fm-backend-hometag-lib.sh"; fm_backend_hometag')
  printf '{"address":"t1","state":"live","labels":{"firstmate.task":"fm-ios","firstmate.home":"%s"},"foreground":{"name":"codex","argv":["codex"],"cwd":"/x","pid":1}}\n' \
    "$tag" > "$TMP/hc/t1.json"
  rm -f "$TMP/hc/send.log"
  write_route default
  out=$(control send ios "hello mate") || fail "a remote hc send should succeed: $out"
  assert_not_contains "$out" "doorbell did not reach" "the hc doorbell is not reported as unreached"
  [ -s "$TMP/hc/send.log" ] || fail "the doorbell must be typed with hc send"
  assert_contains "$(cat "$TMP/hc/send.log")" "t1" "hc send names the mate's terminal"
  pass "remote control: a steer to an hc-backed mate rings its terminal with hc send"
}

fm_test_run \
  test_hc_route_and_state_read_the_default_session \
  test_hc_route_outside_the_default_session_is_refused \
  test_hc_send_rings_the_doorbell_through_hc_send
