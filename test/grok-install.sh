#!/bin/zsh
# The Grok harness in the installer (docs/DESIGN.md section 3, Grok): install over
# Grok's own link, a failure and a kill at each test point, the update, doctor,
# the link replaced behind the guard's back, and uninstall putting the original
# link back. Releases are served by test/release-server.mjs and installed with
# the one-line bootstrap into a disposable home with a fake OpenCode CLI
# (test/fake-opencode.mjs) and a stand-in grok. Runs outside any sandbox, from a
# checkout; needs Node.
emulate -L zsh
setopt no_unset pipe_fail extended_glob
unset AGENT_GUARD_RELEASE AGENT_GUARD_SANDBOXED OPENCODE_SANDBOXED
command -v node >/dev/null || { print -ru2 'Node is required for the release server and the fake OpenCode'; exit 1 }

mode=${1:-all}
case $mode in
  all|drift|removed|project) ;;
  *) print -ru2 'usage: test/grok-install.sh [drift|removed|project]'; exit 2 ;;
esac

source_root=${0:A:h:h}
adapter="$source_root/test/engines/zsh.mjs"
source "$source_root/test/lib.zsh"

run=$(/usr/bin/mktemp -d "$source_root/test/.run-grok-install-XXXXXX")
run=${run:A}
start_release_server
typeset -a exercised
finish() {
  label=coverage
  points_exercised Grok $grok_points
  stop_release_server
  end_run
}

new_home "$run/home"
home=$REPLY
engine="$home/Library/Application Support/AgentGuard"
state="$engine/state"
lb="$home/.local/bin"
grok="$home/.grok"
darwin_temp=${$(/usr/bin/getconf DARWIN_USER_TEMP_DIR):A}
fake_opencode
nodebin="$run/nodebin"
/bin/mkdir -p "$nodebin"
/bin/ln -s "$node_bin" "$nodebin/node"
base="$fakebin:$nodebin:/usr/bin:/bin:/usr/sbin:/sbin"

build "$source_root" 0.0.1 || { print -ru2 'cannot build v0.0.1'; finish }
if [[ $mode != (drift|project) ]]; then
  build "$source_root" 0.0.2 || { print -ru2 'cannot build v0.0.2'; finish }
fi
print -r -- v0.0.1 > "$served/latest.txt"

point=
envv() { reply=(/usr/bin/env -i HOME="$home" PATH="$base" TMPDIR="$darwin_temp/" AG_TEST_POINT="$point") }
boot() {
  local text
  text=$(/usr/bin/curl -fsSL "$url/releases/download/${1:-v0.0.1}/install.sh") || return 99
  note_point
  envv
  run_timeout 600 $reply /bin/zsh -c "$text" install.sh --projects "$home/Projects" < /dev/null > "$run/out" 2>&1
}
ag() {
  note_point
  envv
  run_timeout 600 $reply "$engine/bin/agent-guard" "$@" < /dev/null > "$run/out" 2>&1
}
show() { print -r -- "$(<"$run/out")" | /usr/bin/sed 's/^/    | /' }

# The stand-in grok installed as Grok does: ~/.grok/bin/grok -> ../downloads/<file>,
# and ~/.local/bin/grok -> ~/.grok/bin/grok. It prints its version, or the
# arguments it was started with.
/bin/mkdir -p "$lb" "$grok/bin" "$grok/downloads"
print -r -- '#!/bin/zsh -f
if (( ${argv[(Ie)--version]} )); then print -r -- "grok 1.0.0"; exit 0; fi
print -r -- "argv:${(j:|:)@}"' > "$grok/downloads/grok-1.0.0"
/bin/chmod 755 "$grok/downloads/grok-1.0.0"
/bin/ln -s ../downloads/grok-1.0.0 "$grok/bin/grok"
/bin/ln -s "$grok/bin/grok" "$lb/grok"
print -r -- 'path=("$HOME/.local/bin" $path)' > "$home/.zshenv"
print -r -- "path=(\"$fakebin\" \$path)" > "$home/.zprofile"
print -r -- 'export EDITOR=vi' > "$home/.zshrc"
original=$(/usr/bin/readlink "$lb/grok")
restore() { /bin/chmod -R u+w "$home" 2>/dev/null; /bin/rm -r "$home"; /bin/cp -Rp "$run/saved-$1" "$home" }
save fresh

