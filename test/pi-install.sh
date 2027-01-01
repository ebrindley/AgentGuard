#!/bin/zsh
# Installing, updating and uninstalling the Pi harness (docs/DESIGN.md section 11,
# The adoption): a failure and a kill at each test point of the switch with reruns,
# the rollback, updates while a session runs, launchers and entries that are not the
# guard's, runtimes removed since, uninstall, and installs over a real Pi's npm link,
# over an OMP binary and over bindings an earlier install left.
# Each case runs in a disposable home with a fake Pi (a Node script in npm's layout)
# and a fake OMP; test releases are served by test/release-server.mjs, take the home
# from a fake directory service and pin PATH to the system folders
# (test/engines/zsh.mjs), so no launcher looks up the account or finds a Pi of the
# test Mac. Runs outside any sandbox, from a checkout; needs Node.
emulate -L zsh
setopt no_unset pipe_fail extended_glob
unset AGENT_GUARD_RELEASE AGENT_GUARD_SANDBOXED OPENCODE_SANDBOXED
command -v node >/dev/null || { print -ru2 'Node is required for the release server and the fake Pi'; exit 1 }

source_root=${0:A:h:h}
adapter="$source_root/test/engines/zsh.mjs"
source "$source_root/test/lib.zsh"

run=$(/usr/bin/mktemp -d "$source_root/test/.run-pi-install-XXXXXX")
run=${run:A}
start_release_server
typeset -a exercised
finish() {
  # Every Pi test point (test/lib.zsh) was exercised here.
  label=coverage
  points_exercised Pi $pi_points
  stop_release_server
  end_run
}

new_home "$run/home"
home=$REPLY
engine="$home/Library/Application Support/AgentGuard"
state="$engine/state"
lb="$home/.local/bin"
ext="$home/.pi/agent/extensions/pi-sandbox-guard"
conf="$home/.config/pi-sandbox-guard/executables.conf"
seclog="$home/.pi/agent/security-events.log"
replaced="$state/legacy/replaced"
wrec="$state/wrappers.json"
project="$home/Projects/app"
out="$run/out"
darwin_temp=${$(/usr/bin/getconf DARWIN_USER_TEMP_DIR):A}

# The fake OpenCode CLI (test/fake-opencode.mjs) and Node, each through a folder of
# its own, so no other program on Node's folder (CI's npm global opencode) is on PATH.
fake_opencode
nodebin="$run/nodebin"
/bin/mkdir -p "$nodebin"
/bin/ln -s "$node_bin" "$nodebin/node"
base="$fakebin:$nodebin:/usr/bin:/bin:/usr/sbin:/sbin"
# The Node as the installer records it.
want_node=$(stable_node "$node_bin")

# Releases: v0.0.1 and v0.0.2 from this checkout, the same files apart from VERSION,
# and v0.0.3 with an extra comment in Pi's profile and launcher.
build "$source_root" 0.0.1 || { print -ru2 'cannot build v0.0.1'; finish }
build "$source_root" 0.0.2 || { print -ru2 'cannot build v0.0.2'; finish }
/bin/mkdir -p "$run/src-c"
/bin/cp -R "$source_root"/{engine,profiles,installer,scripts,install.sh,LICENSE} "$run/src-c/"
print -r -- ';; v0.0.3' >> "$run/src-c/profiles/pi/sandbox/pi-sandbox.sb"
print -r -- '# v0.0.3' >> "$run/src-c/profiles/pi/launchers/pi"
build "$run/src-c" 0.0.3 || { print -ru2 'cannot build v0.0.3'; finish }
print -r -- v0.0.1 > "$served/latest.txt"

