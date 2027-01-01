# Threat model

What Agent Guard is trying to prevent, who it trusts, and what a reviewer has to
demonstrate before calling something a defect.

Agent Guard exists to stop a coding agent causing damage that cannot be undone.
Not to keep secrets, not to sandbox for its own sake: to put a limit on the
destructive reach of a process that writes files and runs shell commands on
someone's working machine.

[SECURITY.md](../SECURITY.md) enumerates what each release protects, what it does
not cover, the known limitations and the line between a vulnerability and a bug.
This document states the assumptions behind those lists. It does not repeat them.

For AI-agent work in this repository, this document tailors the baseline threat
model in the agent configuration root (`base-threat-model.md`). Tightenings below
need no justification; where this document scopes a baseline item out, it names
the item, the repository fact behind the decision and the accepted risk. Where
this document is silent, the baseline applies.

## 1. The damage that counts

Ordered by how hard it is to recover from, which is not the same as ordered by how
much of it the profile can stop. Section 3 maps each class to the layer that
covers it, and two of the top three have no boundary under them.

1. **Destruction of work that exists nowhere else.** Uncommitted changes,
   unpushed branches, local-only files, a folder the agent was never meant to
   touch. A recursive delete or a blind overwrite. Unrecoverable, immediately and
   completely.
2. **Destruction of version-control history.** Locally: `reset --hard`,
   `checkout -- .`, `clean -fd`, `stash drop`, `branch -D`. Remotely: force-push,
   branch deletion, mirror push. The remote cases reach other people's clones and
   CI, and recovery ranges from awkward to impossible.
3. **Damage to system and installed state.** Writes into executable folders,
   launch agents, shell startup files, installed CLIs, package stores. Recovery
   means reinstalling, and the breakage often surfaces later with no obvious
   cause.
4. **Code planted for later unguarded execution.** Startup files, launch agents,
   git hooks, configuration and extensions, npm configuration in the cache. The
   damage is deferred and unbounded, because what runs next runs with the
   operator's full authority rather than inside a profile.
5. **Loss of the guard's own ability to enforce.** Changing the engine, the
   profile, the Guard List or the records a launch depends on. Not damage by
   itself; it makes every class above available without limit.
6. **Re-aiming or disarming an operator rule.** Arranging, by writing state the
   session is allowed to write, for a Guard List entry to resolve somewhere else
   at the next launch. An operator-believed DENY stops covering its target, or an
   ALLOW grants a folder the operator never named, which is class 1 with the
   brakes off.

Recoverable annoyance is not in this list. A session deleting its own scratch
files, or a refusal that should not have fired, is a bug.

Confidentiality is not on this list. See section 4.

## 2. Trust boundaries

Not trusted: the guarded harness process, every process it starts, and every file
any of them writes. That covers the agent loop, plugins, MCP children, shell
commands and anything a session leaves on disk for later.

Intent is not modelled. A session that re-aims an operator's rule is treated the
same whether it was confused, following poisoned content, or deliberate. The
guard cannot tell those apart and does not try.

Trusted by assumption:

- The operator, and anything the operator writes outside a guarded session: the
  Guard List, an installer or update run, the contents of the engine folder.
- macOS and `/usr/bin/sandbox-exec`. A Seatbelt defect or an OS privilege
  escalation is out of scope.
- The harness vendors' released code. Agent Guard confines OpenCode, Pi and OMP;
  it does not audit them. A malicious harness release is out of scope.
- Other processes running as the same macOS account outside a guarded session.
  Pre-existing malware on the machine is out of scope.

The inversion is worth stating plainly. General agent-safety tooling treats
same-user actors as trusted and writes off planting and race attacks. Here the
guarded session *is* a same-user actor and is the thing being contained. So:

- State a guarded session can write, which the launcher or a later process reads,
  is attacker-controlled input. Planting it is in scope.
- A failure that requires winning a timing race against a concurrent process is
  out of scope, because that process is trusted. A window a session can set up in
  advance by writing state it is permitted to write is in scope. The two are easy
  to confuse; a finding should say which it needs.

