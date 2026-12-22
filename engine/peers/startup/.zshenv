# OpenCode 2 starts zsh with ZDOTDIR at this folder (peerShell in
# profiles/opencode/plugin.js). The user's own .zshenv runs as it would have, then
# the peer wrappers go first again: it can put the native CLIs ahead of them.
__agent_guard_peers=${ZDOTDIR:h}
if (( ${+AGENT_GUARD_ZDOTDIR} )); then
  export ZDOTDIR=$AGENT_GUARD_ZDOTDIR
  unset AGENT_GUARD_ZDOTDIR
else
  unset ZDOTDIR
fi
{
  [[ ! -r ${ZDOTDIR-$HOME}/.zshenv ]] || source "${ZDOTDIR-$HOME}/.zshenv"
} always {
  export PATH="$__agent_guard_peers:$PATH"
  unset __agent_guard_peers
}
