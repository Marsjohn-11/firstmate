Mode: Claude background-task supervision (T3 Code-hosted session).

This Claude session runs inside T3 Code, which ends an idle Claude session about two minutes after a turn unless Claude has a running background task, and kills every process that session started.
A Stop-hook arm would die between turns with no wake, so `bin/fm-claude-stop-autoarm.sh` stays inert here and you own the arm as a Claude background task; a running background task also keeps T3 Code from ending the session.

When this session owns supervision and away mode is not active:
1. Drain first with `bin/fm-wake-drain.sh`.
   After handling all emitted wakes and reconciling open decisions and unread status lines, run the exact `--ack-through` command printed as `WAKE_ACK_REQUIRED`; until then the work remains durable for idempotent re-handling after interruption.
2. Source `__FM_X_MODE_ENV__` first when Relay is active.
3. First cycle: arm with the Bash tool and `run_in_background: true`, as its own call:

   `[ -f __FM_X_MODE_ENV_SH__ ] && . __FM_X_MODE_ENV_SH__; exec __FM_BACKGROUND_ARM__`

4. Trust only the arm's one-line status.
5. `watcher: started ...` or `watcher: attached ...` means a live cycle exists.
   On attach, the background task follows verified identity-matched successors instead of exiting when the first cycle ends.
6. Failure or missing cycle only: `watcher: FAILED ...` means supervision is down; fix and re-arm.
7. After a successful start or attach status, end the turn.
   The background arm remains the live wait until it returns an actionable wake or failure.
8. Waiting is silent.
9. Never use shell `&` for firstmate supervision, and never bundle the arm onto another command.

When Claude reports that the background arm finished:
1. Run `bin/fm-wake-drain.sh` first.
2. Read the task's output for the reason line.
3. Handle `signal`, `stale`, `check`, or `heartbeat` using the harness-neutral contract in `AGENTS.md`.
4. Ordinary wake: re-arm the next cycle with the same background call if the home still needs supervision, as `bin/fm-supervision-lib.sh` defines it.
5. Do not invent a wake from an attach-status line alone.
   Drain the queue and act only on real wake records, the drain's `OPEN DECISIONS` and `UNREAD STATUS` entries, or a real watcher reason line.
   Re-arm attaches to an existing healthy cycle when one is already present and follows its verified successor chain.
   See [`watcher-continuity.md`](../watcher-continuity.md) for the arm-layer successor and clean-close failure contract.

The turn-end guard (`bin/fm-turnend-guard.sh --claude`) remains the backstop: it blocks a stop with no live identity-matched watcher and a fresh beacon, and its repair line names the background arm above.
Detection is `fm_claude_t3code_hosted` in `bin/fm-hook-host-lib.sh`; a Claude session outside T3 Code uses [`claude.md`](claude.md).
