#!/bin/zsh
# Installer cases from design section 9.4 (step 4): B5, B8, the kill matrix,
# S1-S6, G1-G5, T1, T2, U1-U4, X1-X7 and P1-P5, the refusal of an older guard's
# install, and a Mac an earlier release moved from one. Builds test releases
# served by test/release-server.mjs and installs them in a disposable home with the
# fake CLI (test/fake-opencode.mjs) and a fake OpenCode.app; test/test.sh runs the
# installer with the real CLI. Runs outside any sandbox, from a checkout; needs Node.
emulate -L zsh
setopt no_unset pipe_fail extended_glob
unset AGENT_GUARD_RELEASE AGENT_GUARD_SANDBOXED OPENCODE_SANDBOXED XDG_CACHE_HOME
command -v node >/dev/null || { print -ru2 'Node is required for the release server and the fake CLI'; exit 1 }

source_root=${0:A:h:h}
adapter="$source_root/test/engines/zsh.mjs"
source "$source_root/test/lib.zsh"

run=$(/usr/bin/mktemp -d "$source_root/test/.run-install-XXXXXX")
run=${run:A}
start_release_server
finish() { stop_release_server; end_run }

new_home "$run/home"
home=$REPLY
engine="$home/Library/Application Support/AgentGuard"
state="$engine/state"
plugins="$home/.config/opencode/plugins"
plugin="$plugins/agent-guard.js"
cc="$home/.cc-safety-net/rules"
app="$home/Applications/Agent Guard.app"
cfg="$home/.config/opencode/opencode.json"
list="$home/Agent Guard/Guard List.txt"
out="$run/out"
original='{"model":"m","permission":{"bash":{"ls *":"allow","*":"ask"},"task":"ask"}}'

# The fake CLI, first on PATH.
fake_opencode
system_path=/usr/bin:/bin:/usr/sbin:/sbin
base="$fakebin:$system_path"
tpath=$base

# Releases: A (v0.0.1) from this checkout; B (v0.0.2) with another app icon, so an
# update rebuilds the app; v0.0.3-broken, B whose profile lets the guard write the
# engine's state folder (design A14).
build "$source_root" 0.0.1 || { print -ru2 'cannot build v0.0.1'; finish }
copy_source "$source_root" "$run/src-b"
print -n x >> "$run/src-b/profiles/opencode/assets/AgentGuard.icns"
build "$run/src-b" 0.0.2 || { print -ru2 'cannot build v0.0.2'; finish }
make_broken_source "$run/src-b" "$run/src-broken" || { fail 'cannot make the broken release'; finish }
build "$run/src-broken" 0.0.3-broken || { print -ru2 'cannot build v0.0.3-broken'; finish }
latest() { print -r -- "$1" > "$served/latest.txt" }

point=
# Extra environment for boot, such as AGENT_GUARD_APP=1.
boot_env=()
# boot TAG [ARGS...]: the one-liner with TAG's bootstrap, or the latest release's.
boot() {
  local tag=$1 u text
  shift
  u="$url/releases/download/$tag/install.sh"
  [[ $tag == latest ]] && u="$url/releases/latest/download/install.sh"
  text=$(/usr/bin/curl -fsSL "$u") || return 99
  run_timeout 180 /usr/bin/env -i HOME="$home" PATH="$tpath" AG_TEST_POINT="$point" "${boot_env[@]}" /bin/zsh -c "$text" install.sh "$@" < /dev/null > "$out" 2>&1
}
# ag ARGS...: the installed agent-guard command.
ag() {
  run_timeout 180 /usr/bin/env -i HOME="$home" PATH="$tpath" AG_TEST_POINT="$point" "$engine/bin/agent-guard" "$@" < /dev/null > "$out" 2>&1
}
stamp_version() { if [[ -f $state/stamp.json ]]; then /usr/bin/jq -r .version "$state/stamp.json"; else print -r -- absent; fi }
current_rid() { if [[ -f $engine/current/RELEASE ]]; then print -r -- "$(<"$engine/current/RELEASE")"; else print -r -- absent; fi }
one_block() {  # FILE: one complete agent-guard block
  [[ $(/usr/bin/grep -cFx '# >>> agent-guard >>>' "$1") == 1 && $(/usr/bin/grep -cFx '# <<< agent-guard <<<' "$1") == 1 ]]
}
strip_block() {  # FILE: FILE without its agent-guard block
  /usr/bin/sed '/^# >>> agent-guard >>>$/,/^# <<< agent-guard <<<$/d' "$1"
}

# The disposable home: a .zprofile that puts the fake CLI first, as a user's own
# PATH line would; a symlinked .zshrc with mode 600; an OpenCode config; a rule.json
# with another rule, an override and the agent-guard entry, and the unmodified
# factory rulebook an earlier release installed; the fake app.
/bin/mkdir -p "$home/dotfiles" "$cc/agent-guard"
print -r -- "path=(\"$fakebin\" \$path)" > "$home/.zprofile"
print -r -- 'export EDITOR=vi' > "$home/dotfiles/zshrc"
/bin/chmod 600 "$home/dotfiles/zshrc"
/bin/ln -s "$home/dotfiles/zshrc" "$home/.zshrc"
print -r -- "$original" > "$cfg"
print -r -- '{"version":1,"rules":["custom","agent-guard"],"overrides":{"custom/x":"off"},"transparent_wrappers":["env"]}' > "$cc/rule.json"
/bin/cp "$source_root/profiles/opencode/templates/cc-safety-net/rules/agent-guard/rulebook.json" "$cc/agent-guard/rulebook.json"
fake_app="$home/Applications/OpenCode.app"
/bin/mkdir -p "$fake_app/Contents/MacOS"
print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>FakeOpenCodeApp</string></dict></plist>' > "$fake_app/Contents/Info.plist"
/bin/cp "$fakebin/opencode" "$fake_app/Contents/MacOS/FakeOpenCodeApp"
pre="$run/clean.snapshot"
snapshot "$home" > "$pre"
/bin/cp "$home/.zprofile" "$run/clean-zprofile"
/bin/cp "$home/dotfiles/zshrc" "$run/clean-zshrc"
save clean

# A disowned startup helper can keep stdout open after the login shell exits.
label=lookup
(
  home="$run/lookup-home"
  /bin/mkdir -p "$home"
  print -r -- 'unsetopt GLOBAL_RCS' > "$home/.zshenv"
  print -r -- 'setopt NO_CLOBBER
/bin/sleep 10 &!
print -r -- $! >| "$HOME/helper.pid"
alias opencode=/usr/bin/true' > "$home/.zshrc"
  source "$source_root/engine/lookup.zsh"
  ag_shell_resolve opencode -l -i
  rc=$?
  [[ -s $home/helper.pid ]] || exit 1
  helper=$(<"$home/helper.pid")
  # The result arrived while the helper still held its descriptors.
  kill "$helper" 2>/dev/null && [[ $rc == 3 && $REPLY == 'a shell alias' ]]
) && pass 'terminal lookup finishes before a startup helper exits' || fail 'terminal lookup failed or waited for a startup helper'

# A fresh install must leave a foreign entry at the plugin destination alone.
label=plugin-slot
/bin/mkdir -p "$plugins"
for kind in file link; do
  if [[ $kind == file ]]; then print -r -- '// user plugin' > "$plugin"
  else /bin/ln -s "$home/missing-plugin.js" "$plugin"; fi
  boot v0.0.1 --projects "$home/Projects"
  rc=$?
  if (( rc != 0 )) && /usr/bin/grep -qF "would overwrite $plugin" "$out" &&
     { [[ $kind == file && ! -L $plugin && $(<"$plugin") == '// user plugin' ]] ||
       [[ $kind == link && $(/usr/bin/readlink "$plugin") == "$home/missing-plugin.js" ]]; }; then
    pass "install preserves a foreign plugin $kind"
  else fail "foreign plugin $kind (exit $rc)"; show; fi
  /bin/rm -- "$plugin"
done
restore clean
[[ ${1:-} != plugin-slot ]] || finish

# --- B8: a release's own bootstrap URL installs that release, whatever is latest.
# S4 and S6 on the result.
label=B8
latest v0.0.2
boot v0.0.1 --projects "$home/Projects"
rc=$?
if (( rc == 0 )); then pass 'v0.0.1 bootstrap installs while v0.0.2 is latest'; else fail "install v0.0.1 (exit $rc)"; show; finish; fi
[[ $(stamp_version) == 0.0.1 && $(<"$engine/current/VERSION") == 0.0.1 ]] && pass 'stamp and current name 0.0.1' || fail 'stamp and current name 0.0.1'
# No Pi, OMP or pi-sandbox-guard in the home: the Pi harness is not installed.
/usr/bin/jq -e '.harnesses == ["opencode"]' "$state/stamp.json" >/dev/null && [[ ! -e $home/.local/bin && ! -e $home/.pi && ! -e $engine/current/bin/pi ]] &&
  pass 'without Pi or OMP the stamp lists OpenCode alone and no Pi file is placed' || fail 'without Pi or OMP the stamp lists OpenCode alone and no Pi file is placed'
