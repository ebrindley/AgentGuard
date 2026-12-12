#!/bin/zsh
# usage: scripts/check-seams.zsh TREE BOOTSTRAP
# TREE is the unpacked release folder, BOOTSTRAP the filled install.sh.
# Test copies replace each production form below with a test form
# (test/engines/zsh.mjs, release). Fails when a form is missing or occurs more
# than once, or when AG_TEST_ appears anywhere in the shipped files.
emulate -L zsh
setopt no_unset pipe_fail extended_glob

(( $# == 2 )) && [[ -d $1 && -f $2 ]] || { print -u2 'usage: check-seams.zsh TREE BOOTSTRAP'; exit 2 }
tree=$1 bootstrap=$2
fails=0

# once FILE FORM: FORM must be exactly one line of FILE, apart from indentation.
once() {
  local l n=0
  [[ -f $1 ]] || { print -ru2 -- "seam: missing ${1#$tree/}"; fails=$((fails + 1)); return }
  for l in "${(@f)$(<$1)}"; do
    [[ ${l##[[:space:]]#} == "$2" ]] && n=$((n + 1))
  done
  (( n == 1 )) && return
  print -ru2 -- "seam: ${1:t}: found $n times, expected once: $2"
  fails=$((fails + 1))
}

download_base="local repo='https://github.com/ebrindley/AgentGuard'; local -a curl_proto=(--proto '=https' --proto-redir '=https')"
once "$bootstrap" "$download_base"
once "$bootstrap" 'test_point() { : }'
once "$bootstrap" "account_home || die 'cannot resolve account home'"
# The launcher's account lookup, which test/fixture-home.mjs replaces.
once "$tree/engine/launch" "account_home || { print -ru2 'agent-guard: cannot resolve account home'; exit 1 }"
# account.zsh keeps its function; a test copy appends an override after it.
once "$tree/engine/account.zsh" 'account_home() {'
# The installer's kill and fail points, for every module and uninstall.sh.
once "$tree/installer/lib.zsh" 'test_point() { : }'
# The boot time that decides forwarder removal, and the running-process check of a migration.
once "$tree/installer/lib.zsh" 'boot_time() {'
once "$tree/installer/lib.zsh" 'local pgrep=/usr/bin/pgrep'
once "$tree/installer/lib.zsh" 'system_app="/Applications/Agent Guard.app"'
once "$tree/engine/agent-guard" "$download_base"
# updates.zsh keeps the repository and the transport's protocol limits on separate lines.
once "$tree/engine/updates.zsh" "local repo='https://github.com/ebrindley/AgentGuard'"
once "$tree/engine/updates.zsh" "local -a curl_proto=(--proto '=https' --proto-redir '=https')"
# OpenCode's release lookup addresses, and the address a desktop archive must
# start with, which a test copy points at a local server.
once "$tree/profiles/opencode/update.zsh" "url='https://opencode.ai/update/api/latest/cli/npm'"
once "$tree/profiles/opencode/update.zsh" "url='https://opencode.ai/update/api/latest/cli/homebrew'"
once "$tree/profiles/opencode/update.zsh" "url='https://formulae.brew.sh/api/formula/opencode.json'"
once "$tree/profiles/opencode/update.zsh" "url='https://opencode.ai/update/api/latest/desktop/opencode'"
once "$tree/profiles/opencode/update.zsh" "origin='https://opencode.ai/'"
# Where the update routes look for Homebrew.
once "$tree/profiles/opencode/update.zsh" 'local -a prefixes=(/opt/homebrew /usr/local)'
# Where the launcher looks for the CLI and the app.
once "$tree/profiles/opencode/harness.zsh" 'cli_search=(/opt/homebrew/bin/opencode /usr/local/bin/opencode "$home/.opencode/bin/opencode")'
once "$tree/profiles/opencode/harness.zsh" 'app_paths=(/Applications/OpenCode.app "$home/Applications/OpenCode.app")'
once "$tree/profiles/opencode/harness.zsh" 'app_bundle_id=ai.opencode.desktop'
# Where the Pi harness looks for a Pi or OMP CLI, and the Pi preamble's account
# lookup and pinned PATH.
once "$tree/installer/harness/pi.zsh" 'pi_roots=(/opt/homebrew /usr/local) pi_path=$PATH'
once "$tree/profiles/pi/sandbox/pi-sandbox-preamble.zsh" 'typeset -r DSCL_BIN="/usr/bin/dscl"'
once "$tree/profiles/pi/sandbox/pi-sandbox-preamble.zsh" 'PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"'

found=(${(f)"$(/usr/bin/grep -rl -- AG_TEST_ "$tree" "$bootstrap")"})
if (( $#found )); then
  print -ru2 -- "seam: AG_TEST_ in shipped files: ${(j:, :)found}"
  fails=$((fails + 1))
fi
(( fails == 0 ))
