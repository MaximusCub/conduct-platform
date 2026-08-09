#!/usr/bin/env bash
# conduct-platform, authored by Stefan Kovalik <stefan@aurochs.agency>. https://github.com/skovalik/conduct-platform. MIT License (see LICENSE).
#
# Empirically checks the claim behind the Claude hook's `runtime-verified`
# confidence stamp (claudeHook() in src/emit/hooks.ts): that Claude Code
# actually loads and runs the SessionStart hook conduct-platform writes to
# .claude/settings.json. The shipped session-start script self-silences once
# an install's tokens are filled, so it can't prove firing on its own; this
# swaps in an unconditional marker command at the same matcher/shape/config
# path, runs a real `claude -p` session, and checks for the marker. A
# negative control (same fixture, hook removed) rules out anything else
# producing it.
#
# Needs a live, authenticated `claude` CLI, so this is deliberately NOT part
# of CI (see .github/workflows/ci.yml) -- it's a manual/maintainer check.
# Everything happens under a fresh temp dir, cleaned up on exit; it never
# touches this machine's real ~/.claude.
#
# Usage: bash scripts/verify-claude-hook-fires.sh [--skip-control]
# Exit codes: 0 FIRED, 1 DID NOT FIRE, 2 INCONCLUSIVE (no signal either way).

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKIP_CONTROL=0
[ "${1:-}" = "--skip-control" ] && SKIP_CONTROL=1

say()  { printf '\n=== %s ===\n' "$*"; }
inconclusive() { printf '\nVERDICT: INCONCLUSIVE (%s)\n' "$*"; exit 2; }

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/conduct-platform-hookcheck.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
FIXTURE="$SCRATCH/fixture"
MARKER="$SCRATCH/marker.txt"
SETTINGS="$FIXTURE/.claude/settings.json"

# --- Preflight ---------------------------------------------------------
say "Preflight"
command -v node    >/dev/null 2>&1 || inconclusive "node not found on PATH"
command -v claude  >/dev/null 2>&1 || inconclusive "claude CLI not found on PATH"
command -v timeout >/dev/null 2>&1 || inconclusive "timeout not found on PATH"
echo "node:   $(node --version)"
echo "claude: $(claude --version 2>&1 | head -1)"
echo "repo:   $REPO_ROOT @ $(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"

# --- Build a fresh fixture through the real CLI -------------------------
say "Building fixture at $FIXTURE"
mkdir -p "$FIXTURE"
INPUT_JSON="$SCRATCH/input.json"
cat > "$INPUT_JSON" <<EOF
{
  "root": "$FIXTURE",
  "scope": "project",
  "harness": "claude",
  "tokenMap": {
    "USER_NAME": "verify-claude-hook-fires", "ROLE_BACKGROUND": "n/a",
    "USER_FOCUS": "hook firing check", "NEUROTYPE": "neutral",
    "OS": "$(uname -s | tr '[:upper:]' '[:lower:]')", "SHELL": "bash",
    "WORKSPACE_ROOT": "$FIXTURE", "MEMORY_PATH": "$FIXTURE/memory",
    "TASK_TRACKER": "none", "REFERENCE_FILES": "none",
    "COMMIT_ATTRIBUTION": "single-author, no AI co-author trailer",
    "SCREENSHOT_PATH": "/tmp", "DETECTED_TOOLING": "none"
  },
  "tiers": ["core"],
  "acceptedTools": [],
  "hook": true,
  "committedAt": "$(date -u +%Y-%m-%d)",
  "packageRoot": "$REPO_ROOT",
  "statePath": "$SCRATCH/install-state.json",
  "verifyMcp": false
}
EOF

# Separate streams: the CLI's only stdout is JSON.stringify(report), but the
# real generator it invokes (rulesync, via npx) prints target-support warnings
# to stderr that would otherwise break JSON.parse below.
INSTALL_LOG="$SCRATCH/install-output.json"
INSTALL_ERR="$SCRATCH/install-stderr.log"
( cd "$REPO_ROOT" && node --experimental-strip-types src/cli-impl.ts install --input "$INPUT_JSON" ) \
  > "$INSTALL_LOG" 2> "$INSTALL_ERR"
INSTALL_EXIT=$?
echo "CLI exit code: $INSTALL_EXIT"
[ -s "$INSTALL_ERR" ] && { echo "(generator warnings, non-fatal:)"; cat "$INSTALL_ERR"; }
[ "$INSTALL_EXIT" -eq 0 ] || { tail -40 "$INSTALL_LOG"; inconclusive "install failed (exit $INSTALL_EXIT), see log above"; }

