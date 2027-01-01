# Agent Guard

Agent Guard limits where coding agents can write on macOS using the operating
system sandbox (Seatbelt). The sandbox covers the agent and its child processes;
plugins and command analyzers provide additional checks.

The [latest stable release](https://github.com/ebrindley/AgentGuard/releases/latest)
supports OpenCode, Pi, Oh My Pi (OMP) and Grok CLI. Agent Guard replaces OpenCode
Guard and pi-sandbox-guard. Pi and OMP use a separate project-based policy; see
[Grok](docs/USAGE.md#grok) for Grok.

OpenCode 1 and 2 CLI and desktop use shared Guard checks.
V2 uses a different plugin
API and server lifecycle; see [OpenCode versions](docs/USAGE.md#opencode-versions).

## Supported agents and protection

| Agent | Write access | Read restrictions | Guard List |
|---|---|---|---|
| OpenCode | ALLOW folders, ordinary global configuration and skills, and runtime/cache/temp locations | Fixed credential-path and `.env` denies, plus DENY entries | Applies |
| Pi / OMP | Launched project and permitted runtime/cache/temp locations | Fixed credential-path and `.env` denies | Does not apply |
| Grok | ALLOW folders, `~/.grok` apart from its settings, hooks and executables, and cache/temp locations | Fixed credential-path and `.env` denies, plus DENY entries | Applies |

Guard files remain write-protected. OpenCode can maintain its ordinary
configuration, plugins, MCPs, skills and dependencies under the sandbox.
Pi/OMP retain their separate
configuration restrictions; see [the security policy](SECURITY.md). Network access is unrestricted. Files
inside permitted write locations can still be changed or deleted; keep backups
and review changes before running them outside the guard. Reads outside the
applicable denies remain broad. The operating system sandbox is the enforcement
boundary; plugins and analyzers cannot replace it. OpenCode, Pi and OMP check
shell commands with cc-safety-net. Ordinary Grok sessions run without a checker.
Grok 1.0.97 local agent stdio has handled the shell hook in a native session.
The launcher warns because Grok does not report whether each session loaded it.

## Install and first run

Requires macOS 15 or later and an installed agent. For OpenCode, install the
CLI or desktop app. A Node-based Pi installation also requires Node on PATH
outside folders the session can write, such as a Homebrew installation. The OpenCode guard is
installed on every Mac; the installer adds Pi's guard when it detects Pi
or OMP. An OMP executable stored directly at `~/.local/bin/omp` must be moved
first; see [requirements](docs/OPERATIONS.md#requirements).

### OpenCode Desktop: the Agent Guard app

Download `Agent-Guard-<version>.dmg` from the
[latest release](https://github.com/ebrindley/AgentGuard/releases/latest), open
it, then drag Agent Guard to Applications, or just open it: it moves itself to
`/Applications` (or `~/Applications` on an account that cannot write
`/Applications`) and removes the older `Agent Guard.app` that the Terminal
installer created. It then sets up the guard or updates it, and opens OpenCode
inside it. Eject the disk image afterwards. The app is signed with a Developer ID, notarized by Apple, and updates
itself from GitHub Releases; see [the app](docs/APP.md).

### Terminal

The app runs the same installer, so it also guards the CLIs. Use the Terminal
installer on a Mac without OpenCode Desktop, or to install without the app. Run installation from Terminal outside any agent session or sandbox. A Mac with
OpenCode Guard or pi-sandbox-guard needs
[release 2026.12.23 first](docs/OPERATIONS.md#moving-from-opencode-guard-or-pi-sandbox-guard).
Choose an existing projects folder when prompted; OpenCode will be able to change its contents.

```sh
/bin/zsh -c "$(/usr/bin/curl -fsSL https://github.com/ebrindley/AgentGuard/releases/latest/download/install.sh)"
```

This command executes downloaded bootstrap code. The bootstrap checks the
archive's SHA-256 checksum before installation; the checksum detects corruption,
not publisher authenticity. See [installation](docs/OPERATIONS.md#installation)
for options and rollback.

Open a new terminal, check the installation, then start OpenCode in your project:

```sh
agent-guard doctor
cd ~/Projects/your-project
opencode
```

For Pi or OMP, run `pi` or `omp` from the project instead. Their launcher
prints `OS sandbox ON`. For OpenCode's desktop app, open Agent Guard from
Applications. Its `agent_guard_status` tool reports the
guard's active release.

Read `doctor`'s warnings and skips: it is an installation check, not a full
security audit. The check can use OpenCode 2's bundled desktop CLI and probes it
separately when it differs from the terminal CLI. A CLI probe does not attest
the live desktop service. See [diagnostic coverage](docs/OPERATIONS.md#diagnostic-coverage).

## Configure OpenCode

Edit `~/Agent Guard/Guard List.txt` outside the guard, then save and restart
OpenCode. For example:

```text
ALLOW
~/Projects

READ ONLY
~/Projects/reference

DENY
~/Private
```

ALLOW permits creating, changing and deleting files. READ ONLY removes write
permission, including within ALLOW. DENY blocks reads and writes and wins
overlaps; otherwise the most specific entry wins. READ ONLY is not a read
allowlist: unlisted readable files remain readable.

ALLOW folders must exist; missing ALLOW entries are skipped. Missing READ ONLY
entries still apply. Check
`~/Agent Guard/last-launch-opencode.log` for applied, skipped or refused rules.
Allowing `~/Projects` grants access to every project there. Pi/OMP ignore this
list and select their project from the launch context. See
[configuration and agent usage](docs/USAGE.md) for path rules, credentials,
bindings, custom wrappers and nested launches.

## Maintenance outside the guard

OpenCode can maintain configured plugin dependencies, downloaded tools and model
catalogs inside its writable cache. Pi/OMP packages and protected settings
still need outside maintenance. These commands run with your account's full
authority. Follow the [maintenance procedures](docs/OPERATIONS.md#maintenance-outside-the-guard),
including the cache checks before installing code. Run `agent-guard doctor`
after agent updates. An npm update can replace the compatibility launcher
that custom Pi wrappers use. See
[Pi launcher recovery](docs/OPERATIONS.md#running-pi-or-omp-without-the-guard).
Update the OpenCode CLI with `opencode upgrade` from Terminal
([how](docs/USAGE.md#update-the-opencode-cli)).

## Commands and help

Run these commands from Terminal outside an agent session:

| Command | Purpose |
|---|---|
| `agent-guard doctor` | Check installed components; note warnings and skips |
| `agent-guard diagnose [--json]` | Collect sanitized installation and cached failure observations without launching an agent or writing files |
| `agent-guard version` | Show the installed release and recorded file changes |
| `agent-guard update` | Install the latest stable release |
| `agent-guard update --check` | Check for a newer stable release without installing |
| `agent-guard update-check [on\|off]` | Show or change startup update checks |
| `agent-guard cloud-login [aws\|gcloud\|azure on\|off]` | Show or change which cloud CLI sign-ins OpenCode sessions can use |
| `agent-guard app-projects [remove PATH]` | List or forget the folders `@project` grants OpenCode Desktop |
| `agent-guard list [add allow\|readonly\|deny PATH\|remove PATH\|project on\|off] [--json]` | Show or edit the Guard List |
| `agent-guard uninstall` | Remove the guard; retain `~/Agent Guard` |

`update` follows stable releases and leaves a newer installed version unchanged.
See [release channels](docs/OPERATIONS.md#release-channels) for tagged installs.

Agent launches check GitHub once for a newer stable release by default. When one
is available, interactive launches offer to update before starting. Accepting
runs the updater, reports “Agent Guard updated to <version>.” and restarts the
launcher with the same project and arguments. Declining or an unavailable update
check continues normally. A terminal launch of an OpenCode session also offers
a newer OpenCode 2 release for installations the offer covers
([details](docs/USAGE.md#update-the-opencode-cli)), and opening OpenCode through
Agent Guard.app offers a newer desktop app the same way
([details](docs/USAGE.md#update-offer-for-the-desktop-app)). Use
`agent-guard update-check off` to disable these startup checks; noninteractive
launches never prompt or upgrade.

The `--approval-preference auto|host` records your intended
OpenCode approval mode; it does not enable it. For automatic approval, use
`opencode --auto`, `opencode run --auto …`, or the desktop's Auto-accept
permissions action (`Cmd+Shift+A`). Explicit OpenCode denies, Guard checks and
Seatbelt remain. Agent capability restrictions are separate from approval mode.

For an interrupted installation, rerun its installer from Terminal. See
[recovery](docs/OPERATIONS.md#recovery-after-a-failed-or-interrupted-install)
before changing installation records; do not delete the transaction directory.
`doctor` does not perform recovery. Exact command behavior and retained files
are documented in [operations](docs/OPERATIONS.md#commands).

## Further information

- [User guide](docs/USAGE.md): configuration and agent-specific usage.
- [Operations](docs/OPERATIONS.md): installation, diagnostics and recovery.
- [App](docs/APP.md): the native app, its update checks and how to build it.
- [Development](docs/DEVELOPMENT.md): tests and release building.
- [Security policy](SECURITY.md): full boundaries, limitations and private reporting.
- [Threat model](docs/THREAT-MODEL.md): trust assumptions and the damage classes the guard addresses.
- [Design](docs/DESIGN.md): architecture and planned changes.
- [OpenCode integration proposals (October 2026)](docs/OPENCODE-INTEGRATION.md): upstream contract proposals, not current behavior.

Issues are welcome; external pull requests are not accepted. See
[CONTRIBUTING.md](CONTRIBUTING.md) for bug reports. Report vulnerabilities
privately through the [security advisory form](https://github.com/ebrindley/AgentGuard/security/advisories/new).

MIT; see [LICENSE](LICENSE). Bundled code retains its
[upstream licenses and notices](docs/DEVELOPMENT.md#license).
