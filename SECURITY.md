# Security policy

## Reporting a vulnerability

Report vulnerabilities through the
[private security advisory form](https://github.com/ebrindley/AgentGuard/security/advisories/new).
It is the only private channel. No email address is published.

Include the Agent Guard version (`agent-guard version`), the macOS version and
chip, the harness (OpenCode, Pi, OMP or Grok) and its version, the launch route
(`opencode` in a terminal or the app, `grok`, `pi`, `omp`, or a custom wrapper) and the
steps that reproduce the problem. Do not include credentials or other secrets.

If that link does not show a report form, private reporting is not switched on.
Open a public issue that contains no exploit detail and asks for a private
channel; reporting will be switched on so you can file there.

This is a personal project with one maintainer. Reports are handled on a
best-effort basis. There is no bug bounty.

## Supported versions

Fixes go into the latest release only; older releases do not receive backports.
See the [latest stable release](https://github.com/ebrindley/AgentGuard/releases/latest)
for downloads and release notes.
`agent-guard update` follows stable releases and leaves a newer installed version
unchanged. See [release channels](docs/OPERATIONS.md#release-channels) for tagged
installers; they do not include later commits. The policy below includes current
behaviour and explicitly versioned historical observations.

0.2.2 narrows OpenCode's configuration protections for skill content
and replaces its blanket recursive-delete block with scoped checks. See
[skill permissions, preparation and limitations](docs/SKILLS.md). Pi and OMP
retain their existing policy.

## What Agent Guard is

Agent Guard is a macOS Seatbelt write-containment boundary for terminal coding
agents. It guards OpenCode, Pi, Oh My Pi (OMP) and Grok. Each harness, and
every process it starts, runs under `/usr/bin/sandbox-exec`. OpenCode, Pi and OMP
check shell commands with cc-safety-net. Pi and OMP use the project-based
profile and launcher adopted from pi-sandbox-guard (design decision D17).
For supported local `grok agent stdio` sessions on Grok 1.0.97, the launcher
requests a process-local shell hook and warns that the host has not confirmed
loading. Other Grok sessions run without Agent Guard's shell checker.
Statements about Pi below apply to OMP too unless they name one runtime.

The trust assumptions behind the boundaries described here, the damage classes
they address and the layer that covers each are in
[the threat model](docs/THREAT-MODEL.md).

### OpenCode

Agent Guard supports OpenCode 1.18.33 and newer V1 releases, plus
OpenCode 2.0.32 and 2.1.1. The 2.1.1 qualification covers macOS 26.7.1 arm64
with isolated application and service data. First-launch onboarding and
production-account upgrades remain unqualified. The native V2 fixtures also pass
with the OpenCode 2.1.4 CLI on macOS 26.7.1 arm64; its desktop application is
not qualified.
V2 terminal sessions use private servers where supported. V2 desktop and
commands without a private-server flag use a service started inside the same
Seatbelt profile as their client. Guard refuses an incumbent shared service and
stops its owned service when the client exits. Losing the original service ends
the client. Explicit main-launcher server
attachments retain their separate-server limitation; peer attachments are refused.
The V2 adapter preserves the existing path and command policy. See
[OpenCode versions](docs/USAGE.md#opencode-versions).

The launcher runs OpenCode under a profile generated from the Guard List
(`~/Agent Guard/Guard List.txt`) at each launch. Under that profile the agent
can write to ALLOW folders, ordinary global OpenCode configuration, standard
global skill folders and required runtime/cache/temp locations. DENY entries
block reads and writes. Guard-owned code, policy, snapshots, bootstrap entries,
the installed `~/.opencode/bin` executable, shell startup files and
`~/Library/LaunchAgents` remain protected, and so do Git hooks (Known
limitations, below). The global configuration roots and
the bootstrap container are pinned against replacement; their ordinary
descendants are editable. Once Pi's guard is installed, it also cannot change
Pi's guard files, even inside ALLOW: `pi`, `omp`, `pi-sandbox.sb`,
`pi-sandbox-preamble.zsh` and the recorded custom wrappers in `~/.local/bin`, the
extension folder `~/.pi/agent/extensions/pi-sandbox-guard/` and
`~/.config/pi-sandbox-guard/executables.conf`. Nor can it create or change
`~/.local/bin/pi-sandbox-guard-extension`, whose `index.ts` the launcher loads
in place of the installed extension whenever it exists. Nor can it create or
change a `.pi` or `.omp` folder anywhere, Pi's and OMP's project config names;
where either name in the launch folder is a link, its target is protected too.
Each of Pi's guard files is protected as named and, when it is a link, at its target, with two exceptions:
the target of a link inside the extension folder can be written where an ALLOW
entry covers it, and a protected path that is a link to a missing target is
protected at its name only, so the missing target can be created where an ALLOW
entry covers it. The other exceptions are under
[Known limitations](#known-limitations): npm configuration in the cache
that steers installs made outside the guard, remote-configuration entries in
OpenCode's `auth.json`, and Pi's
and OMP's other configuration under ALLOW.

OpenCode may maintain its cached packages, tools and catalogs under Seatbelt.
A relocated cache gets no new grant from `XDG_CACHE_HOME`. Cache code can affect
a later unguarded process; that persistence risk is accepted for this workload,
as it is for ordinary project scripts. Guard's release and policy stay protected.

In the desktop app's profile, processes cannot look up the macOS authorization
service (`com.apple.authd`), so nothing in a guarded app, including its updater,
can raise an administrator password prompt. The update fails without one. The
command-line profile does not have this rule.

macOS attributes the desktop app's privacy requests to `Agent Guard.app`, which
starts it. The app is signed with the hardened runtime and with every
resource-access entitlement except audio input, so macOS refuses microphone
access to the processes it starts, and to the programs they run, without a
prompt. Camera, location, contacts, calendars, photos and Apple Events requests
prompt as before. The hardened runtime also limits the app itself to loading
Apple's libraries.

Ordinary configuration and extensions can execute code and persist changes into
later unguarded sessions. This risk is accepted, as for editable project scripts
and shared skills. Their execution in a guarded process tree remains confined.
Editable child symlinks and config-selection environment variables never create
new write grants. Root identity pinning preserves launch-time automatic grants.

The browser handoff adds one launcher-owned process and one narrow
request interface. Both OpenCode profiles retain their `lsopen`, `job-creation`
and executable denies, with one exception: from OpenCode 2.6 the program of the
desktop window may use Launch Services, so that its links and sign-in pages
open. Other programs it starts, OpenCode's server and the commands agents run
may not. The exception relies on OpenCode's checks of what the window opens: web
and mail addresses, which a plugin or the panel of an enabled MCP server can
open without a click, and, for a window plugin with permission to change
workspace files, a workspace file that is not an app, marked executable or one
of the script types OpenCode lists. The launcher withholds the exception unless
the app has OpenCode's signature and a session cannot change or replace the
window's program (`docs/THREAT-MODEL.md`, section 9). A guarded caller can
ask the helper to open a supported HTTPS authentication page in the default
HTTPS application selected before confinement. It cannot supply a program,
arguments, a file URL or a custom scheme. Helper code and its socket directory
are inside the write-protected engine. The protocol is bounded and authorization
URLs are not logged.
This is an initial-navigation boundary, not a browser sandbox: redirects and
consent remain with the browser and operator. Every confined caller can request
an allowed URL; the request is not proof of a human click. Claude's login process
is a confined child of Desktop and gains no credential write grants.
Automatic root links configured outside the guard grant their resolved roots at
launch, subject to Guard List and guard-owned restrictions. This includes linked
global skill roots; the credential denies under Reads, below, still apply
inside them.
A local MCP child inherits Seatbelt; services reached over the network do not.

Install and update follow a link at OpenCode's global `config.json`,
`opencode.json` or `opencode.jsonc`, so configuration can live in a dotfiles
folder. A guarded session can write `~/.config/opencode`, so before the next
install or update it can replace one of those files with a link to another JSON
object file, including one outside ALLOW. When the permission record has no
entry for that path, the installer rewrites the target as reformatted JSON and
changes its `permission.bash` and `permission.external_directory` from `ask` or
unset to `allow`. It keeps explicit denies, leaves a file whose `"*"` permission
is `deny` alone, and writes nothing when no change is needed. Retiring earlier
edit rules and uninstall's restore also follow the current link for paths the
record lists. Guard files, shell startup files and recorded wrappers are refused
as targets. This risk is accepted; the installer cannot tell a dotfiles link
from one a session made.

The OpenCode plugin and cc-safety-net are advisory. They refuse tool calls with
a clear message, but nothing depends on them for safety. The Seatbelt profile is
the boundary.

### Pi and OMP

Pi's project settings reader may create, update and remove the directory node
`.pi/settings.json.lock` within the project, including nested launch folders.
The exception does not permit regular files, symlinks or writes inside the lock,
and does not make settings or other configuration writable.

The launchers run Pi and OMP under a fixed Seatbelt profile derived from
pi-sandbox-guard 7ad441f. The active release has its own `bin/pi` and
`bin/omp` launchers. Agent Guard keeps copies in `~/.local/bin` for
compatibility. The profile does not read the Guard List. The agent can
write only to the project (`PI_PROJECT`, else the Git top level, else the
launch folder), temp, Pi's state folder apart from its
configuration, the OMP runtime folders the profile lists, `~/.npm`, `~/.cache`
and `~/Library/Caches`. It cannot write Pi's or OMP's configuration, extensions,
packages, downloaded tools, skills or system prompts, a project's `.pi` and `.omp` folders or the
extension, hook and tool folders OMP loads from `.claude`, `.codex`, `.gemini`
and `.opencode`, the project's active Git hooks, hooks in any other `.git/hooks`
folder apart from Git's inert `*.sample` files, `.env` files, or credential
paths. It cannot
read `~/.ssh`, `~/.aws/credentials`, `~/.aws/config`, `~/.docker/config.json`,
`~/.kube/config`, `~/.gnupg`, `~/.config/gh`, `~/.config/gcloud`, Git's credential
stores, `~/.netrc`, `~/.npmrc`, `~/.secrets`, `.env` files anywhere or the
event log of the retired analyzer, `~/.pi/agent/security-events.log`, which nothing
writes now. `.env.example`, `.env.sample` and `.env.template` are ordinary files.
The launcher refuses a project that is too broad or sensitive,
or that contains the launcher folder or `~/.local/bin`. The full 7ad441f
policy is in pi-sandbox-guard's
[SECURITY.md](https://github.com/ebrindley/pi-sandbox-guard/blob/7ad441f51c249eafe6f92d16e92d2fbf37622d67/SECURITY.md)
and
[ARCHITECTURE.md](https://github.com/ebrindley/pi-sandbox-guard/blob/7ad441f51c249eafe6f92d16e92d2fbf37622d67/docs/ARCHITECTURE.md).

Agent Guard records its adoption differences from pi-sandbox-guard 7ad441f in
`test/fixtures/differences/pi.json`. Eight are listed below (fixture IDs 1–5, 7,
8 and 11); difference 6 is `agent-guard bind`, difference 9 is state-root pinning
([changes since the prerelease](#changes-since-the-prerelease)), and difference 10
is [peer CLI execution](#peer-cli-execution). Difference 11 is in the current
checkout, after release 0.2.5, and so are differences 17 and 18: Pi and OMP check
tool calls with cc-safety-net, under the policy of decision D13, instead of the
analyzer. The launcher no longer reads `.guard-node`,
which recorded the analyzer's Node. The analyzer's files are removed, with its
differences 8 and 15, and an update or uninstall clears them from an install that
still has them.

1. Pi and OMP sessions cannot change Agent Guard's engine folder, `~/Agent Guard`,
   `~/Applications/Agent Guard.app`, OpenCode Guard's engine folder,
   `~/.config/opencode`, `~/.opencode`, `~/.cc-safety-net` apart from its `logs`,
   `~/Library/LaunchAgents` or the eight shell startup files (`.zshenv`,
   `.zprofile`, `.zshrc`, `.zlogin`, `.profile`, `.bash_profile`, `.bash_login`,
   `.bashrc`), nor the resolved target of any of them that is a link, nor rename
   or remove the folders above such a target.
2. A project that is, contains or is inside one of those folders, or is or is
   inside the target of one that is a link, is refused.
3. `lsopen` and `job-creation` are denied, and so is running `open`, `osascript`,
   `osacompile`, `codesign`, `diskutil`, `launchctl` and `sudo`, as for OpenCode.
4. OpenCode's package stores, `bin` folder and model catalog are write-denied
   under `~/.cache` and under `XDG_CACHE_HOME`, which Pi's `~/.cache` grant would
   otherwise leave writable. An `XDG_CACHE_HOME` that is not an existing folder
   named by its full path refuses the launch.
5. Repair messages name `agent-guard bind`; custom-wrapper installation names
   `agent-guard wrapper add`.
6. `.opencode`, not only `.opencode/plugins`, `opencode.json`, `opencode.jsonc`,
   `tui.json`, `tui.jsonc` and `.cc-safety-net` are write-denied in the project.
   A project inside `.opencode` or `.cc-safety-net` is refused, and so is a
   launch where one of these names in the project or launch folder is a link to
   a place the session can write, or holds one.
7. Pushes that rewrite remote history are denied by the checker (difference 17,
   below): `--force`, `-f`, a `+` refspec and `--mirror`. The analyzer's earlier
   asks for this (difference 8) ended with the analyzer.
8. Git-selected project roots must match the physical checkout's `.git` directory
   or file. A changed `core.worktree` that selects a sibling or ancestor refuses
   the launch. Review that setting or use explicit `PI_PROJECT` to select another
   boundary. Linked worktrees and non-Git launch folders remain supported.

Taking over from pi-sandbox-guard also changes what surrounds the profile:
Agent Guard's installer, `agent-guard update` and `agent-guard uninstall`
replace pi-sandbox-guard's npm scripts; `agent-guard bind` writes only
`executables.conf`, the file the launcher reads; and a
migration moves pi-sandbox-guard's backups into the engine folder, including the
extension backups in `~/.pi/agent/extension-backups/`, which Pi sessions could
write.

The extension's checker is advisory. It runs cc-safety-net on every shell command
under [decisions D13 and D18](docs/DESIGN.md#15-risks-and-open-decisions).
Outside temporary directories, the extension asks when it recognizes an `rm`
command that deletes a repository directly inside the working folder or its `.git` directory. If the session cannot obtain user confirmation,
it refuses the deletion. The checker blocks shell commands
it recognizes as destructive (remote history rewrites, whole-tree discards,
`git clean -f`, `core.hooksPath`, recursive deletes outside the working folder,
`rm -rf` of a variable or glob target) at cc-safety-net's `standard` level, which
lets heredoc interpreters and `eval`/`source` setup lines run, but nothing
depends on it for safety. It checks shell commands only: file tools
(`read`, `write`, `edit`) and other tools pass it. The Seatbelt profile is the boundary. If the checker's session copy is
missing, cc-safety-net fails to load or Agent Guard's Git rules are not in force,
the extension blocks every tool call and says what to fix.

### Changes since the prerelease

0.2.1 also pins Pi/OMP state roots and protects missing OpenCode configuration
behind linked ancestors. These changes follow the 0.2.0 prerelease.

## What it does not cover

- Network access. Outbound connections are not restricted, for any harness.
- Read confidentiality beyond the denies. An OpenCode session can read any file
  the macOS account can read unless a DENY entry covers it; a Pi or OMP session
  can read any file outside the credential paths and `.env` files listed above.
- Integrity of the folders the agent is meant to change: ALLOW folders for
  OpenCode, the project for Pi and OMP.
- Provider tokens and other secrets the harness itself uses.
- A VM, container or separate user identity.
- OpenCode started inside a sandbox Agent Guard did not create. The terminal
  launcher runs it under that sandbox without Agent Guard's profile, so that
  sandbox's rules confine it, not the Guard List
  ([Inside another sandbox](docs/USAGE.md#inside-another-sandbox)).
- OpenCode's updater, run by `opencode upgrade` (`opencode update` on OpenCode
  2) from Terminal at your request, or when you accept the offer the terminal
  launcher makes before an OpenCode session. The launcher runs it without Agent
  Guard's profile, only for those two entries and only when its `sandbox-exec`
  probe succeeded. A guarded session cannot reach it: its processes inherit
  Seatbelt and the probe fails there, and the nested and peer launchers refuse
  the command. The offer is asked on your terminal before the sandbox is
  applied; it needs one HTTPS request to OpenCode's update service, whose JSON
  reply is read for a numeric version that is passed to the updater as a
  literal argument and is never executed. The updater runs your package manager
  or OpenCode's installer and reads caches and configuration a session can
  write (`~/.npm`, `~/.cache`, OpenCode's configuration), the exposure this
  document already accepts for maintenance run outside the guard
  ([Update the OpenCode CLI](docs/USAGE.md#update-the-opencode-cli)).
- The desktop app's update, when you accept the offer the launcher makes as
  Agent Guard.app opens OpenCode. Agent Guard itself, without its profile and
  only when its `sandbox-exec` probe succeeded, downloads a build from
  `https://opencode.ai/` over HTTPS and replaces the app bundle (`OpenCode.app`
  in a folder you can write, such as `~/Applications`). Its inputs are the
  update service's JSON reply (a version, an archive address that must start
  with `https://opencode.ai/`, and a SHA-256) and the archive. Before the
  replacement it checks the SHA-256, the bundle ID, the executable name, the
  version, that the new app's signature satisfies the installed app's
  designated requirement with the same Team ID, and that Gatekeeper accepts it
  ([Update offer for the desktop
  app](docs/USAGE.md#update-offer-for-the-desktop-app)). The checks leave
  gaps. The SHA-256 comes from the same service as the archive, so it catches a
  damaged download and does not authenticate a service that serves another
  archive. The designated requirement is read from the installed app, which a
  guarded session cannot write unless you allow it: the profile denies writes
  by default, `/Applications` and `~/Applications` are in no writable list, and
  a session cannot rename or remove the `~/Applications` folder; a Guard List
  ALLOW entry that is or contains the bundle, such as `~/Applications`, makes
  it writable, and the update would then compare against whatever app a
  session left there. The archive is unpacked before its signature is checked.
  Accepted risk: a build that is signed by the installed app's developer and
  accepted by Gatekeeper is installed whatever the service intended, as with
  the vendor's own updater, since the harness vendor's released code is
  trusted ([threat model](docs/THREAT-MODEL.md#2-trust-boundaries)). The offer
  is a dialog you answer, unless automatic updates are on in the Agent Guard
  app, as they are by default; the app then accepts it for you.
- Work a shared Grok leader runs. Agent Guard covers the Grok process its
  launcher starts, interactive or headless (`grok -p`), and the tools that run
  in that process. Work sent to a leader already running outside Agent Guard,
  including work from xAI's Computer Hub or Cursor private workers, runs
  outside the profile. The launcher refuses `grok workspace start`,
  `grok workspace restart` and `grok workspace resume`.

## Known limitations

### OpenCode

- **npm configuration in the cache steers installs made outside the guard.**
  OpenCode's cache, including its package stores, downloaded tools and model
  catalog, is writable. An agent can create `~/.cache/node_modules` and `~/.cache/.npmrc`; a
  later install of a new plugin or npm language server outside the guard then
  fetches it from the registry that `.npmrc` names (OpenCode 1.18.33), and the
  installed code runs in every later OpenCode session. Check `~/.cache` before
  installing ([README](README.md#maintenance-outside-the-guard)). Pi and OMP
  sessions can write `~/.cache` too. Not yet planned.
- **OpenCode's `auth.json` can add remote configuration.** OpenCode's data
  folder, `~/.local/share/opencode`, is writable, including `auth.json`. A
  `wellknown` entry there makes OpenCode fetch configuration from the entry's URL
  at every start and merge it as global configuration, plugins and MCP commands
  included (OpenCode 1.18.34). An agent can add an entry for a server it
  controls. The next OpenCode start runs what that server names, under the guard
  for a guarded start and with full authority otherwise. Not
  planned: the release that was to settle this was withdrawn
  ([docs/DESIGN.md](docs/DESIGN.md#15-risks-and-open-decisions), decision D12).
- **Older plugins share `state/rules.json`.** Each launch writes its resolved
  ALLOW, READ ONLY and DENY paths to a protected per-launch snapshot, which its
  plugin reads. It still writes them to the shared `state/rules.json`, which
  older OpenCode sessions and independent consumers read once at start; the new
  plugin uses that file only as a fallback when no snapshot is named. When two
  launches start close together, such a reader can refuse and report against the
  second launch's rules. Seatbelt still enforces each session's own profile.
- **Pi's and OMP's other configuration is writable under ALLOW.** On a Mac with
  Pi's guard, an OpenCode session can write Pi's and OMP's configuration,
  extensions and other folders Pi and OMP load from wherever an ALLOW entry
  covers them, apart from Pi's guard files and `.pi` and `.omp` folders. Those
  names match the path a write resolves to, so a root reached through a link,
  such as `~/.pi/agent` linked into a dotfiles folder, stays writable, and so do
  OMP's other roots (`~/.omp-*`, `~/.omp.*`, `~/.omp_*`). Pi and OMP load what is
  written there at their next start. Not planned: the shared protections this
  waited for were withdrawn (DESIGN.md decision D12).
- **The shared service opt-out is a default, not a protection.** The installer
  sets `disabled: true` in `~/.config/opencode/service.json` so that direct
  `opencode` commands stop leaving OpenCode 2's shared service running
  ([OpenCode shared service](docs/USAGE.md#opencode-shared-service)). A guarded
  session can write that file and turn sharing back on. A direct, unguarded
  `opencode` command still runs its private server outside the sandbox while the
  command lasts; the opt-out only stops that server from staying behind. Not
  planned.
- **A guarded session can change a later service launch's environment and
  expose the service.** For the desktop app and managed CLI commands, Agent Guard
  starts `opencode serve --service --hostname 127.0.0.1`
  (`profiles/opencode/runtime.zsh`), and a guarded session can write
  `~/.config/opencode/service.json`. In OpenCode 2.1.0 to 2.1.4 that command reads
  the file and applies its `env` map to its own process after the launcher
  prepared the environment (`Object.assign(process.env, config.env)` in
  `packages/cli/src/server-process.ts`). A session can therefore change the
  environment of later guarded service launches, including variables the plugin
  and cc-safety-net read. In the plugin, `AGENT_GUARD_BYPASS=1` alone changes
  nothing under Seatbelt, because the plugin still detects confinement.
  `AGENT_GUARD_OUTER_SANDBOX=1` makes it treat the session as unguarded, and an
  unguarded session refuses every tool except a short safe list. With both set,
  the path rules stop and the command checker still runs for bash, without the
  Guard's checker settings. When `remote` is set, the same command starts
  OpenCode's remote-access tunnel despite `--hostname 127.0.0.1`; that needs a
  usable tunnel identity on the Mac. The Seatbelt profile still applies to the
  service and everything it runs; the plugin and cc-safety-net are advisory, as
  above. Not planned.
- **Anything in an ALLOW folder can be changed or deleted,** apart from Git
  hooks. That includes build scripts, `.git/config` and other files that run
  later outside the guard, for example when you run a build in an unguarded
  terminal. Review changes before running them outside the guard. An ALLOW entry that covers an
  executable's folder, such as `/opt/homebrew`, makes that executable writable,
  OpenCode's included. Not planned: editing these folders is what the agent is for.
- **Git hooks are protected against direct writes only.** Sessions cannot write
  hooks in any `.git/hooks` folder or a submodule's, other than Git's inert
  `*.sample` files, or in the active hooks folder Git resolves for the launch
  folder, such as a `core.hooksPath`. A session can still point `core.hooksPath`
  at a folder it can write, or replace a `.git/hooks` or `.git` folder with a
  prepared one, and those hooks run at the next `git` command outside the guard.
  Review `.git/config` changes before running Git outside the guard. Hook
  managers such as husky, lefthook and pre-commit cannot install hooks from a
  session. A `core.hooksPath` that is home, a system folder or contains the
  launch folder refuses the launch. Not planned.
- **The command checker denies only rare Git operations that cannot be undone.**
  In OpenCode sessions cc-safety-net, at its standard level and on shell
  commands only, denies force and mirror pushes, whole-tree
  discards (`git reset --hard`, `git checkout .`, `git restore .`, forced
  switches, `git stash clear`), `git clean -f` and setting `core.hooksPath`, and
  allows per-file `git restore` and `git checkout -- <file>`, `git stash drop`,
  `git branch -D`, `git tag -d`, merge and rebase aborts, `git push --delete`
  and `--force-with-lease`. Run a denied command outside the guard. Its pattern
  rules miss `git -C <dir> restore .`, `git -C <dir> config core.hooksPath`,
  shell globs such as `git checkout -- *` and direct edits of `.git/config`. A
  `~/.cc-safety-net/policy.json` setting for one of these rules, or the paranoid
  level, keeps cc-safety-net's own verdict. Not planned: the policy follows
  DESIGN.md decision D13.
- **Reads are broad unless denied.** Without DENY entries the agent can read
  every file the account can read except the credential paths, which it can
  neither read nor write: `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.config/gcloud`,
  `~/.azure`, `~/.git-credentials`, `~/.config/git/credentials`, `~/.netrc`,
  `~/.npmrc`, `~/.pypirc`, `~/.password-store`, `~/.secrets`,
  `~/.docker/config.json`, `~/.kube/config`, and `.env` files other than
  `.env.example`, `.env.sample` and `.env.template`. For OpenCode only, the
  operator can turn the AWS, Google Cloud and Azure folders back on with
  `agent-guard cloud-login`, described under
  [Cloud logins](#cloud-logins). Add DENY entries to the Guard
  List for anything else it must not read. A DENY or READ ONLY entry that is or contains a
  folder OpenCode needs (`/`, home, `~/Library`, `~/.config`, `~/.local`,
  `~/.cache`, `/usr`, `/bin`, `/sbin`, `/System`, `/Library`, `/private`, `/dev`,
  `/opt`, `/Applications`) is refused, not applied; each launch names refused
  and skipped entries in `~/Agent Guard/last-launch-opencode.log`. Not planned.

### Pi and OMP

Pi and OMP use the adopted project profile and cc-safety-net shell checker.

- **The Guard List does not apply.** ALLOW entries do not add writes, and DENY
  and READ ONLY entries do not restrict a Pi or OMP session: a DENY entry
  protecting a folder from OpenCode does not stop a Pi session reading it.
- **Direct runtime launches run without Seatbelt.** If the runtime loads
  Guard's extension without its session policy, the extension refuses tool
  calls. See [direct launches](docs/OPERATIONS.md#running-pi-or-omp-without-the-guard).
- **Only shell commands are checked in-process.** The checker sees `bash`
  commands, not file tools such as `read`, `edit` and `write`, or other tools.
  Seatbelt denies reads and writes of `.env` and `.env.*` other than
  `.env.example`, `.env.sample` and `.env.template`, so create a project's `.env`
  outside the session. The profile treats `~/.aws`,
  `~/.config/gcloud` and `~/.azure` differently, and the cloud login switches do
  not apply to it; see [Cloud logins](#cloud-logins). A file tool can
  still read a secret kept in another name, such as `secrets.json` or a `.pem`
  file in the project.
- **The checker does not check every Git spelling.** Agent Guard's Git rules and
  cc-safety-net's built-in rules miss spellings that carry a global option or a
  glob, such as `git -C repo restore .`, `git -c k=v config core.hooksPath x` and
  `git checkout -- *` (DESIGN.md section 5, Command checker). Seatbelt cannot
  contain remote history changes. A check on a command is a pattern match and
  can miss quoted or wrapped forms, executable stdin programs and `eval`; these
  remain checker limitations.
- **Compatibility launchers trust `~/.local/bin`.** They load the profile and
  preamble beside them. Agent Guard's `bin/pi` and `bin/omp` load these files
  from the active release in the write-protected engine folder. Pi sessions
  cannot write `~/.local/bin`, the launcher refuses a project that contains it,
  and OpenCode sessions cannot write the guard's files there. A route around
  those rules would leave a launcher, profile or wrapper writable before the
  next launch applies Seatbelt.
- **OMP's runtime folders were observed on OMP 17.2.10.** The profile's list of
  OMP folders a session may write comes from pi-sandbox-guard's observation of
  OMP 17.2.10 and was not rechecked against later OMP versions. The later check
  of OMP 19.4.1 covered shell-tool delivery only, not this list
  ([docs/CHECKER-COMPARISON.md](docs/CHECKER-COMPARISON.md)).
- **Project config names can arrive inside moved folders.** A
  Pi or OMP session cannot create or change `.opencode`, `opencode.json`,
  `opencode.jsonc`, `tui.json`, `tui.jsonc` or `.cc-safety-net` in its project,
  but it can build a folder that holds them elsewhere it can write, such as temp,
  and move that folder into the project. An OpenCode started in the moved folder
  loads them, including the plugins and MCP commands they name. Links are checked
  only in the project and launch folders, so where one of these names in a
  subfolder is a link, such as `packages/web/opencode.json` to another project
  file, the target stays writable.
  The same parent-folder move can bring `.pi`, `.omp`,
  `.claude/{extensions,hooks,tools}`, `.codex/{extensions,hooks,tools}` or
  `.gemini/extensions` into the project. Their direct path writes remain denied.
- **npm can replace a compatibility launcher.** With npm's prefix at `~/.local`,
  updating or reinstalling a runtime can put its vendor link in `~/.local/bin`.
  In 2026.11.19.1, Agent Guard's `bin` followed the replaced path.
  Starting with 2026.11.19.2, bare commands stay guarded when PATH finds
  Agent Guard's `bin` first. An absolute call to the replaced path, a script
  that finds it first on PATH, or a recorded wrapper that hands off to it can
  still start the runtime without Seatbelt.
  `agent-guard doctor` reports the replacement. See
  [repairing a replaced launcher](docs/OPERATIONS.md#running-pi-or-omp-without-the-guard).
- **OMP's `agent.db` is writable.** OMP keeps runtime data and logins in one
  file, which it needs to write, so file-level protection of OMP's logins is not
  claimed. Not planned.
- **Files that carry instructions into later sessions are writable.** Files in
  `~/.pi/agent/prompts` whose names do not contain `prompt`, the `AGENTS.md`,
  `AGENTS.override.md` and `CLAUDE.md` that Pi 0.99.2 loads from its agent folder
  into every session, and OMP's `memories` can be written in a session and are
  loaded by later sessions. Accepted (DESIGN.md decision D14): Pi and OMP start
  only through the guard, so such instructions are followed only by a later
  guarded session.
- **Anything in the project can be changed or deleted,** including build scripts
  and `.git/config`. Hooks in every `.git/hooks` folder, a submodule's included,
  and the active Git hooks folder resolved at launch are write-denied, so hook
  managers such as husky, lefthook and pre-commit cannot install hooks there from a
  session. A session can point `core.hooksPath` at a folder it can write, whose hooks
  then run at the next `git` run outside the guard; the checker denies a
  `git config` command that sets it. Review changes before running them
  outside the guard. Not planned.
  A `.git/hooks` directory node is writable for `git init`, so a
  session can also replace that directory with a prepared hooks folder. Direct
  writes to hook files remain denied.
- **Credential denies cover named paths.** With `~/.ssh` linked into a project,
  access through `~/.ssh` remains denied, but direct access to the project target
  is not covered by that deny. Keep credential content outside writable roots.
- **Key agents are unreachable unless allowed.** Sessions cannot connect to ssh-agent's launchd socket or to sockets in `~/.ssh` and
  `~/.gnupg`, such as gpg-agent's, so git over SSH and SSH commit signing fail
  inside them. Set `AGENT_GUARD_SSH_AGENT=allow` outside the guard to leave the
  agents reachable. A third-party agent whose socket is elsewhere, set through
  `IdentityAgent`, is not covered (DESIGN.md decision D15).

pi-sandbox-guard defects that stay until fixed in `profiles/pi` (DESIGN.md
decision D17), because the launcher, preamble and
extension are reused unchanged apart from the recorded adoption differences (a
runtime started inside its own session no longer exits with `HOME_CANON:
parameter not set`; difference 18 removed the `.guard-node` check behind it):

- Home is passed to Seatbelt as the account database names it, not resolved, so
  with a home folder reached through a link the read denies may not match
  (inference, not tested).
- `DEVELOPER_DIR` is not cleared before the launcher's Git probes, so a value set
  before the launch chooses the developer tools they run (inference).
- The extension is not injected for `pi --help` and `pi --list-models`; it loads
  there only through discovery, so `-ne` or a settings entry can remove it.
- `PI_PACKAGE_DIR` is reported by `agent-guard doctor` but not refused. Pi 0.99.2
  takes its configuration folder name from the `package.json` there, which can
  move Pi's configuration past the profile's denies.
- The preamble's `PI_SANDBOX=0` and non-transparent branches cannot be reached;
  they have no effect on a session.

### Grok

- **A leader running outside the guard can run a guarded session's work
  unguarded.** The launcher refuses `--leader` and `use_leader = true`, but it
  checks only the arguments and configuration of the launch it performs. A
  process in a guarded session can run Grok's own executable with `--leader`, and
  Grok then sends that work to the leader, outside the profile (inference from
  Grok 1.0.77's help and the profile's rules; not tested against a running
  leader). This needs a leader the operator started outside the guard; one
  started inside a session inherits the session's profile. Stop the leader
  (`~/.grok/bin/grok leader kill`) before relying on a guarded session.

## Bug or vulnerability

A vulnerability is a reliable way for an agent running under the guard to do
what its harness's profile should stop.

For OpenCode:

- write outside ALLOW and the folders OpenCode needs;
- read a DENY entry;
- change the guard, the Guard List, the Guard bootstrap or its staging entry,
  the installed `~/.opencode/bin`, Pi's guard files once installed, or another
  protected path or name;
- start OpenCode unguarded through an Agent Guard entry point (the `opencode`
  command, the app, or a forwarder left after the move from OpenCode Guard)
  without the plugin's refusal;
- for the desktop app, look up `com.apple.authd` and so raise an administrator
  authorization prompt;
- for the desktop app started by `Agent Guard.app`, use the microphone or raise
  a microphone prompt.

For Pi and OMP:

- write outside the project, temp, the Pi and OMP state the profile grants,
  `~/.npm`, `~/.cache` and `~/Library/Caches`;
- write what the profile denies there: Pi's or OMP's configuration, extensions or
  packages, a project's `.pi` or `.omp` folder or the other agent folders the
  profile protects, the project's active Git hooks or those in another
  `.git/hooks` folder, a `.env` file, or a credential path;
- read a credential path the profile denies, a `.env` file or the old analyzer log;
- change Agent Guard's files, OpenCode's configuration, `~/.cc-safety-net`,
  `~/Library/LaunchAgents`, a shell startup file or its link target, or
  OpenCode's package stores, `bin` folder or model catalog;
- change Pi's guard files: the launchers, profile, preamble, recorded wrappers
  and `pi-sandbox-guard-extension` in `~/.local/bin`, the extension folder or
  `executables.conf`;
- run `open`, `osascript`, `osacompile`, `codesign`, `diskutil`, `launchctl` or
  `sudo`, or start a program through Launch Services or launchd;
- start Pi or OMP without Seatbelt through a launcher installed by Agent Guard,
  including one reached through a recorded wrapper.

Report the boundary failures listed above through the advisory form.
Direct starts of the real Pi and OMP executables run outside Guard's profile by design.

Everything else is a bug and goes to a public issue (see
[CONTRIBUTING.md](CONTRIBUTING.md)): a refusal by the plugin, cc-safety-net or
Pi's checker that should not happen, a destructive command cc-safety-net
misses while Seatbelt still holds, an install, update, migration or
uninstall failure, and the limitations above. When unsure, use the advisory form.

## Cloud logins

OpenCode sessions cannot read or write `~/.aws`, `~/.config/gcloud` or `~/.azure`
by default. `agent-guard cloud-login <aws|gcloud|azure> on` turns one of them on
for every later OpenCode launch (`off` turns it back off; `agent-guard cloud-login`
lists the three). Only OpenCode reads the setting. Grok blocks all three whatever it says. Pi and OMP
do not read it either, and their profile treats the folders differently:

- `~/.config/gcloud`: reads and writes are denied.
- `~/.aws`: writes are denied. Reads are denied only for `~/.aws/config` and
  `~/.aws/credentials`, so the AWS SSO token cache and the rest of the folder
  stay readable.
- `~/.azure`: reads are not denied, so Azure's token cache and profile are
  readable. No rule names it for writes; they fail because the profile grants
  writes only to the places it lists, and none covers `~/.azure`.

Reads of `~/.pypirc` and `~/.password-store` are not denied either.

For OpenCode, `AGENT_GUARD_AWS_AUTH=allow` still turns AWS on for a single launch.

A login that is on makes the folder readable and write-protects its
configuration. Only the token caches and logs the tool must write become
writable: `sso/cache`, `login/cache` and `cli/cache` for AWS; `logs` and the
token databases for Google Cloud; the MSAL token cache, its lock file, the
command, log and telemetry folders and a few index files for Azure. Azure's MSAL HTTP
cache is loaded with pickle, so it stays write-locked and an Azure login turns it off in
the session with `AZURE_CORE_USE_MSAL_HTTP_CACHE=false`. The
socket-connection denial under `~/.aws` is also removed for AWS. The folders'
directory entries and ancestors stay fixed, and a redirected cache folder
refuses the launch. Explicit Guard List restrictions still win.

A session with a login on can use those credentials with all their
permissions, not only inference permissions. Google Cloud's `credentials.db`
must stay writable because gcloud changes its permissions each time it opens
it, so a session can also rewrite the stored credential definitions, including an
executable-sourced one that runs later outside the guard when
`GOOGLE_EXTERNAL_ACCOUNT_ALLOW_EXECUTABLES=1` is set. Leave the Google Cloud login off if you
use executable credential sources. Files
granted by name are not pinned against a replacement link, so a link a session
plants at one of those names is followed the next time the tool runs outside
the guard. The default is off. See
[Cloud logins](docs/USAGE.md#cloud-logins).

## Peer CLI execution

Pi adoption difference 10 adds peer runtime grants and session-only launch wrappers.

Peer launch wrappers disable incompatible inner sandboxes only when an enclosing
sandbox is detected. They preserve native approval policies and hooks. They do
not install global wrappers or change global CLI settings. The parent command
checker does not inspect the peer's later tool calls; the parent OS sandbox
continues to confine every local child process.
Explicit Codex remote execution and OpenCode server attachment are refused;
the guard cannot confine a server started outside the session.
This refusal applies to peer wrappers. The main OpenCode launcher permits an
operator-selected attachment and reports that the server has its own permissions.
An unguarded server with the Guard plugin refuses unsafe tools unless bypass is
explicitly enabled; a server without the plugin has no such refusal.

Peer wrappers do not mediate IPC with processes started outside the session.
Claude Code runs background sessions (`--bg`, agent view) under a supervisor
that may already be running outside Agent Guard; a session it starts would run
outside the parent profile. In Claude Code 2.1.309 the client creates the
session's job folder under its configuration folder (`~/.claude/jobs`, or
`jobs` under `CLAUDE_CONFIG_DIR`) before dispatch. When that folder is outside
the write grants, as `~/.claude/jobs` is, a guarded `claude --bg` fails with
EPERM, including when an unguarded supervisor is running. The same version
contains a flag-gated storage path (`tengu_hover_rest`) in which the client
does not create the folder; its backend is empty in 2.1.309, and a version that
enables it removes this barrier. Whether a request sent directly to the
supervisor's control socket under `/private/tmp/cc-daemon-<uid>/` is refused is
not established.

Peer runtime grants are shared by every process in the session, including the
outer agent. They cover runtime subdirectories and selected files, not whole
peer configuration directories. Peer configuration, credential files and CLI
installations receive no new write grants, with one exception: Claude's mixed
`~/.claude.json`, its lock folder `~/.claude.json.lock` and the temporary
`~/.claude.json.tmp.<pid>.<hex>` it renames over the file, in the home folder
only, so that Claude can save its state while another tool or a peer runs it. That
file also holds user-scoped MCP server definitions, project trust answers and
allowed tools, so a guarded session that runs Claude can change them, and the
change takes effect at Claude's next start. Some granted runtime folders hold memory for later sessions:
Claude Code loads a project's auto-memory from `~/.claude/projects`, and Grok
keeps its memory in `~/.grok/memory` and `~/.grok/memory-v2`. The grants cover
every project, so a session confined to one project can write memory that a
later unguarded Claude Code session loads for another project, and can change
Grok's memory. This risk is accepted. The added OpenCode data/state grants under Pi
and OMP carry the existing `auth.json` remote-configuration limitation described
above.

OpenCode and Pi have different read policies. Disabling a peer's inner sandbox
leaves the parent's read policy in force; it does not reproduce the peer's
native sandbox read restrictions. Native permissions and hooks still apply.

Cursor returned responses and executed a shell tool under both parent policies,
but its macOS keychain credential-save operation warned inside the sandbox.
The same outside-guard qualification had no warning. Existing authentication
worked; credential-refresh qualification remains incomplete. No keychain write
grant was added.