Everything the launcher resolves from disk before `exec` — list entries, link
targets, roots, recorded executables — is read in a context where the previous
session's writes are already present. What the guard reads at launch is as much
attack surface as what it denies at runtime.

## 3. Which layer covers which class

The profile bounds *where* writes may land. It does not bound *what* happens
inside the area it permits, and it cannot see the network at all. That is the
central limitation of this design, and classes 1 and 2 above are where it bites.

| Damage class | What covers it |
| --- | --- |
| 1, outside the grant | The Seatbelt profile. Enforced. |
| 1, inside the grant | cc-safety-net, then operator review. No boundary. |
| 2, local history | cc-safety-net. No boundary. |
| 2, remote history | cc-safety-net. Seatbelt cannot reach it. |
| 3 | The Seatbelt profile. Enforced. |
| 4 | The profile, for the assets it names; the exceptions in SECURITY.md are accepted. |
| 5, 6 | The Seatbelt profile. Enforced. |

Grok has no checker for classes 1-inside-the-grant and 2; a warning at each launch
leaves review of its shell commands with the operator. Releases up to 2026.12.23
requested one process-local shell hook, for `grok agent stdio` on exactly Grok
1.0.97. It was removed as disproportionate: Grok could drop it without telling the
launcher, so no session could count on it, it covered one mode of one version, and
it added a policy snapshot, a generated plugin and a Node process per command.
What remains is unchanged: the profile for class 1 outside the grant and classes
3 to 6, the warning, and operator review. Totals: command checkers Agent Guard
requests go from 4 to 3 (OpenCode, Pi and OMP), generated session plugins from 1 to
0; write grants and denials are unchanged.

Two consequences follow, and they pull in opposite directions.

SECURITY.md's statement that the in-process checker is advisory and "nothing
depends on it for safety" means it is not a containment boundary and must
never be the stated defence for a class the profile could enforce. A
boundary-class invariant is defended in the profile or it is not defended;
adding an advisory check for it manufactures the appearance of a control.

But for classes 1-inside-the-grant and 2 there is no boundary to fall back on,
by design — editing the folders the agent is for is the whole point, and
SECURITY.md lists integrity of those folders under what the guard does not cover.
So coverage of ordinary, literal destructive spellings in those checkers carries
real weight, because nothing is underneath it. A missed literal spelling is a
genuine gap in the only coverage that exists. It is still not a vulnerability by
SECURITY.md's definition, and the response is still not to extend the matchers
toward evasive, quoted or nested forms: an evader who has to cooperate with the
parser is not a threat model, and the parser grows without bound. Cover the
spellings an agent emits naturally; document the rest.

## 4. Not this product's subject

**Confidentiality and credential disclosure.** This scopes out a baseline
protected outcome, so it is recorded here rather than left implied. Repository
fact: `engine/profile.sb` opens with `(allow default)`, and the only read denies
in a generated profile are the named credential paths every harness denies and
those Guard List DENY entries produce (`engine/launch` renders each as `deny
file-read* file-write*`). Reason: the product's subject is destructive reach, and
a coding agent has to read the machine it works on; read-deny-by-default would
need a per-user allowlist of every toolchain path. The operator opts in per path
beyond the named set. Accepted risk: credential material outside the named paths
is readable by default and the operator carries the duty to deny it. A read of a
named credential path, or a connection to a key agent the profile denies, is in
scope. The keychain stays reachable under every harness: a session can use the
accounts `gh` and `git` hold. SECURITY.md states the cases per harness.

**Exfiltration of anything a session can read.** Outbound network is unrestricted
for every harness. No read restriction here implies a confidentiality guarantee,
and a finding that a session could send a file somewhere adds nothing to the
finding that it could read it.

**Evasive spellings against the advisory checkers.** See section 3.

**Timing races against trusted processes.** A failure needing a guarded session to
win a race against the installer, an update or another local process is out of
scope; those are trusted and the operator starts them. The installer's own case is
already recorded and accepted in SECURITY.md: it follows a link at OpenCode's
global configuration and cannot tell a dotfiles link from one a session made.