# grok_state: the link, the record, the replaced entry and the stamp's harnesses.
grok_state() {
  [[ -L $lb/grok ]] && print -r -- "link -> $(/usr/bin/readlink "$lb/grok")" || print -r -- "link absent"
  [[ -f $state/grok-executable ]] && print -r -- "record $(<"$state/grok-executable")" || print -r -- "record absent"
  [[ -L $state/grok-replaced/grok ]] && print -r -- "replaced -> $(/usr/bin/readlink "$state/grok-replaced/grok")" || print -r -- "replaced absent"
}

project_doctor() {
  local list="$home/Agent Guard/Guard List.txt" l rc
  /bin/cp "$list" "$run/list-before-doctor"
  print -r -- $'ALLOW\n@project\nREAD ONLY\nDENY' > "$list"
  (cd -q -- "$home" && ag doctor)
  rc=$?
  /bin/mv "$run/list-before-doctor" "$list"
  (( rc == 0 )) && pass 'doctor passes from home with @project enabled' || { fail "doctor (exit $rc)"; show }
  for l in "ok   ~/.local/bin/grok links to Agent Guard's launcher" 'ok   grok in a new terminal window resolves to' 'ok   grok in zsh -c resolves to' 'ok   Grok executable' 'ok   Grok settings write denied' 'ok   Grok launch configuration disables the sandbox and updater and requests no shared leader'; do
    /usr/bin/grep -qF -- "$l" "$run/out" && pass "doctor: $l" || { fail "doctor lacks: $l"; show }
  done
}

launcher_drift() {
  local rc
  label=drift
  /bin/rm "$lb/grok"
  /bin/ln -s "$original" "$lb/grok"
  # The login shell still finds the engine's bin via the installed PATH block.
  /bin/mv -- "$home/.zshenv" "$run/zshenv"
  ag doctor
  rc=$?
  /bin/mv -- "$run/zshenv" "$home/.zshenv"
  if (( rc == 1 )) &&
     /usr/bin/grep -qF 'ok   grok in a new terminal window resolves to' "$run/out" &&
     /usr/bin/grep -qF 'skip grok in zsh -c: not found' "$run/out" &&
     /usr/bin/grep -qF 'FAIL ~/.local/bin/grok is missing or has changed.' "$run/out"; then
    pass 'doctor reports the replaced link while a new terminal still finds the guard'
  else
    fail "doctor after the link was replaced (exit $rc)"; show
  fi
}

removed_runtime() {
  label='removed Grok runtime'
  /bin/rm -- "$grok/bin/grok"
  ag update --to v0.0.2 --no-prompt
  if (( $? == 0 )) && /usr/bin/jq -e '.tag == "v0.0.2" and .harnesses == ["opencode","grok"]' "$state/stamp.json" >/dev/null; then
    pass 'OpenCode updates while the removed Grok still has a saved link'
  else
    fail 'update after removing Grok'; show
  fi
  ag uninstall
  (( $? == 0 )) && [[ ! -e $engine && -L $lb/grok && $(/usr/bin/readlink "$lb/grok") == "$original" ]] &&
    pass 'uninstall restores the original dangling vendor link' || { fail 'uninstall after removing Grok'; show }
  label='deleted Grok, link included'
  restore fresh
  boot || { fail 'install'; show; return }
  save installed
  /bin/rm -r -- "$grok" "$lb/grok"
  ag update --to v0.0.2 --no-prompt
  (( $? == 0 )) && /usr/bin/jq -e '.tag == "v0.0.2"' "$state/stamp.json" >/dev/null && [[ $(/usr/bin/readlink "$lb/grok") == "$engine/bin/grok" ]] &&
    pass 'the update goes through and puts the guard link back' || { fail 'update after deleting Grok and its link'; show }
  restore installed
  /bin/rm -r -- "$grok" "$lb/grok"
  print -r -- 'not ours' > "$lb/grok"
  ag update --to v0.0.2 --no-prompt
  (( $? != 0 )) && [[ $(<"$lb/grok") == 'not ours' ]] && /usr/bin/jq -e '.tag == "v0.0.1"' "$state/stamp.json" >/dev/null &&
    pass 'an unknown file at the link still stops the update, unchanged' || { fail 'update with an unknown file at the link'; show }
}

