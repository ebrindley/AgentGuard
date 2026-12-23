# Browser authority stays in this launcher's child, never in the agent profile.
opencode_browser_cli_requested() {
  local arg
  for arg in "$@"; do
    [[ $arg != -- ]] || break
    [[ $arg != (--help|-h|--version|-v) ]] || return 1
  done
  opencode_project_arg "$@" || return 1
  (( opencode_browser_needed ))
}

# PROGRAM: sets window_params, the profile parameters the app's window starts with.
# From 2.6 the window's program checks what it opens, so it may open links itself
# (docs/THREAT-MODEL.md section 9). Older windows run plugin code in that program.
# An earlier session may have left another program or version there, and this one
# could still replace it, so the signature and the folders are both checked.
opencode_window() {
  local window=${1:A} part=${1:A} blocked='links stay blocked in the OpenCode window:' rc=0
  local -a parts
  window_params=(-D GUI=1)
  opencode_desktop_version "${window:h:h:h}" || return 0
  [[ ${REPLY%%-*} == <->.<->(.<->)# ]] && ! older "${REPLY%%-*}" 2.6 || return 0
  opencode_desktop_genuine "$window" || { note "$blocked $window does not have OpenCode's signature"; return 0 }
  while [[ $part != / ]]; do parts+=("$part"); part=${part:h}; done
  $sandbox -D GUI=1 /bin/zsh -fc 'for part; do [[ ! -w $part ]] || exit 0; done; exit 3' zsh $parts || rc=$?
  (( rc == 3 )) || { note "$blocked the Guard List lets sessions change $window"; return 0 }
  window_params+=(-D "WINDOW=$window")
}

opencode_browser_start() {
  local browser_path entry browser_path_env=$PATH config
  opencode_browser_pid= opencode_browser_dir=
  browser_path=$(/usr/bin/osascript -l JavaScript "$profile_dir/browser/default-browser.js" 2>/dev/null) || {
    note 'browser handoff unavailable: no default HTTPS browser'; return 0
  }
  [[ $browser_path == /* && -d $browser_path ]] || { note 'browser handoff unavailable: invalid browser application'; return 0; }
  opencode_browser_dir=$(/usr/bin/mktemp -d "$engine/state/b.XXXXXXXX") || return 1
  local socket="$opencode_browser_dir/s"
  if (( ${#socket} > 103 )); then
    /bin/rmdir "$opencode_browser_dir"
    opencode_browser_dir=
    note 'browser handoff unavailable: account path exceeds the local socket limit'
    return 0
  fi
  /bin/zsh -f "$profile_dir/browser/helper.zsh" "$socket" "$browser_path" </dev/null >/dev/null 2>&1 &
  opencode_browser_pid=$!
  # The socket file appears at bind, before the helper listens: connect to it.
  local i fd ready=0
  zmodload zsh/net/socket 2>/dev/null
  for i in {1..40}; do
    if [[ -S $socket ]] && zsocket "$socket" 2>/dev/null; then
      fd=$REPLY
      exec {fd}>&-
      ready=1
      break
    fi
    kill -0 "$opencode_browser_pid" 2>/dev/null || break
    /bin/sleep 0.05
  done
  if (( ! ready )); then
    opencode_browser_stop
    note 'browser handoff unavailable: helper failed to start'
    return 0
  fi
  for entry in "${opencode_host_env[@]}"; do
    [[ $entry != PATH=* ]] || browser_path_env=${entry#PATH=}
  done
  export AGENT_GUARD_BROWSER_SOCKET=$socket
  export PATH="$profile_dir/browser/bin:$browser_path_env"
  export BROWSER="$profile_dir/browser/bin/open"
  (( $#opencode_host_env )) || opencode_host_env=(/usr/bin/env)
  opencode_host_env+=("AGENT_GUARD_BROWSER_SOCKET=$socket" "PATH=$PATH" "BROWSER=$BROWSER")
  # From 2.6 the window opens its own sign-in pages (opencode_window).
  if [[ $mode == gui ]] && older "${opencode_version:-}" 2.6; then
    config=${OPENCODE_CONFIG_CONTENT:-'{}'}
    config=$(/usr/bin/jq -ce --arg plugin "$profile_dir/browser" '
      if type != "object" then error("expected configuration object") else . end |
      .plugins = (.plugins // []) |
      if (.plugins | type) != "array" then error("expected plugin array") else . end |
      if (.plugins | index($plugin)) == null then .plugins += [$plugin] else . end
    ' <<< "$config") || { opencode_browser_stop; fail 'cannot add browser commands to inline OpenCode configuration'; }
    opencode_host_env+=("OPENCODE_CONFIG_CONTENT=$config")
  fi
}

opencode_browser_stop() {
  if [[ -n ${opencode_browser_pid:-} ]]; then
    kill "$opencode_browser_pid" 2>/dev/null || true
    wait "$opencode_browser_pid" 2>/dev/null || true
  fi
  if [[ -n ${opencode_browser_dir:-} ]]; then
    /bin/rm -f -- "$opencode_browser_dir/s"
    /bin/rmdir -- "$opencode_browser_dir" 2>/dev/null || true
  fi
  opencode_browser_pid= opencode_browser_dir=
}

opencode_browser_cli() {
  opencode_server_pid= opencode_client_pid=
  trap opencode_stop_children EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  opencode_browser_start
  # zsh redirects descriptor 0 for an asynchronous command before applying its
  # redirections. Preserve the caller's terminal on a separate descriptor.
  local input_fd
  exec {input_fd}<&0
  $sandbox "$@" <&$input_fd &
  opencode_client_pid=$!
  exec {input_fd}<&-
  local rc=0
  wait "$opencode_client_pid" || rc=$?
  opencode_client_pid=
  exit $rc
}