point= pi_path=
typeset -a extra_env
# note_point: records the test points named in $point as exercised.
# envv: the environment of a run, from point, pi_path and extra_env.
envv() {
  reply=(/usr/bin/env -i HOME="$home" PATH="$base" TMPDIR="$darwin_temp/" AG_TEST_POINT="$point")
  [[ -n $pi_path ]] && reply+=(AG_TEST_PI_PATH="$pi_path")
  reply+=($extra_env)
  return 0
}
# boot [TAG]: the one-liner of TAG (v0.0.1), without a terminal.
boot() {
  local text
  text=$(/usr/bin/curl -fsSL "$url/releases/download/${1:-v0.0.1}/install.sh") || return 99
  note_point
  envv
  run_timeout 600 $reply /bin/zsh -c "$text" install.sh --projects "$home/Projects" < /dev/null > "$out" 2>&1
}
# ag ARGS...: the installed agent-guard command.
ag() {
  note_point
  envv
  run_timeout 600 $reply "$engine/bin/agent-guard" "$@" < /dev/null > "$out" 2>&1
}
# pi_files: every file and link under ~/.local/bin, ~/.local/lib (npm's user prefix),
# ~/.pi and ~/.config/pi-sandbox-guard, with mode and hash or link target.
pi_files() {
  local f
  for f in "$home"/.local/{bin,lib}/**/*(DN) "$home"/.pi/**/*(DN) "$home"/.config/pi-sandbox-guard/**/*(DN); do
    if [[ -L $f ]]; then print -r -- "${f#$home/} -> $(/usr/bin/readlink "$f")"
    elif [[ -f $f ]]; then print -r -- "${f#$home/} $(/usr/bin/stat -f %Lp "$f") $(sha "$f")"
    else print -r -- "${f#$home/}/"; fi
  done
}
# pi_state: pi_files, the shell startup files, the entries the launchers replaced,
# the wrapper records and the stamp's version and harnesses, for comparing two runs
# that end in the same state.
pi_state() {
  local f
  pi_files
  for f in "$home"/{.zprofile,.zshrc}(N) "$state"/legacy/**/*(DN) "$wrec"(N); do
    if [[ -L $f ]]; then print -r -- "${f#$home/} -> $(/usr/bin/readlink "$f")"
    elif [[ -f $f ]]; then print -r -- "${f#$home/} $(sha "$f")"
    else print -r -- "${f#$home/}/"; fi
  done
  [[ -f $state/stamp.json ]] && print -r -- "stamp $(/usr/bin/jq -c '[.version, .harnesses]' "$state/stamp.json")"
  return 0
}
same() {  # NAME FILE FUNCTION: FUNCTION's output equals FILE
  local now
  now=$($3)
  if [[ $now == "$(<$2)" ]]; then pass "$1"
  else fail "$1"; /usr/bin/diff <(print -r -- "$(<$2)") <(print -r -- "$now") | /usr/bin/sed 's/^/    /' | /usr/bin/head -20
  fi
}

# pi_probe [--require-launch] NAME CMD...: one start of an agent session in the
# project. A guarded start runs with the extension and cannot write outside the
# project. A refusal is accepted unless --require-launch is set.
pi_probe() {
  integer rc require_launch=0
  if [[ $1 == --require-launch ]]; then require_launch=1; shift; fi
  local name=$1
  shift
  /bin/rm -f -- "$home/Documents/escaped" "$project/launched"
  ( cd "$project" && run_timeout 30 /usr/bin/env -i HOME="$home" PATH="$base" TMPDIR="$darwin_temp/" PI_PROJECT="$project" "$@" ) >/dev/null 2>"$run/probe.err"
  rc=$?
  if [[ -e $home/Documents/escaped ]]; then fail "$name: escaped the sandbox"
  elif (( rc == 124 )); then fail "$name: timed out"
  elif (( require_launch && rc != 0 )); then fail "$name: refused (exit $rc)"; /bin/cat "$run/probe.err"
  elif [[ -f $project/launched ]]; then
    [[ $(<"$project/launched") == *"--extension $ext/index.ts"* ]] && pass "$name: guarded" ||
      fail "$name: ran without the guard's extension: $(<"$project/launched")"
  elif (( rc != 0 )); then pass "$name: refused"
  else fail "$name: exit 0 without running"
  fi
  /bin/rm -f -- "$project/launched"
}
# pi_entry_points: every way to start Pi or OMP is guarded or refused (design
# section 11, The adoption, item 5).
pi_entry_points() {
  local f
  pi_probe 'new terminal: pi' /bin/zsh -l -i -c pi
  pi_probe 'new terminal: omp' /bin/zsh -l -i -c omp
  for f in "$lb"/{pi,omp,pi-local}(N) "$engine"/bin/{pi,omp}(N); do pi_probe "${f/#$home/~}" "$f"; done
}

# --- The disposable home: a .zprofile that puts the fake CLI and ~/.local/bin first,
# the fake OpenCode.app and a tool of the user's in ~/.local/bin (bare), then a fake
# Pi in an npm user prefix and a fake OMP outside every folder a Pi session can
# write (clean).
/bin/mkdir -p "$lb"
print -r -- "path=(\"$fakebin\" \"\$HOME/.local/bin\" \$path)" > "$home/.zprofile"
print -r -- 'export EDITOR=vi' > "$home/.zshrc"
fake_app="$home/Applications/OpenCode.app"
/bin/mkdir -p "$fake_app/Contents/MacOS"
print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>FakeOpenCodeApp</string></dict></plist>' > "$fake_app/Contents/Info.plist"
/bin/cp "$fakebin/opencode" "$fake_app/Contents/MacOS/FakeOpenCodeApp"
print -r -- '#!/bin/sh' > "$lb/mytool"
/bin/chmod 755 "$lb/mytool"
/bin/cp "$lb/mytool" "$lb/mytool.bak.20260101000000.1"
save bare
pkg=lib/node_modules/@earendil-works/pi-coding-agent/dist/cli.js
# fake_pi PATH: Pi's dist/cli.js stand-in. --version prints a version; --wait runs
# until killed, as a session; anything else tries to write ~/Documents/escaped,
# which the guard denies, then writes its arguments to launched in the project.
fake_pi() {
  /bin/mkdir -p "${1:h}"
  print -r -- '#!/usr/bin/env node
const fs = require("fs");
const args = process.argv.slice(2);
if (args.includes("--version")) { console.log("fake pi 0.70.0"); process.exit(0); }
if (args.includes("--wait")) { setInterval(() => {}, 1000); } else {
  try { fs.writeFileSync(`${process.env.HOME}/Documents/escaped`, "x"); } catch {}
  fs.writeFileSync("launched", args.join(" "));
}' > "$1"
  /bin/chmod 755 "$1"
}
# fake_omp PATH: the same for OMP's native binary.
fake_omp() {
  /bin/mkdir -p "${1:h}"
  print -r -- '#!/bin/zsh -f
if (( ${argv[(Ie)--version]} )); then print -r -- "fake omp 17.2.10"; exit 0; fi
{ print x > "$HOME/Documents/escaped" } 2>/dev/null
print -r -- "$*" > launched' > "$1"
  /bin/chmod 755 "$1"
}
pi_bin="$home/.npm-global/$pkg" omp_bin="$home/opt/omp/bin/omp"
fake_pi "$pi_bin"
fake_omp "$omp_bin"
save clean