**Supply-chain ordering.** An adversary who can publish can bump a version, so
version gates do not defend the cache and `.npmrc` limitation.

**Secrets the harness itself holds.** Provider tokens the harness needs are
outside the guard's reach by design.

**Opt-in cloud logins.** For OpenCode only, `agent-guard cloud-login <aws|gcloud|azure> on`
(stored in `state/cloud-logins.json`, written under the installer lock) relaxes the
named read deny for `~/.aws`, `~/.config/gcloud` or `~/.azure` at each later launch so the
tool's credential chain can run; `AGENT_GUARD_AWS_AUTH=allow` does the same for AWS
for one launch. The default is off, and no other harness reads the setting: Grok keeps all three denied, and the Pi and OMP
profile denies `~/.config/gcloud`, writes to `~/.aws` and reads of `~/.aws/config` and `~/.aws/credentials` only (the SSO token cache stays readable), and not `~/.azure`. This is an
operator-selected relaxation of named-credential confidentiality: the session can
read and use those credentials with their full permissions. Configuration writes
stay denied and only the token caches, logs and databases the tool must write are
writable; granted folders and their ancestors are pinned against redirection.
The Azure MSAL HTTP cache is loaded with pickle, so it stays write-locked and the login
sets `AZURE_CORE_USE_MSAL_HTTP_CACHE=false` in the session. Accepted risks: Google Cloud's
`credentials.db` must be writable (gcloud changes its permissions each time it opens the
store), so a session can rewrite stored credential definitions, including an
executable-sourced one that runs later outside the guard when
`GOOGLE_EXTERNAL_ACCOUNT_ALLOW_EXECUTABLES=1` is set, and the operator who uses executable
credential sources leaves the gcloud login off; files granted by name are not pinned, so a link planted at one of
those names is followed by the next unguarded run of the tool. The first update
that adds the feature turns Google Cloud and Azure on when their folders exist and the launcher
would accept them, to keep sessions that used them working; AWS stays off. Totals: named credential
folders OpenCode sessions cannot read go from 8 to 12 (adding `~/.config/gcloud`,
`~/.azure`, `~/.pypirc`, `~/.password-store`), and the opt-in logins go from 1 to 3
(AWS only before), each off unless the operator or the one-time update step turns it on.

**OpenCode inside a sandbox Agent Guard did not create.** The terminal launcher
steps aside there (DESIGN.md section 15, D10): it runs OpenCode under the existing
sandbox without its own profile and without reading the Guard List. This turns a
launch failure into a pass-through, so it is recorded here. Repository fact:
`engine/launch` takes this path only when its `sandbox-exec` probe fails with
`sandbox_apply: Operation not permitted` and no engine marker is set, and macOS
cannot apply a second profile (section 6). No Agent Guard protection is lost:
these launches failed before OpenCode started. Accepted risk: such a session is
confined only as far as the enclosing sandbox's rules reach, which may cover
fewer of the classes in section 1 than Agent Guard's profile; the tool that
applied that sandbox owns its policy. Any other probe failure keeps the normal
path, which fails before OpenCode runs.