label=install
boot
rc=$?
(( rc == 0 )) && pass 'installed (exit 0)' || { fail "install (exit $rc)"; show; finish }
if [[ $mode != all ]]; then
  case $mode in
    drift) launcher_drift ;;
    removed) removed_runtime ;;
    project) project_doctor ;;
  esac
  stop_release_server
  end_run
fi
rid=$(<"$engine/current/RELEASE")
[[ -L $lb/grok && $(/usr/bin/readlink "$lb/grok") == "$engine/bin/grok" ]] && pass '~/.local/bin/grok links to the launcher' || fail "link: $(grok_state)"
[[ $(<"$state/grok-executable") == "$grok/bin/grok" ]] && pass 'the real executable is recorded' || fail "record: $(grok_state)"
[[ -L $state/grok-replaced/grok && $(/usr/bin/readlink "$state/grok-replaced/grok") == "$original" ]] && pass 'the replaced link is kept' || fail "replaced: $(grok_state)"
/usr/bin/jq -e '.harnesses == ["opencode", "grok"] and (.links | has("'"$lb/grok"'"))' "$state/stamp.json" >/dev/null && pass 'the stamp lists grok and its link' || fail "stamp: $(/usr/bin/jq -c '[.harnesses, .links]' "$state/stamp.json")"
[[ $("$lb/grok" --version) == 'grok 1.0.0' && $(/usr/bin/head -1 "$home/Agent Guard/last-launch-grok.log") == "Agent Guard cli $rid "* ]] &&
  pass 'grok --version runs the real executable through the guard' || fail 'launch through the link'
[[ $("$lb/grok" -p hi) == 'argv:--sandbox|off|-p|hi' ]] && pass 'the arguments reach it with --sandbox off' || fail 'arguments'
[[ -f $engine/current/profiles/grok/args.zsh && -x $engine/current/bin/grok ]] && pass "the release holds Grok's files and bin/grok" || fail 'release files'
project_doctor
ag version
(( $? == 0 )) && pass 'version: no drift' || { fail 'version reports drift'; show }

label=update
grok_state > "$run/state.1"
print -r -- 'alias grok=/usr/bin/true' > "$home/.zlogin"
boot v0.0.2
rc=$?
(( rc == 0 )) && /usr/bin/grep -qF 'warn grok in a new terminal window resolves to a shell alias' "$run/out" &&
  pass 'update succeeds and warns about the shell alias' || { fail "update (exit $rc)"; show; finish }
[[ $(grok_state) == "$(<"$run/state.1")" ]] && pass 'link, record and replaced link are unchanged' || fail "state changed: $(grok_state)"
[[ $("$lb/grok" --version) == 'grok 1.0.0' ]] && pass 'grok still runs' || fail 'grok after update'
ag doctor
rc=$?
(( rc != 0 )) && /usr/bin/grep -qF 'FAIL grok in a new terminal window resolves to a shell alias' "$run/out" &&
  pass 'standalone doctor fails on the shell alias' || { fail "doctor with a shell alias (exit $rc)"; show }
/bin/rm -- "$home/.zlogin"

launcher_drift

label=uninstall
ag uninstall
rc=$?
(( rc == 0 )) && pass 'uninstalled (exit 0)' || { fail "uninstall (exit $rc)"; show }
[[ -L $lb/grok && $(/usr/bin/readlink "$lb/grok") == "$original" && ! -e $engine ]] && pass 'the original link is in place and the engine is gone' || fail "after uninstall: $(grok_state); engine $([[ -e $engine ]] && print present)"

