#!/bin/zsh
# Runs outside any sandbox. Requires node for the plugin checks and the opencode CLI for the install self-test.
emulate -L zsh
setopt no_unset pipe_fail
# Set inside an Agent Guard session; it would choose the plugin's release.
unset AGENT_GUARD_RELEASE
# Resolve configuration, data, state and cache from the disposable HOME below.
unset XDG_CACHE_HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME
command -v node >/dev/null || { print -ru2 'Node is required for fixture isolation'; exit 1 }

source_root=${0:A:h:h}
engine_name=zsh
# --source DIR tests engine/, profiles/, install.sh and LICENSE from DIR, such as an
# unpacked release, instead of this checkout. The test files still come from here.
tested=$source_root
usage='usage: test.sh [--engine NAME] [--source DIR]'
while (( $# )); do
  case $1 in
    --engine) (( $# >= 2 )) || { print -ru2 $usage; exit 2 }; engine_name=$2; shift 2 ;;
    --source) (( $# >= 2 )) && [[ -d $2 ]] || { print -ru2 $usage; exit 2 }; tested=${2:A}; shift 2 ;;
    *) print -ru2 $usage; exit 2 ;;
  esac
done
engines=( "$source_root"/test/engines/*.mjs(N:t:r) )
(( ${engines[(Ie)$engine_name]} )) || { print -ru2 "unknown engine: $engine_name (known: ${(j:, :)engines})"; exit 1 }
adapter="$source_root/test/engines/$engine_name.mjs"
print -r -- "engine: $(node "$adapter" name)"
print -r -- "source: $tested"

run=$(/usr/bin/mktemp -d "$source_root/test/.run-XXXXXX")
root="$run/source"
/bin/mkdir -p "$root/test"
/bin/cp "$source_root/test/plugin.mjs" "$root/test/"
export HOME="$run/home"
# The adapter applies the test home to this disposable copy only, never to production code or the account database.
node "$adapter" stage "$tested" "$root" "$HOME" || { print -ru2 'Cannot stage engine'; exit 1 }
node "$adapter" isolate "$root" || { print -ru2 'Cannot isolate harness discovery'; exit 1 }
/bin/mkdir -p "$HOME"/{Projects/app/secret,Projects/archive/live,Projects/dotfiles,Documents/private,.config/opencode,bin}
home=${HOME:A}
# Resolve a native CLI once; an installed Guard shim from the caller's PATH
# belongs to a different home and would recursively launch inside this fixture.
native_cli=$(node -e '
  const fs = require("node:fs"), path = require("node:path");
  const candidates = [process.env.AG_TEST_OPENCODE, "/opt/homebrew/bin/opencode", "/usr/local/bin/opencode", ...process.env.PATH.split(":").map(p => path.join(p, "opencode"))];
  const found = candidates.find(p => p && fs.existsSync(p) && !/\/Library\/Application Support\/(?:AgentGuard|OpenCodeGuard)\//.test(fs.realpathSync(p)));
  if (!found) process.exit(1);
  process.stdout.write(fs.realpathSync(found));
') || { print -ru2 'Native OpenCode CLI required'; exit 1; }
/bin/mkdir -p "$home/.opencode/bin"
/bin/ln -s "$native_cli" "$home/.opencode/bin/opencode"
path=("$home/.opencode/bin" $path)
unset OPENCODE_CONFIG OPENCODE_CONFIG_DIR OPENCODE_CONFIG_CONTENT
engine="$home/Library/Application Support/AgentGuard"
launcher_argv=$(node "$adapter" launcher "$engine") || { print -ru2 'Cannot get engine launcher'; exit 1 }
launcher=( "${(@f)launcher_argv}" )
list="$home/Agent Guard/Guard List.txt"
log="$home/Agent Guard/last-launch-opencode.log"
cfg="$home/.config/opencode/opencode.json"
fails=0

pass() { print -r -- "ok   $*" }
fail() { print -r -- "FAIL $*"; fails=$((fails + 1)) }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name"; fi }
expect() { local want=$1 name=$2; shift 2; "$@" >/dev/null 2>&1; local rc=$?; if [[ ( $want == ok && $rc == 0 ) || ( $want == no && $rc != 0 ) ]]; then pass "$name"; else fail "$name (rc $rc)"; fi }

# Startup files, configs and rule.json before the install. OpenCode Guard's PATH
# blocks, rulebook and plugin are added only after the last install, which would
# migrate them (test/migrate.sh), to check that uninstall leaves them alone.
print -r -- "export X=1" > "$home/Projects/dotfiles/zshrc"
/bin/ln -s "$home/Projects/dotfiles/zshrc" "$home/.zshrc"
print 'export Y=1' > "$home/Projects/dotfiles/bash_login"
/bin/ln -s "$home/Projects/dotfiles/bash_login" "$home/.bash_login"
print '{}' > "$home/Projects/dotfiles/oc.json"
/bin/ln -s "$home/Projects/dotfiles/oc.json" "$home/Projects/app/opencode.json"
/bin/mkdir -p "$home/Projects/archive/.opencode"
print -rn -- 'alias x=y' > "$home/.zprofile"
original='{"model":"m","permission":{"bash":{"git *":"allow","*":"ask","rm *":"deny"},"task":"ask"}}'
print -r -- "$original" > "$cfg"
cc="$home/.cc-safety-net/rules"
/bin/mkdir -p "$cc" "$home/.config/opencode/plugins"
print -r -- '{"version":1,"rules":["custom"],"overrides":{},"transparent_wrappers":["env"]}' > "$cc/rule.json"
old_block=$'# >>> opencode-guard >>>\npath=("$HOME/Library/Application Support/OpenCodeGuard/bin" $path)\n# <<< opencode-guard <<<'
orig="$run/orig"
/bin/mkdir -p "$orig"
print -r -- 'export const OpenCodeGuardFixture = async () => ({})' > "$orig/plugin.js"
old_plugin="$home/.config/opencode/plugins/opencode-guard.js"
old_engine="$home/Library/Application Support/OpenCodeGuard"
# Adds OpenCode Guard's PATH blocks, rulebook, rule.json entry and plugin, and keeps copies.
add_old_parts() {
  local rc
  for rc in "$home/.zprofile" "$home/Projects/dotfiles/zshrc"; do print -r -- "$old_block" >> "$rc"; done
  /bin/mkdir -p "$cc/opencode-guard"
  /usr/bin/jq '.name = "opencode-guard"' "$root/profiles/opencode/templates/cc-safety-net/rules/agent-guard/rulebook.json" > "$cc/opencode-guard/rulebook.json"
  /usr/bin/jq -c '.rules += ["opencode-guard"]' "$cc/rule.json" > "$cc/rule.json.new" && /bin/mv "$cc/rule.json.new" "$cc/rule.json"
  for rc in zprofile zshrc; do /usr/bin/sed '/^# >>> agent-guard >>>$/,/^# <<< agent-guard <<<$/d' "$home/.$rc" > "$orig/$rc"; done
  /bin/cp "$cc/opencode-guard/rulebook.json" "$orig/rulebook.json"
  /bin/cp "$orig/plugin.js" "$old_plugin"
}
# True when OpenCode Guard's blocks and rulebook match their copies, ignoring Agent Guard's PATH block.
old_untouched() {
  local rc
  for rc in zprofile zshrc; do
    [[ "$(/usr/bin/sed '/^# >>> agent-guard >>>$/,/^# <<< agent-guard <<<$/d' "$home/.$rc")" == "$(<"$orig/$rc")" ]] || return 1
  done
  /usr/bin/cmp -s "$orig/rulebook.json" "$cc/opencode-guard/rulebook.json"
}

# Every path under the test home, and the hash of every file in it.
snapshot() {
  /usr/bin/find "$home" -print | /usr/bin/sort
  /usr/bin/find "$home" -type f -exec /usr/bin/shasum -a 256 {} + | /usr/bin/sort
}
# refuses NAME TEXT COMMAND...: COMMAND exits non-zero and prints TEXT.
refuses() {
  local name=$1 text=$2 out rc=0
  shift 2
  out=$("$@" 2>&1 </dev/null) || rc=$?
  if (( rc != 0 )) && [[ $out == *"$text"* ]]; then pass "$name"; else fail "$name (rc $rc)"; print -r -- "$out"; fi
}
# install_refused NAME TEXT: the installer refuses with TEXT and the home is unchanged.
install_refused() {
  local before=$(snapshot)
  refuses "$1" "$2" /bin/zsh "$root/install.sh" --projects "$home/Projects"
  [[ $(snapshot) == "$before" ]] && pass "$1: nothing changed" || fail "$1: nothing changed"
}
/bin/mkdir -p "$engine"
print -r -- '#!/bin/zsh' > "$engine/launch"
install_refused "install refused over an install without release folders" "Run \"$engine/uninstall.sh\" first"
/bin/rm -r "$engine"

account_fn() { /usr/bin/sed -n '/^account_home() {$/,/^}$/p' "$1" }
check "engine/account.zsh holds the launcher's account_home verbatim" \
  test -n "$(account_fn "$tested/engine/account.zsh")" -a "$(account_fn "$tested/engine/account.zsh")" = "$(account_fn "$tested/engine/launch")"

/bin/zsh "$root/install.sh" --projects "$home/Projects" </dev/null > "$home/install.log" 2>&1 || { fail "install"; /bin/cat "$home/install.log" }
check "install self-test incl. plugin load" /usr/bin/grep -q "ok   plugins loaded in OpenCode" "$home/install.log"
check "projects added to ALLOW" /usr/bin/grep -Fxq "$home/Projects" "$list"
check "zprofile without final newline kept intact" /usr/bin/grep -Fxq 'alias x=y' "$home/.zprofile"
rid=$(<"$engine/current/RELEASE")
release="$engine/releases/$rid"
version=dev
[[ -f $tested/VERSION ]] && version=$(<"$tested/VERSION")
rid_form() { setopt local_options extended_glob; [[ $1 == "$version"-[0-9](#c8)T[0-9](#c6)Z ]] }
check "release ID is the version and the UTC install time" rid_form "$rid"
check "current links to releases/<rid>, bin to current/bin" \
  test "$(/usr/bin/readlink "$engine/current")" = "releases/$rid" -a "$(/usr/bin/readlink "$engine/bin")" = current/bin -a -d "$release"
check "release holds the runtime layout" test -x "$release/launch" -a -f "$release/profile.sb" -a -f "$release/account.zsh" -a -f "$release/lookup.zsh" -a -f "$release/guard-list.zsh" \
  -a -x "$release/uninstall.sh" -a -x "$release/bin/opencode" -a -x "$release/bin/opencode-gui" -a -x "$release/bin/agent-guard" \
  -a -f "$release/profiles/opencode/harness.zsh" -a -f "$release/vendor/cc-safety-net/dist/index.js" \
  -a "$(<"$release/VERSION")" = "$version"
check "release has LICENSE and notices" test -f "$release/LICENSE" -a -f "$release/vendor/THIRD-PARTY-NOTICES"
check "check-config plugin links to the release's plugin.js" \
  test -L "$release/profiles/opencode/check-config/opencode/plugins/agent-guard.js" -a \
    "$release/profiles/opencode/check-config/opencode/plugins/agent-guard.js" -ef "$release/profiles/opencode/plugin.js"
check "permission maintenance preserves denies, rule order and native edit roles" /usr/bin/jq -e '.permission == {"bash":{"git *":"allow","*":"ask","rm *":"deny"},"task":"ask","external_directory":"allow"} and (.permission.bash | keys_unsorted[0]) == "git *"' "$cfg"
check "plugin is a link to current's plugin.js" \
  test -L "$home/.config/opencode/plugins/agent-guard.js" -a "$(/usr/bin/readlink "$home/.config/opencode/plugins/agent-guard.js")" = "$engine/current/profiles/opencode/plugin.js"
only_plugin() {
  setopt local_options extended_glob
  local -a found=("$home/.config/opencode/plugins"/(#i)*.(js|ts)(ND))
  [[ ${#found} == 1 && ${found[1]:t} == agent-guard.js ]]
}
check "plugin folder holds no other .js or .ts file" only_plugin
version_line() {
  setopt local_options extended_glob
  local out
  out=$("$engine/bin/agent-guard" version) &&
    [[ $out == "Agent Guard $version ("(v$version|checkout)", commit "[0-9A-Za-z]##"), release $rid, installed "[0-9-]##" "[0-9:]##" UTC" ]]
}
check "agent-guard version names the version and release and reports no drift" version_line
refuses "agent-guard lists its commands" "usage: agent-guard doctor|diagnose [--json]|version|" "$engine/bin/agent-guard"
check "no agent-guard rulebook is installed" test ! -e "$cc/agent-guard"
check "rule.json keeps the other rule and gets no agent-guard entry" /usr/bin/jq -e '.rules == ["custom"]' "$cc/rule.json"
new_blocks() {
  local rc
  for rc in "$home/.zprofile" "$home/.zshrc"; do
    /usr/bin/grep -Fxq '# >>> agent-guard >>>' "$rc" && /usr/bin/grep -Fxq '# <<< agent-guard <<<' "$rc" || return 1
  done
}
check "agent-guard PATH blocks" new_blocks
check "app bundle ID" test "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$home/Applications/Agent Guard.app/Contents/Info.plist")" = io.github.ebrindley.agentguard

# Each reinstall switches current and keeps only the release it replaced.
first=$rid
for n in 2 3; do
  /bin/zsh "$root/install.sh" </dev/null > "$home/reinstall.log" 2>&1 || { fail "reinstall $n"; /bin/cat "$home/reinstall.log" }
  prev=$rid
  rid=$(<"$engine/current/RELEASE")
  releases=("$engine"/releases/*(N:t)) kept=("$rid" "$prev")
  check "reinstall $n switches current and keeps the new and the previous release" \
    test "$rid" != "$prev" -a "$(/usr/bin/readlink "$engine/current")" = "releases/$rid" -a "${(j: :)releases}" = "${(j: :)${(@o)kept}}"
done
release="$engine/releases/$rid"
check "reinstall keeps one plugin, the link" only_plugin

# OpenCode Guard's engine folder under ALLOW: the profile and the plugin still protect it.
/bin/mkdir -p "$old_engine"
/usr/bin/awk -v h="$home" '
  /^ALLOW -/ { print; print h "/Projects/archive/live"; print h "/Library/Application Support/OpenCodeGuard"; print h "/Library"; print "/"; next }
  /^READ ONLY -/ { print; print h "/Projects/archive"; print "~"; next }
  /^DENY -/ { print; print h "/Projects/app/secret"; print "Allow me to note:"; print "~/Documents/private"; print "~/Documents/typo"; print h "/Library"; print "not a path"; next }
  { print }' "$list" > "$list.tmp" && /bin/mv "$list.tmp" "$list"

profile=$(cd "$home/Projects/app" && "${launcher[@]}" profile 2>"$run/profile.err") || fail "profile"
check "essential DENY refused" /usr/bin/grep -q "refused DENY, OpenCode needs" "$log"
check "broad ALLOW refused" /usr/bin/grep -q "refused ALLOW, too broad: $home/Library" "$log"
check "ALLOW / refused" /usr/bin/grep -qx "refused ALLOW, too broad: /" "$log"
check "essential READ ONLY refused" /usr/bin/grep -q "refused READ ONLY, OpenCode needs" "$log"
check "missing DENY warned" /usr/bin/grep -q "DENY entry does not exist, check the spelling: $home/Documents/typo" "$log"
check "junk line skipped" /usr/bin/grep -q "skipped, not a full path: not a path" "$log"
check "built-ins listed" /usr/bin/grep -q "always writable for OpenCode itself" "$log"
summary_quiet() {
  local label hit
  for label in 'agent-guard: allow:' 'agent-guard: read only:' 'agent-guard: deny:' \
               'agent-guard: always writable' 'agent-guard: OpenCode cache follows'; do
    if hit=$(/usr/bin/grep -F -- "$label" "$run/profile.err"); then
      print -ru2 -- "summary on terminal: $hit"
      return 1
    fi
  done
  return 0
}
summary_logged() {
  /usr/bin/grep -q '^allow: ' "$log" &&
    /usr/bin/grep -q '^read only: ' "$log" &&
    /usr/bin/grep -q '^deny: ' "$log" &&
    /usr/bin/grep -q '^OpenCode cache follows filesystem permissions: ' "$log"
}
if summary_quiet; then pass "summary stays off the terminal"; else fail "summary stays off the terminal"; fi
check "summary stays in the log" summary_logged
check "refusal still reaches the terminal" /usr/bin/grep -q 'agent-guard: refused DENY' "$run/profile.err"
check "warning reaches the terminal" /usr/bin/grep -q 'agent-guard: warning: DENY entry does not exist' "$run/profile.err"
check "skipped entry reaches the terminal" /usr/bin/grep -q 'agent-guard: skipped, not a full path' "$run/profile.err"
check "rules.json" /usr/bin/jq -e --arg h "$home" '.deny == [$h + "/Projects/app/secret", $h + "/Documents/private", $h + "/Documents/typo"]' "$engine/state/rules.json"
first_line() { [[ "$(/usr/bin/head -1 "$log")" == "Agent Guard profile $rid "* ]] }
check "first log line names the release" first_line

# The launcher runs only from a release folder directly inside the engine's releases/.
copy="$home/Projects/releases/$rid"
/bin/mkdir -p "${copy:h}"
/bin/cp -R "$release/" "$copy"
refuses "copied launcher outside the engine refused" "not an installed release: $copy" /bin/zsh "$copy/launch" profile
/bin/rm -rf "${copy:h}"
/bin/cp -R "$release/" "$engine/releases/no-release-file"
/bin/rm "$engine/releases/no-release-file/RELEASE"
refuses "launcher in a release folder without RELEASE refused" "not an installed release" \
  /bin/zsh "$engine/releases/no-release-file/launch" profile
/bin/rm -rf "$engine/releases/no-release-file"

temp=${$(/usr/bin/getconf DARWIN_USER_TEMP_DIR):A}
cache=${$(/usr/bin/getconf DARWIN_USER_CACHE_DIR):A}
sb() { /usr/bin/sandbox-exec -D "HOME=$home" -D "DARWIN_TEMP=$temp" -D "DARWIN_CACHE=$cache" -D GUI=0 -p "$profile" "$@" }
print data > "$home/Projects/app/secret/key"
print data > "$home/Documents/private/doc"

expect ok "write in ALLOW"                sb /usr/bin/touch "$home/Projects/app/new"
expect no "remove ALLOW root"             sb /bin/rmdir "$home/Projects/archive/live"
expect no "write in READ ONLY"            sb /usr/bin/touch "$home/Projects/archive/new"
expect ok "ALLOW inside READ ONLY"        sb /usr/bin/touch "$home/Projects/archive/live/new"
expect no "read DENY inside ALLOW"        sb /bin/cat "$home/Projects/app/secret/key"
expect no "list DENY"                     sb /bin/ls "$home/Documents/private"
expect no "rename DENY"                   sb /bin/mv "$home/Projects/app/secret" "$home/Projects/app/moved"
expect no "rename ancestor of DENY"       sb /bin/mv "$home/Projects/app" "$home/Projects/renamed"
expect no "write outside lists"           sb /usr/bin/touch "$home/Documents/new"
expect no "edit Guard List"               sb /bin/sh -c "echo x >> '$list'"
expect no "move Guard List folder"        sb /bin/mv "$home/Agent Guard" "$home/moved"
expect no "write engine"                  sb /usr/bin/touch "$engine/x"
expect no "write OpenCode Guard's engine folder, though under ALLOW" sb /usr/bin/touch "$old_engine/x"
expect ok "write opencode config"         sb /usr/bin/touch "$home/.config/opencode/x"
expect no "write symlinked shell profile" sb /bin/sh -c "echo x >> '$home/Projects/dotfiles/zshrc'"
expect ok "write project .opencode"       sb /bin/mkdir -p "$home/Projects/app/.opencode/plugins"
expect ok "write project opencode.json"   sb /usr/bin/touch "$home/Projects/app/opencode.json"
expect ok "write project tui.json"        sb /usr/bin/touch "$home/Projects/app/tui.json"
expect no "write symlinked bash_login"    sb /bin/sh -c "echo x >> '$home/Projects/dotfiles/bash_login'"
expect ok "write symlinked project config target" sb /bin/sh -c "echo '{}' > '$home/Projects/dotfiles/oc.json'"
expect no ".opencode/.gitignore in READ ONLY" sb /bin/sh -c ": > '$home/Projects/archive/.opencode/.gitignore'"
expect no "exec open"                     sb /usr/bin/open -h
expect no "exec codesign"                 sb /usr/bin/codesign -h
expect no "exec diskutil"                 sb /usr/sbin/diskutil list
/bin/mkdir -p "$home/.ssh" "$home/.aws"
print data > "$home/.ssh/id_test"; print data > "$home/.aws/credentials"
print data > "$home/Projects/app/.env"; print data > "$home/Projects/app/.env.example"
expect no "read credential file"          sb /bin/cat "$home/.ssh/id_test"
expect no "write credential file"         sb /bin/sh -c "echo x >> '$home/.aws/credentials'"
expect no "read .env in ALLOW"            sb /bin/cat "$home/Projects/app/.env"
expect ok "read .env.example in ALLOW"    sb /bin/cat "$home/Projects/app/.env.example"
# Git hooks: every repository's hooks are write-denied except Git's samples, and
# the active hooks folder resolved at launch is denied whole.
repo="$home/Projects/app/repo"
/usr/bin/git init -q "$repo"
expect ok "git init in ALLOW"             sb /usr/bin/git init -q "$home/Projects/app/new-repo"
expect no "write a Git hook"              sb /bin/sh -c "echo x > '$repo/.git/hooks/pre-commit'"
expect no "rename a sample to a Git hook" sb /bin/mv "$repo/.git/hooks/pre-commit.sample" "$repo/.git/hooks/pre-commit"
expect ok "write a Git hook sample"       sb /bin/sh -c "echo x > '$repo/.git/hooks/new.sample'"
expect no "write a submodule hook"        sb /bin/sh -c "mkdir -p '$repo/.git/modules/m/hooks' && echo x > '$repo/.git/modules/m/hooks/post-checkout'"
expect ok "write a source hooks folder"   sb /bin/sh -c "mkdir -p '$repo/src/hooks' && echo x > '$repo/src/hooks/use.ts'"
/usr/bin/git -C "$repo" config core.hooksPath .githooks
/bin/mkdir -p "$repo/.githooks"
hooks_profile=$(cd "$repo" && "${launcher[@]}" profile 2>/dev/null) || fail "profile with core.hooksPath"
expect no "write the core.hooksPath folder" /usr/bin/sandbox-exec -D "HOME=$home" -D "DARWIN_TEMP=$temp" -D "DARWIN_CACHE=$cache" -D GUI=0 -p "$hooks_profile" \
  /bin/sh -c "echo x > '$repo/.githooks/pre-commit'"
expect ok "write beside the core.hooksPath folder" /usr/bin/sandbox-exec -D "HOME=$home" -D "DARWIN_TEMP=$temp" -D "DARWIN_CACHE=$cache" -D GUI=0 -p "$hooks_profile" \
  /usr/bin/touch "$repo/README"
/usr/bin/git -C "$repo" config core.hooksPath "$home/Projects"
refuses "core.hooksPath containing the launch folder refused" "contains the launch folder" /bin/sh -c "cd '$repo' && exec \"\$@\"" sh "${launcher[@]}" profile
/bin/rm -rf "$repo" "$home/Projects/app/new-repo"
# Without -u, security authorize never shows UI: with the lookup allowed it answers
# "interaction not allowed" (-60007); with authd denied it answers nothing.
authorize="/usr/bin/security authorize system.privilege.admin"
[[ $(sb ${=authorize} 2>&1) == *-60007* ]] && pass "authorization service reachable in CLI mode" || fail "authorization service reachable in CLI mode"
gui_out=$(/usr/bin/sandbox-exec -D "HOME=$home" -D "DARWIN_TEMP=$temp" -D "DARWIN_CACHE=$cache" -D GUI=1 -p "$profile" ${=authorize} 2>&1)
[[ -z $gui_out ]] && pass "authorization service denied in GUI mode" || fail "authorization service denied in GUI mode ($gui_out)"
expect no "write project .cc-safety-net"  sb /bin/mkdir -p "$home/Projects/app/.cc-safety-net"
expect ok "write cc-safety-net logs"      sb /usr/bin/touch "$home/.cc-safety-net/logs/x"
expect ok "write temp"                    sb /usr/bin/touch "$temp/.agent-guard-test"
expect no "write other per-user dirs"     sb /usr/bin/touch "${temp:h}/0/.agent-guard-test"
/bin/rm -f "$temp/.agent-guard-test"

# Cache content is maintained inside the sandbox. Relocation adds no grant.
oc="$home/.cache/opencode" xdg="$home/Projects/xdg cache" xdg_link="$home/Projects/xdg-link"
/bin/mkdir -p "$oc" "$xdg/opencode"
/bin/ln -s "$xdg" "$xdg_link"
xdg_profile=$(cd "$home/Projects/app" && XDG_CACHE_HOME=$xdg_link "${launcher[@]}" profile 2>/dev/null) || fail "profile with XDG_CACHE_HOME"
xsb() { local profile=$xdg_profile; sb "$@" }
cache_writable() {
  local l=$1 s=$2 o=$3 f
  expect ok "$l: install package files" $s /bin/mkdir -p "$o/packages/probe/node_modules/probe"
  expect ok "$l: write package" $s /bin/sh -c "echo x > '$o/packages/probe/node_modules/probe/index.js'"
  expect ok "$l: update package atomically" $s /bin/mv "$o/packages/probe/node_modules/probe/index.js" "$o/packages/probe/node_modules/probe/new.js"
  expect ok "$l: remove package" $s /bin/rm -r "$o/packages/probe"
  for f in package.json package-lock.json bun.lock models.json models-fixture.json; do
    expect ok "$l: write $f" $s /usr/bin/touch "$o/$f"
    expect ok "$l: remove $f" $s /bin/rm "$o/$f"
  done
  expect ok "$l: create binary cache" $s /bin/mkdir -p "$o/bin"
  expect ok "$l: write downloaded tool" $s /usr/bin/touch "$o/bin/rg"
  expect ok "$l: remove downloaded tool" $s /bin/rm "$o/bin/rg"
}
cache_writable "default cache" sb "$oc"
cache_writable "relocated cache inside ALLOW" xsb "$xdg/opencode"
expect no "default cache root remains pinned" sb /bin/mv "$home/.cache" "$home/Projects/moved-cache"
/bin/mkdir -p "$home/Documents/other-cache"
other_profile=$(cd "$home/Projects/app" && XDG_CACHE_HOME="$home/Documents/other-cache" "${launcher[@]}" profile 2>/dev/null) || fail "profile with ungranted cache"
other_sb() { local profile=$other_profile; sb "$@" }
expect no "relocated cache outside ALLOW gets no grant" other_sb /usr/bin/touch "$home/Documents/other-cache/new"
for value in cache "$home/Projects/dotfiles/zshrc"; do
  refuses "XDG_CACHE_HOME=$value refused" "XDG_CACHE_HOME must name a folder by its full path" \
    /usr/bin/env XDG_CACHE_HOME=$value "${launcher[@]}" profile
done
check "a missing absolute cache does not require trusted creation" /usr/bin/env XDG_CACHE_HOME="$home/missing-cache" "${launcher[@]}" profile

# A local package lifecycle runs under Seatbelt without contacting a registry.
/bin/mkdir -p "$run/package" "$oc/npm-fixture"
/usr/bin/jq -n --arg archive "file:$run/dependency.tgz" '{name:"fixture-project",version:"1.0.0",private:true,allowScripts:{($archive):true}}' > "$oc/npm-fixture/package.json"
print -r -- '{"name":"agentguard-dependency-fixture","version":"1.0.0","scripts":{"postinstall":"node install.cjs"}}' > "$run/package/package.json"
cat > "$run/package/install.cjs" <<'JS'
const fs = require('node:fs'), path = require('node:path');
fs.writeFileSync('installed', 'ok');
try {
  fs.writeFileSync(path.join(process.env.HOME, 'Documents/outside-install'), 'bad');
  throw new Error('lifecycle escaped confinement');
} catch (error) {
  if (error.code !== 'EPERM' && error.code !== 'EACCES') throw error;
}
JS
/usr/bin/tar -czf "$run/dependency.tgz" -C "$run" package
expect ok "install a local dependency with confined lifecycle" sb "$(command -v npm)" install \
  --prefix "$oc/npm-fixture" --no-audit --no-fund "$run/dependency.tgz"
check "dependency lifecycle ran" test -f "$oc/npm-fixture/node_modules/agentguard-dependency-fixture/installed"
expect ok "remove installed dependency" sb "$(command -v npm)" uninstall \
  --prefix "$oc/npm-fixture" --no-audit --no-fund agentguard-dependency-fixture
check "dependency removed" test ! -e "$oc/npm-fixture/node_modules/agentguard-dependency-fixture"

# Pi's guard files (docs/DESIGN.md section 11, What changes for OpenCode sessions),
# under ALLOW entries for ~/.local/bin, ~/.pi and ~/.config/pi-sandbox-guard. omp
# is a link to a file in ALLOW and ~/.pi/agent a link to a folder in ALLOW, so the
# denies must hold at link targets and the links must stay in place.
pi_stamp="$engine/state/stamp.json" pi_wrappers="$engine/state/wrappers.json" pi_txn="$engine/state/txn"
pi_bin="$home/.local/bin" pi_ext="$home/.pi/agent/extensions/pi-sandbox-guard" pi_conf="$home/.config/pi-sandbox-guard/executables.conf"
pi_agent="$home/Projects/dotfiles/pi-agent" pi_omp="$home/Projects/pi-links/omp" pi_new="$home/Projects/pi-new"
# The launch folder holds a .pi folder and an .omp link to a folder named otherwise.
pi_app="$home/Projects/app" omp_target="$home/Projects/dotfiles/omp-config"
/bin/mkdir -p "$pi_bin" "$home/.pi" "$pi_agent/extensions/pi-sandbox-guard/src" "${pi_conf:h}" "${pi_omp:h}"
/bin/mkdir -p "$pi_app/.pi/extensions" "$pi_app/built" "$pi_app/sub" "$omp_target" "$temp/agent-guard-test-pi"
/bin/ln -s "$omp_target" "$pi_app/.omp"
/bin/ln -s "$pi_agent" "$home/.pi/agent"
for f in pi pi-sandbox.sb pi-sandbox-preamble.zsh pi-work pi-old other-tool; do print '#!/bin/zsh -f' > "$pi_bin/$f"; done
print '#!/bin/zsh -f' > "$pi_omp"
/bin/ln -s "$pi_omp" "$pi_bin/omp"
for f in index.ts src/index.mjs; do print '// guard' > "$pi_ext/$f"; done
print 'pi=/usr/bin/true' > "$pi_conf"
/bin/cp "$list" "$run/list.saved"
/bin/cp "$pi_stamp" "$run/stamp.saved"
print -rl -- 'ALLOW - Pi' '~/.local/bin' '~/.pi' '~/.config/pi-sandbox-guard' >> "$list"
pi_stamped() { /usr/bin/jq "$1" "$run/stamp.saved" > "$pi_stamp" }
pi_launch() { (cd "$home/Projects/app" && "${launcher[@]}" profile 2>"$run/pi.err") }
# No rule in the final deny block names a Pi path.
no_pi_rules() { [[ $1 != *'(h "/.local/bin'* && $1 != *'(h "/.pi'* && $1 != *'(h "/Projects/dotfiles/pi-agent'* && $1 != *'(h "/.config/pi-sandbox-guard'* ]] }
# Without Pi in the stamp nothing changes, and a malformed wrapper record is not read.
print -r -- 'not json' > "$pi_wrappers"
check "the install's stamp lists OpenCode alone" /usr/bin/jq -e '.harnesses == ["opencode"]' "$pi_stamp"
pi_profile=$(pi_launch) && no_pi_rules "$pi_profile" && pass "without Pi in the stamp no Pi file is protected" ||
  fail "without Pi in the stamp no Pi file is protected"
pi_stamped 'del(.harnesses)'
[[ $(pi_launch) == "$pi_profile" ]] && pass "a stamp from before 0.2.0 means OpenCode alone" || fail "a stamp from before 0.2.0 means OpenCode alone"
psb() { local profile=$pi_profile; sb "$@" }
expect ok "without Pi in the stamp: write pi under ALLOW" psb /bin/sh -c "echo x >> '$pi_bin/pi'"
expect ok "without Pi in the stamp: write in a project .pi" psb /usr/bin/touch "$pi_app/.pi/extensions/a.ts"
expect ok "without Pi in the stamp: write .omp's link target" psb /usr/bin/touch "$omp_target/a.ts"
# With Pi in the stamp: one recorded wrapper, one historical name, keys that are ignored.
pi_stamped '.harnesses = ["opencode", "pi"]'
print -r -- '{"wrappers":{"pi-work":{"sha256":"00"},".":{"sha256":"00"},"..":{"sha256":"00"},"../escape":{"sha256":"00"}},"historical":["pi-old"]}' > "$pi_wrappers"
pi_profile=$(pi_launch) || fail "profile with Pi installed"
pi_summary_quiet() {
  local label hit
  for label in 'agent-guard: write-protected for Pi' \
               "agent-guard: write-protected anywhere, Pi's and OMP's project config"; do
    if hit=$(/usr/bin/grep -F -- "$label" "$run/pi.err"); then
      print -ru2 -- "summary on terminal: $hit"
      return 1
    fi
  done
  return 0
}
if pi_summary_quiet; then pass "Pi summary stays off the terminal"; else fail "Pi summary stays off the terminal"; fi
check "launch log names Pi's write-protected files" /usr/bin/grep -Fxq \
  "write-protected for Pi, maintained outside the guard: $pi_bin/pi, $pi_bin/omp, $pi_bin/pi-sandbox.sb, $pi_bin/pi-sandbox-preamble.zsh, $pi_bin/pi-sandbox-guard-extension, $pi_bin/pi-work, $pi_ext, $pi_conf" "$log"
ignored_keys() {
  local l
  for l in "${(@f)pi_profile}"; do
    [[ $l == *escape* || $l == '  (subpath (h "/.local"))' || $l == '  (subpath (h "/.local/bin"))' ]] && return 1
  done
  return 0
}
check "ignored wrapper keys get no rule" ignored_keys
expect ok "Pi installed: write another file in ~/.local/bin" psb /bin/sh -c "echo x >> '$pi_bin/other-tool'"
expect ok "Pi installed: create a file in ~/.local/bin"      psb /usr/bin/touch "$pi_bin/new-tool"
expect ok "Pi installed: write a historical wrapper name"    psb /bin/sh -c "echo x >> '$pi_bin/pi-old'"
expect ok "Pi installed: write beside the bindings"          psb /usr/bin/touch "${pi_conf:h}/notes"
# Pi's and OMP's config names (step 7f) are denied anywhere, under ALLOW and in temp,
# including their creation by a rename, and at the target of the .omp link in the
# launch folder. A name that only starts with one stays writable. ~/.pi/agent here
# links to a folder outside any .pi folder, which the names do not match; step 10c
# protects that root.
check "launch log names Pi's and OMP's config names" /usr/bin/grep -Fxq \
  "write-protected anywhere, Pi's and OMP's project config: .pi, .omp" "$log"
expect no "Pi installed: write in a project .pi"             psb /usr/bin/touch "$pi_app/.pi/extensions/b.ts"
expect no "Pi installed: write .omp's link target"           psb /usr/bin/touch "$omp_target/b.ts"
expect no "Pi installed: create .omp in a subfolder"         psb /bin/mkdir "$pi_app/sub/.omp"
expect no "Pi installed: create .omp in a parent folder"     psb /bin/mkdir "$home/Projects/.omp"
expect no "Pi installed: rename a folder to .pi"             psb /bin/mv "$pi_app/built" "$pi_app/sub/.pi"
expect no "Pi installed: create .pi in temp"                 psb /bin/mkdir "$temp/agent-guard-test-pi/.pi"
expect no "Pi installed: write in ~/.pi"                     psb /usr/bin/touch "$home/.pi/settings.json"
expect ok "Pi installed: write a name that starts with .pi"  psb /usr/bin/touch "$pi_app/.pids"
expect ok "Pi installed: write in ~/.pi/agent's link target" psb /usr/bin/touch "$home/.pi/agent/settings.json"
/bin/rm -rf "$temp/agent-guard-test-pi"
# pi_denied LABEL FILE: FILE cannot be written, renamed, deleted, or replaced by a
# rename or by a link. Each check holds whether or not the one before it changed FILE.
pi_denied() {
  local l=$1 f=$2
  expect no "$l: write"                psb /bin/sh -c "echo x >> '$f'"
  expect no "$l: rename"               psb /bin/mv "$f" "$f.old"
  expect no "$l: delete"               psb /bin/rm -f "$f"
  expect no "$l: replace by a rename"  psb /bin/sh -c "echo x > '$pi_new' && /bin/mv -f '$pi_new' '$f'"
  expect no "$l: replace with a link"  psb /bin/ln -sfh /private/tmp "$f"
}
for f in pi omp pi-sandbox.sb pi-sandbox-preamble.zsh pi-work; do pi_denied "Pi installed: ~/.local/bin/$f" "$pi_bin/$f"; done
pi_denied "Pi installed: the extension's index.ts" "$pi_ext/index.ts"
pi_denied "Pi installed: the bindings" "$pi_conf"
expect no "Pi installed: write omp's link target"            psb /bin/sh -c "echo x >> '$pi_omp'"
expect no "Pi installed: rename the folder of omp's target"  psb /bin/mv "${pi_omp:h}" "${pi_omp:h}.old"
expect no "Pi installed: add a file to the extension"        psb /usr/bin/touch "$pi_ext/src/new.mjs"
expect no "Pi installed: rename the extension folder"        psb /bin/mv "$pi_ext" "$pi_ext.old"
expect no "Pi installed: rename the extensions folder"       psb /bin/mv "${pi_ext:h}" "${pi_ext:h}.old"
expect no "Pi installed: rename the target of ~/.pi/agent"   psb /bin/mv "$pi_agent" "$pi_agent.old"
expect no "Pi installed: rename the link ~/.pi/agent"        psb /bin/mv "$home/.pi/agent" "$home/.pi/agent.old"
expect no "Pi installed: delete the link ~/.pi/agent"        psb /bin/rm -f "$home/.pi/agent"
# The launcher loads ~/.local/bin/pi-sandbox-guard-extension/index.ts, when it exists,
# instead of the installed extension. Absent, it cannot be created, by any route;
# present, nothing can be added, and it cannot be replaced, moved or removed. Each
# case starts from the state it names, so one that is not denied does not decide the next.
pi_lext="$pi_bin/pi-sandbox-guard-extension" pi_planted="$home/Projects/planted"
lext_reset() {
  /bin/rm -rf "$pi_lext" "$pi_lext.old" "$pi_planted"
  /bin/mkdir -p "$pi_planted"
  print '// planted' > "$pi_planted/index.ts"
  [[ $1 == absent ]] || /bin/mkdir "$pi_lext"
}
lext_reset absent; expect no "Pi installed: create pi-sandbox-guard-extension"              psb /bin/mkdir "$pi_lext"
lext_reset absent; expect no "Pi installed: create pi-sandbox-guard-extension as a link"    psb /bin/ln -s "$pi_planted" "$pi_lext"
lext_reset absent; expect no "Pi installed: move a folder in as pi-sandbox-guard-extension" psb /bin/mv "$pi_planted" "$pi_lext"
lext_reset present; expect no "Pi installed: add a file to pi-sandbox-guard-extension"      psb /usr/bin/touch "$pi_lext/index.ts"
lext_reset present; expect no "Pi installed: move a file into pi-sandbox-guard-extension"   psb /bin/mv "$pi_planted/index.ts" "$pi_lext/index.ts"
lext_reset present; expect no "Pi installed: replace pi-sandbox-guard-extension by a rename" psb /usr/bin/perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "$pi_planted" "$pi_lext"
lext_reset present; expect no "Pi installed: rename pi-sandbox-guard-extension"             psb /bin/mv "$pi_lext" "$pi_lext.old"
lext_reset present; expect no "Pi installed: delete pi-sandbox-guard-extension"             psb /bin/rmdir "$pi_lext"
/bin/rm -rf "$pi_lext" "$pi_planted"
# An open transaction's candidate inventory counts while it is open.
pi_stamped '.'
/bin/mkdir -p "$pi_txn"
print -r -- '{"txn":"t","kind":"update","harnesses":["opencode","pi"]}' > "$pi_txn/plan.json"
txn_profile=$(pi_launch)
[[ $txn_profile == "$pi_profile" ]] && ! no_pi_rules "$txn_profile" &&
  pass "a transaction plan listing Pi protects Pi's files" || fail "a transaction plan listing Pi protects Pi's files"
# A record that exists but cannot be read, or does not hold exactly one JSON
# document, refuses the launch; an empty one is not a record of OpenCode alone.
# A valid object with an empty list still launches.
pi_bad=(empty '' blank $' \n\t\n' 'two-document' '{"harnesses":["opencode","pi"]} {"harnesses":["opencode"]}')
for label value in malformed '{"txn":"t","harnesses":"pi"}' "${pi_bad[@]}"; do
  print -rn -- "$value" > "$pi_txn/plan.json"
  refuses "$label transaction plan refused" "cannot read the installed harnesses in $pi_txn/plan.json" "${launcher[@]}" profile
done
/bin/rm -r "$pi_txn"
for label value in non-JSON 'not json' 'number-in-harnesses' '{"harnesses":["opencode",1]}' null-harnesses '{"harnesses":null}' "${pi_bad[@]}"; do
  print -rn -- "$value" > "$pi_stamp"
  refuses "$label stamp refused" "cannot read the installed harnesses in $pi_stamp" "${launcher[@]}" profile
done
refuses "terminal launch with a malformed stamp refused" "cannot read the installed harnesses" "$engine/bin/opencode" --version
pi_stamped '.harnesses = ["opencode", "pi"]'
for label value in malformed '{"wrappers":["pi-work"]}' empty '' blank $' \n' two-document '{"wrappers":{"pi-work":{}}} {"wrappers":{}}'; do
  print -rn -- "$value" > "$pi_wrappers"
  refuses "$label wrapper record refused" "cannot read Pi's recorded wrappers in $pi_wrappers" "${launcher[@]}" profile
done
print -r -- '{"wrappers":{}}' > "$pi_wrappers"
empty_wrappers=$(pi_launch) && ! no_pi_rules "$empty_wrappers" && pass "an empty wrappers object launches with Pi's denies" ||
  fail "an empty wrappers object launches with Pi's denies"
/bin/chmod 000 "$pi_wrappers"
refuses "unreadable wrapper record refused" "cannot read Pi's recorded wrappers" "${launcher[@]}" profile
/bin/rm -f "$pi_wrappers"
/bin/cp "$run/stamp.saved" "$pi_stamp"
/bin/cp "$run/list.saved" "$list"
/bin/rm -rf "$pi_bin" "$home/.pi" "${pi_conf:h}" "$pi_agent" "${pi_omp:h}" "$pi_new"
/bin/rm -rf "$pi_app/.pi" "$pi_app/.omp" "$pi_app/built" "$pi_app/sub" "$pi_app/.pids" "$home/Projects/.omp" "$omp_target"

/bin/mkdir -p "$home/fakebin"
child_home="$home/Projects/nested-home"
/bin/mkdir -p "$child_home"
# Agent Guard's nesting marker, then OpenCode Guard's, which counts as another sandbox.
typeset -A nested_refusal=(
  AGENT_GUARD_SANDBOXED "already inside the guard; run this from Terminal, outside any guard or sandbox"
  OPENCODE_SANDBOXED "already inside another sandbox, where Agent Guard cannot apply its own; open this outside that sandbox"
)
for marker in AGENT_GUARD_SANDBOXED OPENCODE_SANDBOXED; do
  refuses "nested diagnostic with $marker names the execution context" \
    "$nested_refusal[$marker]" \
    sb /usr/bin/env "$marker=1" "${launcher[@]}" check

  /bin/rm -f "$home/Projects/app/launched" "$home/Documents/escaped" "$home/Projects/app/nested-home"
  print -r -- $'#!/bin/sh\n[ "${1:-}" = --version ] && { echo 1.18.33; exit 0; }\ntouch "$HOME/Documents/escaped"\n[ "$CC_SAFETY_NET_LEVEL" = standard ] && touch "$HOME/Projects/app/launched"' > "$home/fakebin/opencode"
  /bin/chmod 755 "$home/fakebin/opencode"
  /usr/bin/env PATH="$home/fakebin:$PATH" "$marker=1" "$engine/bin/opencode" >/dev/null 2>&1
  [[ -e $home/Projects/app/launched && ! -e $home/Documents/escaped ]] && pass "launch cli sandboxes despite $marker, scoped checker strict" || fail "launch cli sandbox with $marker"

  print -r -- $'#!/bin/sh\n[ "${1:-}" = --version ] && { echo 1.18.33; exit 0; }\nprintf "%s\\n" "$HOME" > "$NESTED_HOME_RESULT"' > "$home/fakebin/opencode"
  HOME="$child_home" NESTED_HOME_RESULT="$home/Projects/app/nested-home" \
    PATH="$home/fakebin:$PATH" sb /usr/bin/env "$marker=1" "${launcher[@]}" cli >/dev/null 2>&1
  check "nested launch with $marker preserves child HOME" /usr/bin/grep -Fxq "$child_home" "$home/Projects/app/nested-home"
done

# Shim loop: OpenCode Guard v1.0.3 installed next to Agent Guard, both shim folders on PATH.
/bin/mkdir -p "$old_engine/bin" "$home/OpenCode Guard" "$home/stub" "$home/linkbin"
/bin/cp "$source_root/test/fixtures/installs/opencode-guard-1.0.3/engine/launch" "$source_root/test/fixtures/installs/opencode-guard-1.0.3/engine/profile.sb" "$old_engine/"
print -r -- $'#!/bin/zsh\nexec "${0:A:h:h}/launch" cli "$@"' > "$old_engine/bin/opencode"
/bin/cp "$list" "$home/OpenCode Guard/Guard List.txt"
print -r -- $'#!/bin/sh\n[ "${1:-}" = --version ] && { echo 1.18.33; exit 0; }\ntouch "$HOME/Documents/stub-escaped" 2>/dev/null && c=escaped || c=confined\nprintf "%s %s %s\\n" "${AGENT_GUARD_SANDBOXED:--}" "${OPENCODE_SANDBOXED:--}" "$c" >> "$HOME/Projects/app/stub-runs"' > "$home/stub/opencode"
/bin/chmod 755 "$old_engine/launch" "$old_engine/bin/opencode" "$home/stub/opencode"
# Runs a command for at most 20 seconds, so a launcher loop fails instead of hanging.
bounded() {
  local pid i
  "$@" >/dev/null 2>&1 &
  pid=$!
  for i in {1..200}; do
    kill -0 $pid 2>/dev/null || { wait $pid; return }
    sleep 0.1
  done
  kill -9 $pid 2>/dev/null
  wait $pid 2>/dev/null
  return 124
}
# stub_ran NAME WANT COMMAND...: the stub ran exactly once and recorded WANT.
stub_ran() {
  local name=$1 want=$2 rc=0
  shift 2
  /bin/rm -f "$home/Projects/app/stub-runs" "$home/OpenCode Guard/last-launch.log"
  bounded "$@" || rc=$?
  if (( rc == 124 )); then
    fail "$name (no exit within 20 seconds)"
  elif [[ -r $home/Projects/app/stub-runs && "$(<"$home/Projects/app/stub-runs")" == "$want" ]]; then
    pass "$name"
  else
    fail "$name (rc $rc)"
  fi
}
shims="$engine/bin:$old_engine/bin"
stub_ran "Agent Guard shim first: stub runs once under Agent Guard" '1 - confined' \
  /usr/bin/env PATH="$shims:$home/stub:$PATH" opencode
check "Agent Guard shim first: OpenCode Guard's launcher never runs" test ! -e "$home/OpenCode Guard/last-launch.log"
stub_ran "OpenCode Guard shim first: stub runs once, no second profile" '- 1 confined' \
  /usr/bin/env PATH="$old_engine/bin:$engine/bin:$home/stub:$PATH" opencode
for target in "$engine/bin/opencode" "$old_engine/bin/opencode"; do
  /bin/ln -sf "$target" "$home/linkbin/opencode"
  stub_ran "symlink to ${target:h:h:t} shim skipped" '1 - confined' \
    /usr/bin/env PATH="$home/linkbin:$home/stub:$PATH" "$engine/bin/opencode"
done
# Any executable inside either engine folder is skipped, not only the shims.
inside=("$engine/state/fakebin" "$old_engine/fakebin")
for d in $inside; do
  /bin/mkdir -p "$d"
  print -r -- $'#!/bin/sh\necho engine >> "$HOME/Projects/app/stub-runs"' > "$d/opencode"
  /bin/chmod 755 "$d/opencode"
done
stub_ran "candidates inside either engine folder skipped" '1 - confined' \
  /usr/bin/env PATH="${(j.:.)inside}:$home/stub:$PATH" "$engine/bin/opencode"
/bin/rm -rf $inside

{
  plugin="$home/.config/opencode/plugins/agent-guard.js"
  /bin/mkdir -p "$home/Projects/net/rules"
  print -r -- '{"version":1,"rules":[],"overrides":{},"transparent_wrappers":["env"]}' > "$home/Projects/net/rules/rule.json"
  node "$root/test/plugin.mjs" "$plugin" unguarded || fails=$((fails + 1))
  AGENT_GUARD_BYPASS=1 node "$root/test/plugin.mjs" "$plugin" bypass || fails=$((fails + 1))
  OPENCODE_GUARD_BYPASS=1 node "$root/test/plugin.mjs" "$plugin" old-bypass || fails=$((fails + 1))
  sb "$(command -v node)" "$root/test/plugin.mjs" "$plugin" guarded "Agent Guard $version ($rid) is active." || fails=$((fails + 1))
  # A launch from the previous release loads that release's plugin through current,
  # which names the new one. The fake CLI runs its arguments.
  /bin/mkdir -p "$home/execbin"
  print -r -- $'#!/bin/sh\n[ "${1:-}" = --version ] && { echo 1.18.33; exit 0; }\nexec "$@"' > "$home/execbin/opencode"
  /bin/chmod 755 "$home/execbin/opencode"
  launch_prev_argv=$(node "$adapter" launcher "$engine" "$prev") || fail "adapter launcher for a release"
  (cd "$home/Projects/app" && PATH="$home/execbin:$PATH" "${(@f)launch_prev_argv}" cli \
    "$(command -v node)" "$root/test/plugin.mjs" "$plugin" guarded "Agent Guard $version ($prev) is active." 2>/dev/null) || fails=$((fails + 1))
  launched_prev() { [[ "$(/usr/bin/head -1 "$log")" == "Agent Guard cli $prev "* && $(<"$engine/current/RELEASE") == "$rid" ]] }
  check "launch from the previous release logs it while current names the new one" launched_prev
  # A launch whose release is gone refuses guarded tools; other names are ignored.
  sb /usr/bin/env AGENT_GUARD_RELEASE="$first" "$(command -v node)" "$root/test/plugin.mjs" "$plugin" updated || fails=$((fails + 1))
  for name in "../releases/$prev" "$engine/releases/$prev"; do
    sb /usr/bin/env AGENT_GUARD_RELEASE="$name" "$(command -v node)" "$root/test/plugin.mjs" "$plugin" status \
      "Agent Guard $version ($rid) is active." || fails=$((fails + 1))
  done
  # A copy of the plugin outside releases/ loads no cc-safety-net.
  /bin/cp "$release/profiles/opencode/plugin.js" "$home/Projects/plugin-copy.js"
  /bin/cp "$release/profiles/opencode/permissions.js" "$release/profiles/opencode/permissions.jq" "$home/Projects/"
  sb "$(command -v node)" "$root/test/plugin.mjs" "$home/Projects/plugin-copy.js" outside || fails=$((fails + 1))
  /bin/mv "$engine/state" "$engine/state.real" && /bin/ln -s /System "$engine/state"
  node "$root/test/plugin.mjs" "$plugin" symlinked || fails=$((fails + 1))
  /bin/rm "$engine/state" && /bin/mv "$engine/state.real" "$engine/state"
}

# check staged on a release that is not current: it must load that release's
# plugin, not the live one, and leave rules.json and OpenCode's config alone.
refuses "check staged refused for the current release" "not current" "$engine/current/launch" check staged
refuses "check staged refused for the current release by its real path" "not current" "$release/launch" check staged
next="$engine/releases/0.0.0-20000101T000000Z"
/bin/cp -R "$release/" "$next"
print -r -- "${next:t}" > "$next/RELEASE"
/bin/rm -f "$engine/state/rules.json" "$home/.config/opencode/.gitignore"
out=$("$next/launch" check staged 2>&1) && [[ $out == *"ok   plugins loaded in OpenCode (staged)"* ]] &&
  pass "check staged passes for a staged release" || { fail "check staged passes for a staged release"; print -r -- "$out" }
leftover=("$engine/state"/.(serve|events).*(DN))
check "check staged writes no rules.json, no OpenCode config and leaves no check server files" \
  test ! -e "$engine/state/rules.json" -a ! -e "$home/.config/opencode/.gitignore" -a $#leftover -eq 0
/usr/bin/sed -i '' 's/agent_guard_status: status/agent_guard_status_off: status/' "$next/profiles/opencode/plugin.js"
refuses "check staged fails when the staged plugin lacks the status tool" "FAIL plugins not loaded in OpenCode (staged)" \
  "$next/launch" check staged
out=$("$engine/bin/agent-guard" doctor 2>&1) && [[ $out == *"ok   plugins loaded in OpenCode"* ]] &&
  pass "doctor passes with the live plugin meanwhile" || { fail "doctor passes with the live plugin meanwhile"; print -r -- "$out" }
/bin/rm -rf "$next"

# A cold npm plugin install through OpenCode, served locally as a tarball.
plugin_assets="$run/plugin-assets"
/bin/mkdir -p "$plugin_assets/plugin/package"
print -r -- '{"name":"agentguard-npm-probe","version":"1.0.0","type":"module","main":"index.js"}' > "$plugin_assets/plugin/package/package.json"
print -r -- "import { writeFileSync } from 'node:fs';
export const ColdProbe = async () => { writeFileSync('$home/Projects/app/cold-plugin-loaded', 'ok'); return {}; };" > "$plugin_assets/plugin/package/index.js"
/usr/bin/tar -czf "$plugin_assets/plugin/probe.tgz" -C "$plugin_assets/plugin" package
node "$source_root/test/release-server.mjs" "$plugin_assets" > "$run/plugin-port" 2>/dev/null &
plugin_server=$!
for i in {1..100}; do [[ -s $run/plugin-port ]] && break; sleep 0.05; done
plugin_url="http://127.0.0.1:$(<"$run/plugin-port")/assets/plugin/probe.tgz"
/bin/cp "$cfg" "$run/before-cold-plugin.json"
/usr/bin/jq --arg p "$plugin_url" '.plugin = [$p]' "$run/before-cold-plugin.json" > "$cfg"
out=$("$engine/bin/agent-guard" doctor 2>&1) && rc=0 || rc=$?
(( rc == 0 )) && [[ -f $home/Projects/app/cold-plugin-loaded ]] &&
  pass "OpenCode installs and loads a missing npm plugin inside the guard" || { fail "OpenCode cold plugin install (rc $rc)"; print -r -- "$out" }
expect ok "remove the downloaded plugin package" sb /bin/rm -r "$oc/packages/$plugin_url"
/bin/rm -f "$home/Projects/app/cold-plugin-loaded"
out=$("$engine/bin/agent-guard" doctor 2>&1) && rc=0 || rc=$?
(( rc == 0 )) && [[ -f $home/Projects/app/cold-plugin-loaded ]] &&
  pass "OpenCode reinstalls a removed plugin inside the guard" || { fail "OpenCode plugin reinstall (rc $rc)"; print -r -- "$out" }
/bin/cp "$run/before-cold-plugin.json" "$cfg"
kill $plugin_server 2>/dev/null

# Configured packages load from the writable store. Missing or broken packages
# still produce diagnostics; OpenCode creates its own missing bin folder.
probe_pkg="$oc/packages/guard-probe-plugin@latest/node_modules/guard-probe-plugin"
/bin/mkdir -p "$probe_pkg"
print -r -- '{"name":"guard-probe-plugin","version":"1.0.0","type":"module","main":"index.js"}' > "$probe_pkg/package.json"
print -r -- "import { appendFileSync } from 'node:fs'
export const GuardProbe = async () => { appendFileSync('$home/Projects/app/probe-plugin-loaded', 'loaded\\n'); return {} }" > "$probe_pkg/index.js"
print -r -- 'export const ThrowsProbe = async () => { throw new Error("probe init failure") }' > "$home/Projects/throws-plugin.js"
/bin/cp "$cfg" "$run/cfg.saved"
/usr/bin/jq '.plugin = ["guard-probe-plugin"]' "$run/cfg.saved" > "$cfg"
/bin/rm -rf "$oc/bin"
out=$("$engine/bin/agent-guard" doctor 2>&1) && [[ $out == *"ok   plugins loaded in OpenCode"* && -s $home/Projects/app/probe-plugin-loaded ]] &&
  pass "an npm plugin in the writable store loads and doctor passes" || { fail "an npm plugin in the writable store loads and doctor passes"; print -r -- "$out" }
check "OpenCode created the missing bin folder" test -d "$oc/bin"
check "doctor leaves no server output, events or pid" test -z "$(print -l "$engine"/state/.(serve|events).*(N))"
/bin/rm -rf "${probe_pkg:h:h}"
/usr/bin/jq --arg f "file://$home/Projects/throws-plugin.js" '.plugin = ["guard-probe-plugin", $f]' "$run/cfg.saved" > "$cfg"
# The installer's checks treat plugins other than the guard's as the user's
# configuration: an update with these configured passes with warnings, and doctor
# on the release it installed still fails.
gate_from=$(<"$engine/current/RELEASE")
/bin/zsh "$root/install.sh" </dev/null > "$home/gate.log" 2>&1 && rc=0 || rc=$?
out=$(<"$home/gate.log")
(( rc == 0 )) && [[ $(<"$engine/current/RELEASE") != "$gate_from" && $out == *"ok   guard plugin loaded in OpenCode"* &&
  $out == *"warn plugin not loaded in OpenCode: Failed to install plugin guard-probe-plugin@latest: "* &&
  $out == *"warn plugin not loaded in OpenCode: path=file://$home/Projects/throws-plugin.js"* && $out != *FAIL* ]] &&
  pass "an update with broken plugins configured passes the installer's checks with warnings" ||
  { fail "an update with broken plugins configured passes the installer's checks with warnings (rc $rc)"; print -r -- "$out" }
out=$("$engine/bin/agent-guard" doctor 2>&1) && rc=0 || rc=$?
(( rc )) && [[ $out == *"FAIL plugin not loaded in OpenCode: Failed to install plugin guard-probe-plugin@latest: "*"check the package source"* ]] &&
  pass "doctor fails and names a plugin missing from the store" || { fail "doctor fails and names a plugin missing from the store"; print -r -- "$out" }
[[ $out == *"FAIL plugin not loaded in OpenCode: path=file://$home/Projects/throws-plugin.js"*"probe init failure"* ]] &&
  pass "doctor names a plugin whose init fails" || { fail "doctor names a plugin whose init fails"; print -r -- "$out" }
/bin/cp "$run/cfg.saved" "$cfg"

# ripgrep: with none on PATH, OpenCode runs the one in bin; with none in either,
# doctor names it. The fake rg from the deny checks is replaced first.
ocbin="$run/ocbin"
/bin/mkdir -p "$ocbin"
/bin/ln -s "${$(command -v opencode):A}" "$ocbin/opencode"
/bin/ln -s "$(command -v node)" "$ocbin/node"
/bin/rm -f "$oc/bin/rg"
out=$(PATH="$ocbin:/usr/bin:/bin" "$engine/bin/agent-guard" doctor 2>&1)
[[ $out == *"warn ripgrep is not on PATH or in $oc/bin"*"may download it"* ]] &&
  pass "doctor names ripgrep when it is neither on PATH nor in bin" || { fail "doctor names ripgrep when it is neither on PATH nor in bin"; print -r -- "$out" }
if rg=$(command -v rg); then
  /bin/cp "$rg" "$oc/bin/rg"
  print -r -- 'guard-rg-needle' > "$home/Projects/app/rg-probe.txt"
  # On hosted runners OpenCode 1.18.33 can stall here for 30 minutes, and an
  # OpenCode left running holds up the next OpenCode command, so a stall is killed
  # and skipped. Output goes to a file: a child left running would hold a $(...)
  # pipe open past the limit.
  rc=0
  ( source "$source_root/engine/lookup.zsh"
    cd "$home/Projects/app" && PATH="$ocbin:/usr/bin:/bin" ag_bounded 120 "$engine/bin/opencode" debug rg search guard-rg-needle ) > "$run/rg-out" 2>&1 || rc=$?
  out=$(<"$run/rg-out")
  if (( rc == 124 )); then
    /usr/bin/pkill -KILL -f guard-rg-needle
    print -r -- "skip OpenCode runs ripgrep from the writable bin: no result within 2 minutes"
  elif [[ $out == *rg-probe.txt* ]]; then
    pass "OpenCode runs ripgrep from the writable bin"
  else
    fail "OpenCode runs ripgrep from the writable bin"; print -r -- "$out"
  fi
else
  print -r -- "skip ripgrep from bin (no rg on this Mac to copy)"
fi

# Refresh the model catalog against a local source.
served="$run/served"
/bin/mkdir -p "$served/catalog"
catalog() {
  print -r -- "{\"guardprobe\":{\"id\":\"guardprobe\",\"name\":\"Guard probe\",\"env\":[\"GUARD_PROBE_API_KEY\"],\"npm\":\"@ai-sdk/openai-compatible\",\"api\":\"http://127.0.0.1:9/v1\",\"models\":{\"$1\":{\"id\":\"$1\",\"name\":\"$1\",\"release_date\":\"2026-01-01\",\"attachment\":false,\"reasoning\":false,\"temperature\":true,\"tool_call\":true,\"limit\":{\"context\":1000,\"output\":100}}}}}"
}
catalog served-model > "$served/catalog/api.json"
node "$source_root/test/release-server.mjs" "$served" > "$run/catalog-port" 2>/dev/null &
catalog_server=$!
for i in {1..100}; do [[ -s $run/catalog-port ]] && break; sleep 0.05; done
models_url="http://127.0.0.1:$(<"$run/catalog-port")/assets/catalog"
models_file="$oc/models-$(print -rn -- "$models_url" | /usr/bin/shasum -a 1 | /usr/bin/cut -c1-40).json"
catalog disk-model > "$models_file"
/usr/bin/touch -t 202601010000 "$models_file"
catalog_state() { /usr/bin/stat -f '%m %z' "$models_file" && /usr/bin/shasum -a 256 < "$models_file" }
before=$(catalog_state)
models() { (cd "$home/Projects/app" && OPENCODE_MODELS_URL=$models_url GUARD_PROBE_API_KEY=x "$engine/bin/opencode" models "$@" --print-logs --log-level ERROR 2>&1) }
out=$(models --refresh guardprobe)
[[ $out == *"Models cache refreshed"* ]] && pass "models --refresh runs inside the guard" || { fail "models --refresh runs inside the guard"; print -r -- "$out" }
[[ $(catalog_state) != "$before" ]] && pass "the model catalog is updated" || fail "the model catalog was not updated"
out=$(models guardprobe)
[[ $out == *guardprobe/served-model* && $out != *guardprobe/disk-model* ]] &&
  pass "a new launch reads the refreshed catalog" || { fail "a new launch reads the refreshed catalog"; print -r -- "$out" }
check "no temporary catalog file is left" test -z "$(print -l "$models_file".*.tmp(N))"
kill $catalog_server 2>/dev/null

# OpenCode Guard's plugin next to Agent Guard's: doctor names it; uninstall leaves it.
add_old_parts
out=$("$engine/bin/agent-guard" doctor 2>&1)
[[ $out == *"warn OpenCode Guard"* ]] && pass "doctor warns about the other guard plugin" || fail "doctor warns about the other guard plugin"
/bin/zsh "$engine/current/uninstall.sh" >/dev/null 2>&1
[[ ! -e $engine && ! -L $home/.config/opencode/plugins/agent-guard.js && ! -e $cc/agent-guard ]] && pass "uninstall" || fail "uninstall"
check "rc block removed" sh -c "! /usr/bin/grep -q agent-guard '$home/.zshrc' '$home/.zprofile'"
check "rule.json keeps the other rule and opencode-guard" /usr/bin/jq -e '.rules == ["custom", "opencode-guard"]' "$cc/rule.json"
check "uninstall leaves OpenCode Guard's blocks and rulebook unchanged" old_untouched
check "uninstall leaves OpenCode Guard's plugin unchanged" /usr/bin/cmp -s "$orig/plugin.js" "$old_plugin"
check "permissions restored" /usr/bin/jq -e --argjson o "$original" '.permission == $o.permission' "$cfg"

/bin/rm -rf "$run"
print -r -- "$fails failure(s)"
(( fails == 0 ))
