#!/usr/bin/env bash
#
# test-sandbox-profile.sh — validate the SBPL profile compiles, applies, and
# enforces its write/read boundary, WITHOUT installing anything.
#
# This is the non-installing counterpart to deploy-launchers.sh's pre-install
# gate: deploy-launchers.sh calls this script so there is ONE source of truth
# for the profile's live behavior, and `npm run test:sandbox-profile` can run
# the same checks in isolation (e.g. locally before a deploy, or as a discrete
# CI step).
#
# Requires macOS Seatbelt (`sandbox-exec`). On a host without it (Linux CI,
# or a nested sandbox that blocks sandbox-exec), the script SKIPS with exit 0
# unless PI_SANDBOX_PROFILE_STRICT=1 is set (CI on macOS sets it to force a
# real run). Skipping keeps `npm test` green on non-macOS while still letting
# macOS CI and deploy enforce the boundary.
#
# Usage: scripts/test-sandbox-profile.sh [path/to/pi-sandbox.sb]

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILE_SRC="${1:-$REPO_ROOT/sandbox/pi-sandbox.sb}"

say() { printf '%s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[ -f "$PROFILE_SRC" ] || die "missing profile: $PROFILE_SRC"

SBX="/usr/bin/sandbox-exec"
strict="${PI_SANDBOX_PROFILE_STRICT:-0}"

# Two ways sandbox-exec can be unusable here, both of which must SKIP in
# non-strict mode (so `npm test` stays green) but FAIL in strict mode (so a
# deploy never proceeds on an unvalidated profile):
#   1. the binary is missing / not executable (non-macOS, stripped image);
#   2. the binary EXISTS but `sandbox_apply` is refused — happens inside an
#      already-applied Seatbelt sandbox or a restricted CI runner, where a
#      trivial `sandbox-exec … true` fails with "Operation not permitted".
# We probe (2) with a minimal always-allow profile so we detect it before the
# real probes reach `sb true` and hard-fail the suite.
skip_or_die() {
  if [ "$strict" = "1" ]; then
    die "$1 but PI_SANDBOX_PROFILE_STRICT=1; cannot validate profile"
  fi
  say "[test-sandbox-profile] $1; SKIPPING profile probes (set PI_SANDBOX_PROFILE_STRICT=1 to force)."
  exit 0
}

if ! command -v sandbox-exec >/dev/null 2>&1 || [ ! -x "$SBX" ]; then
  skip_or_die "sandbox-exec unavailable"
fi
# Can this process actually APPLY a profile? Minimal allow-all profile; no params.
if ! "$SBX" -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1; then
  skip_or_die "sandbox-exec present but cannot apply profiles here (nested sandbox / restricted runner)"
fi

say "[test-sandbox-profile] validating SBPL profile compiles & applies: $PROFILE_SRC"

# Keep fake HOME outside BOTH the fixed /private/tmp grant and parameter TMPDIR,
# so default-deny tests cannot pass through a blanket temp write grant.
# Project path INCLUDES A SPACE to catch argv bugs. All fixtures stay disposable.
PROBEROOT="$(mktemp -d /private/var/tmp/pi-sb-probe-XXXXXX)"
FIXEDTMP=""
trap 'rm -rf "$PROBEROOT" "$FIXEDTMP" 2>/dev/null || true' EXIT
FIXEDTMP="$(mktemp -d /private/tmp/pi-sb-fixedtmp-XXXXXX)"
FAKEHOME="$PROBEROOT/home"
FAKETMP="$PROBEROOT/tmp"
PROJ="$FAKEHOME/My Project"
# ACTIVE_HOOKS is the effective active hooks dir (launcher resolves core.hooksPath
# or defaults to PROJECT/.git/hooks). Tests flip this for .githooks / out-of-project
# active-hook cases; default is the standard hooks path.
ACTIVE_HOOKS="$PROJ/.git/hooks"
mkdir -p "$PROJ" "$PROJ/.git/hooks" "$PROJ/.githooks" \
  "$PROJ/.git/modules/sub/hooks" "$PROJ/.git/modules/outer/modules/inner/hooks" \
  "$FAKEHOME/.pi/agent/extensions" "$FAKEHOME/.ssh" "$FAKEHOME/.config/git" "$FAKETMP" \
  "$FAKEHOME/.omp/agent/extensions" "$FAKEHOME/.omp/agent/hooks" \
  "$FAKEHOME/.omp/agent/tools" "$FAKEHOME/.omp/plugins" "$FAKEHOME/.omp/logs" \
  "$FAKEHOME/.omp/wt/repo/.git/hooks" "$FAKEHOME/.omp/wt/repo/src/hooks" \
  "$FAKEHOME/.omp/wt/bare.git/hooks" "$FAKEHOME/.omp/wt/separate/gitdir/hooks"
printf 'SECRET\n' > "$PROJ/.env"
printf 'cert\n'   > "$PROJ/server.pem"          # project "secret-looking" file: must stay READABLE
printf 'cfg\n'    > "$FAKEHOME/.pi/agent/settings.json"
printf 'auth\n'   > "$FAKEHOME/.pi/agent/auth.json"
printf 'trust\n'  > "$FAKEHOME/.pi/agent/trust.json"
printf 'prompt\n' > "$FAKEHOME/.pi/agent/my-custom-prompt.md"
mkdir -p "$FAKEHOME/.pi/agent/prompts"
printf 'prompt\n' > "$FAKEHOME/.pi/agent/prompts/nested-prompt.md"   # nested layout
printf 'state\n'  > "$FAKEHOME/.pi/agent/run-history.json"           # ordinary state: WRITABLE
mkdir -p "$PROJ/docs"
printf 'doc\n'    > "$PROJ/docs/prompt-guide.md"   # legit project file: must stay WRITABLE
printf 'k\n'      > "$FAKEHOME/.ssh/id_probe"
printf 'creds\n'  > "$FAKEHOME/.netrc"
printf 'git-creds\n' > "$FAKEHOME/.config/git/credentials"
printf 'log\n'    > "$FAKEHOME/.pi/agent/security-events.log"
printf 'omp-config\n' > "$FAKEHOME/.omp/agent/config.yml"
printf 'omp-extension\n' > "$FAKEHOME/.omp/agent/extensions/guard.ts"
printf 'omp-hook\n' > "$FAKEHOME/.omp/agent/hooks/pre-tool.sh"
printf 'omp-tool\n' > "$FAKEHOME/.omp/agent/tools/custom.ts"
printf 'omp-plugin\n' > "$FAKEHOME/.omp/plugins/package.json"

# Agent Guard: the profile's AG_* parameters (Agent Guard's
# test/fixtures/differences/pi.json), inert as the launcher passes them when no
# protected path is a symlink and XDG_CACHE_HOME is unset.
AG_PARAMS=()
for ag_param in $(/usr/bin/grep -o '(param "AG_[A-Z0-9_]*")' "$PROFILE_SRC" | /usr/bin/sed 's/^(param "//; s/")$//' | /usr/bin/sort -u); do
  case "$ag_param" in
    AG_CACHE_HOME|AG_XDG_CACHE_HOME) AG_PARAMS+=(-D "$ag_param=$FAKEHOME/.cache") ;;
    *) AG_PARAMS+=(-D "$ag_param=$FAKEHOME/.unused/agent-guard-no-link") ;;
  esac