**OpenCode's updater, run at the operator's request.** `opencode upgrade`
(`opencode update` on OpenCode 2) from Terminal, or an accepted launch-time
offer, runs OpenCode's own updater outside the profile (DESIGN.md section 15,
D19, D20). Repository fact: `engine/launch` takes this path only in `cli` mode
for the OpenCode harness and only when its `sandbox-exec` probe exited 0; a
failed probe of any kind keeps the command confined. The explicit command is
the first entry. The second is the offer made when the launch starts an
interactive session (`opencode` or `opencode <project>`, not attached, no
subcommand), asked on the operator's terminal before the sandbox is applied and
run only after the operator answers yes. The offer adds one input: an HTTPS
request to OpenCode's update service (or, for Homebrew's `opencode` formula,
Homebrew's formula index at `formulae.brew.sh`), whose JSON reply is parsed for a version
of three numeric components that is passed to the updater as one literal
argument; the reply is never executed. A guarded session cannot reach either
entry: its processes inherit Seatbelt, so the probe fails there, and the nested
launcher and the peer wrapper refuse the command with status 2 or never reach
the offer. The updater runs the operator's package manager or OpenCode's
installer and reads caches and configuration a session can write (`~/.npm`,
`~/.cache`, OpenCode's configuration). Accepted risk: that is the exposure
SECURITY.md already accepts for maintenance run outside the guard, and here the
operator starts it. The reply only chooses which version number the operator is
asked about; what gets installed comes from the updater's own source, as with
`opencode upgrade <version>` typed by the operator. Totals: guard-provided unconfined OpenCode maintenance routes stay at 1
and its entry paths go from 1 to 2; no write grant or denial changes.

**The OpenCode desktop app's update, run at the operator's request.** The
launcher's offer when the Agent Guard app opens OpenCode (DESIGN.md section 15,
D21) lets Agent Guard itself replace `OpenCode.app` outside the profile. This is
a second unconfined maintenance route, with one entry. Repository fact:
`engine/launch` reaches it only in `gui` mode for the OpenCode harness and only
when its `sandbox-exec` probe exited 0, after the operator accepted a dialog
or, when the native app sets `AGENT_GUARD_APP_AUTO_UPDATE=1` because automatic
updates are on in it, as they are by default, without one (DESIGN.md section 6, The app
protocol); `update-check off` suppresses it. A guarded session gains nothing by
setting the variable: `gui` mode refuses inside the guard. Inputs: the update
service's JSON reply, of which the version, an archive address that must start
with `https://opencode.ai/` and a SHA-256 are used, and the archive, which
`ditto` unpacks into a private folder inside the app's parent folder. Checks
before the replacement: the SHA-256, the bundle ID, executable name and version,
the signature against the installed bundle's designated requirement and Team
ID, and the Gatekeeper assessment; each failure leaves the installed app as it
was. Whoever controls the network can keep the installed version in use by
breaking the download, as by blocking the lookup. What the checks do not cover: the SHA-256 comes from the same service as
the archive, so it catches damage and does not authenticate the service; the
archive is unpacked before the signature is checked; and the designated
requirement is read from the installed bundle. Whether a session can write that
bundle is a repository fact: `engine/profile.sb` denies file writes by default,
the OpenCode profile's `writable` and `writable_gui` lists and the base
profile's grants name neither `/Applications` nor `~/Applications`, and the
profile denies renaming or removing the `~/Applications` folder, so a guarded
session cannot write `OpenCode.app` in either folder unless the operator allows
it. A Guard List ALLOW entry that is or contains the bundle, such as
`~/Applications`, is accepted by the launcher and makes it writable. A guarded
session cannot reach the route: its processes inherit Seatbelt, so the probe
fails there. Accepted risk: a build signed by the installed app's developer and
accepted by Gatekeeper is installed whatever the service intended, as with the
vendor's own updater (section 2 trusts the harness vendor's released code); and
the operator who allows sessions to write the bundle accepts that the update
compares against what they leave. Totals: guard-provided unconfined OpenCode
maintenance routes go from 1 to 2 (the updater route and this one), and their
entry paths from 2 to 3; no write grant or denial changes.

**A VM, container or separate identity.** Agent Guard is a profile over one
account and is not an isolation substitute.

## 5. What a finding has to show

Beyond the baseline's requirement of concrete inputs leading to plausible damage:

- **Which damage class**, from section 1. A finding with no class is an
  observation.
- **Which layer**, from section 3. A finding against an advisory layer is a bug
  unless it also defeats the profile — but see the weight that layer carries for
  classes 1-inside and 2.
- **Which actor.** A guarded session, or another local process. The second is out
  of scope per section 2.