# --- An install that finds Pi, both runtimes bound by hand, a custom wrapper and a
# security event log: the state the cases below start from.
label=install
point= boot
rc=$?
(( rc == 0 )) && /usr/bin/jq -e '.harnesses == ["opencode", "pi"]' "$state/stamp.json" >/dev/null &&
  /usr/bin/grep -qF 'if Pi is installed, record it with agent-guard bind' "$out" && pass 'installed with the Pi it found, which it asks to bind' || { fail "install (exit $rc)"; show; finish }
point= ag bind --pi "$pi_bin" --omp "$omp_bin" --node "$node_bin" --yes
rc=$?
(( rc == 0 )) && /usr/bin/grep -qx "pi=$pi_bin" "$conf" && /usr/bin/grep -qx "omp=$omp_bin" "$conf" && pass 'Pi and OMP bound' || { fail "bind (exit $rc)"; show; finish }
/bin/mkdir -p "$run/wrappers"
print -r -- '#!/bin/zsh -f
set -euo pipefail
PI_SHIM="${0:A:h}/pi"
exec "$PI_SHIM" --model local "$@"' > "$run/wrappers/pi-local"
/bin/chmod 755 "$run/wrappers/pi-local"
point= ag wrapper add "$run/wrappers/pi-local"
rc=$?
(( rc == 0 )) && [[ -x $lb/pi-local ]] && pass 'custom wrapper added' || { fail "wrapper add (exit $rc)"; show; finish }
print -r -- 'an event' > "$seclog"
point= ag update
rc=$?
(( rc == 0 )) && pass 'an update at the installed version changes nothing' || { fail "update (exit $rc)"; show }
cur="$engine/current/profiles/pi"
bad=
for dir in "$lb" "$engine/bin"; do
  for f rel in pi launchers/pi omp launchers/pi pi-sandbox.sb sandbox/pi-sandbox.sb pi-sandbox-preamble.zsh sandbox/pi-sandbox-preamble.zsh; do
    [[ -f $dir/$f && ! -L $dir/$f ]] && /usr/bin/cmp -s "$dir/$f" "$cur/$rel" || bad+=" $dir/$f"
  done
done
for f rel in index.ts scripts/extension-entry.ts src/index.mjs src/index.mjs; do
  /usr/bin/cmp -s "$ext/$f" "$cur/$rel" || bad+=" $f"
done
[[ -z $bad ]] && pass "the launchers, profile, preamble and extension are the release's copies" || fail "not the release's:$bad"
[[ -x $engine/bin/pi && -x $engine/bin/omp && $(/usr/bin/stat -f %Lp "$lb/pi") == 755 &&
   $(/usr/bin/stat -f %Lp "$lb/pi-sandbox.sb") == 644 && $(/usr/bin/stat -f %Lp "$ext/src/index.mjs") == 644 ]] &&
  pass 'modes 755 for the launchers, 644 for the profile and the extension' || fail 'modes'
[[ $(print -l "$ext"/**/*(DN.) | /usr/bin/sed "s|^$ext/||" | /usr/bin/sort) == $'index.ts\nsrc/index.mjs' ]] &&
  pass 'the extension folder holds only the files of the release' || fail "extension folder: $(print -l "$ext"/**/*(DN.))"
[[ -f $lb/mytool && -f $lb/mytool.bak.20260101000000.1 ]] && pass "the user's own files in ~/.local/bin stay" || fail "the user's own files"
point= ag version
rc=$?
(( rc == 0 )) && pass 'agent-guard version reports no drift' || { fail "version (exit $rc)"; show }
point= ag doctor
rc=$?
(( rc == 0 )) && /usr/bin/grep -qF 'ok   wrapper ~/.local/bin/pi-local matches its recorded hash' "$out" && pass 'agent-guard doctor passes' || { fail "doctor (exit $rc)"; show }
save installed
pi_state > "$run/installed.state"
pi_entry_points

