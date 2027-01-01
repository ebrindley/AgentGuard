# Agent Guard installer: the Grok harness (docs/DESIGN.md section 3, Grok): the
# link at ~/.local/bin/grok to Agent Guard's launcher, the recorded real
# executable, their switch actions with backup and undo, the staged and gate
# checks, the doctor entry and the uninstall steps, and the hooks of the harness
# interface (actions.zsh). The backup helpers are the Pi harness's
# (ag_pi_backup, ag_pi_put, ag_pi_put_undo, ag_pi_missing, ag_pi_rmdirs).

ag_h_grok_init() {
  grok_shim="$home/.local/bin/grok"
  grok_default="$home/.grok/bin/grok"
  grok_record="$state/grok-executable"
  grok_kept="$state/grok-kept"
  grok_replaced="$state/grok-replaced"
  grok_release_files=(args.zsh credentials.sb harness.zsh hooks.zsh)
  ag_grok_exec=
}

ag_h_grok_title() { REPLY=Grok }

# Installed when the stamp lists it or Grok's own executable or link is in the
# account home. Nothing else is looked up, so the test home alone decides.
ag_h_grok_detect() {
  ag_stamp_harnesses
  (( ${reply[(Ie)grok]} )) && return 0
  [[ -x $grok_default && ! -d $grok_default ]] && return 0
  [[ -x $grok_shim && ! -d $grok_shim ]]
}

ag_h_grok_volume() { reply=("${grok_shim:h}") }

# Ownership uses the target text the installer writes.
ag_grok_shim_owned() {
  [[ -L $grok_shim && $(/usr/bin/readlink -- "$grok_shim") == "$engine/bin/grok" ]]
}