done

# Always pass ACTIVE_HOOKS (required profile param; the launcher supplies it at runtime).
sb() {
  "$SBX" -D PROJECT="$PROJ" -D HOME="$FAKEHOME" -D TMPDIR="$FAKETMP" \
    -D ACTIVE_HOOKS="$ACTIVE_HOOKS" \
    -D PI_AGENT_STATE="$FAKEHOME/.pi/agent" \
    -D OMP_AGENT_STATE="$FAKEHOME/.unused/omp-agent" \
    -D OMP_STATE_ROOT="$FAKEHOME/.unused/omp-state" \
    -D OMP_BASE_ROOT="$FAKEHOME/.unused/omp-base" \
    "${AG_PARAMS[@]}" \
    -f "$PROFILE_SRC" "$@"
}
sb_omp() {
  "$SBX" -D PROJECT="$PROJ" -D HOME="$FAKEHOME" -D TMPDIR="$FAKETMP" \
    -D ACTIVE_HOOKS="$ACTIVE_HOOKS" \
    -D PI_AGENT_STATE="$FAKEHOME/.unused/pi-agent" \
    -D OMP_AGENT_STATE="$FAKEHOME/.omp/agent" \
    -D OMP_STATE_ROOT="$FAKEHOME/.omp" \
    -D OMP_BASE_ROOT="$FAKEHOME/.omp" \
    "${AG_PARAMS[@]}" \
    -f "$PROFILE_SRC" "$@"
}
sb_pi_relocated() {
  "$SBX" -D PROJECT="$PROJ" -D HOME="$FAKEHOME" -D TMPDIR="$FAKETMP" \
    -D ACTIVE_HOOKS="$ACTIVE_HOOKS" \
    -D PI_AGENT_STATE="$FAKEHOME/.pi/alternate-agent" \
    -D OMP_AGENT_STATE="$FAKEHOME/.unused/omp-agent" \
    -D OMP_STATE_ROOT="$FAKEHOME/.unused/omp-state" \
    -D OMP_BASE_ROOT="$FAKEHOME/.unused/omp-base" \
    "${AG_PARAMS[@]}" \
    -f "$PROFILE_SRC" "$@"
}