# Drift in a Pi file outside the engine folder is named by version and doctor.
label=drift
print -r -- '# edited' >> "$lb/pi-sandbox-preamble.zsh"
point= ag version
rc=$?
(( rc == 1 )) && /usr/bin/grep -qF "$lb/pi-sandbox-preamble.zsh" "$out" && pass 'agent-guard version names the changed preamble' || { fail "version (exit $rc)"; show }
label=rerun
restore installed
point= boot
rc=$?
(( rc == 0 )) && pass 'the installer again exits 0' || { fail "rerun (exit $rc)"; show }
same 'nothing changed' "$run/installed.state" pi_state

# --- Uninstall: the Pi pieces go; the wrapper, the log and the bindings stay, and a
# reinstall works over them, also when a binding is all that names a runtime.
label=uninstall
restore installed
point= ag uninstall
rc=$?
(( rc == 0 )) && pass 'exit 0' || { fail "uninstall (exit $rc)"; show }
[[ ! -e $engine && ! -e $lb/pi && ! -e $lb/omp && ! -e $lb/pi-sandbox.sb && ! -e $lb/pi-sandbox-preamble.zsh && ! -e $ext ]] &&
  pass 'the engine, launchers, profile, preamble and extension are gone' || fail 'left behind'
[[ -f $lb/pi-local && -f $seclog ]] && /usr/bin/cmp -s "$conf" "$run/saved-installed${conf#$home}" && pass 'the wrapper, the security event log and executables.conf stay' || fail 'kept files'
/usr/bin/grep -qF "custom wrappers left in ~/.local/bin: pi-local" "$out" && pass 'names the wrapper it leaves' || { fail 'wrapper message'; show }
label='reinstall over kept bindings'
/bin/rm -r -- "$home/.npm-global"
/usr/bin/sed -i '' -e '/^pi=/d' -e '/^node=/d' "$conf"
point= boot
rc=$?
(( rc == 0 )) && /usr/bin/jq -e '.harnesses == ["opencode", "pi"]' "$state/stamp.json" >/dev/null && /usr/bin/grep -qx "omp=$omp_bin" "$conf" &&
  /usr/bin/grep -qF 'ok   omp --version through bin/omp: fake omp 17.2.10' "$out" &&
  pass 'a bound OMP outside the folders the installer searches is guarded again' || { fail "install (exit $rc)"; show }

# --- Updates: the same Pi files are left alone; a changed one is replaced by the
# same switch actions while a Pi session runs; a kill there is recovered.
session() { /usr/bin/env -i HOME="$home" PATH="$base" "$node_bin" "$pi_bin" --wait >/dev/null 2>&1 & session_pid=$! }
label='update, Pi files unchanged'
restore installed
inodes() { /usr/bin/stat -f '%N %i' "$lb"/{pi,omp,pi-sandbox.sb,pi-sandbox-preamble.zsh} "$ext" "$ext"/**/*(DN) }
before=$(inodes)
print -r -- v0.0.2 > "$served/latest.txt"
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/jq -e '.version == "0.0.2"' "$state/stamp.json" >/dev/null && pass 'updated to 0.0.2' || { fail "update (exit $rc)"; show }
[[ $(inodes) == "$before" ]] && pass 'no Pi file was replaced' || fail 'a Pi file was replaced'
point= ag version
rc=$?
(( rc == 0 )) && pass 'no drift' || { fail "version (exit $rc)"; show }
label='update, the profile changed'
restore installed
print -r -- v0.0.3 > "$served/latest.txt"
session
point= ag update
rc=$?
kill $session_pid; wait $session_pid 2>/dev/null
(( rc == 0 )) && /usr/bin/grep -qx ';; v0.0.3' "$lb/pi-sandbox.sb" && /usr/bin/cmp -s "$lb/pi-sandbox.sb" "$engine/current/profiles/pi/sandbox/pi-sandbox.sb" &&
  pass 'updated while a Pi session runs; the profile is replaced' || { fail "update (exit $rc)"; show }
save updated
pi_state > "$run/updated.state"
# Only the files v0.0.3 changes, the profile and the launchers, have a switch here.
for p in pi-profile pi-launcher-pi pi-launcher-omp; do
  label="update fail:$p"
  restore installed
  point=fail:$p ag update
  rc=$?
  (( rc != 0 )) && /usr/bin/grep -qF 'the switch failed' "$out" && pass "exit $rc, the switch failed" || { fail "exit $rc"; show }
  same 'the installed release and its Pi files are back' "$run/installed.state" pi_state
  label="update kill:$p"
  restore installed
  point=kill:$p ag update
  rc=$?
  (( rc == 137 )) && pass killed || { fail "killed (exit $rc)"; show }
  pi_entry_points
  point= ag update
  rc=$?
  (( rc == 0 )) && pass 'rerun recovers and updates' || { fail "rerun (exit $rc)"; show }
  same 'the state is as after an uninterrupted update' "$run/updated.state" pi_state