label=reinstall
boot
(( $? == 0 )) && pass 'installed again' || { fail 'reinstall'; show; finish }
removed_runtime

# An entry in state/grok-replaced that uninstall does not put back, because the link
# was replaced or is gone or an earlier install replaced it (a time suffix), would go
# with the engine folder: it is copied to ~/Agent Guard/grok-replaced-<time> first.
for c in replaced missing suffixed; do
  label="uninstall, $c link"
  restore fresh
  boot || { fail "install for $c"; show; continue }
  case $c in
    replaced) /bin/rm "$lb/grok"; /bin/ln -s /usr/bin/true "$lb/grok" ;;
    missing) /bin/rm "$lb/grok" ;;
    suffixed) /bin/ln -s ../old/grok "$state/grok-replaced/grok.1700000000" ;;
  esac
  ag uninstall
  rc=$?
  kept=("$home/Agent Guard"/grok-replaced-*(N))
  (( rc == 0 && $#kept == 1 )) && [[ ! -e $engine ]] && /usr/bin/grep -qF "are copied to ${kept[1]/#$home/~}" "$run/out" ||
    { fail "uninstall (exit $rc)"; show; continue }
  case $c in
    replaced) [[ $(/usr/bin/readlink "$kept[1]/grok") == "$original" && $(/usr/bin/readlink "$lb/grok") == /usr/bin/true ]] && pass 'the original is copied and the replacing link is left' || fail 'replaced' ;;
    missing) [[ $(/usr/bin/readlink "$kept[1]/grok") == "$original" && ! -e $lb/grok && ! -L $lb/grok ]] && pass 'the original is copied and nothing is put at the path' || fail 'missing' ;;
    suffixed) [[ $(/usr/bin/readlink "$kept[1]/grok.1700000000") == ../old/grok && $(/usr/bin/readlink "$lb/grok") == "$original" ]] && pass 'the earlier copy is exported and the latest is put back' || fail 'suffixed' ;;
  esac
done

# A failure and a kill at each point leave the original link or a finished install.
for p in grok-binding grok-shim grok-keep; do
  label="fail:$p"
  restore fresh
  point="fail:$p"
  boot
  rc=$?
  point=
  if (( rc != 0 )) && [[ $(/usr/bin/readlink "$lb/grok") == "$original" && ! -e $engine/state/grok-executable ]]; then pass 'the install fails and rolls back to the original link, with no record'
  else
    # grok-keep runs after the stamp; the install is then finished by the next run.
    [[ $p == grok-keep ]] && (( rc != 0 )) && { boot; (( $? == 0 )) && [[ -L $state/grok-replaced/grok ]] && pass 'the next run finishes the keep step'; } || { fail "after a failure at $p (exit $rc): $(grok_state)"; show }
  fi
  label="kill:$p"
  restore fresh
  point="kill:$p"
  boot
  point=
  boot
  (( $? == 0 )) && [[ $(/usr/bin/readlink "$lb/grok") == "$engine/bin/grok" && $(<"$state/grok-executable") == "$grok/bin/grok" && -L $state/grok-replaced/grok ]] &&
    pass 'killed there, the next run leaves a working install' || { fail "after a kill at $p: $(grok_state)"; show }
  ag doctor
  (( $? == 0 )) && pass 'doctor passes after recovery' || { fail 'doctor after recovery'; show }
done