- **A probe, for any claim about Seatbelt filter semantics.** How `subpath`,
  `literal`, `regex`, link handling, hard links and case folding behave is not
  settled by reading the profile or reasoning about SBPL. Run it under
  `sandbox-exec` in a disposable directory and record the result. This rule comes
  from a recorded failure: in the 2026-10-22 design review, six of roughly
  twenty-nine candidates asserted Seatbelt behaviour — hard-link aliasing of a
  write-denied file, case-sensitive name denies — that probes refuted, and the
  refuting cost more than the review.
- **Separation of observation from inference.** SECURITY.md marks its inferences
  as such; findings should too.
- **Whether the gap is already documented.** A checker miss that DESIGN.md or
  SECURITY.md already records is not a new finding. Section 3 asks for coverage
  of the spellings agents emit naturally; a reproduction does not show that a
  documented miss is one of them, a command or failure recorded from real use
  does. Example: DESIGN.md section 5 (Command checker) records that Agent Guard's
  Git rulebook, which replaces cc-safety-net's built-in restore and checkout rules
  under D13, misses `git -C <dir> restore .`.
- **Whose limitation it is.** When an upstream component documents a behaviour
  and only Agent Guard's integration choice exposes it, any justified fix belongs
  in Agent Guard, not in an upstream report. Example: cc-safety-net's rulebook
  matcher fails open by design on unlisted options that take a value.

Removing an existing control follows the baseline disposition rule: show it is out
of scope, redundant in the same enforcement path, or disproportionate, and map
each in-scope invariant it covered to what remains.

## 6. Established platform behaviour