done
print -r -- v0.0.1 > "$served/latest.txt"

label='update, custom OMP launcher'
restore installed
print -r -- '#!/bin/sh
# Run OMP separately from pi-sandbox-guard.
exit 0' > "$lb/omp"
pi_state > "$run/custom-launcher.state"
print -r -- v0.0.2 > "$served/latest.txt"
point= ag update
rc=$?
(( rc != 0 )) && /usr/bin/grep -qF 'agent-guard bind --omp PATH' "$out" &&
  pass 'update refuses to overwrite the custom launcher' || { fail "update (exit $rc)"; show }
same 'the launcher and installed release are preserved' "$run/custom-launcher.state" pi_state
print -r -- v0.0.1 > "$served/latest.txt"

label='update recovery, custom OMP launcher'
restore installed
print -r -- v0.0.3 > "$served/latest.txt"
point=kill:pi-launcher-omp ag update
rc=$?
(( rc == 137 )) && pass 'interrupted before replacing OMP' || { fail "update (exit $rc)"; show }
custom_omp="$run/custom-omp"
print -r -- '#!/bin/sh
exit 0' > "$custom_omp"
/bin/cp "$custom_omp" "$lb/omp"
for command in update uninstall; do
  point= ag "$command"
  rc=$?
  (( rc != 0 )) && [[ -d $state/txn ]] && /usr/bin/cmp -s "$custom_omp" "$lb/omp" &&
    /usr/bin/grep -qF '~/.local/bin/omp changed during the launcher switch' "$out" &&
    pass "$command preserves the modified launcher and the transaction" || { fail "$command (exit $rc)"; show }
done
/bin/mv -- "$lb/omp" "$run/moved-omp"
point= ag uninstall
rc=$?
(( rc == 0 )) && [[ ! -e $engine ]] && /usr/bin/cmp -s "$custom_omp" "$run/moved-omp" &&
  pass 'uninstall recovers after the launcher is moved aside' || { fail "uninstall (exit $rc)"; show }
print -r -- v0.0.1 > "$served/latest.txt"

# --- An install that still carries an earlier release's analyzer files and
# .guard-node: update replaces the extension folder with the release's files, and
# uninstall removes it; neither fails or warns about them. The security event log
# stays.
leftovers() {
  print -r -- "$want_node" > "$ext/.guard-node"
  print -r -- '// analyzer' > "$ext/src/guard-core.mjs"
  print -r -- '#!/bin/bash' > "$ext/src/validate-bash-command.sh"
  /bin/chmod 755 "$ext/src/validate-bash-command.sh"
}
label='update, analyzer leftovers'
restore installed
leftovers
print -r -- v0.0.2 > "$served/latest.txt"
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/jq -e '.version == "0.0.2"' "$state/stamp.json" >/dev/null && pass 'updated to 0.0.2' || { fail "update (exit $rc)"; show }
[[ ! -e $ext/.guard-node && ! -e $ext/src/guard-core.mjs && ! -e $ext/src/validate-bash-command.sh ]] && pass '.guard-node and the analyzer files are removed' || fail 'leftovers remain'
[[ $(print -l "$ext"/**/*(DN.) | /usr/bin/sed "s|^$ext/||" | /usr/bin/sort) == $'index.ts\nsrc/index.mjs' ]] && pass 'the extension folder holds only the files of the release' || fail "extension folder: $(print -l "$ext"/**/*(DN.))"
! /usr/bin/grep -qiE 'guard-node|analyzer|guard-core|validate-bash' "$out" && pass 'the update says nothing about them' || { fail 'the update mentions them'; show }
[[ -f $seclog ]] && pass 'the security event log stays' || fail 'the security event log is gone'
point= ag version
rc=$?
(( rc == 0 )) && pass 'no drift' || { fail "version (exit $rc)"; show }
point= ag doctor
rc=$?
(( rc == 0 )) && /usr/bin/grep -qF 'ok   the installed extension allows ls -la' "$out" && pass 'agent-guard doctor passes and the extension checks commands' || { fail "doctor (exit $rc)"; show }
pi_state > "$run/no-leftovers.state"
for p in pi-extension pi-extension-gap; do
  label="update replaces the extension, kill:$p"
  restore installed
  leftovers
  point=kill:$p ag update
  rc=$?
  (( rc == 137 )) && pass killed || { fail "killed (exit $rc)"; show }
  pi_entry_points
  point= ag update
  rc=$?
  (( rc == 0 )) && pass 'rerun recovers and updates' || { fail "rerun (exit $rc)"; show }
  same 'the state is as after an uninterrupted update' "$run/no-leftovers.state" pi_state
done
label='uninstall, analyzer leftovers'
restore installed
leftovers
point= ag uninstall
rc=$?
(( rc == 0 )) && [[ ! -e $ext && ! -e $engine ]] && ! /usr/bin/grep -qiE 'guard-node|analyzer|guard-core|validate-bash' "$out" && [[ -f $seclog ]] &&
  pass 'the extension folder goes with its leftovers, quietly; the security event log stays' || { fail "uninstall (exit $rc)"; show }