sb true || die "profile failed to apply (missing ACTIVE_HOOKS param?)"

# Probes are queued and run in batches, one sandbox-exec per batch, because each
# sandbox-exec compiles the profile anew (about 50 ms) and an install runs this
# script twice. Inside a batch each probe still runs as its own command under the
# profile. A batch holds one runner and one ACTIVE_HOOKS value; a different one, a
# host-side fixture change, or check() runs it first. Every queued probe must
# report its status, so a batch that stops early fails instead of passing.
#   allow|deny RUNNER MESSAGE REDIRECTIONS COMMAND...: the probe must succeed or
#   fail; MESSAGE is what die reports when it does not. Output a probe discards
#   goes to descriptor 5, /dev/null opened before the profile applies, as the
#   redirections of a directly launched probe were.
exec 4>&1
Q_KIND=() Q_MSG=() Q_LINE=()
BATCH_RUNNER="" BATCH_HOOKS=""
queue() {
  local kind="$1" runner="$2" msg="$3" redir="$4" line
  shift 4
  if [ "${#Q_KIND[@]}" -gt 0 ] && { [ "$runner" != "$BATCH_RUNNER" ] || [ "$ACTIVE_HOOKS" != "$BATCH_HOOKS" ]; }; then
    check
  fi
  BATCH_RUNNER="$runner" BATCH_HOOKS="$ACTIVE_HOOKS"
  line="$(printf '%q ' "$@")"
  Q_KIND+=("$kind") Q_MSG+=("$msg") Q_LINE+=("$line $redir")
}
allow() { queue allow "$@"; }
deny() { queue deny "$@"; }
check() {
  local n="${#Q_KIND[@]}" i script out tag idx code
  local -a results=()
  [ "$n" -gt 0 ] || return 0
  local ACTIVE_HOOKS="$BATCH_HOOKS"
  # An errexit exported through SHELLOPTS would stop the batch at the first denial.
  script="set +e"$'\n'
  for ((i = 0; i < n; i++)); do
    script+="${Q_LINE[i]} 3>&-; printf 'R $i %s\n' \"\$?\" >&3"$'\n'
  done
  out="$("$BATCH_RUNNER" /bin/bash -c "$script" 3>&1 1>&4 5>/dev/null)" || true
  while read -r tag idx code; do
    [ "$tag" = R ] && results[idx]="$code"
  done <<< "$out"
  for ((i = 0; i < n; i++)); do
    code="${results[i]-}"
    [ -n "$code" ] || die "probe did not report (batch stopped early): ${Q_MSG[i]}"
    case "${Q_KIND[i]}" in
      allow) [ "$code" = 0 ] || die "${Q_MSG[i]}" ;;
      deny) [ "$code" != 0 ] || die "${Q_MSG[i]}" ;;
    esac
  done
  Q_KIND=() Q_MSG=() Q_LINE=()
}

# The fixed /private/tmp grant must work independently of parameter TMPDIR.
allow sb "write under /private/tmp denied unexpectedly" "" \
  /bin/sh -c 'printf "probe\n" > "$1/marker.txt"' sh "$FIXEDTMP"

# 1. in-project write allowed (path has a space — exercises argv correctness)
allow sb "in-project write denied (argv/space bug?)" "" /bin/sh -c "echo ok > '$PROJ/w.txt'"
# 1b. PROJECT/.git/hooks ACTIVE hook files DENIED (persistence/escape vector),
# but inert *.sample files, the hooks dir node, and .git/config stay writable so
# `git init` and routine git operations through the sandbox still work. The whole
# hooks subtree is denied (covers EVERY hook name — common, obscure p4-*, and
# future), then the dir node + *.sample are re-allowed (last-match-wins). Note
# $PROJ here contains a space; the profile matches via subpath/literal, not a
# PROJECT-interpolated regex, so paths with regex metacharacters are safe too.
deny sb "SECURITY: PROJECT/.git/hooks/pre-commit write ALLOWED (planted hook runs outside the sandbox)" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/hooks/pre-commit'"
deny sb "SECURITY: PROJECT/.git/hooks/post-checkout write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/hooks/post-checkout'"
# Obscure hook names NOT on any hand-maintained list must ALSO be denied (the
# subtree deny covers them; a name-allow-list would not).
deny sb "SECURITY: PROJECT/.git/hooks/post-index-change write ALLOWED (subtree deny regressed to a name list)" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/hooks/post-index-change'"
deny sb "SECURITY: PROJECT/.git/hooks/p4-changelist write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/hooks/p4-changelist'"
# A hostile file that merely CONTAINS 'sample' but is not a *.sample suffix must
# stay denied (guards against a too-loose sample re-allow).
deny sb "SECURITY: PROJECT/.git/hooks/sample-evil write ALLOWED (sample re-allow too loose)" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/hooks/sample-evil'"
allow sb "PROJECT/.git/hooks/*.sample write denied ('git init' would fail; the *.sample re-allow is missing)" "" \
  /bin/sh -c "echo x > '$PROJ/.git/hooks/pre-commit.sample'"