# Preserve operator changes made before either resume or rollback.
replacement="$run/replacement-grok"
/bin/cp -p /usr/bin/true "$replacement"
for caller in install uninstall; do
  label="recovery preserves replacement:$caller"
  restore fresh
  if [[ $caller == install ]]; then
    point=kill:grok-shim boot
  else
    point=kill:rc boot
  fi
  rc=$?
  (( rc == 137 )) && [[ -d $state/txn ]] || { fail "interrupted switch (exit $rc)"; show; continue }
  /bin/cp -p "$replacement" "$lb/grok.next" && /bin/mv -fh "$lb/grok.next" "$lb/grok" ||
    { fail 'cannot replace the Grok launcher'; continue }
  if [[ $caller == install ]]; then boot; else ag uninstall; fi
  rc=$?
  (( rc != 0 )) && [[ -d $state/txn && ! -L $lb/grok ]] && /usr/bin/cmp -s "$replacement" "$lb/grok" &&
    /usr/bin/grep -qF '~/.local/bin/grok changed during the launcher switch' "$run/out" &&
    pass 'recovery keeps the replacement and its journal' || { fail "recovery (exit $rc)"; show; continue }
  /bin/mv -- "$lb/grok" "$lb/grok.saved"
  boot
  rc=$?
  (( rc == 0 )) && [[ ! -e $state/txn && $(/usr/bin/readlink "$lb/grok") == "$engine/bin/grok" ]] &&
    /usr/bin/cmp -s "$replacement" "$lb/grok.saved" && pass 'installer finishes after the replacement is moved aside' ||
    { fail "retry (exit $rc)"; show }
done

# A regular executable of the user's at ~/.local/bin/grok, with no Grok install folder, is
# copied into the engine's state folder, which the record names, then replaced by the link
# and put back by uninstall. A failure or a kill at the copy leaves the file or a finished install.
label=file
restore fresh
/bin/rm "$lb/grok" "$grok/bin/grok"
print -r -- '#!/bin/sh
echo kept-stand-in' > "$lb/grok"
/bin/chmod 755 "$lb/grok"
boot
if (( $? == 0 )) && [[ -f $state/grok-replaced/grok && ! -L $state/grok-replaced/grok && -x $state/grok-kept/grok && $(<"$state/grok-executable") == "$state/grok-kept/grok" &&
    $(/usr/bin/readlink "$lb/grok") == "$engine/bin/grok" ]]; then pass 'a regular file is copied into the engine, replaced and kept'; else fail 'install over a file'; show; fi
ag doctor
(( $? == 0 )) && pass 'doctor passes with the kept executable' || { fail 'doctor with the kept executable'; show }
ag uninstall
[[ -f $lb/grok && ! -L $lb/grok && -x $lb/grok && $(<"$lb/grok") == $'#!/bin/sh\necho kept-stand-in' && ! -e $engine ]] && pass 'uninstall puts the file back' || fail 'file after uninstall'
for p in grok-kept grok-binding grok-shim; do
  label="file fail:$p"
  restore fresh
  /bin/rm "$lb/grok" "$grok/bin/grok"
  print -r -- '#!/bin/sh
echo kept-stand-in' > "$lb/grok"
  /bin/chmod 755 "$lb/grok"
  point="fail:$p"
  boot
  rc=$?
  point=
  (( rc != 0 )) && [[ -f $lb/grok && ! -L $lb/grok && ! -e $state/grok-kept && ! -e $state/grok-executable ]] && pass 'the install fails and rolls back to the file, with no copy and no record' || { fail "after a failure at $p (exit $rc): $(grok_state)"; show }
  label="file kill:$p"
  restore fresh
  /bin/rm "$lb/grok" "$grok/bin/grok"
  print -r -- '#!/bin/sh
echo kept-stand-in' > "$lb/grok"
  /bin/chmod 755 "$lb/grok"
  point="kill:$p"
  boot
  point=
  boot
  (( $? == 0 )) && [[ $(/usr/bin/readlink "$lb/grok") == "$engine/bin/grok" && -x $state/grok-kept/grok && $(<"$state/grok-executable") == "$state/grok-kept/grok" ]] &&
    pass 'killed there, the next run leaves a working install' || { fail "after a kill at $p: $(grok_state)"; show }
done
label=none
restore fresh
/bin/rm "$lb/grok" "$grok/bin/grok"
boot
(( $? == 0 )) && [[ ! -e $lb/grok && ! -e $state/grok-executable ]] && /usr/bin/jq -e '.harnesses == ["opencode"]' "$state/stamp.json" >/dev/null && pass 'without Grok nothing is installed for it' || { fail 'install without Grok'; show }

finish