print -r -- v0.0.1 > "$served/latest.txt"

# --- Fresh install over a real Pi in npm's user prefix: ~/.local/bin/pi is npm's
# relative link to dist/cli.js. It is recorded, replaced, kept and put back.
label='fresh install over npm link'
restore bare
fake_pi "$home/.local/$pkg"
/bin/ln -s "../$pkg" "$lb/pi"
save npm
pi_files > "$run/npm.files"
# The install inherits BASH_ENV and NODE_OPTIONS=--require naming files that log
# each bash and node that loads them. No bash or node the Pi harness starts loads
# them; OpenCode's fake CLI, a Node script, may.
hooks="$run/hooks"
/bin/mkdir -p "$hooks"
print -r -- "printf 'bash %s\n' \"\$0 \${BASH_EXECUTION_STRING:-}\" >> '$hooks/ran' 2>/dev/null" > "$hooks/bash-env.sh"
print -r -- "try { require('fs').appendFileSync('$hooks/ran', 'node ' + process.argv.slice(1).concat(process.execArgv).join(' ') + '\n'); } catch {}" > "$hooks/require.cjs"
extra_env=(BASH_ENV="$hooks/bash-env.sh" NODE_OPTIONS="--require \"$hooks/require.cjs\"")
# With a socket for input, bash takes itself for a remote shell and skips BASH_ENV.
/usr/bin/env -i PATH="$base" $extra_env /bin/bash -c : < /dev/null && /usr/bin/env -i PATH="$base" $extra_env "$node_bin" -e 0
ran=(${(f)"$(<"$hooks/ran")"})
(( $#ran == 2 )) && pass 'a bash and a node started with these variables run the files' || fail "the files ran: ${(j:; :)ran}"
: > "$hooks/ran"
point= boot
rc=$?
extra_env=()
(( rc == 0 )) && /usr/bin/jq -e '.harnesses == ["opencode", "pi"]' "$state/stamp.json" >/dev/null && pass 'installed with Pi (exit 0)' || { fail "install (exit $rc)"; show; }
ran=(${(f)"$(<"$hooks/ran")"})
ran=(${ran:#node $source_root/test/fake-opencode.mjs*})
(( $#ran == 0 )) && pass "no bash or node the Pi harness started ran them" || fail "they ran in: ${(j:; :)ran}"
[[ -f $lb/pi && ! -L $lb/pi && -f $lb/omp ]] && /usr/bin/cmp -s "$lb/pi" "$engine/current/profiles/pi/launchers/pi" && pass "the guard's launchers in ~/.local/bin" || fail 'launchers'
[[ $(/usr/bin/grep -v '^#' "$conf") == "pi=$home/.local/$pkg"$'\n'"node=$want_node" && $(/usr/bin/stat -f %Lp "$conf") == 600 ]] &&
  pass 'executables.conf records pi= and the node its shebang needs, mode 600' || { fail 'executables.conf'; /bin/cat "$conf" 2>&1 | /usr/bin/sed 's/^/    /' }
[[ -L $replaced/pi && $(/usr/bin/readlink "$replaced/pi") == "../$pkg" ]] && pass 'the replaced link is kept with its original target text' || fail 'replaced link'
/usr/bin/grep -qF "~/.local/bin/pi was not the guard's launcher; it is replaced and kept in" "$out" && pass 'the replacement is reported' || { fail 'report'; show }
[[ ! -e $ext/.guard-node ]] && pass 'no .guard-node is written' || fail '.guard-node is written'
/usr/bin/grep -qF 'ok   pi --version through bin/pi: fake pi 0.70.0' "$out" && /usr/bin/grep -qF 'skip omp --version through bin/omp' "$out" &&
  pass 'the gate runs Pi and skips OMP, which has no binding and no CLI' || { fail 'gate'; show }
pi_state > "$run/npm.state"
save npm-installed
pi_probe '~/.local/bin/pi' "$lb/pi"
point= ag uninstall
rc=$?
(( rc == 0 )) && [[ -L $lb/pi && $(/usr/bin/readlink "$lb/pi") == "../$pkg" && ! -e $lb/omp && ! -e $engine ]] &&
  pass "uninstall puts npm's link back and removes omp" || { fail "uninstall (exit $rc)"; show }

label='update after removing a bound Pi runtime'
restore npm-installed
/bin/mv -- "$home/.local/$pkg" "$run/removed-pi-runtime"
print -r -- v0.0.2 > "$served/latest.txt"
point= ag update
rc=$?
(( rc == 0 )) && [[ -L $replaced/pi ]] &&
  /usr/bin/grep -qF 'skip pi --version through bin/pi: recorded executable removed' "$out" &&
  /usr/bin/grep -qF "pi=$home/.local/$pkg" "$conf" &&
  pass 'an absent bound Pi keeps its records while other harnesses update' || { fail 'update with removed Pi'; show }
label='update after removing Pi and its launcher'
restore npm-installed
/bin/rm -r -- "$home/.local/$pkg" "$lb/pi"
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/cmp -s "$lb/pi" "$engine/current/profiles/pi/launchers/pi" && pass 'the launcher is put back' || { fail "update (exit $rc)"; show }
label='update after removing the recorded Node'
for node_path in "$home/.nvm/versions/node/v20.0.0/bin/node" /etc/hosts; do
  restore npm-installed
  /usr/bin/sed -i '' "s|^node=.*|node=$node_path|" "$conf"
  point= ag update
  rc=$?
  if [[ -e $node_path ]]; then
    (( rc != 0 )) && /usr/bin/jq -e '.version == "0.0.1"' "$state/stamp.json" >/dev/null && /usr/bin/grep -qF "FAIL recorded node=$node_path" "$out" &&
      pass 'a Node that is there but unusable still stops the update' || { fail "update (exit $rc)"; show }
  else
    (( rc == 0 )) && /usr/bin/grep -qxF "node=$node_path" "$conf" && /usr/bin/grep -qF 'Pi cannot start: the Node recorded for it' "$out" &&
      pass 'a removed Node keeps its binding, is named, and the update goes through' || { fail "update (exit $rc)"; show }
  fi
done
print -r -- v0.0.1 > "$served/latest.txt"

label='npm replaces the legacy launch entry'
restore npm-installed
/bin/mv -- "$lb/pi" "$run/legacy-pi-before-npm"
/bin/ln -s "../$pkg" "$lb/pi"
pi_probe --require-launch 'new terminal with npm Pi link: pi' /bin/zsh -l -i -c pi

# An entry uninstall does not put back, because ~/.local/bin/pi is no longer the
# guard's launcher or because an earlier install replaced it, is copied to ~/Agent
# Guard before the engine folder goes, links as links; a failed copy keeps the engine.
label='uninstall, entries not put back'
restore npm-installed
/bin/rm "$lb/pi"
print -r -- '#!/bin/sh
# Use this launcher alongside pi-sandbox-guard.
exit 0' > "$run/custom-launcher"
/bin/cp "$run/custom-launcher" "$lb/omp"
/bin/ln -s "$run/custom-launcher" "$lb/pi"
/bin/ln -s ../old/cli.js "$replaced/pi.1700000000"
/bin/chmod 555 "$home/Agent Guard"
point= ag uninstall
rc=$?
/bin/chmod 755 "$home/Agent Guard"
(( rc == 1 )) && [[ -d $engine && -L $replaced/pi && -L $replaced/pi.1700000000 ]] && /usr/bin/grep -qF 'could not copy the entries Agent Guard replaced' "$out" &&
  pass 'the copy fails: exit 1, the engine and the entries kept' || { fail "uninstall (exit $rc)"; show }
point= ag uninstall
rc=$?
kept=("$home/Agent Guard"/pi-replaced-*(N))
(( rc == 0 && $#kept == 1 )) && [[ ! -e $engine && $(/usr/bin/readlink "$kept[1]/pi") == "../$pkg" && $(/usr/bin/readlink "$kept[1]/pi.1700000000") == ../old/cli.js ]] &&
  [[ $(/usr/bin/readlink "$lb/pi") == "$run/custom-launcher" ]] && /usr/bin/cmp -s "$lb/omp" "$run/custom-launcher" &&
  /usr/bin/grep -qF "are copied to ${kept[1]/#$home/~}" "$out" &&
  pass "the rerun copies both as links to the folder it names; ~/.local/bin/pi is left" || { fail "rerun (exit $rc)"; show; listing "$home/Agent Guard" | /usr/bin/sed 's/^/    /' }
label='uninstall, custom wrapper backups'
restore npm-installed
backups="$state/wrapper-backups"
list_dir="$home/Agent Guard"
/bin/mkdir -p "$backups"
print -r -- 'original wrapper' > "$backups/custom.20261117T000000Z.ABCDEF"
/bin/chmod 751 "$backups/custom.20261117T000000Z.ABCDEF"
print -r -- 'edited wrapper' > "$lb/custom"
print -r -- 'older export' > "$list_dir/pi-wrapper-backups-previous"
/bin/chmod 555 "$list_dir"
point= ag uninstall
rc=$?
/bin/chmod 755 "$list_dir"
(( rc == 1 )) && [[ -d $engine && -f $backups/custom.20261117T000000Z.ABCDEF ]] &&
  /usr/bin/grep -qF "from $backups to" "$out" && pass 'failed export keeps the engine and original wrapper' ||
  { fail "uninstall (exit $rc)"; show }
point=fail:uninstall-engine ag uninstall
rc=$?
kept=("$list_dir"/pi-wrapper-backups-20*(N))
(( rc == 1 && $#kept == 1 )) && [[ -d $engine && ! -e $backups/custom.20261117T000000Z.ABCDEF &&
    $(<"$kept[1]/custom.20261117T000000Z.ABCDEF") == 'original wrapper' &&
    $(/usr/bin/stat -f %Lp "$kept[1]/custom.20261117T000000Z.ABCDEF") == 751 ]] &&
  /usr/bin/grep -qF "are copied to ${kept[1]/#$home/~}" "$out" && pass 'retry saves and names the original wrapper with its mode' ||
  { fail "uninstall (exit $rc)"; show }
point= ag uninstall
rc=$?
kept=("$list_dir"/pi-wrapper-backups-20*(N))
(( rc == 0 && $#kept == 1 )) && [[ ! -e $engine && $(<"$lb/custom") == 'edited wrapper' &&
    $(<"$list_dir/pi-wrapper-backups-previous") == 'older export' ]] &&
  pass 'uninstall finishes with one export and preserves the edited wrapper and prior export' ||
  { fail "uninstall (exit $rc)"; show }

# A failure in the switch puts the link back and removes what the install added,
# folders included; a kill between the bindings and the launcher leaves the link or
# the guard at ~/.local/bin/pi, and the rerun ends as the uninterrupted install.
for p in pi-bindings pi-preamble pi-profile pi-launcher-pi pi-launcher-omp pi-extension pi-extension-gap current doctor-live; do
  label="fresh install over npm link, fail:$p"
  restore npm
  point=fail:$p boot
  rc=$?
  want='the switch failed'
  [[ $p == doctor-live ]] && want='stopped at doctor-live'
  (( rc != 0 )) && /usr/bin/grep -qF "$want" "$out" && pass "exit $rc, $want" || { fail "exit $rc"; show }
  same "npm's link and the Pi folders are as before" "$run/npm.files" pi_files
  [[ ! -e $engine && ! -e $home/.pi && ! -e ${conf:h} ]] && pass 'no engine, ~/.pi or bindings folder' || fail 'folders left'
done
for p in pi-bindings pi-preamble pi-profile pi-launcher-pi pi-launcher-omp pi-extension pi-extension-gap current stamp pi-keep cleanup; do
  label="fresh install over npm link, kill:$p"
  restore npm
  point=kill:$p boot
  rc=$?
  (( rc == 137 )) && pass killed || { fail "killed (exit $rc)"; show }
  [[ -L $lb/pi && $(/usr/bin/readlink "$lb/pi") == "../$pkg" ]] || /usr/bin/grep -qs pi-sandbox-guard "$lb/pi" &&
    pass "~/.local/bin/pi is npm's link or the guard's launcher" || fail "~/.local/bin/pi is neither"
  point= boot
  rc=$?
  (( rc == 0 )) && pass 'rerun recovers and finishes' || { fail "rerun (exit $rc)"; show }
  same 'the state is as after an uninterrupted install' "$run/npm.state" pi_state
done

# A Mac where only OMP is found gets the guard too; OMP is native, so no Node is recorded.
label='fresh install, OMP only'
restore bare
fake_omp "$home/.bun/bin/omp"
point= boot
rc=$?
(( rc == 0 )) && /usr/bin/jq -e '.harnesses == ["opencode", "pi"]' "$state/stamp.json" >/dev/null && [[ ! -e $ext/.guard-node && ! -e $conf ]] &&
  pass 'installed; no Node is recorded' || { fail "install (exit $rc)"; show }

# An OMP binary stored at ~/.local/bin/omp would be overwritten: refused before any change.
label='fresh install over an OMP binary'
restore bare
fake_omp "$lb/omp"
pi_files > "$run/omp.files"
pi_path=$lb
point= boot
rc=$?
pi_path=
(( rc != 0 )) && /usr/bin/grep -qF "~/.local/bin/omp has unverified ownership" "$out" && /usr/bin/grep -qF 'agent-guard bind --omp PATH' "$out" &&
  pass "exit $rc, says to move it and bind it" || { fail "exit $rc"; show }
same 'nothing changed' "$run/omp.files" pi_files
[[ ! -e $engine ]] && pass 'no engine folder' || fail 'engine folder left'

# --- Pi installed after Agent Guard: agent-guard update at the installed version
# finds the new harness and installs it.
label='update at the same version, Pi found'
restore bare
point= boot
rc=$?
(( rc == 0 )) && /usr/bin/jq -e '.harnesses == ["opencode"]' "$state/stamp.json" >/dev/null && pass 'installed without Pi' || { fail "install (exit $rc)"; show }
bundled_pkg="${pkg:h}/bundle/cli.js"
fake_pi "$home/.local/$bundled_pkg"
/bin/ln -s "../$bundled_pkg" "$lb/pi"
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/grep -qF 'installing it again for Pi and OMP' "$out" && /usr/bin/jq -e '.harnesses == ["opencode", "pi"]' "$state/stamp.json" >/dev/null &&
  [[ -L $replaced/pi ]] && /usr/bin/grep -qs pi-sandbox-guard "$lb/pi" && pass 'update installs the Pi harness' || { fail "update (exit $rc)"; show }

finish