# The executable the launcher runs: the recorded one while it still works, else
# the target of a link that is not ours, else Grok's own install folder, else a
# regular executable at the link's place, which the link replaces and so which
# the install copies to $grok_kept first (ag_grok_stage). Sets ag_grok_exec, to
# the link's own path for that last case, or fails when there is none.
ag_grok_resolve() {
  local t
  ag_grok_exec=
  if [[ -r $grok_record ]]; then
    t=$(<"$grok_record")
    [[ $t == /* && -x $t && ! -d $t ]] && [[ ${t:A} != "$engine"/* || ${t:A} == ${grok_kept:A}/grok ]] && { ag_grok_exec=$t; return 0 }
  fi
  if [[ -L $grok_shim ]] && ! ag_grok_shim_owned; then
    t=$(/usr/bin/readlink -- "$grok_shim")
    [[ $t == /* ]] || t="${grok_shim:h}/$t"
    [[ -x $t && ! -d $t && ${t:A} != "$engine"/* ]] && { ag_grok_exec=$t; return 0 }
  fi
  [[ -x $grok_default && ! -d $grok_default ]] && { ag_grok_exec=$grok_default; return 0 }
  [[ -f $grok_shim && ! -L $grok_shim && -x $grok_shim ]] && { ag_grok_exec=$grok_shim; return 0 }
  ag_grok_runtime_removed || return 1
  ag_grok_exec=$(<"$grok_record")
}

# An installed shim can outlive the external Grok it replaced, or be deleted with
# it; the switch then puts the shim back. Keep the recorded path for uninstall; a
# damaged kept copy, a non-executable file or anything else at the shim still fails.
ag_grok_runtime_removed() {
  local t
  [[ -r $grok_record ]] || return 1
  ag_grok_shim_owned || [[ ! -e $grok_shim && ! -L $grok_shim ]] || return 1
  t=$(<"$grok_record")
  [[ $t == /* && ${t:A} != "$engine"/* && ! -e $t && ! -x $grok_default ]] || return 1
  ag_stamp_harnesses
  (( ${reply[(Ie)grok]} ))
}

ag_grok_check_release() {
  local -x AGENT_GUARD_GROK_RUNTIME_REMOVED=0
  ag_grok_runtime_removed && AGENT_GUARD_GROK_RUNTIME_REMOVED=1
  ag_scratch_run "$1/launch" --harness grok check "${@:2}"
}

ag_h_grok_prepare() {
  ag_grok_resolve ||
    { ag_err "no Grok executable: ${grok_default/#$home/~} is missing and ${grok_shim/#$home/~} is not a link to one"; return 1 }
}

# P4: the release's Grok files and bin/grok, which ~/.local/bin/grok links to.
ag_h_grok_assemble() {  # RELEASE-FOLDER
  local r=$1 f
  /bin/mkdir -p -- "$r/profiles/grok" || return 1
  for f in $grok_release_files; do
    /bin/cp -- "$ag_tree/profiles/grok/$f" "$r/profiles/grok/$f" || return 1
  done
  /bin/cp -- "$ag_tree/profiles/grok/grok" "$r/bin/grok" && /bin/chmod 755 "$r/bin/grok" || return 1
  for f in profiles/grok/{args,harness,hooks}.zsh bin/grok; do
    /bin/zsh -fn "$r/$f" || { ag_err "$f does not parse"; return 1 }
  done
}

# The staged record and its identical copy, which ag_pi_put compares against.
# A regular executable at the link's place is copied for grok-kept, and the record
# names the copy, since the link is about to replace the original.
ag_grok_stage() {
  local s="$ag_tstage/grok"
  /bin/rm -rf -- "$s"
  /bin/mkdir -p -- "$s" || return 1
  ag_grok_resolve || return 1
  if [[ $ag_grok_exec == "$grok_shim" ]]; then
    /bin/cp -p -- "$grok_shim" "$s/grok-kept" && /bin/cp -p -- "$grok_shim" "$s/grok-kept.want" || return 1
    ag_grok_exec="$grok_kept/grok"
  fi
  print -r -- "$ag_grok_exec" > "$s/grok-executable" && print -r -- "$ag_grok_exec" > "$s/grok-executable.want" &&
    /bin/chmod 644 "$s/grok-executable" "$s/grok-executable.want"
}

# P7: the staged release's own check, with the executable found as the launcher
# finds it before the switch.
ag_h_grok_staged() {
  ag_grok_stage || { ag_failed+=('FAIL cannot stage the Grok record'); return 1 }
  ag_run_check 'FAIL Grok check staged' ag_grok_check_release "$engine/releases/$ag_rid_new" staged
}

# --- Switch actions, registered in actions.zsh: the record, then the link, so the
# launcher can find the executable the moment the link points at it.

# The copy of a regular executable the link replaces, in the engine's state folder,
# which a guarded session cannot write. Nothing to do for any other layout.
do_grok_kept() {
  ag_grok_stage || return 1
  [[ -e $ag_tstage/grok/grok-kept ]] || { ag_jlast grok-kept; [[ $REPLY == done ]] || return 0 }
  ag_pi_put grok-kept "$grok_kept/grok" "$ag_tstage/grok/grok-kept" "$ag_tstage/grok/grok-kept.want"
}
undo_grok_kept() { ag_pi_put_undo grok-kept "$grok_kept/grok" }

do_grok_binding() {
  ag_grok_stage || return 1
  ag_pi_put grok-binding "$grok_record" "$ag_tstage/grok/grok-executable" "$ag_tstage/grok/grok-executable.want"
}
undo_grok_binding() { ag_pi_put_undo grok-binding "$grok_record" }

ag_grok_shim_unchanged() {
  ag_grok_shim_owned || ag_pi_launcher_unchanged "$grok_shim" "$txn_dir/backup/grok-shim/file"
}

do_grok_shim() {
  local tmp="${grok_shim:h}/.grok.partial" want="$engine/bin/grok"
  ag_jlast grok-shim
  [[ $REPLY == done ]] && return 0
  if [[ -z $REPLY ]]; then
    if ag_grok_shim_owned; then test_point grok-shim; return; fi
    ag_pi_missing "$grok_shim"
    ag_pi_backup grok-shim "$grok_shim" && ag_jnl grok-shim begun "mk=$REPLY" || return 1
  else
    ag_grok_shim_unchanged || return 1
  fi
  test_point grok-shim || return 1
  /bin/mkdir -p -- "${grok_shim:h}" && /bin/rm -f -- "$tmp" && /bin/ln -s "$want" "$tmp" && /bin/mv -fh -- "$tmp" "$grok_shim" || return 1
  ag_grok_shim_owned || return 1
  ag_jnl grok-shim done
}
undo_grok_shim() {
  ag_jlast grok-shim
  [[ $REPLY == (begun|done) ]] || return 0
  ag_grok_shim_unchanged && ag_pi_put_undo grok-shim "$grok_shim"
}

# --- After the switch.

# The gate's launch through $engine/bin: the log's first line names the release.
ag_h_grok_gate() {
  local out log="$list_dir/last-launch-grok.log" first=
  integer rc
  if ag_grok_runtime_removed; then
    ag_say 'skip Grok --version: recorded executable is absent'
    return 0
  fi
  /bin/rm -f -- "$log"
  out=$(ag_bounded 20 "$engine/bin/grok" --version 2>&1)
  rc=$?
  [[ -r $log ]] && first=$(/usr/bin/head -1 -- "$log")
  if (( rc == 124 )); then
    ag_failed+=('FAIL grok --version through bin/grok did not finish within 20 seconds')
  elif (( rc )); then
    ag_failed+=("FAIL grok --version through bin/grok exited $rc: ${${(f)out}[-1]:-no output}")
  elif [[ $first != "Agent Guard cli $ag_rid_new "* ]]; then
    ag_failed+=("FAIL grok --version through bin/grok did not run release $ag_rid_new")
  else
    ag_say "ok   grok --version through bin/grok ran release $ag_rid_new"
  fi
}

ag_h_grok_links() { reply=("$grok_shim" "$(/usr/bin/readlink -- "$grok_shim")") }

# After the stamp: the entry the link replaced moves from the transaction backup to
# state/grok-replaced, which outlives the cleanup and from which uninstall puts it
# back.
ag_h_grok_keep() {
  local b="$txn_dir/backup/grok-shim/file"
  test_point grok-keep || return 1
  [[ -e $b || -L $b ]] || return 0
  move_into "$b" "$grok_replaced/grok"
}

# Names the executable the install recorded, which is the kept copy when Grok was
# a regular file at the link's place, and is quoted for the shell.
ag_h_grok_report() {
  if ag_grok_runtime_removed; then
    ag_say 'Grok: recorded executable is absent; its launcher and uninstall record were retained'
    return 0
  fi
  local real=$grok_default shown
  [[ -r $grok_record ]] && real=$(<"$grok_record")
  [[ $real == /* ]] || real=$grok_default
  if [[ $real == "$home"/* ]]; then
    shown="~/${(q)real#"$home"/}"
  else
    shown=${(q)real}
  fi
  ag_say "Grok: grok in ${grok_shim:h} and in Agent Guard's bin starts Grok inside the guard with --sandbox off; sign in, switch accounts and update Grok with $shown, outside the guard"
  return 0
}

# Grok's part of agent-guard doctor: the release's launch check, the installed
# link, and which grok each kind of shell finds first (ag_shell_lookup).
ag_h_grok_doctor() {  # RELEASE [--json]
  local out shim="${grok_shim/#$home/~}" remedy='run the installer again to put the link back'
  local -a lines
  integer rc=0
  out=$(ag_grok_check_release "$1" 2>&1) || rc=1
  lines=("${(@f)out}")
  if ag_grok_shim_owned; then
    lines+=("ok   $shim links to Agent Guard's launcher")
  else
    lines+=("FAIL $shim is missing or has changed. To restore Agent Guard's launcher, run the installer again.")
    rc=1
  fi
  out=$(ag_shell_lookup grok 'a new terminal window' "$remedy" -l -i) || rc=1
  lines+=("${(@f)out}")
  out=$(ag_shell_lookup grok 'zsh -c' "$remedy") || rc=1
  lines+=("${(@f)out}")
  if [[ ${2:-} == --json ]]; then reply=("${lines[@]}") REPLY='{}'; else print -rl -- "${lines[@]}"; fi
  return $rc
}

# --- Uninstall.

# U3: the link goes, and the entry it replaced is put back by one rename, a link
# with its original target text. A grok that is no longer our link is left. An
# entry in state/grok-replaced that is not put back (the place holds something
# else or nothing, or an earlier install replaced it, a time suffix) would go with
# the engine folder, so it is copied to ~/Agent Guard/grok-replaced-<time> first.
ag_h_grok_uninstall_remove() {
  local f=$grok_shim
  /bin/rm -f -- "${f:h}/.grok.partial"
  if ag_grok_shim_owned; then
    if [[ -e $grok_replaced/grok || -L $grok_replaced/grok ]]; then
      /bin/mv -fh -- "$grok_replaced/grok" "$f" ||
        { ag_err "cannot put back ${f/#$home/~}; $engine is kept. To resume uninstall, run ${(q)engine}/bin/agent-guard uninstall"; return 1 }
      ag_say "put back ${f/#$home/~} as it was before Agent Guard"
    else
      /bin/rm -f -- "$f" || { ag_err "cannot remove ${f/#$home/~}; $engine is kept. To resume uninstall, run ${(q)engine}/bin/agent-guard uninstall"; return 1 }
    fi
  elif [[ -e $f || -L $f ]]; then
    ag_warn "${f/#$home/~} is not Agent Guard's link; left as it is"
  fi
  ag_export_replaced grok-replaced "${f:h}" "$grok_replaced"
}