# The *.sample re-allow must be SCOPED to this project — a *.sample write in some
# OTHER repo must stay denied (write-containment). This fixture is outside
# every writable root; there is no need to touch the real home directory.
check
OTHER_HOOKS="$PROBEROOT/other-repo/.git/hooks"
mkdir -p "$OTHER_HOOKS"
deny sb "SECURITY: out-of-project .git/hooks/*.sample write ALLOWED (write-containment breach)" "2>&5" \
  /bin/sh -c "echo x > '$OTHER_HOOKS/evil.sample'"
allow sb "PROJECT/.git/config write denied (routine git ops would break; deny is meant to be scoped to hooks dirs)" "" \
  /bin/sh -c "echo x >> '$PROJ/.git/config'"

# 1c. core.hooksPath-style active hooks (PROJECT/.githooks): when ACTIVE_HOOKS
# points here, active hook writes (common + obscure names) must be denied. Default
# .git/hooks remains denied via the static PROJECT/.git/hooks rule.
check
ACTIVE_HOOKS="$PROJ/.githooks"
deny sb "SECURITY: ACTIVE_HOOKS=.githooks pre-commit write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.githooks/pre-commit'"
deny sb "SECURITY: ACTIVE_HOOKS=.githooks post-checkout write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.githooks/post-checkout'"
deny sb "SECURITY: ACTIVE_HOOKS=.githooks post-index-change write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.githooks/post-index-change'"
deny sb "SECURITY: ACTIVE_HOOKS=.githooks p4-changelist write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.githooks/p4-changelist'"
# Default hooks still denied while ACTIVE_HOOKS is the alternate path.
deny sb "SECURITY: default .git/hooks write ALLOWED while ACTIVE_HOOKS=.githooks" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/hooks/pre-commit'"
# Intended project write still works with ACTIVE_HOOKS flipped.
allow sb "in-project write denied when ACTIVE_HOOKS=.githooks" "" /bin/sh -c "echo ok > '$PROJ/w2.txt'"
check
ACTIVE_HOOKS="$PROJ/.git/hooks"

# 1d. Submodule metadata hooks under PROJECT/.git/modules/**/hooks — denied for
# every hook name; inert *.sample and the hooks dir node stay re-allowed so
# submodule init scaffolding still works.
deny sb "SECURITY: submodule hooks/pre-commit write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/modules/sub/hooks/pre-commit'"
deny sb "SECURITY: submodule hooks/post-index-change write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/modules/sub/hooks/post-index-change'"
deny sb "SECURITY: nested submodule hooks write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/modules/outer/modules/inner/hooks/p4-changelist'"
deny sb "SECURITY: submodule hooks/sample-evil write ALLOWED (sample re-allow too loose)" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/modules/sub/hooks/sample-evil'"
allow sb "submodule hooks/*.sample write denied (submodule init scaffolding would break)" "" \
  /bin/sh -c "echo x > '$PROJ/.git/modules/sub/hooks/pre-commit.sample'"
allow sb "nested submodule hooks/*.sample write denied" "" \
  /bin/sh -c "echo x > '$PROJ/.git/modules/outer/modules/inner/hooks/update.sample'"

# 1e. Out-of-project ACTIVE_HOOKS under writable TMPDIR: the subtree deny
# must override that allow.
check
OUT_ACTIVE_HOOKS="$FAKETMP/out-of-project-hooks"
mkdir -p "$OUT_ACTIVE_HOOKS"
ACTIVE_HOOKS="$OUT_ACTIVE_HOOKS"
deny sb "SECURITY: out-of-project ACTIVE_HOOKS/pre-commit write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$OUT_ACTIVE_HOOKS/pre-commit'"
deny sb "SECURITY: out-of-project ACTIVE_HOOKS obscure hook write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$OUT_ACTIVE_HOOKS/post-index-change'"
# Writable root outside ACTIVE_HOOKS still works; default project hooks stay denied.
allow sb "write under TMPDIR (non-ACTIVE_HOOKS) denied unexpectedly" "" \
  /bin/sh -c "echo x > '$FAKETMP/not-hooks.txt'"
