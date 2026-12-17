#!/usr/bin/env bash
# Shared "which harness delivered this hook payload?" predicate for the tracked
# Claude-shaped hook entries.
# This file is sourced by hook entrypoints and has no side effects on source.
#
# Why it exists: Cursor Agent CLI loads `<project>/.claude/settings.json` in
# addition to its own `<project>/.cursor/hooks.json` (verified live, cursor-agent
# 2026.08.11-e8db854). A Cursor primary running in a Firstmate checkout therefore
# fires BOTH registrations for every event Cursor's Claude-compatibility map
# covers, which would run session start twice and evaluate each PreToolUse
# seatbelt twice. Firstmate's Cursor registration owns those events, so the
# tracked Claude-shaped entry must stand down.
#
# The signal is the PAYLOAD, not the environment, and that choice is
# load-bearing. Cursor exports CURSOR_INVOKED_AS, CURSOR_PROJECT_DIR, and
# CURSOR_VERSION into every child process, so an environment guard would also
# fire inside a Claude session a human started by hand from a Cursor pane and
# would silently disable Claude's own supervision - the exact hazard
# docs/turnend-guard.md records for GROK_SESSION_ID. The delivered payload
# describes THIS event and cannot be inherited: Cursor stamps every hook payload
# with its own `cursor_version`, and Claude never emits that key.
#
# Fail direction: when the host cannot be determined (no payload, no jq), the
# caller RUNS. A redundant run under Cursor wastes work; a skipped run under
# Claude breaks the primary's supervision, which is the worse failure.

# Return 0 when payload $1 was delivered by a foreign host whose own tracked
# Firstmate registration already covers this event.
fm_hook_payload_is_foreign_host() {  # <payload>
  local payload=${1-}
  [ -n "$payload" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  printf '%s' "$payload" | jq -e '
    type == "object" and has("cursor_version") and (.cursor_version | type) == "string"
  ' >/dev/null 2>&1
}

# Return 0 when this Claude session runs as a T3 Code-hosted agent. T3 Code
# exports T3CODE_THREAD_ID (and T3CODE_CLAUDE_CLI, its process marker) into the
# Claude process it launches, and strips T3CODE_THREAD_ID from the terminals it
# opens, so a shell in a T3 terminal does not match. T3 Code idle-releases such a
# session about 120 s after a turn ends unless Claude has pending background
# work, and the release SIGKILLs every process descended from or marked by that
# Claude process - including anything a Stop hook started. A Claude primary
# hosted this way therefore keeps supervision as a model-owned Claude background
# task (docs/supervision-protocols/claude-t3code.md) instead of the Stop-hook
# auto-arm. This is an environment signal, unlike the payload predicate above,
# so a process started from such a session inherits it; the background-task
# protocol it selects works in any Claude session, so a false match costs one
# model turn per wake rather than supervision.
fm_claude_t3code_hosted() {
  [ -n "${T3CODE_THREAD_ID:-}" ] || [ -n "${T3CODE_CLAUDE_CLI:-}" ]
}
