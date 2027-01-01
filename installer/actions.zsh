# Agent Guard installer: the module list, the action registry and the interface a
# harness module implements (docs/DESIGN.md section 6).
#
# Modules. lib.zsh holds the transaction machinery and the engine's own steps,
# legacy.zsh what concerns the two guards Agent Guard replaced, and
# harness/<name>.zsh adds a harness. ag_modules names the harnesses; install.sh
# sources lib.zsh, this file, legacy.zsh and then each harness module, and a module
# only defines functions. A harness's hooks are functions named ag_h_<name>_<hook>;
# lib.zsh calls them through ag_hook (required) and ag_hook_opt (optional). The
# transaction copies every module into state/txn, and recovery runs those copies
# (frozen recovery bundle), so a do or undo handler may call any module's functions.
#
# Action registry. ag_registry lists, in switch order, every action that changes
# files outside the engine folder and the list, one row each. They run in the switch
# (ag_switch); a rollback undoes them in reverse order (ag_rollback); a journal line
# naming one means the switch began (ag_switch_begun).
#   name   the journal name: [a-z-]+, one name per action.
#   owner  engine; harness:<name>, run when the transaction installs that harness
#          (plan.json harnesses).
#   run    the do handler. It journals "<name> begun [detail]" after taking its
#          backup (ag_backup) and before its first change, calls test_point <name>,
#          and journals "<name> done" last; run again after an interruption it
#          finishes from the journal and backup. It returns 0 without a journal
#          line when nothing needs changing.
#   back   the undo handler: puts back what run changed, from the journal and the
#          backup, journals "<name> undone", and does nothing when the action has
#          no begun line.
# do_rulebook and undo_rulebook in lib.zsh are the model.
#
# Harness interface, ag_h_<name>_<hook>. Required unless marked optional:
#   detect          status 0 when the harness is to be installed on this Mac.
#   staged          the staged check of releases/$ag_rid_new (P7); prints its
#                   results, adds FAIL lines to ag_failed and fails.
#   gate            after the live doctor (design section 6, Gate); adds FAIL lines
#                   to ag_failed.
#   doctor RELEASE [--json]  this harness's part of agent-guard doctor, from
#                   RELEASE. With --json it prints nothing and sets reply to its
#                   check lines and REPLY to the JSON object of fields it adds.
#   uninstall_remove  U3: removes what keeps an unguarded start refused (OpenCode:
#                   the plugin); fails, naming it, to keep the engine folder.
#   init            optional: sets the harness's paths (ag_init calls it).
#   title           optional: REPLY = its name for messages.
#   prepare         optional: preflight before the transaction (OpenCode: which
#                   configs get permission values, ag_configs).
#   volume          optional: reply = paths that must be on the engine's volume.
#   assemble DIR    optional: adds the harness's files to the release folder DIR
#                   being assembled (P4; Pi: profiles/pi and bin/pi, bin/omp).
#   links           optional: reply = link and target pairs for the stamp.
#   files           optional: reply = installed files outside the release folder
#                   whose hashes the stamp records (Pi: its copies in ~/.local/bin
#                   and the extension folder).
#   keep            optional: after the stamp, before the cleanup deletes
#                   txn/backup, moves what must outlive the transaction into
#                   state/ (Pi: replaced entries into state/legacy/replaced); fails
#                   to keep the transaction open for the next run's recovery.
#   uninstall_restore DIR  optional: U2, puts back the values the harness changed,
#                   using DIR for scratch files; adds a file it could not restore
#                   to ag_unrestored, and sets ag_unreadable when its record
#                   cannot be read.
#   report          optional: lines after a successful install.
# Its switch actions are rows with owner harness:<name>.

# Every harness this release installs, in order.
ag_modules() {
  typeset -ga ag_harness_modules
  ag_harness_modules=(opencode pi grok)
}
# The Pi files come first, in the order of design section 11 (The adoption, item
# 5), so the current step that adds bin/pi and bin/omp never links to a missing
# launcher.
ag_registry() {
  typeset -ga ag_actions
  ag_actions=(
    # name               owner             run                     back
    pi-bindings          harness:pi        do_pi_bindings          undo_pi_bindings
    pi-preamble          harness:pi        do_pi_preamble          undo_pi_preamble
    pi-profile           harness:pi        do_pi_profile           undo_pi_profile
    pi-launcher-pi       harness:pi        do_pi_launcher_pi       undo_pi_launcher_pi
    pi-launcher-omp      harness:pi        do_pi_launcher_omp      undo_pi_launcher_omp
    pi-extension         harness:pi        do_pi_extension         undo_pi_extension
    rulebook             engine            do_rulebook             undo_rulebook
    rulejson             engine            do_rulejson             undo_rulejson
    cloud-logins         engine            do_cloud_logins         undo_cloud_logins
    app                  engine            do_app                  undo_app
    current              engine            do_current              undo_current
    plugin               harness:opencode  do_plugin               undo_plugin
    opencode-preference  harness:opencode  do_opencode_preference  undo_opencode_preference
    retire-edit          harness:opencode  do_retire_edit          undo_retire_edit
    permissions          harness:opencode  do_permissions          undo_permissions
    opencode-service     harness:opencode  do_opencode_service     undo_opencode_service
    grok-kept            harness:grok      do_grok_kept            undo_grok_kept
    grok-binding         harness:grok      do_grok_binding         undo_grok_binding
    grok-shim            harness:grok      do_grok_shim            undo_grok_shim
    rc                   engine            do_rc                   undo_rc
  )
}
# ag_actions_for: reply = the run and back handlers, in pairs and in registry order,
# of the actions this transaction selects: the engine's and those of the harnesses it
# installs (ag_harnesses).
ag_actions_for() {
  local name owner run back
  reply=()
  for name owner run back in $ag_actions; do
    [[ $owner == engine ]] || (( ${ag_harnesses[(Ie)${owner#harness:}]} )) || continue
    reply+=("$run" "$back")
  done
  return 0
}
# ag_action_names: reply = every registered name, whatever its owner.
ag_action_names() {
  local name owner run back
  reply=()
  for name owner run back in $ag_actions; do reply+=("$name"); done
}
# ag_do_actions: runs each selected action in order and stops at the first that
# fails.
ag_do_actions() {
  local run back
  ag_actions_for
  for run back in $reply; do $run || return 1; done
  return 0
}
# ag_undo_actions: undoes each selected action in reverse order, all of them even
# after a failure; fails when any failed.
ag_undo_actions() {
  local run back
  integer bad=0
  ag_actions_for
  for back run in ${(Oa)reply}; do $back || bad=1; done
  (( ! bad ))
}