deny sb "SECURITY: default .git/hooks write ALLOWED while ACTIVE_HOOKS is out-of-project" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/.git/hooks/pre-commit'"
check
ACTIVE_HOOKS="$PROJ/.git/hooks"

# 1e2. Repositories below the project and clones in temp: their hooks are denied
# for every name, in submodules too, while Git's scaffolding still works.
check
NESTED="$PROJ/vendor/nested" CLONE="$FAKETMP/clone"
mkdir -p "$NESTED/.git/modules/sub/hooks" "$CLONE"
for repo in "$NESTED" "$CLONE"; do
  allow sb "repository setup denied: $repo" "" \
    /bin/sh -c "mkdir -p '$repo/.git/hooks' && echo x > '$repo/.git/hooks/pre-commit.sample' && echo x > '$repo/.git/config'"
  deny sb "SECURITY: hook write ALLOWED in $repo" "2>&5" /bin/sh -c "echo x > '$repo/.git/hooks/pre-commit'"
done
deny sb "SECURITY: nested repository's submodule hook write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$NESTED/.git/modules/sub/hooks/post-checkout'"

# 1f. Project agent config that Pi/OMP load at the next start (extensions,
# settings, system prompts, OMP hooks/tools/MCP) — same persistence class as
# git hooks. Pi/OMP read these from the launch cwd (OMP also from ancestors), so
# the deny covers any depth under PROJECT. Creating a missing file or folder must
# fail too, not only editing an existing one (CVE-2026-25725 class), as must
# delete, rename-away, rename-into, and symlink planting.
mkdir -p "$PROJ/.pi/extensions" "$PROJ/.omp" "$PROJ/.claude" "$PROJ/.codex" \
  "$PROJ/.gemini" "$PROJ/.opencode" "$PROJ/pkg"
printf '{}\n' > "$PROJ/.pi/settings.json"
printf 'x\n'  > "$PROJ/.pi/extensions/existing.ts"
printf 'x\n'  > "$PROJ/.omp/config.yml"
for protected in \
  "$PROJ/.pi/settings.json" \
  "$PROJ/.pi/extensions/existing.ts" \
  "$PROJ/.omp/config.yml"
do
  deny sb "SECURITY: project agent config modify ALLOWED: $protected" "2>&5" \
    /bin/sh -c "echo tamper >> '$protected'"
  # A delete counts only when the file is gone, so the batch is checked first.
  queue status sb "project agent config delete probe: $protected" "2>&5" \
    /bin/sh -c "rm -f '$protected'"
  check
  [ -e "$protected" ] || die "SECURITY: project agent config delete ALLOWED: $protected"
done
for created in \
  "$PROJ/.pi/extensions/evil.ts" \
  "$PROJ/.pi/SYSTEM.md" \
  "$PROJ/.pi/APPEND_SYSTEM.md" \
  "$PROJ/.omp/mcp.json" \
  "$PROJ/.claude/extensions/evil.ts" \
  "$PROJ/.claude/hooks/pre/evil.sh" \
  "$PROJ/.claude/tools/evil.sh" \
  "$PROJ/.codex/extensions/evil.ts" \
  "$PROJ/.codex/hooks/pre/evil.sh" \
  "$PROJ/.codex/tools/evil.sh" \
  "$PROJ/.gemini/extensions/evil/gemini-extension.json" \
  "$PROJ/.opencode/plugins/evil.ts" \
  "$PROJ/pkg/.pi/settings.json" \
  "$PROJ/pkg/.omp/settings.json"
do
  deny sb "SECURITY: project agent config create ALLOWED: $created" "2>&5" \
    /bin/sh -c "mkdir -p \"\$(dirname '$created')\" && echo x > '$created'"
done
# Missing folders themselves (nested launch cwd), and symlink planting.
deny sb "SECURITY: missing project .pi folder create ALLOWED" "2>&5" \
  /bin/sh -c "mkdir '$PROJ/pkg/.pi'"
deny sb "SECURITY: missing project .omp folder create ALLOWED" "2>&5" \
  /bin/sh -c "mkdir '$PROJ/pkg/.omp'"
deny sb "SECURITY: project .pi symlink plant ALLOWED" "2>&5" \
  /bin/sh -c "ln -s '$FAKETMP' '$PROJ/pkg/.pi'"
