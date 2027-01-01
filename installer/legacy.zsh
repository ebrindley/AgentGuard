# Agent Guard installer: Macs that have, or had, one of the two guards Agent Guard
# replaced, OpenCode Guard and pi-sandbox-guard. Release 2026.12.23 is the last that
# moves their installs; this one refuses them and names it. On a Mac an earlier
# release moved, it removes the links that served old terminals, and uninstall hands
# back what the move kept.

ag_legacy_init() {
  ocg="$home/Library/Application Support/OpenCodeGuard"
  ocg_copy="$state/opencode-guard-permissions.json"
  # pi-sandbox-guard's files as they were before the move.
  psg_legacy="$state/legacy/pi-sandbox-guard"
}

# ag_legacy_moves FILTER: REPLY = the result of a jq filter over the records of
# state/migration.json, a list of {from, switched_at, retired}; one record may be
# written as a bare object. Fails when the file cannot be read.
ag_legacy_moves() {
  REPLY=
  [[ -f $migration ]] || return 0
  REPLY=$(/usr/bin/jq -r "(if type == \"object\" then [.] else . end)
    | if type == \"array\" and all(.[]; type == \"object\" and (.retired | type) == \"boolean\") then . else error(\"invalid\") end
    | $1" "$migration" 2>/dev/null)
}

# Before any change: refuses while an older guard is installed, or while the move
# from one stopped before its last step. Two guards would each wrap the same
# commands, and Agent Guard cannot run inside another sandbox. Only files that make
# an older guard work count; executables.conf, which Agent Guard's own uninstall
# leaves, does not.
ag_legacy_check() {
  local f what= command='/bin/zsh -c "$(/usr/bin/curl -fsSL https://github.com/ebrindley/AgentGuard/releases/download/v2026.12.23/install.sh)"'
  local -a found
  ag_legacy_moves 'first(.[] | select(.retired | not) | .from) // empty' || { ag_err "cannot read $migration; nothing changed"; return 1 }
  if [[ -n $REPLY ]]; then
    what="The move from $REPLY to Agent Guard is unfinished"
  else
    for f in "$ocg/launch" "$plugins/opencode-guard.js"; do
      [[ -e $f || -L $f ]] && ! ag_ours "$f" && found+=("${f/#$home/~}")
    done
    (( $#found )) && what="OpenCode Guard is installed (${(j:, :)found})"
    ag_stamp_harnesses
    if [[ -z $what ]] && (( ! ${reply[(Ie)pi]} )); then
      for f in "$pi_bin/pi-sandbox.sb" "$pi_bin/pi-sandbox-preamble.zsh" "$pi_ext"; do
        [[ -e $f || -L $f ]] && found+=("${f/#$home/~}")
      done
      (( $#found )) && what="pi-sandbox-guard is installed (${(j:, :)found})"
    fi
  fi
  [[ -n $what ]] || return 0
  ag_err "$what, and release 2026.12.23 is the last that can move it. Nothing changed. Run that release's installer in Terminal, then run this again: $command"
  return 1
}

# After every install and update, and in agent-guard update: removes the links at
# OpenCode Guard's old command paths once no shell started before the move can
# remain, which is when the Mac has booted since. With ignore-boot (uninstall) they
# go whatever the boot time. Names anything else left there.
ag_legacy_maintenance() {  # [ignore-boot]
  local f p
  integer moved
  local -a left
  [[ -e $ocg || -L $ocg ]] || return 0
  if [[ ${1:-} != ignore-boot ]]; then
    ag_legacy_moves 'map(select((.from | IN("opencode-guard", "forwarders")) and .retired) | .switched_at) | max // empty' || return 0
    [[ $REPLY == <-> ]] || return 0
    moved=$REPLY
    boot_time && (( REPLY > moved )) || return 0
  fi
  for f in opencode opencode-gui; do
    p="$ocg/bin/$f"
    [[ -L $p && $(/usr/bin/readlink -- "$p") == "$engine/bin/$f" ]] && /bin/rm -f -- "$p"
  done
  /bin/rmdir -- "$ocg/bin" "$ocg" 2>/dev/null
  if [[ -e $ocg ]]; then
    left=("$ocg"/**/*(DN))
    ag_warn "kept in $ocg, not Agent Guard's: ${(j:, :)${left:-$ocg}}"
  else
    ag_say "removed the links in $ocg"
  fi
  return 0
}

# U6: the links above, then a copy of pi-sandbox-guard's files in ~/Agent Guard with
# the steps that put them back. reply = what could not be removed. Fails when the
# copy fails, so the engine folder, which holds the only other one, is kept.
ag_legacy_uninstall() {
  local copy="$list_dir/pi-sandbox-guard-legacy" partial="$list_dir/.pi-sandbox-guard-legacy.partial"
  reply=()
  # Unless the record says OpenCode Guard was never moved here: then its folder is
  # not Agent Guard's. An unreadable record does not say so.
  if [[ -f $migration ]] &&
     ! { ag_legacy_moves 'any(.[]; .from | IN("opencode-guard", "forwarders"))' && [[ $REPLY == false ]] }; then
    ag_legacy_maintenance ignore-boot
    [[ -e $ocg ]] && reply+=("$ocg")
  fi
  [[ -d $psg_legacy ]] || return 0
  test_point legacy-copy || return 1
  if [[ -e $copy ]] && ! /usr/bin/diff -rq -- "$psg_legacy" "$copy" >/dev/null 2>&1; then
    copy+="-$(/bin/date -u +%Y%m%dT%H%M%SZ)"
  fi
  if [[ ! -e $copy ]]; then
    /bin/rm -rf -- "$partial"
    if ! { /bin/mkdir -p -- "$list_dir" && /bin/cp -Rp -- "$psg_legacy" "$partial" && /bin/mv -- "$partial" "$copy" }; then
      /bin/rm -rf -- "$partial"
      ag_err "could not copy pi-sandbox-guard's files from $psg_legacy to $copy, so $engine is kept. To resume uninstall, run ${(q)engine}/bin/agent-guard uninstall"
      return 1
    fi
  fi
  ag_say "pi-sandbox-guard's files from before Agent Guard are in $copy. To reinstate pi-sandbox-guard 7ad441f there:"
  ag_say "  /bin/cp -p \"$copy/local-bin/\"{pi,omp,pi-sandbox.sb,pi-sandbox-preamble.zsh} ~/.local/bin/"
  ag_say "  /bin/cp -Rp \"$copy/extension/pi-sandbox-guard\" ~/.pi/agent/extensions/"
  return 0
}

# U7: OpenCode Guard's permission record, whose values the move imported, next to
# the saved record. reply = the line to print.
ag_legacy_save() {  # PARTIAL
  reply=()
  [[ -f $ocg_copy ]] || return 0
  /bin/cp -- "$ocg_copy" "$1" && /bin/mv -f -- "$1" "$list_dir/opencode-guard-permissions.json" || return 1
  reply=("OpenCode Guard's permission record saved to $list_dir/opencode-guard-permissions.json")
}
