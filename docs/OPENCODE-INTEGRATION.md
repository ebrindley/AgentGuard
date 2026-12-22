# OpenCode integration requests

Agent Guard can normalize its command prelude, preserve agent roles and explain
the host-resolved permission arrays. These improvements need a supported host
contract. These are proposals for upstream coordination; no upstream issue or
pull request has been submitted from this workstream.

## Approval mode

Expose a capability-preserving automatic-approval setting usable by desktop
launch/configuration, plus authoritative current-state reporting. It should
handle ASK requests without overriding effective DENYs, include child-session
behavior and explicit session overrides, and agree with the desktop indicator,
notifications and stored project/session choice.

OpenCode 1.18.33–1.19.0 stores desktop auto-accept in frontend state. Its public
server replies do not distinguish a manual `once` from an automatic one. A
backend replier would leave the desktop's notification behavior and indicator
inconsistent. Guard does not edit private desktop storage or use global scalar
`permission: "allow"` as a substitute.

## Permission provenance

Return the winning rule's source and location with resolved permissions or
approval requests, preserving provenance through global/project/environment/
managed and per-agent merges and appended session restrictions. Current rule
objects contain only permission, pattern and action. Guard's source matches are
candidates; it cannot establish a file/line from an identical resolved value.

## Command presentation

OpenCode 1's `shell.env` hook and OpenCode 2's shell `create.before` hook let
Guard put the peer wrappers first without changing the command
([Command display](OPERATIONS.md#command-display)). OpenCode 1's hook does not name
the shell, so Guard sets the startup variables of both zsh and bash there.

Two parts of the "Shell finished" notice need a host change. In OpenCode 2.6.6
each notice is a line of its own that also splits the grouped tool calls, and the
terminal has no setting to fold or hide it. The terminal notice also reads
"Shell finished" for a command that exits with an error or times out. Folding
successful notices into the group and labelling the others would address both.