The OpenCode and Grok base profile protects two Agent Guard app locations,
up from one. Write grants are unchanged. On macOS 26 the [system app probe](https://github.com/ebrindley/AgentGuard/actions/runs/48929199647)
with an ALLOW for the parent folder wrote inside the stand-in system bundle
and beside it. The fixed write denial now includes `/Applications/Agent Guard.app`
alongside `~/Applications/Agent Guard.app` (classes 3 and 5).

Observations from probes under `sandbox-exec`, recorded so they are not
re-derived. All on macOS 26 (Darwin 25.6) arm64, case-insensitive APFS, 2026-10.

- `file-write*` is evaluated against the path a write names, not against a file's
  other links. Hard-linking a write-denied file into a writable folder is refused
  at the link call, so a hard link cannot alias a protected file into a grant.
- `subpath` and `regex` filters match case-insensitively on a case-insensitive
  volume, for reads and for creates. DESIGN.md section 9 records the `subpath`
  observation; `regex` was confirmed to behave the same way.
- `sandbox-exec` cannot nest inside an enclosing Seatbelt profile; the inner apply
  fails with `Operation not permitted`. Probes have to run outside any agent
  sandbox.

## 7. Gaps between this model and current behaviour

Each needs its own item; this is not a backlog. Ranked by the damage class they
touch.

- Shell startup protection (class 4) covers the eight files named directly in
  `$HOME` (`engine/profile.sb`). SECURITY.md's enumeration is accurate; the
  shorter phrasing earlier in that document reads as a general guarantee. With
  `ZDOTDIR` set, zsh reads startup files elsewhere and they get no guard-owned
  deny.
- The `process-exec` denies name seven absolute paths. They are a secondary layer;
  the operation-class denies (`lsopen`, with the exception in section 9, and
  `job-creation`) and setuid semantics carry the guarantee. A claim that a copied binary defeats the path deny is a finding
  only if the underlying capability is shown to be reachable.
- The profile restricts `mach-lookup` for one service, `com.apple.authd`, and only
  with `GUI=1`. It stops guarded desktop processes, in practice OpenCode's
  updater, from raising administrator authorization prompts (observed 2026-10-24).
  That is a recorded failure of a process that has no legitimate need for such a
  prompt. Other Mach services stay reachable, and a claim about one of them needs
  its own recorded failure.
- `Agent Guard.app` is signed with the hardened runtime and with every
  resource-access entitlement except audio input. macOS then refuses the
  microphone, without a prompt, to processes whose privacy requests it
  attributes to the app. The recorded failure is a microphone prompt naming
  Agent Guard when OpenCode Desktop played its "agent finished" sound on an
  output device with inputs (observed 2026-10-24 and 2026-10-25). A Seatbelt
  `device-microphone` deny did not stop it, because `coreaudiod` makes the
  request outside the sandbox. The cost is that no process the app starts can
  use the microphone. The other resource-access entitlements keep their prompts
  unchanged.
- Guard List entries are compared as written, after escape and link resolution.
  Unicode normalization differences between an entry and the path on disk are in
  scope under class 6 and have not been tested.

## 8. Checker severity

The baseline's decision rule puts literal force-pushes and pipe-to-shell installs
at ASK. This repository uses no ASK tier for them; each checker verdict is deny
or allow (DESIGN.md section 15, D13). One operation asks: deleting a whole Git
repository below the folder a command runs in (D18, approved by the operator on
2026-11-14). It has a routine valid use and an outcome that cannot be undone,
which is the baseline's ASK. The baseline's admission rule asks for a recorded
failure; the records hold one deliberate delete of this kind and no accidental
one, and the exposure was shown by a probe. The operator admitted it on that
basis, as an exception to the rule, because the loss is a whole repository's
unpushed work and the question is expected about once a year. Approved by the operator on 2026-10-29; revised on
2026-10-30 so that routine work is never denied. The rule applies to every
harness with a command checker. Pi and OMP ran pi-sandbox-guard's analyzer, which
asked, until the switch to cc-safety-net (step 10d); their confirmations ended
with it, and an operation the analyzer asked about is now allowed or denied by
the lists below, so that Pi, OMP and OpenCode give the same verdict. The Pi
extension forwards shell commands only; file tools are covered by Seatbelt.
Revised 2026-11-02: the checker runs at cc-safety-net's `standard` level, with
the session copy keeping `rm.recursive-force-dynamic-target` on; heredoc
interpreters and shell setup lines such as `eval "$(pyenv init -)"` are allowed;
and OpenCode, like Pi and OMP, checks shell commands only, so cc-safety-net's
secret-name checks on file tools no longer run. Revised 2026-11-14: the session
copy switches off cc-safety-net's two `.env` rules, since Seatbelt denies those
reads in every session that uses the copy and the rules refused commands whose
text only named such a file.
Revised 2026-11-13, accepted by the operator: with cc-safety-net 2.7.12 a script
sourced from a `$HOME` path is allowed.

- **Tightened to DENY:** plain force pushes (`--force`, `-f`, a `+` refspec),
  mirror pushes and force-pushed tags, setting `core.hooksPath`, whole-tree
  discards (`git reset --hard`, `git checkout .`, `git restore .`, forced
  switches and checkouts, `git stash clear`) and `git clean -f` with or without a
  path. Evidence: the maintainer's Claude Code and Codex history held about 13
  deliberate force or mirror pushes in five and a half months, and no
  `core.hooksPath` writes. The operator runs these outside the guard.
- **Kept at DENY:** a download piped to a shell, and a variable or sourced
  script run as shell (`sh -c "$CMD"`, `. "$FILE"`). Repository
  fact: these were fixed denials in cc-safety-net 2.6.0, which no setting could
  lift, and 2.7.12 still denies them on the session copy (observed 2026-11-13).
  2.6.0 also denied a script sourced from a `$HOME` path, such as
  `. "$HOME/.nvm/nvm.sh"`; 2.7.12 allows it, like the `~` spelling.
  Every guarded session runs inside Seatbelt, so allowing them would have been an
  accepted risk; keeping them costs an agent one retry with the tool's direct
  form. Shell setup such as `eval "$(pyenv init -)"` was denied at the strict
  level and is allowed at the standard level the sessions now run.
- **Kept at DENY, by setting:** `rm -rf` of a variable or glob target
  (`rm -rf "$DIR"`, `rm -rf *`): the standard level allows it, and the session
  copy switches `rm.recursive-force-dynamic-target` on.
- **Relaxed to ALLOW:** `--force-with-lease`, `git push --delete` and `--prune`,
  path-scoped `git restore` and `git checkout -- <path>`, `git stash drop`,
  `git branch -D`, `git tag -d`, and `git merge --abort` and `git rebase --abort`.
  Repository fact: the history above shows these as routine work on branches and
  files the agent created. Accepted risk: a remote branch or tag deleted by
  mistake is recovered from a clone or the hosting service, a path-scoped discard
  can lose uncommitted changes to the named paths, and an abort loses the
  conflict resolution in progress.

## 9. Browser handoff

Browser handoff addresses the observed refusal of provider sign-in browser
launches. For terminal sessions and desktop versions before 2.6 the
implementation keeps direct Launch Services denied and adds a launcher-owned
sibling that validates the initial authentication URL and uses a fixed browser
target. Requests from the confined process are untrusted, including requests from
GUI plugins. The helper does not accept code, application paths or command
arguments. It adds one mediated browser capability and one trusted process;
filesystem grants are unchanged. Browser redirects and consent decisions are
outside this boundary. The operator may still be shown an allowed provider consent
page requested by agent-controlled code.

**The OpenCode window's own links.** From OpenCode 2.6 the profile allows
`lsopen` to one program, the desktop window's, so that OpenCode's sign-in
screens work as they do without Agent Guard. This relaxes a deny that serves
class 4, because what Launch Services opens runs outside the profile. Repository
fact: the launcher names that program (`WINDOW`) only for the window it starts,
and only when three checks pass. The program belongs to an intact app signed by
OpenCode's developer; that app, whose version the signature covers, is 2.6 or
later; and a session cannot change or replace the program. An app that an
earlier session altered, or replaced with another developer's, fails the first
check. `process-path` matches the running program, so another program the window starts loses the exception,
while OpenCode's own program started again by the window keeps it. The server
and the commands agents run never have it (`test/opencode-runtime.mjs`).

Observed in the 2.6.7 release: the program is signed with the hardened runtime
and without the entitlements that allow injected or unsigned libraries. Read in
the 2.6.7 source: links are limited to `http`, `https` and `mailto` addresses,
checked twice, and other app links, **Open in** and **Show in Finder** run
`/usr/bin/open`, which stays denied. Three things open without a click: the page
of a sign-in the operator started; a web or mail address that a window plugin
asks for, or that the panel of an enabled MCP server asks for (`ui/open-link`);
and, through `System.OpenPath`, a file or folder in the workspace or in a
plugin's own folders. That last call needs the plugin's workspace-write
permission and refuses apps, files marked executable and the script extensions
OpenCode lists. The operator approves an installed plugin by the hash of its
files. OpenCode keeps the approval in the same database as the window's
settings, tabs and drafts, in
`~/Library/Application Support/rune-opencode.stable`. Under the same three checks
the window's program, and no other program, can write that folder, except for
the copy of OpenCode's command-line program in `cli`, which an unguarded launch
would run. That adds one write grant, for one program. OpenCode 1 and the
versions before 2.6 do not get it, because their agents or plugins run in or
under the window. The server and agent commands cannot write the folder unless
the Guard List allows it. An ALLOW entry for that folder lets a session approve
a plugin itself.

Accepted risk: what the window opens is limited by OpenCode's checks and not by
the profile. A web page can open without a click, as above. An approved plugin
with that permission can hand a workspace file to its default app, which then
runs outside the guard, and OpenCode's list does not cover every type that can
run code there, such as an editor workspace with automatic tasks or a script
whose default app runs it. A defect in the window's program that opened other
targets would not be stopped, and a later OpenCode version that opens more
through Launch Services can do so without a change here. Section 2 trusts the
vendor's released code, and the versions before 2.6, whose plugins run code in
the window's program, stay denied. Totals: programs that may use Launch Services
directly go from 0 to 1, in the desktop window's profile only; Agent Guard's
commands in the desktop app from OpenCode 2.6 go from 3 to 0; the other direct
operation denials and the filesystem grants are unchanged.