rid_a=$(current_rid)
label=S4
[[ -L $home/.zshrc && $(/usr/bin/readlink "$home/.zshrc") == "$home/dotfiles/zshrc" ]] && pass '.zshrc is still a link to its target' || fail '.zshrc is still a link'
[[ $(/usr/bin/stat -f %Lp "$home/dotfiles/zshrc") == 600 ]] && pass 'the target keeps mode 600' || fail 'the target keeps mode 600'
one_block "$home/dotfiles/zshrc" && one_block "$home/.zprofile" && pass 'one PATH block in the target and in .zprofile' || fail 'one PATH block each'
/usr/bin/grep -qFx 'export EDITOR=vi' "$home/dotfiles/zshrc" && pass "the target keeps its contents" || fail "the target keeps its contents"
label=S6
/usr/bin/jq -e '.rules == ["custom"] and .overrides == {"custom/x": "off"} and (.transparent_wrappers | index("timeout") != null)' "$cc/rule.json" >/dev/null &&
  pass 'rule.json keeps the other rule and its override, gains the wrappers and loses agent-guard' || fail 'rule.json keeps the other rule and its override, gains the wrappers and loses agent-guard'
[[ ! -e $cc/agent-guard ]] && pass 'the unmodified factory rulebook is removed' || fail 'the unmodified factory rulebook is removed'
label=S7
icon=$(/usr/bin/plutil -extract CFBundleIconFile raw "$app/Contents/Info.plist")
[[ $icon == *.icns ]] || icon+=.icns
/usr/bin/cmp -s "$app/Contents/Resources/$icon" "$source_root/profiles/opencode/assets/AgentGuard.icns" &&
  pass 'the bundle-selected icon matches Agent Guard artwork' || fail 'the bundle-selected icon differs from Agent Guard artwork'
usage='OpenCode asked for this while running inside Agent Guard. Agent Guard does not use it itself.'
/usr/bin/plutil -convert json -o - "$app/Contents/Info.plist" |
  /usr/bin/jq -e --arg t "$usage" '[to_entries[] | select(.key | endswith("UsageDescription"))] | length == 11 and all(.value == $t)' >/dev/null &&
  /usr/bin/codesign --verify --strict "$app" 2>/dev/null &&
  pass 'all 11 usage strings carry the new text and the signature verifies' || fail 'usage strings or signature'
# Drain codesign output: grep -q can cause SIGPIPE and a false failure under pipe_fail.
/usr/bin/codesign -dv "$app" 2>&1 | /usr/bin/grep -E '^CodeDirectory .* flags=0x[0-9a-f]+\([^)]*runtime' >/dev/null &&
  /usr/bin/codesign -d --entitlements - --xml "$app" 2>/dev/null | /usr/bin/plutil -convert json -o - - |
  /usr/bin/jq -e 'keys == ["com.apple.security.automation.apple-events", "com.apple.security.device.camera",
    "com.apple.security.personal-information.addressbook", "com.apple.security.personal-information.calendars",
    "com.apple.security.personal-information.location", "com.apple.security.personal-information.photos-library"]
    and all(.[]; . == true)' >/dev/null &&
  pass 'the app has the hardened runtime and every resource-access entitlement but audio input' || fail 'hardened runtime or entitlements'
# A change to the privacy text, the signing options or the entitlements alone rebuilds an
# existing app; without the entitlements file, ag_app_decide fails.
decided=$( (
  source "$source_root/installer/lib.zsh"
  t="$run/decide/tree"
  /bin/mkdir -p "$t/profiles/opencode" && /bin/cp -R "$source_root/profiles/opencode/assets" "$t/profiles/opencode/" || exit 1
  /usr/bin/ditto "$app" "$run/decide/App.app" || exit 1
  ag_tree=$t engine="$run/decide/engine" bundle_id=test.bundle app="$run/decide/App.app" stamp="$run/decide/stamp.json"
  system_app="$run/decide/System App.app"
  keep() { ag_app_decide || exit 1; print -r -- "{\"app_inputs\":\"$ag_app_inputs\"}" > "$stamp" }
  keep; ag_app_decide; print -n "$ag_app_rebuild "
  ag_app_usage_text() { REPLY='another sentence' }
  ag_app_decide; print -n "$ag_app_rebuild "
  keep; ag_app_sign_options() { reply=() }
  ag_app_decide; print -n "$ag_app_rebuild "
  keep; print >> "$t/profiles/opencode/assets/AgentGuard.entitlements"
  ag_app_decide; print -n "$ag_app_rebuild "
  /bin/rm -f "$t/profiles/opencode/assets/AgentGuard.entitlements"
  ag_app_decide 2>/dev/null; print -n $?
) )
[[ $decided == '0 1 1 1 1' ]] && pass 'privacy text, signing options and entitlements each rebuild a matching app; a missing entitlements file fails' ||
  fail "ag_app_decide: '$decided'"
save A
snapshot "$home" > "$run/A.snapshot"

