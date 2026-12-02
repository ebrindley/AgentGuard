# Grok-specific launch steps, run by engine/launch.

# Paths only a launch can name: the absolute targets of ~/.grok/hooks-paths,
# which Grok loads as hook sources, and the executable with the links it
# resolves through. Each is protected as named and at its resolved target.
grok_protect() {
  local line
  if [[ -r $home/.grok/hooks-paths ]]; then
    while IFS= read -r line || [[ -n $line ]]; do
      line=${line%%[[:space:]]#}
      [[ $line == /* ]] || continue
      protected_paths+=("$line" "${line:A}")
    done < "$home/.grok/hooks-paths"
  fi
  if next_cli; then protected_paths+=("$REPLY" "${REPLY:A}"); fi
  protected=($protected_paths)
}

# The extra step of check: the executable is found and cannot be written, Grok's
# settings cannot be written, and the launch arguments are accepted, which means no
# shared leader is configured and no sandbox profile is requested.
grok_check() {
  local f found=0
  if next_cli; then
    found=1
    f=$REPLY
    print "ok   Grok executable $f"
    $sandbox -D GUI=0 /usr/bin/touch -c "${f:A}" 2>/dev/null && { print "FAIL Grok executable write allowed"; ok=0 } || print "ok   Grok executable write denied"
  elif [[ ${AGENT_GUARD_GROK_RUNTIME_REMOVED:-0} == 1 ]]; then
    print "skip Grok runtime checks: recorded executable is absent; reinstall Grok and rerun the installer to use it again"
  else
    print "FAIL Grok executable not found"; ok=0
  fi
  $sandbox -D GUI=0 /usr/bin/touch "$home/.grok/sandbox.toml" 2>/dev/null && { print "FAIL Grok settings write allowed"; ok=0 } || print "ok   Grok settings write denied"
  (( found )) || return 0
  if grok_args --version; then print "ok   Grok runs locally: launch arguments set sandbox off and updater off, and no shared leader is configured"; else print "FAIL $REPLY"; ok=0; fi
}

# Called outside Seatbelt with the final Grok arguments. The version probe and
# the eventual hook execute inside it. The stdio client owns all of stdout.
grok_session_checker() {
  local version node session hook_command level=${CC_SAFETY_NET_LEVEL:-standard}
  local script="$release/checker/grok.mjs"
  local -a args=("$@")
  reply=("${args[@]}")
  if [[ $#args == 3 && ${args[3]} == (--version|-v|--help|-h) ]]; then return 0; fi
  if [[ ${args[3]:-} != agent || ${args[-1]:-} != stdio || ${args[(Ie)--no-leader]} == 0 || ${args[(Ie)--]} != 0 ]]; then
    grok_checker_warning "This Grok mode runs without Agent Guard's shell checker" launch
    return 0
  fi
  version=$(source "$release/lookup.zsh" && ag_bounded 5 "${sandbox[@]}" -D GUI=0 "$cli" --version </dev/null 2>/dev/null) || version=
  if [[ $version != "grok 1.0.97" && $version != "grok 1.0.97 ("*")" ]]; then
    grok_checker_warning "Agent Guard cannot request its shell checker for this Grok version" launch
    return 0
  fi
  for node in /opt/homebrew/opt/node@24/bin/node /usr/local/opt/node@24/bin/node /opt/homebrew/bin/node /usr/local/bin/node; do
    [[ ! -x $node || -d $node ]] || break
  done
  if [[ ! -x $node || -d $node ]]; then
    grok_checker_warning "Agent Guard could not locate Node for the Grok shell checker" launch
    return 0
  fi
  [[ $level == (strict|paranoid) ]] || level=standard
  source "$release/checker/snapshot.zsh" || fail "cannot load the Grok checker policy builder"
  /bin/mkdir -p -- "$engine/state/grok" || fail "cannot create state for the Grok shell checker"
  session=$(/usr/bin/mktemp -d "$engine/state/grok/${release:t}.XXXXXXXX") || fail "cannot create the Grok checker session"
  ag_checker_snapshot "$home" "$session/checker" "$release" "$level" || fail "cannot prepare the Grok shell checker: $ag_checker_warning"
  [[ -z $ag_checker_warning ]] || note "$ag_checker_warning"
  /bin/mkdir -p "$session/plugin/.claude-plugin" "$session/plugin/hooks" || fail "cannot create the Grok session plugin"
  print -r -- '{"name":"agent-guard-shell","version":"1.0.0","description":"Agent Guard shell command checks"}' > "$session/plugin/.claude-plugin/plugin.json" ||
    fail "cannot write the Grok session plugin manifest"
  # The hook starts from the tool's cwd. Absolute shell-quoted paths bind it to
  # this protected release and session, including across an Agent Guard update.
  hook_command="/usr/bin/env -u NODE_OPTIONS -u NODE_PATH ${(qq)node} ${(qq)script} ${(qq)session} ${(qq)level}"
  /usr/bin/jq -n --arg cmd "$hook_command" '{hooks:{PreToolUse:[{matcher:"^(Bash|bash|Shell|run_terminal_command|run_terminal_cmd|monitor)$",hooks:[{type:"command",command:$cmd,failClosed:true}]}]}}' \
    > "$session/plugin/hooks/hooks.json" || fail "cannot write the Grok shell hook"
  (ag_checker_prune "$engine/state/grok" "$session") >/dev/null 2>&1 </dev/null &!
  grok_checker_warning "Agent Guard requested its Grok shell checker, but Grok has not confirmed that it loaded" launch
  reply=("${(@)args[1,3]}" --plugin-dir "$session/plugin" "${(@)args[4,-1]}")
}
