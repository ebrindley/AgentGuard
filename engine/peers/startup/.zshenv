# OpenCode starts zsh with ZDOTDIR at this folder (peerEnv in
# profiles/opencode/plugin.js). The user's own .zshenv runs as it would have, then
# the peer wrappers go first again: it can put the native CLIs ahead of them.
__agent_guard_peers=${ZDOTDIR:h}
if [[ ${BASH_ENV-} == "$ZDOTDIR/bash" ]]; then
  if (( ${+AGENT_GUARD_BASH_ENV} )); then export BASH_ENV=$AGENT_GUARD_BASH_ENV; else unset BASH_ENV; fi
fi
if (( ${+AGENT_GUARD_ZDOTDIR} )); then export ZDOTDIR=$AGENT_GUARD_ZDOTDIR; else unset ZDOTDIR; fi
unset AGENT_GUARD_ZDOTDIR AGENT_GUARD_BASH_ENV
{
  [[ ! -r ${ZDOTDIR-$HOME}/.zshenv ]] || source "${ZDOTDIR-$HOME}/.zshenv"
} always {
  export PATH="$__agent_guard_peers:$PATH"
  unset __agent_guard_peers
}