# Reinstalling the same recipe repairs a broken installed app.
label='reinstall repairs app'
app_exec=$(/usr/bin/plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")
for damage in executable signature; do
  restore A
  recipe=$(/usr/bin/jq -r .app_inputs "$state/stamp.json")
  case $damage in
    (executable) /bin/rm -- "$app/Contents/MacOS/$app_exec" ;;
    (signature) print -r -- damaged >> "$app/Contents/Resources/Scripts/main.scpt" ;;
  esac
  point= boot v0.0.1
  rc=$?
  (( rc == 0 )) && [[ -x $app/Contents/MacOS/$app_exec && $(/usr/bin/jq -r .app_inputs "$state/stamp.json") == "$recipe" ]] &&
    /usr/bin/codesign --verify --strict "$app" 2>/dev/null && pass "same recipe repairs the app's $damage" ||
    { fail "repair app $damage (exit $rc)"; show }
done
restore A

# --- The native app: with it installed, or with --native-app, the installer never
# builds, replaces, removes or hashes the AppleScript applet, and with AGENT_GUARD_APP=1
# it prints stage lines.
label=native-app
make_native() {
  /bin/rm -rf "$app"
  /bin/mkdir -p "$app/Contents/MacOS"
  print -r -- '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>AgentGuard</string><key>AGNativeApp</key><true/></dict></plist>' > "$app/Contents/Info.plist"
  print -r -- '#!/bin/sh' > "$app/Contents/MacOS/AgentGuard"
  /bin/chmod 755 "$app/Contents/MacOS/AgentGuard"
}
native_tree() { /usr/bin/find "$app" -type f -exec /usr/bin/shasum -a 256 {} + | /usr/bin/sort }
make_native
native=$(native_tree)
boot_env=(AGENT_GUARD_APP=1)
point= boot v0.0.2
rc=$?
boot_env=()
(( rc == 0 )) && [[ $(stamp_version) == 0.0.2 && $(native_tree) == "$native" ]] && pass 'an update leaves an installed native app as it was' ||
  { fail "update over a native app (exit $rc)"; show }
/usr/bin/jq -e --arg a "$app/" '.app_inputs == "native" and ([.files | keys[] | select(startswith($a))] | length == 0)' "$state/stamp.json" >/dev/null &&
  pass "the stamp records the native app and hashes none of its files" || fail 'the stamp and the native app'
[[ $(/usr/bin/grep '^agent-guard-stage:' "$out") == $'agent-guard-stage: prepare\nagent-guard-stage: assemble\nagent-guard-stage: selftest\nagent-guard-stage: switch\nagent-guard-stage: verify\nagent-guard-stage: finish' ]] &&
  pass 'with AGENT_GUARD_APP=1 the installer prints its stages in order' || { fail 'stage lines'; show }
point= ag version
rc=$?
(( rc == 0 )) && pass 'agent-guard version finds no drift with the native app installed' || { fail "version (exit $rc)"; show }
point= ag doctor
rc=$?
(( rc == 0 )) && pass 'the doctor accepts the native app' || { fail "doctor (exit $rc)"; show }
/bin/mkdir -p "$home/SystemApplications"
system_fixture="$home/SystemApplications/Agent Guard.app"
/bin/mv "$app" "$system_fixture" || { fail 'move native app into the system fixture'; finish }
point= boot v0.0.2
rc=$?
(( rc == 0 )) && [[ ! -e $app && $(/usr/bin/jq -r .app_inputs "$state/stamp.json") == native ]] &&
  ! /usr/bin/grep -q '^agent-guard-stage:' "$out" &&
  pass 'a system installation suppresses the applet without app mode' || { fail "rerun over a system app (exit $rc)"; show }
/bin/mv "$system_fixture" "$app" && [[ $(native_tree) == "$native" ]] &&
  pass 'the system app is unchanged' || fail 'system app was changed'
/bin/rm -rf "$app"
point= boot v0.0.2 --native-app
rc=$?
(( rc == 0 )) && [[ ! -e $app && $(/usr/bin/jq -r .app_inputs "$state/stamp.json") == native ]] &&
  pass '--native-app installs without building the applet' || { fail "--native-app (exit $rc)"; show }
point= boot v0.0.2
rc=$?
(( rc == 0 )) && ! /usr/bin/plutil -extract AGNativeApp raw "$app/Contents/Info.plist" >/dev/null 2>&1 && [[ $(/usr/bin/jq -r .app_inputs "$state/stamp.json") != native ]] &&
  /usr/bin/codesign --verify --strict "$app" 2>/dev/null && pass 'without either, the applet is built as before' || { fail "applet after the native app (exit $rc)"; show }
# A link at the app's path is neither replaced nor removed.
/bin/mv "$app" "$run/real.app" && /bin/ln -s "$run/real.app" "$app"
linked=$(/usr/bin/find "$run/real.app" -type f -exec /usr/bin/shasum -a 256 {} + | /usr/bin/sort)
point= boot v0.0.2
rc=$?
(( rc != 0 )) && /usr/bin/grep -q "Agent Guard.app is a link, which the installer does not replace; remove the link" "$out" && [[ -L $app && $(/usr/bin/readlink "$app") == "$run/real.app" ]] &&
  [[ $(/usr/bin/find "$run/real.app" -type f -exec /usr/bin/shasum -a 256 {} + | /usr/bin/sort) == "$linked" ]] &&
  pass 'a link at the app path is refused with a message and left as it was' || { fail "link at the app path (exit $rc)"; show }
boot_env=()
point= boot v0.0.2 --native-app
rc=$?
(( rc == 0 )) && [[ -L $app ]] && pass '--native-app leaves a link at the app path alone' || { fail "--native-app over a link (exit $rc)"; show }
# Stamp writing follows the transaction's recorded decision, as when recovery resumes it.
stamped=$( (
  source "$source_root/installer/lib.zsh"
  zmodload zsh/datetime
  t="$run/stamp-decision"
  /bin/mkdir -p "$t/engine/releases/r1" "$t/stage" "$t/app/Contents"
  print x > "$t/engine/releases/r1/f"
  print x > "$t/app/Contents/junk"
  ag_tstage="$t/stage" engine="$t/engine" ag_rid_new=r1 stamp="$t/stamp.json" app="$t/app" ag_version=0.0.0 ag_tag=v0.0.0 ag_commit=c
  ag_harnesses=()
  test_point() { : }
  replace_file() { /bin/mv -f "$2" "$1" }
  ag_app_inputs=native
  ag_stamp_write || exit 1
  print -rn -- "$(/usr/bin/jq -r '[.app_inputs, (.files | keys | map(select(contains("/app/"))) | length)] | join(" ")' "$stamp")"
  ag_app_inputs=applet
  ag_stamp_write 2>/dev/null && print -n ' applet-stamped' || print -n ' applet-refused'
) )
[[ $stamped == 'native 0 applet-refused' ]] && pass 'the stamp follows the recorded decision: native hashes no app file, an applet that is not valid refuses the stamp' || fail "stamp decision: '$stamped'"
restore A
[[ ${1:-} != native-app ]] || finish

# --- --projects on a regular Guard List, then on one that is a link into dotfiles
# (mode 600): the link stays, and its target gets the entry and keeps its mode.
label=P6
/bin/mkdir -p "$home/Projects/one" "$home/Projects/two"
boot v0.0.1 --projects "$home/Projects/one"
[[ $? == 0 && -f $list && ! -L $list ]] && /usr/bin/grep -Fxq "$home/Projects/one" "$list" &&
  pass 'a regular Guard List gains the entry and stays a regular file' || { fail 'a regular Guard List gains the entry'; show }
/bin/mv "$list" "$home/dotfiles/guard-list.txt" && /bin/chmod 600 "$home/dotfiles/guard-list.txt" &&
  /bin/ln -s "$home/dotfiles/guard-list.txt" "$list"
boot v0.0.1 --projects "$home/Projects/two"
[[ $? == 0 && -L $list && $(/usr/bin/readlink "$list") == "$home/dotfiles/guard-list.txt" ]] &&
  /usr/bin/grep -Fxq "$home/Projects/two" "$home/dotfiles/guard-list.txt" &&
  /usr/bin/grep -Fxq "$home/Projects/one" "$home/dotfiles/guard-list.txt" &&
  [[ $(/usr/bin/stat -f %Lp "$home/dotfiles/guard-list.txt") == 600 && ! -e "$list.tmp" ]] &&
  pass 'a symlinked Guard List stays a link; its target gets the entry and keeps mode 600' || { fail 'a symlinked Guard List stays a link'; show }

# --- B5 (design A10): the bootstrap's stage survives the installer's recovery; a
# rerun after a kill there, or after the bootstrap's last point, installs.
label=B5
for p in after-unpack txn-open; do
  restore clean
  point=kill:$p boot v0.0.1 --projects "$home/Projects"
  rc=$?
  (( rc == 137 )) && pass "killed at $p" || { fail "killed at $p (exit $rc)"; show }
  if [[ $p == txn-open ]]; then
    staged=("$engine"/stage/*/tree/agent-guard-0.0.1/profiles/opencode/install.sh(N))
    (( $#staged == 1 )) && [[ -d $state/txn ]] && pass 'the installer found stage/<txn>/tree intact after the handoff and its recovery' ||
      fail 'stage/<txn>/tree intact after the handoff'
  fi
  point= boot v0.0.1 --projects "$home/Projects"
  rc=$?
  (( rc == 0 )) && [[ $(stamp_version) == 0.0.1 && -z $(print -l "$engine"/stage/*(DN)) && ! -e $state/txn ]] &&
    pass "rerun after kill:$p installs and leaves no stage or transaction" || { fail "rerun after kill:$p (exit $rc)"; show }
done

# --- Kill matrix on a fresh install: every S, C and K point (design 9.4), then
# the entry points (9.3), then a rerun of the one-liner, which recovers and must
# end as a full install followed by a rerun does. P3 and S3 ride along.
restore A
point= boot v0.0.1 --projects "$home/Projects" || { fail 'rerun over A'; show }
snapshot "$home" > "$run/fresh-ref.snapshot"
fresh_points=(rulebook rulejson app app-gap current plugin perm-recorded rc doctor-live launch-check stamp cleanup)
for p in $fresh_points; do
  label="K fresh kill:$p"
  restore clean
  point=kill:$p boot v0.0.1 --projects "$home/Projects"
  rc=$?
  (( rc == 137 )) && pass killed || { fail "killed (exit $rc)"; show; continue }
  case $p in
    (plugin)
      label="S3 kill:plugin"
      others=("$plugins"/*(DN:t))
      [[ -L $plugins/.agent-guard.js.partial && ! -e $plugin ]] && pass 'the link waits under its temporary name' || fail 'the link waits under its temporary name'
      [[ -z ${(M)others:#(#i)*.(js|ts)} ]] && pass "no other file in the plugin folder is a .js or .ts name: ${(j:, :)others}" ||
        fail "a .js or .ts name in the plugin folder: ${(j:, :)others}"
      label="K fresh kill:$p" ;;
    (rc)
      for f t in "$home/.zprofile" "$run/clean-zprofile" "$home/dotfiles/zshrc" "$run/clean-zshrc"; do
        /usr/bin/cmp -s "$f" "$t" || { one_block "$f" && /usr/bin/cmp -s <(strip_block "$f") "$t" } &&
          pass "S4 ${f:t} holds its old content or the old content plus one block" || fail "S4 ${f:t} is neither old nor new"
      done ;;
    (stamp) [[ $(stamp_version) == absent ]] && pass 'T1 no stamp before the commit point' || fail 'T1 no stamp before the commit point' ;;
  esac
  probe_entry_points "$home" "$base" "$base" "$pre"
  point= boot v0.0.1 --projects "$home/Projects"
  rc=$?
  (( rc == 0 )) && pass 'rerun recovers and installs' || { fail "rerun (exit $rc)"; show }
  same_snapshot 'final state equals a full install and a rerun' "$run/fresh-ref.snapshot"
  if [[ $p == perm-recorded ]]; then
    /usr/bin/jq -e '(.permission | has("edit") | not) and .permission.external_directory == "allow" and .permission.bash["*"] == "allow"' "$cfg" >/dev/null &&
      pass 'P3 the rerun wrote allow' || fail 'P3 the rerun wrote allow'
    /usr/bin/jq -e --arg f "$cfg" '(.[$f] | has("edit") | not) and .[$f].bash.orig == {"ls *": "allow", "*": "ask"}' "$state/permissions.json" >/dev/null &&
      pass 'P3 orig holds the original values' || fail 'P3 orig holds the original values'
  fi
done

# --- Kill matrix on an update from A to B, through agent-guard update: every P,
# S, C and K point. A config.json added after A has no record entry, so the
# permission step writes it. The rerun is agent-guard update again.
restore A
print -r -- '{"theme":"x"}' > "$home/.config/opencode/config.json"
save Aplus
latest v0.0.2
point= ag update
rc=$?
(( rc == 0 )) && [[ $(stamp_version) == 0.0.2 ]] || { fail "update A+ to B (exit $rc)"; show }
snapshot "$home" > "$run/update-ref.snapshot"
update_points=(txn-open assemble build list selftest-staged $fresh_points)
for p in $update_points; do
  label="K update kill:$p"
  restore Aplus
  point=kill:$p ag update
  rc=$?
  (( rc == 137 )) && pass killed || { fail "killed (exit $rc)"; show; continue }
  case $p in
    (rc) one_block "$home/.zprofile" && one_block "$home/dotfiles/zshrc" && pass 'S4 both startup files keep one block' || fail 'S4 a startup file lost its block' ;;
    (stamp) [[ $(stamp_version) == 0.0.1 ]] && pass 'T1 the stamp still names 0.0.1' || fail 'T1 the stamp still names 0.0.1' ;;
  esac
  probe_entry_points "$home" "$base" "$engine/bin:$base"
  point= ag update
  rc=$?
  (( rc == 0 )) && [[ $(stamp_version) == 0.0.2 ]] && pass 'rerun recovers; stamp 0.0.2' || { fail "rerun (exit $rc)"; show }
  same_snapshot 'final state equals an uninterrupted update' "$run/update-ref.snapshot"
done

# --- A6: a kill during a rollback; the next run continues the rollback whatever
# its caller. The rollback follows a failed post-switch launch check.
label=A6
restore A
point='fail:launch-check kill:rollback' ag update
rc=$?
(( rc == 137 )) && /usr/bin/grep -qx 'rollback begun' "$state/txn/journal" 2>/dev/null &&
  pass 'killed after journaling rollback begun' || { fail "killed in the rollback (exit $rc)"; show }
probe_entry_points "$home" "$base" "$engine/bin:$base"
latest v0.0.1
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/grep -q 'Agent Guard 0.0.1 is current.' "$out" && [[ ! -e $state/txn ]] &&
  pass 'agent-guard update finishes the rollback, then finds 0.0.1 current' || { fail "update after the killed rollback (exit $rc)"; show }
same_snapshot 'A is back as before the update' "$run/A.snapshot"

# --- U1, S1, S2: agent-guard update from A to B while OpenCode launches run.
label=U1
restore A
record_hash=$(sha "$state/permissions.json")
latest v0.0.2
point=
ag update &
upid=$!
samples=()
while kill -0 $upid 2>/dev/null; do
  s=$(/usr/bin/env -i HOME="$home" PATH="$base" "$engine/bin/opencode" status 2>/dev/null)
  samples+=("${s:-none}")
done
wait $upid
rc=$?
(( rc == 0 )) && [[ $(stamp_version) == 0.0.2 ]] && pass 'agent-guard update installs 0.0.2' || { fail "update (exit $rc)"; show }
rid_b=$(current_rid)
label=S1
bad=()
for s in $samples; do
  launched=${${s#launcher=}%% status=*}
  print -r -- "${s#* status=}" | /usr/bin/jq -e --arg launched "$launched" --arg a "$rid_a" --arg b "$rid_b" '
    .state == "active" and .sandbox.result == "confined" and .releases.loaded == $launched and ($launched == $a or $launched == $b)' >/dev/null 2>&1 || bad+=("$s")
done
(( $#samples >= 3 )) && pass "$#samples launches during the update" || fail "only $#samples launches during the update"
(( $#bad == 0 )) && pass 'each was guarded and its plugin answered for the release that launched it, A or B' ||
  fail "launches that were not guarded or mixed releases: ${(j:; :)bad}"
label=S2
[[ $(sha "$state/permissions.json") == "$record_hash" ]] && pass 'the permission record is unchanged by the update' || fail 'the permission record changed'
save B
snapshot "$home" > "$run/B.snapshot"

# --- U2: latest equals the stamp.
label=U2
restore B
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/grep -q 'Agent Guard 0.0.2 is current.' "$out" && pass 'exit 0, "is current"' || { fail "update when current (exit $rc)"; show }
same_snapshot 'nothing changed' "$run/B.snapshot"

# --- PS: another opencode ahead of Agent Guard's in a new terminal, as the
# opencode.ai installer leaves it by appending to .zshrc after the block.
# opencode_path prints the opencode a new terminal window finds.
opencode_path() { /usr/bin/env -i HOME="$home" PATH=$system_path /bin/zsh -l -i -c 'whence -p opencode' </dev/null 2>/dev/null }
label=PS
restore B
/bin/mkdir -p "$home/.opencode/bin"
print -r -- '#!/bin/sh' > "$home/.opencode/bin/opencode"
/bin/chmod 755 "$home/.opencode/bin/opencode"
zshrc="$home/dotfiles/zshrc"
rc_shadow() { print -r -- 'export PATH="$HOME/.opencode/bin:$PATH"' >> "$1" }
rc_ends() { [[ $(/usr/bin/tail -n 3 "$1") == $'# >>> agent-guard >>>\n'*$'\n# <<< agent-guard <<<' ]] }
[[ $(opencode_path) == "$engine/bin/opencode" ]] && pass 'a new terminal finds the guarded opencode before the shadow' || fail 'a new terminal finds the guarded opencode'
rc_shadow "$zshrc"
save Bshadow
[[ $(opencode_path) == "$home/.opencode/bin/opencode" ]] && ! rc_ends "$zshrc" && pass 'the appended line puts another opencode first' || fail 'the appended line puts another opencode first'
point= ag doctor
rc=$?
(( rc != 0 )) && /usr/bin/grep -qF "FAIL opencode in a new terminal window resolves to ~/.opencode/bin/opencode, not Agent Guard's launcher; run agent-guard update" "$out" &&
  pass 'doctor fails and names the opencode it found' || { fail "doctor with a shadow (exit $rc)"; show }
# Same version: the update moves the block to the end instead of only running doctor.
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/grep -q 'installing it again for the PATH block order' "$out" && rc_ends "$zshrc" && one_block "$zshrc" &&
  /usr/bin/grep -qFx 'export PATH="$HOME/.opencode/bin:$PATH"' "$zshrc" && pass 'update on the current release moves the block after the added line' || { fail "update with a shadow (exit $rc)"; show }
[[ -L $home/.zshrc && $(/usr/bin/stat -f %Lp "$zshrc") == 600 ]] && pass 'the link and the mode stay' || fail 'the link and the mode stay'
[[ $(opencode_path) == "$engine/bin/opencode" ]] && pass 'a new terminal finds the guarded opencode again' || fail 'a new terminal finds the guarded opencode again'
# A logout file that prints does not change what the lookup reports.
print -r -- 'print Goodbye' > "$home/.zlogout"
point= ag doctor
rc=$?
/bin/rm -f "$home/.zlogout"
(( rc == 0 )) && /usr/bin/grep -q "^ok   opencode in a new terminal window resolves to .*, Agent Guard's launcher" "$out" && pass 'doctor passes' || { fail "doctor after the repair (exit $rc)"; show }
# With @project on, doctor run from the home folder checks from a scratch project.
/bin/cp -p "$list" "$run/list.keep"
/usr/bin/sed -i '' 's/^# @project$/@project/' "$list"
(cd "$home" && point= ag doctor)
rc=$?
/bin/cp -p "$run/list.keep" "$list"
(( rc == 0 )) && ! /usr/bin/grep -q '^agent-guard: @project' "$out" && pass 'doctor passes from the home folder with @project on' || { fail "doctor from the home folder with @project (exit $rc)"; show }
# Not shadowed: nothing is rewritten.
repaired=$(sha "$zshrc")$(sha "$home/.zprofile")
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/grep -q 'is current; checking' "$out" && [[ $(sha "$zshrc")$(sha "$home/.zprofile") == "$repaired" ]] &&
  pass 'an update with no shadow rewrites no startup file' || { fail "update without a shadow (exit $rc)"; show }
# A failed gate puts the file back as it was, shadow and all.
restore Bshadow
point=fail:launch-check ag update
rc=$?
(( rc != 0 )) && [[ ! -e $state/txn ]] && /usr/bin/cmp -s "$zshrc" "$run/saved-Bshadow/dotfiles/zshrc" && ! rc_ends "$zshrc" &&
  pass 'a rollback restores the startup file' || { fail "failed update with a shadow (exit $rc)"; show }
# A shadow another file adds is not repaired and does not fail the install; doctor still fails.
restore B
/bin/mkdir -p "$home/.opencode/bin"
/bin/cp "$run/saved-Bshadow/.opencode/bin/opencode" "$home/.opencode/bin/opencode"
print -r -- 'export PATH="$HOME/.opencode/bin:$PATH"' > "$home/.zlogin"
unrepaired=$(sha "$zshrc")$(sha "$home/.zprofile")
point= boot latest
rc=$?
(( rc == 0 )) && /usr/bin/grep -q '^warn opencode in a new terminal window resolves to ~/.opencode/bin/opencode' "$out" &&
  /usr/bin/grep -q "a new terminal window starts ~/.opencode/bin/opencode, not Agent Guard's opencode" "$out" &&
  [[ $(sha "$zshrc")$(sha "$home/.zprofile") == "$unrepaired" ]] && pass 'install succeeds, warns, and rewrites nothing' || { fail "install with a shadow from .zlogin (exit $rc)"; show }
point= ag doctor
rc=$?
(( rc != 0 )) && /usr/bin/grep -q '^FAIL opencode in a new terminal window' "$out" && pass 'doctor fails on the shadow the install could not repair' || { fail "doctor (exit $rc)"; show }

# --- U3, G5: the one-liner again repairs with a new release ID; folders older than
# the previous release go.
label=U3
restore B
plist_inode=$(/usr/bin/stat -f %i "$app/Contents/Info.plist")
point= boot latest
rc=$?
rid_c=$(current_rid)
(( rc == 0 )) && [[ $rid_c != "$rid_b" && $rid_c != absent ]] && pass "rerun installs a new release ID ($rid_c)" || { fail "rerun of B (exit $rc)"; show }
same_snapshot 'user data unchanged' "$run/B.snapshot"
[[ $(/usr/bin/stat -f %i "$app/Contents/Info.plist") == "$plist_inode" ]] && pass 'the app is not rebuilt when its inputs are unchanged' || fail 'the app was rebuilt'
label=G5
rels=("$engine"/releases/*(N:t)) want=("$rid_b" "$rid_c")
[[ ${(j: :)${(o)rels}} == ${(j: :)${(o)want}} ]] && pass 'releases/ holds the current and the previous release only' ||
  fail "releases/ holds: ${(j: :)rels}"

# --- G1: the staged check fails before the switch.
label=G1
restore A
point= boot v0.0.3-broken
rc=$?
(( rc != 0 )) && /usr/bin/grep -q 'FAIL protected write allowed' "$out" && pass "exit $rc; FAIL protected write allowed printed" || { fail "broken release (exit $rc)"; show }
[[ $(stamp_version) == 0.0.1 && $(current_rid) == "$rid_a" && ! -e $state/txn ]] && pass 'T1 stamp and current still A' || fail 'T1 stamp and current still A'
[[ $(print -l "$engine"/releases/*(N:t)) == "$rid_a" ]] && pass 'the staged release is gone' || fail 'the staged release is gone'
same_snapshot 'nothing changed' "$run/A.snapshot"
probe_entry_points "$home" "$base" "$engine/bin:$base"

# --- G2: a post-switch failure over A puts A back.
label=G2
restore A
record_hash=$(sha "$state/permissions.json")
point=fail:doctor-live boot v0.0.2
rc=$?
(( rc != 0 )) && pass "exit $rc" || { fail 'exit 0'; show }
[[ $(stamp_version) == 0.0.1 && $(current_rid) == "$rid_a" && ! -e $state/txn ]] && pass 'T1 stamp and current still A' || fail 'T1 stamp and current still A'
[[ $(sha "$state/permissions.json") == "$record_hash" ]] && pass 'S2 the permission record is unchanged' || fail 'S2 the permission record changed'
same_snapshot 'everything as before the update' "$run/A.snapshot"
probe_entry_points "$home" "$base" "$engine/bin:$base"

# --- S8: over an earlier release's unmodified rulebook and its rule.json entry, a
# post-switch failure puts both back and an update removes both; a changed copy
# and its entry stay; uninstall removes an unmodified copy and its entry.
label=S8
restore A
/bin/mkdir -p "$cc/agent-guard"
/bin/cp "$source_root/profiles/opencode/templates/cc-safety-net/rules/agent-guard/rulebook.json" "$cc/agent-guard/rulebook.json"
/usr/bin/jq '.rules += ["agent-guard"]' "$cc/rule.json" > "$run/rule.json" && /bin/cp "$run/rule.json" "$cc/rule.json"
save S8
snapshot "$home" > "$run/S8.snapshot"
point=fail:doctor-live boot v0.0.2
rc=$?
(( rc != 0 )) && pass "post-switch failure: exit $rc" || { fail 'exit 0'; show }
same_snapshot 'the rollback puts the rulebook and its rule.json entry back' "$run/S8.snapshot"
point= boot v0.0.2
rc=$?
(( rc == 0 )) && [[ ! -e $cc/agent-guard ]] && /usr/bin/jq -e '.rules == ["custom"]' "$cc/rule.json" >/dev/null &&
  pass 'the update removes the unmodified rulebook and its entry' || { fail "update (exit $rc)"; show }
restore S8
/usr/bin/jq -c . "$cc/agent-guard/rulebook.json" > "$run/rulebook.json" && /bin/cp "$run/rulebook.json" "$cc/agent-guard/rulebook.json"
rulebook_hash=$(sha "$cc/agent-guard/rulebook.json")
point= boot v0.0.2
rc=$?
(( rc == 0 )) && [[ $(sha "$cc/agent-guard/rulebook.json") == "$rulebook_hash" ]] &&
  /usr/bin/jq -e '.rules == ["custom", "agent-guard"]' "$cc/rule.json" >/dev/null &&
  /usr/bin/grep -qF "custom rulebook kept: $cc/agent-guard/rulebook.json" "$out" &&
  pass 'a reformatted copy stays with its entry and is named' || { fail "update (exit $rc)"; show }
restore S8
point= ag uninstall
rc=$?
(( rc == 0 )) && [[ ! -e $cc/agent-guard ]] && /usr/bin/jq -e '.rules == ["custom"]' "$cc/rule.json" >/dev/null &&
  pass 'uninstall removes the unmodified rulebook and its entry' || { fail "uninstall (exit $rc)"; show }

# --- G3: the same on a fresh install removes what the run added.
label=G3
restore clean
point=fail:doctor-live boot v0.0.1 --projects "$home/Projects"
rc=$?
(( rc != 0 )) && pass "exit $rc" || { fail 'exit 0'; show }
[[ ! -e $engine ]] && pass 'engine folder gone' || fail 'engine folder gone'
[[ $(<"$cfg") == "$original" ]] && pass 'config as before' || fail 'config as before'
[[ -f $list ]] && pass 'list kept' || fail 'list kept'
[[ ! -e $plugin && ! -L $plugin && ! -e $app ]] && /usr/bin/cmp -s "$home/.zprofile" "$run/clean-zprofile" &&
  /usr/bin/cmp -s "$home/dotfiles/zshrc" "$run/clean-zshrc" && pass 'no plugin, no app, startup files as before' || fail 'plugin, app or startup files left'

# --- G4: no CLI and no app: skipped checks do not fail the install.
label=G4
restore clean
/bin/rm -rf "$fake_app"
tpath=$system_path point= boot v0.0.1 --projects "$home/Projects"
rc=$?
(( rc == 0 )) && pass 'exit 0' || { fail "exit $rc"; show }
/usr/bin/grep -q 'skip plugin check (opencode CLI not found)' "$out" && /usr/bin/grep -q 'skip launch check (opencode CLI not found)' "$out" &&
  /usr/bin/grep -q 'OpenCode.app not found' "$out" && pass 'skip lines and the app warning printed' || { fail 'skip lines'; show }

# --- S5: a failed build over A leaves A's app.
label=S5
restore A
plist=$(sha "$app/Contents/Info.plist") scpt=$(sha "$app/Contents/Resources/Scripts/main.scpt")
point=fail:build boot v0.0.2
rc=$?
(( rc != 0 )) && /usr/bin/grep -q 'stopped at build' "$out" && pass "exit $rc at build" || { fail "fail:build (exit $rc)"; show }
[[ $(sha "$app/Contents/Info.plist") == "$plist" && $(sha "$app/Contents/Resources/Scripts/main.scpt") == "$scpt" ]] &&
  pass "the app's Info.plist and main.scpt are unchanged" || fail "the app changed"
[[ -z $(print -l "$engine"/stage/*(DN)) && ! -e $state/txn ]] && pass 'no stage or transaction left' || fail 'stage or transaction left'

# --- T2: version names a changed file.
label=T2
restore B
point= ag version
rc=$?
(( rc == 0 )) && /usr/bin/grep -q "^Agent Guard 0.0.2 (v0.0.2, commit [0-9a-z]*), release $rid_b, installed " "$out" &&
  pass 'exit 0 and the stamp line for a clean install' || { fail "version (exit $rc)"; show }
changed="$engine/releases/$rid_b/profiles/opencode/hooks.zsh"
print -r -- '# changed' >> "$changed"
point= ag version
rc=$?
(( rc == 1 )) && /usr/bin/grep -qFx "changed: $changed" "$out" && pass 'exit 1 and the changed file named' || { fail "drift (exit $rc)"; show }

# --- U4: update and uninstall refuse inside the guard.
label=U4
restore A
temp=${$(/usr/bin/getconf DARWIN_USER_TEMP_DIR):A} cache=${$(/usr/bin/getconf DARWIN_USER_CACHE_DIR):A}
profile=$(/usr/bin/env -i HOME="$home" PATH="$base" "$engine/current/launch" profile 2>/dev/null)
before=$(snapshot "$home")
for c in update uninstall; do
  /usr/bin/sandbox-exec -D "HOME=$home" -D "DARWIN_TEMP=$temp" -D "DARWIN_CACHE=$cache" -D GUI=0 -p "$profile" \
    /usr/bin/env -i HOME="$home" PATH="$base" "$engine/bin/agent-guard" $c < /dev/null > "$out" 2>&1
  rc=$?
  (( rc != 0 )) && /usr/bin/grep -q 'outside any guard or sandbox' "$out" && pass "$c refused (exit $rc)" || { fail "$c inside the guard (exit $rc)"; show }
  [[ $(snapshot "$home") == "$before" && -d $engine/current/ ]] && pass "$c changed nothing" || fail "$c changed something"
done

# --- X1: uninstall.
label=X1
restore A
point= ag uninstall
rc=$?
(( rc == 0 )) && /usr/bin/grep -q 'Agent Guard removed.' "$out" && pass 'exit 0' || { fail "uninstall (exit $rc)"; show }
! /usr/bin/grep -q agent-guard "$home/.zprofile" "$home/dotfiles/zshrc" && pass 'PATH blocks gone' || fail 'PATH blocks gone'
[[ ! -e $plugin && ! -L $plugin && ! -e $app && ! -e $cc/agent-guard && ! -e $engine ]] && pass 'plugin, app, rulebook and engine gone' || fail 'plugin, app, rulebook and engine gone'
/usr/bin/jq -e '.rules == ["custom"]' "$cc/rule.json" >/dev/null && pass 'rule.json without agent-guard' || fail 'rule.json without agent-guard'
[[ -f $list ]] && pass 'list kept' || fail 'list kept'
[[ $(<"$cfg") == "$original" ]] || /usr/bin/jq -e --argjson o "$original" '. == $o' "$cfg" >/dev/null && pass 'permissions restored' || fail 'permissions restored'
snapshot "$home" > "$run/uninstalled.snapshot"

# A valid block followed by a stray marker must leave the whole file intact.
label='malformed startup blocks'
for marker in '# >>> agent-guard >>>' '# <<< agent-guard <<<'; do
  restore A
  printf '\n%s\nexport EDITOR=emacs\n' "$marker" >> "$home/.zshrc"
  before=$(sha "$home/.zshrc")
  point= boot v0.0.1
  rc=$?
  (( rc != 0 )) && /usr/bin/grep -qF "$home/.zshrc has unbalanced or misordered PATH block markers" "$out" &&
    [[ $(sha "$home/.zshrc") == "$before" ]] && pass "install preserves .zshrc with a stray $marker" ||
    { fail "install with a stray $marker (exit $rc)"; show }
  point= ag uninstall
  rc=$?
  (( rc != 0 )) && /usr/bin/grep -qF "$home/.zshrc has unbalanced or misordered PATH block markers" "$out" &&
    [[ -L $home/.zshrc && $(sha "$home/.zshrc") == "$before" ]] && pass "uninstall preserves .zshrc with a stray $marker" ||
    { fail "uninstall with a stray $marker (exit $rc)"; show }
done

# --- X7: a record entry without wrote (an interrupted OpenCode Guard install) and
# a config whose bash key the user deleted: uninstall leaves the config as it is.
label=X7
restore A
/usr/bin/jq --arg f "$cfg" '.[$f] = {"edit":{"orig":null},"bash":{"orig":{"ls *":"allow","*":"ask"}},"external_directory":{"orig":null}}' \
  "$state/permissions.json" > "$state/permissions.json.new" && /bin/mv "$state/permissions.json.new" "$state/permissions.json"
print -r -- '{"model":"m","permission":{"task":"ask"}}' > "$cfg"
cfg_hash=$(sha "$cfg")
point= ag uninstall
rc=$?
(( rc == 0 )) && /usr/bin/grep -q 'Agent Guard removed.' "$out" && pass 'exit 0' || { fail "uninstall (exit $rc)"; show }
[[ $(sha "$cfg") == "$cfg_hash" ]] && pass 'config byte-identical, bash still absent' || { fail "config changed: $(/usr/bin/jq -c . "$cfg")"; show }

# --- X2, X3: a config that cannot be restored.
label=X2
restore A
print -r -- '{not json' > "$cfg"
point= ag uninstall
rc=$?
(( rc != 0 )) && /usr/bin/grep -qF "$cfg" "$out" && pass "exit $rc, the file named" || { fail "uninstall (exit $rc)"; show }
[[ -f "$home/Agent Guard/permissions-backup.json" && ! -e $engine ]] && pass 'permissions-backup.json saved, engine removed' || fail 'permissions-backup.json saved'
label=X3
restore A
print -r -- '{not json' > "$cfg"
/bin/chmod 555 "$home/Agent Guard"
point= ag uninstall
rc=$?
/bin/chmod 755 "$home/Agent Guard"
(( rc == 1 )) && [[ -d $engine && -L $plugin ]] && pass 'exit 1; engine and plugin kept' || { fail "uninstall (exit $rc)"; show }
# X5: a first install killed after its permission write, then a config that cannot
# be restored: recovery rolls the install back, uninstall saves the record and
# removes the engine.
label=X5
restore clean
point=kill:rc boot v0.0.1
rc=$?
(( rc == 137 )) && pass killed || { fail "killed (exit $rc)"; show }
print -r -- '{not json' > "$cfg"
point= ag uninstall
rc=$?
(( rc == 1 )) && /usr/bin/grep -qF "$cfg" "$out" && pass 'exit 1, the file named' || { fail "uninstall (exit $rc)"; show }
[[ -f "$home/Agent Guard/permissions-backup.json" && ! -e $engine ]] && pass 'permissions-backup.json saved, engine removed' || fail 'permissions-backup.json saved, engine removed'
# X6: a plugin that cannot be removed keeps the engine; the rerun finishes.
label=X6
restore A
/bin/chmod 555 "$plugins"
point= ag uninstall
rc=$?
/bin/chmod 755 "$plugins"
(( rc == 1 )) && [[ -d $engine && -L $plugin ]] && pass 'exit 1; engine and plugin kept' || { fail "uninstall (exit $rc)"; show }
/usr/bin/grep -qFx "Agent Guard: cannot remove $plugin; $engine is kept. To resume uninstall, run ${(q)engine}/bin/agent-guard uninstall" "$out" &&
  pass 'uninstall gives the absolute retry command' || { fail 'missing absolute retry command'; show }
point= ag uninstall
rc=$?
(( rc == 0 )) && pass 'rerun exits 0' || { fail "rerun (exit $rc)"; show }
same_snapshot 'final state equals one full run' "$run/uninstalled.snapshot"
# X8: uninstall.sh takes no arguments, so --help does not uninstall; a regular
# file at the plugin name is not Agent Guard's and stays.
label=X8
restore A
run_timeout 60 /usr/bin/env -i HOME="$home" PATH="$tpath" /bin/zsh -f "$engine/current/uninstall.sh" --help < /dev/null > "$out" 2>&1
rc=$?
(( rc == 2 )) && [[ -d $engine && -L $plugin ]] && pass 'an argument is refused; nothing removed' || { fail "uninstall.sh --help (exit $rc)"; show }
/bin/rm -f "$plugin"
print -r -- '// user plugin' > "$plugin"
point= ag uninstall
rc=$?
(( rc == 0 )) && [[ ! -e $engine && -f $plugin && ! -L $plugin && $(<"$plugin") == '// user plugin' ]] && pass 'a regular plugin file is kept' || { fail "uninstall (exit $rc)"; show }

# --- X4: a kill at each uninstall point, then a rerun. Before the plugin goes every
# entry point is guarded or refuses (design A2).
uninstall_points=(uninstall-rc uninstall-restore uninstall-app uninstall-rulebook uninstall-legacy uninstall-backup uninstall-plugin uninstall-engine)
for p in $uninstall_points; do
  label="X4 kill:$p"
  restore A
  point=kill:$p ag uninstall
  rc=$?
  (( rc == 137 )) && pass killed || { fail "killed (exit $rc)"; show; continue }
  [[ $p == uninstall-engine ]] || probe_entry_points "$home" "$base" "$engine/bin:$base"
  point= ag uninstall
  rc=$?
  (( rc == 0 )) && pass 'rerun exits 0' || { fail "rerun (exit $rc)"; show }
  same_snapshot 'final state equals one full run' "$run/uninstalled.snapshot"
done

# --- An older guard, or an unfinished move from one, is refused before any change
# with the release that can move it.
home_files() {  # every path in the home, with hashes of the files
  local f
  for f in "$home"/**/*(DN); do
    if [[ -L $f ]]; then print -r -- "${f#$home/} -> $(/usr/bin/readlink "$f")"
    elif [[ -f $f ]]; then print -r -- "${f#$home/} $(sha "$f")"
    else print -r -- "${f#$home/}/"; fi
  done
}
refused() {  # NAME TEXT CMD...: CMD refuses with TEXT, names 2026.12.23 and changes nothing
  local name=$1 text=$2 before=$(home_files)
  shift 2
  "$@"
  rc=$?
  (( rc != 0 )) && /usr/bin/grep -qF "$text" "$out" && /usr/bin/grep -qF 'releases/download/v2026.12.23/install.sh' "$out" &&
    pass "$name: exit $rc, names the release that moves it" || { fail "$name (exit $rc)"; show }
  [[ $(home_files) == "$before" ]] && pass "$name: nothing changed" || fail "$name: files changed"
}
ocg="$home/Library/Application Support/OpenCodeGuard"
label='older guard'
point=
restore clean
/bin/mkdir -p "$ocg/bin" "$plugins"
print -r -- '#!/bin/zsh' > "$ocg/launch"
print -r -- '// OpenCode Guard' > "$plugins/opencode-guard.js"
refused 'OpenCode Guard' 'OpenCode Guard is installed (~/Library/Application Support/OpenCodeGuard/launch, ~/.config/opencode/plugins/opencode-guard.js)' boot v0.0.1 --projects "$home/Projects"
restore clean
/bin/mkdir -p "$home/.local/bin" "$home/.pi/agent/extensions/pi-sandbox-guard"
print -r -- '(version 1)' > "$home/.local/bin/pi-sandbox.sb"
refused 'pi-sandbox-guard' 'pi-sandbox-guard is installed (~/.local/bin/pi-sandbox.sb, ~/.pi/agent/extensions/pi-sandbox-guard)' boot v0.0.1 --projects "$home/Projects"
restore A
print -r -- '[{"from":"opencode-guard","switched_at":1,"retired":false}]' > "$state/migration.json"
latest v0.0.2
refused 'an unfinished move' 'The move from opencode-guard to Agent Guard is unfinished' ag update

# --- A Mac an earlier release moved from both guards: the links at OpenCode Guard's
# command paths stay until a boot after the move, and uninstall hands back what the
# move kept.
label='moved Mac'
restore A
/bin/mkdir -p "$ocg/bin" "$state/legacy/pi-sandbox-guard/"{local-bin,extension/pi-sandbox-guard}
/bin/ln -s "$engine/bin/opencode" "$ocg/bin/opencode"
/bin/ln -s "$engine/bin/opencode-gui" "$ocg/bin/opencode-gui"
for f in pi omp pi-sandbox.sb pi-sandbox-preamble.zsh; do print -r -- "old $f" > "$state/legacy/pi-sandbox-guard/local-bin/$f"; done
print -r -- '// old' > "$state/legacy/pi-sandbox-guard/extension/pi-sandbox-guard/index.ts"
print -r -- '{"old":"record"}' > "$state/opencode-guard-permissions.json"
moved() {  # OCG_TIME: the record of both moves
  /usr/bin/jq -cn --argjson t "$1" '[{from: "opencode-guard", switched_at: $t, retired: true}, {from: "pi-sandbox-guard", switched_at: $t, retired: true}]' > "$state/migration.json"
}
moved $(( $(/bin/date +%s) + 3600 ))
save moved
/bin/cp -Rp "$state/legacy/pi-sandbox-guard" "$run/psg-legacy"
ag update
rc=$?
(( rc == 0 )) && [[ $(stamp_version) == 0.0.2 && -L $ocg/bin/opencode && -L $ocg/bin/opencode-gui ]] &&
  pass 'update works and keeps the links until the Mac restarts' || { fail "update (exit $rc)"; show }
probe_entry_points "$home" "$base" "$ocg/bin:$base"
moved 1
print -r -- 'mine' > "$ocg/notes.txt"
ag update
rc=$?
(( rc == 0 )) && [[ ! -e $ocg/bin && -f $ocg/notes.txt ]] && /usr/bin/grep -qF "kept in $ocg, not Agent Guard's: $ocg/notes.txt" "$out" &&
  pass "after a restart update removes the links and names the user's own file" || { fail "update (exit $rc)"; show }
/bin/rm -- "$ocg/notes.txt"
ag update
rc=$?
(( rc == 0 )) && [[ ! -e $ocg ]] && pass 'the empty folder goes at the next update' || { fail "update (exit $rc)"; show }
legacy_copy="$home/Agent Guard/pi-sandbox-guard-legacy"
for p in fail:legacy-copy kill:legacy-copy; do
  restore moved
  point=$p ag uninstall
  rc=$?
  (( rc != 0 )) && [[ -d $engine && -L $plugin && ! -e $legacy_copy ]] && pass "uninstall $p: exit $rc, the engine and plugin kept" || { fail "uninstall $p (exit $rc)"; show }
  probe_entry_points "$home" "$base" "$engine/bin:$base"
  point= ag uninstall
  rc=$?
  (( rc == 0 )) && [[ ! -e $engine && ! -e $ocg ]] && /usr/bin/diff -r "$legacy_copy" "$run/psg-legacy" >/dev/null &&
    /usr/bin/grep -qF "pi-sandbox-guard's files from before Agent Guard are in $legacy_copy" "$out" &&
    pass "uninstall $p: the rerun hands back pi-sandbox-guard's files and removes the links and the engine" || { fail "rerun (exit $rc)"; show }
done
restore moved
print -r -- '{ broken' > "$state/migration.json"
point= ag uninstall
rc=$?
(( rc == 0 )) && [[ ! -e $engine && ! -e $ocg ]] && pass 'an unreadable record of the move: uninstall still removes the links' || { fail "uninstall (exit $rc)"; show }
restore A
/bin/mkdir -p "$ocg"
/usr/bin/jq -cn '[{from: "pi-sandbox-guard", switched_at: 1, retired: true}]' > "$state/migration.json"
point= ag uninstall
rc=$?
(( rc == 0 )) && [[ ! -e $engine && -d $ocg ]] && ! /usr/bin/grep -qF "$ocg" "$out" && pass 'moved from pi-sandbox-guard alone: uninstall leaves an OpenCodeGuard folder unmentioned' || { fail "uninstall (exit $rc)"; show }
restore moved
print -r -- '{not json' > "$cfg"
point= ag uninstall
rc=$?
(( rc != 0 )) && [[ ! -e $engine && $(<"$home/Agent Guard/opencode-guard-permissions.json") == '{"old":"record"}' && -f "$home/Agent Guard/permissions-backup.json" ]] &&
  pass "a config that cannot be restored: OpenCode Guard's record is saved too" || { fail "uninstall (exit $rc)"; show }

# --- An update from a release before the cloud login switches turns on the login the
# launcher can use and says why it leaves the other one off.
label='update, cloud logins'
restore A
/usr/bin/jq -c 'del(.cloud_logins)' "$state/stamp.json" > "$run/stamp.old" && /bin/cp "$run/stamp.old" "$state/stamp.json"
/bin/rm -f "$state/cloud-logins.json"
/bin/mkdir -p "$home/.config/gcloud" "$run/azure-elsewhere"
/bin/ln -s "$run/azure-elsewhere" "$home/.azure"
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/grep -qF 'Azure login left off' "$out" &&
  /usr/bin/jq -e '. == {aws: "off", gcloud: "on", azure: "off"}' "$state/cloud-logins.json" >/dev/null &&
  /usr/bin/jq -e '.cloud_logins == true' "$state/stamp.json" >/dev/null &&
  pass 'Google Cloud is on, the linked Azure folder is off and the stamp records the step' || { fail "update (exit $rc)"; show }

# --- P1, P4, P5: a rerun keeps the edited list, the record and edited permissions.
label=P
restore A
print -r -- '# my note' >> "$list"
/usr/bin/jq -c '.permission.edit = "ask"' "$cfg" > "$cfg.new" && /bin/mv "$cfg.new" "$cfg"
list_hash=$(sha "$list") cfg_hash=$(sha "$cfg") record_hash=$(sha "$state/permissions.json")
point= boot v0.0.1
rc=$?
(( rc == 0 )) && pass 'rerun exits 0' || { fail "rerun (exit $rc)"; show }
[[ $(sha "$list") == "$list_hash" ]] && pass 'P1 the edited list is identical' || fail 'P1 the edited list changed'
[[ $(sha "$state/permissions.json") == "$record_hash" ]] && pass 'P4 the record is byte-identical' || fail 'P4 the record changed'
[[ $(sha "$cfg") == "$cfg_hash" ]] && pass 'P5 edit stays ask; model, task and the rest untouched' || fail 'P5 the config changed'
/usr/bin/grep -qF 'global edit policy can override Plan/Explore restrictions' "$out" && pass 'P5 the edit role conflict is reported' || { fail 'P5 the edit is reported'; show }

# Old managed edit writes are retired on updates, including the same version.
label='edit migration'
restore A
/usr/bin/jq --arg f "$cfg" '.[$f].edit = {orig: null, wrote: "allow"}' "$state/permissions.json" > "$state/permissions.json.new" && /bin/mv "$state/permissions.json.new" "$state/permissions.json"
/usr/bin/jq '.permission.edit = "allow"' "$cfg" > "$cfg.new" && /bin/mv "$cfg.new" "$cfg"
save old-edit
for p in edit-restored edit-retired; do
  restore old-edit
  point=kill:$p ag update
  rc=$?
  (( rc == 137 )) && pass "killed at $p" || { fail "kill $p (exit $rc)"; show; continue }
  point= ag update
  rc=$?
  (( rc == 0 )) && /usr/bin/jq -e '(.permission | has("edit") | not)' "$cfg" >/dev/null &&
    /usr/bin/jq -e --arg f "$cfg" '(.[$f] | has("edit") | not) and .[$f].bash.orig == {"ls *": "allow", "*": "ask"}' "$state/permissions.json" >/dev/null &&
    pass "$p recovery retires edit and preserves first-install originals" || { fail "$p recovery (exit $rc)"; show }
done
restore old-edit
/usr/bin/jq --arg f "$cfg" '.[$f].edit.orig = "ask"' "$state/permissions.json" > "$state/permissions.json.new" && /bin/mv "$state/permissions.json.new" "$state/permissions.json"
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/grep -q 'approval-prompts-would-return' "$out" &&
  /usr/bin/jq -e '.permission.edit == "allow"' "$cfg" >/dev/null && pass 'ASK restoration is deferred without an explicit choice' || { fail 'ASK default'; show }
point= ag update --restore-edit-permissions
rc=$?
(( rc == 0 )) && /usr/bin/jq -e '.permission.edit == "ask"' "$cfg" >/dev/null &&
  /usr/bin/jq -e --arg f "$cfg" '(.[$f] | has("edit") | not)' "$state/permissions.json" >/dev/null &&
  pass 'explicit ASK restoration retires ownership' || { fail 'ASK explicit'; show }
restore old-edit
/usr/bin/jq --arg f "$cfg" '.[$f].edit.orig = "ask"' "$state/permissions.json" > "$state/permissions.json.new" && /bin/mv "$state/permissions.json.new" "$state/permissions.json"
point=kill:edit-restored ag update --restore-edit-permissions --approval-preference auto
rc=$?
(( rc == 137 )) && /usr/bin/jq -e '.restore_edit_permissions == true and .approval_preference == "auto"' "$state/txn/plan.json" >/dev/null &&
  pass 'explicit retirement and requested auto mode are frozen for recovery' || { fail 'frozen setup choice'; show }
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/jq -e '.permission.edit == "ask"' "$cfg" >/dev/null &&
  /usr/bin/jq -e '. == {schemaVersion:1, approvalPreference:"auto"}' "$state/opencode-preferences.json" >/dev/null &&
  pass 'recovery preserves the requested preference without enabling native mode' || { fail 'preference recovery'; show }

# --- P2: a kill after the record write, then uninstall: the originals come back.
label=P2
restore clean
point=kill:perm-recorded boot v0.0.1 --projects "$home/Projects"
rc=$?
(( rc == 137 )) && pass killed || { fail "killed (exit $rc)"; show }
point= ag uninstall
rc=$?
(( rc == 0 )) && [[ ! -e $engine ]] && pass 'uninstall recovers and removes the engine' || { fail "uninstall (exit $rc)"; show }
[[ $(<"$cfg") == "$original" ]] && pass 'config as before' || fail 'config as before'

# --- A rollback is finished by the next run when it is killed just before it
# removes the rolled back release.
label='kill:discard'
restore A
latest v0.0.2
point='fail:launch-check kill:discard' ag update
rc=$?
(( rc == 137 )) && [[ -d $state/txn && $(stamp_version) == 0.0.1 ]] && pass 'killed before the release is removed' || { fail "exit $rc"; show }
probe_entry_points "$home" "$base" "$engine/bin:$base"
point= ag update
rc=$?
(( rc == 0 )) && [[ ! -e $state/txn && $(stamp_version) == 0.0.2 ]] && pass 'the rerun finishes it and updates' || { fail "rerun (exit $rc)"; show }

# --- R1: a switch action whose name is outside 0.1.x's fixed pattern of action
# names (a test release registers test-probe as the first switch action). Killed
# after its begun line, the journal names no other action; recovery must count
# that as a begun switch and roll it back, not discard the release and leave its
# change in place.
label=R1
copy_source "$source_root" "$run/src-probe"
probe_actions="$run/src-probe/installer/actions.zsh"
/usr/bin/sed -i '' 's/^  ag_actions=($/&\
    test-probe engine do_test_probe undo_test_probe/' "$probe_actions"
print -r -- '
do_test_probe() {
  ag_jlast test-probe
  [[ $REPLY == done ]] && return 0
  if [[ -z $REPLY ]]; then ag_jnl test-probe begun || return 1; fi
  print -r -- probe > "$home/probe-marker" || return 1
  test_point test-probe || return 1
  ag_jnl test-probe done
}
undo_test_probe() {
  ag_jlast test-probe
  [[ $REPLY == (begun|done) ]] || return 0
  /bin/rm -f -- "$home/probe-marker" && ag_jnl test-probe undone
}' >> "$probe_actions"
if /usr/bin/grep -q '^    test-probe engine do_test_probe' "$probe_actions" && build "$run/src-probe" 0.0.4; then
  restore A
  point=kill:test-probe boot v0.0.4
  rc=$?
  (( rc == 137 )) && [[ -f $home/probe-marker && $(<"$state/txn/journal") == 'test-probe begun' ]] &&
    pass 'killed with test-probe begun, the only line in the journal' || { fail "kill:test-probe (exit $rc)"; show }
  point= ag uninstall
  rc=$?
  (( rc == 0 )) && /usr/bin/grep -q 'rolling back the unfinished switch' "$out" && [[ ! -e $home/probe-marker && ! -e $engine ]] &&
    pass 'recovery counts it as a begun switch and rolls it back; uninstall then finishes' || { fail "uninstall after kill:test-probe (exit $rc)"; show }
else
  fail 'cannot build the test release with test-probe'
fi

# --- R2: recovery reads only the transaction's copies. An update killed in its
# switch, then its new release folder deleted: the next run rolls the switch back
# from state/txn and updates again.
label=R2
restore Aplus
latest v0.0.2
point=kill:current ag update
rc=$?
copies=("$state"/txn/{install.sh,account.zsh,lookup.zsh,uninstall.sh}(N) "$state"/txn/installer/{lib,actions,legacy,harness/opencode}.zsh(N))
(( rc == 137 && $#copies == 8 )) && pass 'killed in the switch; the transaction holds its installer and modules' ||
  { fail "kill:current (exit $rc, $#copies copies)"; show }
new_rid=$(/usr/bin/jq -r .rid_new "$state/txn/plan.json" 2>/dev/null)
[[ -n $new_rid ]] && /bin/rm -rf "$engine/releases/$new_rid"
[[ -n $new_rid && ! -e $engine/releases/$new_rid ]] && pass "release $new_rid deleted" || fail 'release deleted'
point= ag update
rc=$?
(( rc == 0 )) && /usr/bin/grep -qF "release $new_rid is missing; rolling back" "$out" && [[ $(stamp_version) == 0.0.2 ]] &&
  pass 'the rerun rolls back from the copies, then updates' || { fail "rerun (exit $rc)"; show }
same_snapshot 'final state equals an uninterrupted update' "$run/update-ref.snapshot"

# --- R3: no transaction opens over an open one, where mv would put the new
# transaction inside it. ag_txn_open, from the installed release, refuses and
# leaves the open transaction as it was.
label=R3
restore A
/bin/mkdir -p "$state/txn/backup/rc" && print -r -- 'rc begun' > "$state/txn/journal" && print -r -- x > "$state/txn/backup/rc/file"
txn_files() { local f; for f in "$state"/txn/**/*(DN); do print -r -- "${f#$state/} $(sha "$f")"; done }
txn_before=$(txn_files)
run_timeout 60 /usr/bin/env -i HOME="$home" PATH="$tpath" /bin/zsh -fc 'emulate zsh; setopt no_unset pipe_fail extended_glob
  source "$1/install.sh" --lib && ag_init && ag_txn_open' R3 "$engine/current" < /dev/null > "$out" 2>&1
rc=$?
(( rc == 1 )) && /usr/bin/grep -qF "$state/txn is still open" "$out" && [[ $(txn_files) == "$txn_before" && ! -e $state/txn.new ]] &&
  pass 'opening a transaction while one is open fails and leaves the open one as it was' || { fail "ag_txn_open (exit $rc)"; show }

# Every test point in the shipped scripts is exercised: here, in test/bootstrap.sh
# (after-download, after-verify), in test/opencode-config.mjs (edit-restored,
# edit-retired, opencode-service), in test/pi-install.sh ($pi_points, test/lib.zsh) or
# in test/grok-install.sh ($grok_points); the last two fail for any they do not exercise.
label=coverage
covered=($update_points $uninstall_points rollback discard legacy-copy after-unpack after-download after-verify edit-restored edit-retired opencode-service $pi_points $grok_points)
points=(${(f)"$(/usr/bin/grep -ohE 'test_point [a-z0-9-]+' "$source_root"/profiles/opencode/{install,uninstall}.sh "$source_root"/installer/**/*.zsh "$source_root"/scripts/bootstrap.zsh "$source_root"/engine/agent-guard | /usr/bin/sort -u)"})
missing=()
for p in ${points#test_point }; do (( ${covered[(Ie)$p]} )) || missing+=("$p"); done
(( $#points >= 20 && $#missing == 0 )) && pass "all $#points test points are exercised" || fail "test points not exercised: ${missing:-none found}"

node "$source_root/test/install-state.mjs" || fails+=1

finish
