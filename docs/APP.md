# Agent Guard app

`Agent Guard.app` is the native macOS app that sets Agent Guard up, opens
OpenCode Desktop inside the guard, and edits the Guard List. It holds no policy:
the zsh engine decides everything, and the app only runs the engine's commands and
shows their JSON. It replaces the AppleScript applet.

## What it does

First run (the engine is not installed). One window, four steps:

1. Welcome.
2. Projects folder. The bundled detector lists up to three folders with
   repository counts and preselects the suggested one. "Choose another folder…"
   opens a file chooser; with no candidates the app offers to create `~/Developer`.
3. Blocked. The built-in credential paths and `.env` files show as locked rows.
   `~/.pypirc` and `~/.password-store` show when they exist. Each cloud login found
   (AWS, Google Cloud, Azure) has a switch, on when OpenCode's configuration uses
   it, with the reason underneath. "Add more…" blocks extra files or folders.
4. Set Up. The app runs the bundled installer, then saves the cloud-login choices
   and extra DENY entries through `agent-guard`. A failure shows inline, with the
   installer's output under "Show Details".

Every other open shows a small splash with four rows: Agent Guard updates, finding
OpenCode, OpenCode updates, opening OpenCode. The splash closes when OpenCode is
open. The app then stays in the menu bar ("OpenCode is protected") with Access…,
Settings…, Check for Updates and Quit Agent Guard. When OpenCode quits and no
window is open, the app quits. Quitting Agent Guard while OpenCode is open asks
first and quits OpenCode too, because OpenCode's output goes through a pipe the
app holds.

- OpenCode already open and started by the app: the app brings it to the front.
- OpenCode open but not started by the app: the splash offers "Quit and Reopen
  Protected". There is no way to continue unprotected.
- OpenCode not installed: the splash links to https://opencode.ai/download.
- Folders dropped on the Dock icon open OpenCode with those folders as
  `--project PATH` arguments, as the applet did.
- Run from anywhere but `~/Applications/Agent Guard.app` (a disk image, App
  Translocation, Downloads), the app offers to copy itself there and reopen. It
  copies, so a read-only source works; it removes the quarantine flag from the copy
  and requires the copy to pass `codesign --verify --strict` before it replaces
  anything.

Access lists `agent-guard list --json`: one row per entry with a Can change /
Read only / Blocked menu, a remove button, and warnings for entries the engine
reports as refused, missing or overridden by a DENY entry. "+" and drag and drop
from Finder add files and folders. The Projects choice maps "Everything in my
projects folder" to `list project off` and "Only the project I open" to
`list project on`. The window reloads when the Guard List changes on disk. Changes
apply the next time OpenCode opens; while OpenCode is open, "Quit and Reopen
OpenCode" does that.

Settings has "Install updates automatically" (default on), "Notify me when
something is blocked" (default on) and a Health check that runs
`agent-guard doctor --json`. The first setting is also passed to the engine with
`agent-guard update-check on|off`, which gates OpenCode Desktop updates.

While OpenCode runs, the app watches `~/.cc-safety-net/logs/agent-guard-events.json`
and posts "Agent Guard blocked something" with an "Open Access" action for new
`path-denied`, `path-protected`, `path-not-writable` and `command-denied` events,
at most one a minute. Sessions can write that file, so it is untrusted: the app
reads it without following links, ignores anything over 256 KiB, malformed or
with a future timestamp, and only compares event codes and times.

## Engine interface

The app uses these engine commands and nothing else: `agent-guard list`
(`add`, `remove`, `project`), `status`, `update` (`--check`, `--no-prompt`),
`update-check`, `cloud-login`, `doctor`, the bundled `detect.zsh`, the bundled
`install.sh --archive … --gui --native-app --projects DIR`, and the launcher
`opencode-gui [--project PATH]…` with `AGENT_GUARD_APP=1`
(and `AGENT_GUARD_APP_AUTO_UPDATE=1` when automatic updates are on). The app
starts the launcher as its own child process, so it stays the responsible process
for OpenCode's privacy prompts. It reads the launcher's `agent-guard-stage:` and
`agent-guard-error: <code>: <message>` lines; the codes it acts on are
`opencode-running`, `opencode-missing`, `update-failed` and `project-off`.

## Updates and trust

The Agent Guard update check is GitHub's `releases/latest` redirect, read with a
two second timeout, the same lookup as `engine/updates.zsh`. A lookup that fails
changes nothing.

- If the engine bundled in the app is newer than the installed engine, the app
  runs the bundled installer first.
- Release build (Info.plist `AGTeamIdentifier` is a Team ID), automatic updates on,
  newer release: the app downloads `Agent-Guard-<V>.zip` and its `.sha256` over
  HTTPS and checks, in order: the SHA-256 matches; the archive holds
  `Agent Guard.app`; the app's bundle ID is `io.github.ebrindley.agentguard` and
  its version is the release's and newer than the running one (so an older signed
  release cannot be replayed); and its code signature, checked with `SecStaticCode`
  in strict mode, satisfies
  `anchor apple generic and identifier "io.github.ebrindley.agentguard" and certificate leaf[subject.OU] = "<team id>"`.
  Only then does it swap the bundle in one rename and relaunch. Any failure leaves
  the running app alone and the launch continues.
- Development build (`AGTeamIdentifier` empty): the app runs `agent-guard update
  --no-prompt`, which updates the engine only.
- Automatic updates off: the splash shows the version with Update and Not Now.

The checksum comes from the same release as the archive, so it detects a damaged
download, not a replaced release. Authenticity comes from the Developer ID
signature and the Team ID in the requirement. The Team ID is a fact the app is
built with, not something it reads from the network.

## Build

Needs only the Command Line Tools and macOS 15 or later.

```sh
scripts/build-app.zsh --dev --out /tmp/agent-guard-app
scripts/build-app.zsh --version 2026.12.5 --team-id ABCDE12345 --out dist
```

`--dev` builds version 0.0.0 from a dirty tree with an empty Team ID. A release
build needs a clean checkout; `--identity NAME` signs with that identity instead
of ad hoc. The script runs `scripts/release.sh` for the engine payload, builds the
Swift package in `app/` (universal when the toolchain can), assembles
`Contents/MacOS/AgentGuard`, the Info.plist (bundle ID, version, `AGNativeApp`,
`AGTeamIdentifier`, the applet's privacy usage strings, a folder document type for
Dock drops) and `Contents/Resources/engine/` (`install.sh`,
`agent-guard-<V>.tar.gz`, its checksum and `detect.zsh`), runs
`scripts/compile-icon.zsh` when it exists, signs with the hardened runtime and
`profiles/opencode/assets/AgentGuard.entitlements`, and ends with
`codesign --verify --strict`. Do not change `install.sh` or the archive after
`release.sh` writes them: the bootstrap embeds the archive's hash.

Tests: `cd app && swift test`. The package has a library, `AgentGuardCore` (engine
client, parsers, event file, updater checks), with all the unit tests, and the
SwiftUI target `AgentGuard`. The Command Line Tools' SDK declares SwiftUI's
`@State` as a macro whose plugin ships only with Xcode, so the app keeps view state
in `@Observable` models. The first `swift test` after editing test files can fail
with "plugin for module TestingMacros not found"; run it again.