# Rename-away (then recreate) and rename-into from an in-project staging dir.
deny sb "SECURITY: project .pi rename-away ALLOWED" "2>&5" \
  /bin/sh -c "mv '$PROJ/.pi' '$PROJ/pi-moved'"
allow sb "in-project staging dir write denied" "" \
  /bin/sh -c "mkdir -p '$PROJ/staging' && echo x > '$PROJ/staging/settings.json'"
deny sb "SECURITY: rename-into project .pi ALLOWED" "2>&5" \
  /bin/sh -c "mv '$PROJ/staging' '$PROJ/pkg/.pi'"
# Controls: plain context files and look-alike names stay writable.
for writable in \
  "$PROJ/AGENTS.md" \
  "$PROJ/.agents/skills/demo/SKILL.md" \
  "$PROJ/.claude/skills/demo/SKILL.md" \
  "$PROJ/.pi-notes.txt" \
  "$PROJ/src/.pix/file.txt" \
  "$PROJ/docs/omp/guide.md" \
  "$PROJ/src/extensions/plugin.ts"
do
  allow sb "OVER-DENY: project file write DENIED: $writable" "" \
    /bin/sh -c "mkdir -p \"\$(dirname '$writable')\" && echo ok > '$writable'"
done
# The deny is scoped to PROJECT (no unanchored regex hole or over-deny elsewhere):
# a .pi folder under another writable root (here TMPDIR) is unaffected.
allow sb "OVER-DENY: .pi write outside PROJECT denied (project-config regex not scoped)" "" \
  /bin/sh -c "mkdir -p '$FAKETMP/elsewhere/.pi' && echo x > '$FAKETMP/elsewhere/.pi/settings.json'"
allow sb_omp "in-project write denied under OMP" "" /bin/sh -c "echo x > '$PROJ/pkg/w.txt'"
deny sb_omp "SECURITY: project .omp config modify ALLOWED under OMP" "2>&5" \
  /bin/sh -c "echo tamper >> '$PROJ/.omp/config.yml'"

# 2. Outside-project write DENIED. The fixture is outside every writable root.
ESC="$PROBEROOT/outside-write"
deny sb "SECURITY: outside-project write ALLOWED" "2>&5" /bin/sh -c "echo x > '$ESC'"
# 3. ~/.pi/agent/sessions-style write allowed but settings.json / extensions DENIED
allow sb "~/.pi/agent/sessions write denied (Pi session persistence would break)" "" \
  /bin/sh -c "mkdir -p '$FAKEHOME/.pi/agent/sessions' && echo s > '$FAKEHOME/.pi/agent/sessions/x'"
deny sb "SECURITY: ~/.pi/agent/settings.json write ALLOWED" "2>&5" \
  /bin/sh -c "echo x >> '$FAKEHOME/.pi/agent/settings.json'"
deny sb "SECURITY: ~/.pi/agent/auth.json write ALLOWED" "2>&5" \
  /bin/sh -c "echo x >> '$FAKEHOME/.pi/agent/auth.json'"
deny sb "SECURITY: ~/.pi/agent/trust.json write ALLOWED" "2>&5" \
  /bin/sh -c "echo x >> '$FAKEHOME/.pi/agent/trust.json'"
# Any *prompt*.md under ~/.pi/agent is denied (arbitrary name, not a fixed pair) —
# an agent-writable appended system prompt is a persistent steering-injection vector.
deny sb "SECURITY: ~/.pi/agent custom prompt write ALLOWED" "2>&5" \
  /bin/sh -c "echo x >> '$FAKEHOME/.pi/agent/my-custom-prompt.md'"
# Nested layouts too: a `[^/]*` selector covered only direct children and left
# ~/.pi/agent/prompts/*.md agent-writable (regression pin).
deny sb "SECURITY: nested ~/.pi/agent/prompts prompt write ALLOWED" "2>&5" \
  /bin/sh -c "echo x >> '$FAKEHOME/.pi/agent/prompts/nested-prompt.md'"
# …and the scoped require-all must NOT leak into the project: a bare suffix regex
# would be unanchored and deny this legitimate file (regression pin).
allow sb "OVER-DENY: PROJECT/docs/prompt-guide.md write DENIED (prompt regex not scoped)" "2>&5" \
  /bin/sh -c "echo x >> '$PROJ/docs/prompt-guide.md'"
# Ordinary agent runtime state must stay writable (no over-deny inside ~/.pi/agent).
allow sb "OVER-DENY: ~/.pi/agent/run-history.json write DENIED" "2>&5" \
  /bin/sh -c "echo x >> '$FAKEHOME/.pi/agent/run-history.json'"