node -e '
  const r = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8"));
  // Anchored: notes are "<category>: <detail>", and an unanchored /hook/i can
  // false-match an unrelated note whose path happens to contain "hook" (e.g.
  // this fixture, whose own temp dir is named *-hookcheck.XXXXXX).
  console.log("hook note:", (r.notes || []).find((n) => /^hook:/i.test(n)) || "(none found)");
' "$INSTALL_LOG"

[ -f "$SETTINGS" ] || inconclusive "install did not produce $SETTINGS"
grep -q '"SessionStart"' "$SETTINGS" || inconclusive "$SETTINGS has no SessionStart entry -- emitted config is wrong, not a firing question"
echo "confirmed: $SETTINGS carries a SessionStart hook"

# --- Patch the SAME hook entry to prove firing unconditionally ----------
say "Patching the emitted hook's command (same matcher/shape/path) to write a marker"
node -e '
  const fs = require("node:fs");
  const [, settingsPath, markerPath] = process.argv;
  const cfg = JSON.parse(fs.readFileSync(settingsPath, "utf8"));
  const entry = cfg.hooks.SessionStart[0].hooks[0];
  if (entry.type !== "command") { console.error("unexpected hook shape:", entry.type); process.exit(1); }
  // $$/$PPID are meant for the hook subshell at fire time, not this node process.
  entry.command = `date -u > ${markerPath}; echo "HOOK-FIRED pid=$$ ppid=$PPID" >> ${markerPath}`;
  fs.writeFileSync(settingsPath, JSON.stringify(cfg, null, 2) + "\n");
  console.log("patched command ->", entry.command);
  console.log("matcher preserved:", cfg.hooks.SessionStart[0].matcher);
' "$SETTINGS" "$MARKER" || inconclusive "could not patch $SETTINGS into marker-proof shape"

# --- Real claude -p session against the fixture -------------------------
say "Running a real 'claude -p' session (cwd = fixture, timeout 120s)"
SESSION_LOG="$SCRATCH/claude-session.log"
( cd "$FIXTURE" && timeout 120 claude -p "say ok" ) > "$SESSION_LOG" 2>&1
SESSION_EXIT=$?
echo "claude -p exit code: $SESSION_EXIT"
cat "$SESSION_LOG"
[ "$SESSION_EXIT" -eq 124 ] && inconclusive "'claude -p' timed out after 120s -- could not observe firing either way"

POSITIVE=0
if [ -f "$MARKER" ]; then
  say "Marker found"
  cat "$MARKER"
  POSITIVE=1
else
  say "Marker not found"
fi

# --- Negative control: same fixture, hook removed ------------------------
CONFOUNDED=0
if [ "$SKIP_CONTROL" -eq 0 ]; then
  say "Negative control: same fixture, SessionStart hook removed"
  rm -f "$MARKER"
  mv "$SETTINGS" "$SETTINGS.disabled"
  CONTROL_LOG="$SCRATCH/claude-session-control.log"
  ( cd "$FIXTURE" && timeout 120 claude -p "say ok" ) > "$CONTROL_LOG" 2>&1
  mv "$SETTINGS.disabled" "$SETTINGS"
  if [ -f "$MARKER" ]; then
    echo "control MARKER FOUND -- something other than this hook produced it; the positive result above is not trustworthy evidence"
    CONFOUNDED=1
  else
    echo "control clean: no marker without the hook, so the positive marker above came from the hook firing"
  fi
fi

# --- Verdict --------------------------------------------------------------
say "VERDICT"
if [ "$POSITIVE" -eq 1 ] && [ "$CONFOUNDED" -eq 0 ]; then
  echo "FIRED"
  echo "The SessionStart hook, wired into .claude/settings.json at the exact"
  echo "path/matcher/shape claudeHook() emits, was loaded and executed by a"
  echo "real 'claude -p' session with the fixture directory as cwd."
  exit 0
elif [ "$POSITIVE" -eq 0 ]; then
  echo "DID NOT FIRE"
  echo "The hook config was present and well-formed but no marker appeared"
  echo "during a real 'claude -p \"say ok\"' session. See the session log"
  echo "above and check: does -p load project-level SessionStart hooks at"
  echo "all, does the matcher cover whatever session type -p triggers, is a"
  echo "permission/sandbox rule blocking hook commands specifically."
  exit 1
else
  inconclusive "the negative control also produced a marker, so the positive result above does not isolate this hook"
fi