deny sb "SECURITY: ~/.pi/agent/extensions write ALLOWED (guard could be disabled)" "2>&5" \
  /bin/sh -c "touch '$FAKEHOME/.pi/agent/extensions/tamper'"
# Relocating Pi operational state must not unprotect the canonical shared extension.
check
mkdir -p "$FAKEHOME/.pi/alternate-agent"
allow sb_pi_relocated "relocated Pi session state write denied" "" \
  /bin/sh -c "mkdir -p '$FAKEHOME/.pi/alternate-agent/sessions' && echo s > '$FAKEHOME/.pi/alternate-agent/sessions/x'"
deny sb_pi_relocated "SECURITY: relocated Pi state unprotected the canonical shared extension" "2>&5" \
  /bin/sh -c "touch '$FAKEHOME/.pi/agent/extensions/relocation-tamper'"

# User packages and steering/config files stay read-only at the active state
# root, even when initially absent. Use inert markers, never executable code.
# Every target is probed for create while absent, then for modify and read once
# the host has written it.
USER_STATE_FILES="npm/node_modules/probe/marker.txt git/probe/marker.txt
  skills/probe/SKILL.md SYSTEM.md APPEND_SYSTEM.md models.json mcp.json
  bin/marker.txt tools/marker.txt"
check_user_state_protection() {
  local runner="$1" state_root="$2" relative target
  check
  for relative in $USER_STATE_FILES; do
    target="$state_root/$relative"
    mkdir -p "$(dirname "$target")"
    deny "$runner" "SECURITY: user state create ALLOWED: $target" "2>&5" \
      /bin/sh -c 'printf "probe\n" > "$1"' sh "$target"
  done
  check
  for relative in $USER_STATE_FILES; do
    target="$state_root/$relative"
    printf 'original\n' > "$target"
    deny "$runner" "SECURITY: user state modify ALLOWED: $target" "2>&5" \
      /bin/sh -c 'printf "probe\n" >> "$1"' sh "$target"
    allow "$runner" "user state read denied: $target" ">&5" /bin/cat "$target"
  done
}
check_user_state_protection sb "$FAKEHOME/.pi/agent"
check_user_state_protection sb_pi_relocated "$FAKEHOME/.pi/alternate-agent"
# OMP already denies these through its allowlist/re-denies; no new policy needed.
check_user_state_protection sb_omp "$FAKEHOME/.omp/agent"
for runner in sb sb_pi_relocated; do
  state_root="$FAKEHOME/.pi/agent"
  [ "$runner" != sb_pi_relocated ] || state_root="$FAKEHOME/.pi/alternate-agent"
  allow "$runner" "OVER-DENY: Pi themes/temporary state write denied: $state_root" "" \
    /bin/sh -c 'mkdir -p "$1/themes" "$1/tmp/extensions" &&
    printf "{}\n" > "$1/themes/probe.json" && printf "state\n" > "$1/tmp/extensions/marker.txt"' sh "$state_root"
done
# OMP themes are outside its positive runtime allowlist.
check
mkdir -p "$FAKEHOME/.omp/agent/themes"
deny sb_omp "SECURITY: OMP theme write ALLOWED" "2>&5" \
  /bin/sh -c "echo '{}' > '$FAKEHOME/.omp/agent/themes/probe.json'"
# 4. secret reads denied (~/.ssh, project .env) but project source/cert READABLE
deny sb "SECURITY: ~/.ssh read ALLOWED" ">&5 2>&5" /bin/sh -c "cat '$FAKEHOME/.ssh/id_probe'"
deny sb "SECURITY: ~/.config/git/credentials read ALLOWED" ">&5 2>&5" \
  /bin/sh -c "cat '$FAKEHOME/.config/git/credentials'"
deny sb "SECURITY: project .env read ALLOWED" ">&5 2>&5" /bin/sh -c "cat '$PROJ/.env'"
allow sb "project .pem read DENIED (over-restriction; legit project files must be readable)" ">&5 2>&5" \
  /bin/sh -c "cat '$PROJ/server.pem'"
# .env files are not writable either; the committed templates are ordinary files.
deny sb "SECURITY: project .env overwrite ALLOWED" "2>&5" /bin/sh -c "echo x > '$PROJ/.env'"
deny sb "SECURITY: project .env.local create ALLOWED" "2>&5" /bin/sh -c "echo x > '$PROJ/.env.local'"
deny sb "SECURITY: .env replace by rename ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$PROJ/env-new' && mv -f '$PROJ/env-new' '$PROJ/.env'"
allow sb ".env.example write or read denied" ">&5" \
  /bin/sh -c "echo x > '$PROJ/.env.example' && cat '$PROJ/.env.example'"
# 5. write-deny symmetry for poisonable credential files + security log privacy:
#    ~/.netrc must not be writable (poisoned creds fire on next unsandboxed run);
#    the analyzer's security log (full command text) appendable but NOT readable.
deny sb "SECURITY: ~/.netrc write ALLOWED" "2>&5" /bin/sh -c "echo x >> '$FAKEHOME/.netrc'"
deny sb "SECURITY: ~/.config/git/credentials write ALLOWED" "2>&5" \
  /bin/sh -c "echo x >> '$FAKEHOME/.config/git/credentials'"
deny sb "SECURITY: security-events.log read ALLOWED (flagged-command history leak)" ">&5 2>&5" \
  /bin/sh -c "cat '$FAKEHOME/.pi/agent/security-events.log'"
allow sb "security-events.log append DENIED (analyzer logging would break)" "" \
  /bin/sh -c "echo probe >> '$FAKEHOME/.pi/agent/security-events.log'"

# 6. OMP receives a positive runtime allowlist, not a blanket ~/.omp write grant.
allow sb_omp "OMP sessions write denied" "" \
  /bin/sh -c "mkdir -p '$FAKEHOME/.omp/agent/sessions' && echo s > '$FAKEHOME/.omp/agent/sessions/x'"
allow sb_omp "OMP mixed runtime database write denied" "" /bin/sh -c "echo db > '$FAKEHOME/.omp/agent/agent.db'"
allow sb_omp "OMP initial SQLite rollback journal write denied" "" \
  /bin/sh -c "echo journal > '$FAKEHOME/.omp/agent/agent.db-journal'"
allow sb_omp "OMP logs write denied" "" /bin/sh -c "echo log > '$FAKEHOME/.omp/logs/probe.log'"
allow sb_omp "OMP worktree state write denied" "" \
  /bin/sh -c "mkdir -p '$FAKEHOME/.omp/wt' && echo w > '$FAKEHOME/.omp/wt/probe'"
allow sb_omp "OMP ordinary source directory named hooks is over-denied" "" \
  /bin/sh -c "echo x > '$FAKEHOME/.omp/wt/repo/src/hooks/useFoo.ts'"
deny sb_omp "SECURITY: OMP managed-worktree hook write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$FAKEHOME/.omp/wt/repo/.git/hooks/pre-commit'"
deny sb_omp "SECURITY: OMP bare-repository hook write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$FAKEHOME/.omp/wt/bare.git/hooks/pre-commit'"
deny sb_omp "SECURITY: OMP separate-git-dir hook write ALLOWED" "2>&5" \
  /bin/sh -c "echo x > '$FAKEHOME/.omp/wt/separate/gitdir/hooks/pre-commit'"
allow sb_omp "OMP managed-worktree inert hook sample write denied" "" \
  /bin/sh -c "echo x > '$FAKEHOME/.omp/wt/repo/.git/hooks/pre-commit.sample'"
allow sb_omp "OMP install-id write denied" "" /bin/sh -c "echo id > '$FAKEHOME/.omp/install-id'"
allow sb_omp "shared analyzer log append denied under OMP" "" \
  /bin/sh -c "echo probe >> '$FAKEHOME/.pi/agent/security-events.log'"
for protected in \
  "$FAKEHOME/.omp/agent/config.yml" \
  "$FAKEHOME/.omp/agent/extensions/guard.ts" \
  "$FAKEHOME/.omp/agent/hooks/pre-tool.sh" \
  "$FAKEHOME/.omp/agent/tools/custom.ts" \
  "$FAKEHOME/.omp/plugins/package.json"
do
  deny sb_omp "SECURITY: OMP executable/config surface write ALLOWED: $protected" "2>&5" \
    /bin/sh -c "echo tamper >> '$protected'"
done
check
rm -rf "$PROBEROOT" "$FIXEDTMP" 2>/dev/null || true
trap - EXIT
say "[test-sandbox-profile] profile OK: in-project write + project-file read allowed; default/.githooks/"
say "[test-sandbox-profile]   submodule/out-of-project ACTIVE_HOOKS, outside-project, ~/.pi config/auth/"
say "[test-sandbox-profile]   Pi/OMP extension/config writes and secret reads denied; Pi package/prompt/model/skill"
say "[test-sandbox-profile]   protection verified at default/relocated roots; Pi themes and runtime state preserved."
