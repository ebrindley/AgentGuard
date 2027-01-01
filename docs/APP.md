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
4. Set Up. The app runs the bundled installer, then saves every cloud-login choice
   (on and off, each time, so a retry matches the switches as they are) and the
   extra DENY entries through `agent-guard`. It remembers the projects folder in
   the app's preferences. A failure shows inline, with the installer's output under
   "Show Details".

Every other open shows a small splash with four rows: Agent Guard updates, finding
OpenCode, OpenCode updates, opening OpenCode. The splash closes when OpenCode is
open. The app then stays in the menu bar ("OpenCode is protected") with Access…,
Settings…, Check for Updates and Quit Agent Guard. When OpenCode quits and no
window is open, the app quits. Quitting Agent Guard while OpenCode is open asks
first and quits OpenCode too, because OpenCode's output goes through a pipe the
app holds. Quitting, or closing the splash before OpenCode opens, sends the
launcher SIGTERM and waits up to 15 seconds for it to stop OpenCode and its
server before SIGKILL. Quitting while the installer runs asks first, with "Keep
Installing" as the default; "Quit Anyway" stops the installer partway, and its
next run finishes or undoes the change. The setup window and the splash cannot be
closed until it ends. Agent Guard stops only the OpenCode its own launcher
started. An OpenCode that was already open, or that you opened yourself meanwhile,
is left alone, and quitting Agent Guard does not close it.

OpenCode counts as open on evidence, never on a timeout. After the launcher's
`opening` stage, a Desktop launch is open once a process of the OpenCode app
(`ai.opencode.desktop`) exists that was not running before the launch. The app
lists those PIDs before it starts the launcher, because the engine starts the
OpenCode binary directly, outside Launch Services, so the app's launch date is
not available. A PID that was listed before is not counted unless its process
start time is after the launch began. The processes the app may stop are the new
ones that are its launcher's own process, which OpenCode 1 Desktop replaces, or
that descend from it through the parent chain (one seen to
descend is remembered by PID and start time, for after the launcher exits). A
shared session proves nothing. Without such a process after 60 seconds the splash says "OpenCode is
still starting" with the launcher's last output under "Show Details" and keeps
waiting; it never says protected. A launcher that exits with a non-zero status
after OpenCode opened, and that the app did not ask to stop, is shown as an error
with its output. The app keeps the launcher's last 200 lines and its last
`agent-guard-error` line only. Output waiting to be read is capped at 500 plain
lines (more are dropped as they arrive) and 1,000 protocol lines (the oldest stage
lines go first; the latest error and the `opening` stage are always kept).

- An engine that cannot answer `status --json` (installed by the AppleScript
  applet), or has no version, is a legacy install. The splash shows "Updating Agent
  Guard" and runs the bundled installer (`--archive … --gui --native-app`, no
  `--projects`) before anything else. The app never starts a legacy launcher. A
  `status` that is busy or times out is shown as an error to try again.
- OpenCode already open and started by the app: the app brings it to the front.
- OpenCode open but not started by the app: the splash offers "Quit and Reopen
  Protected". There is no way to continue unprotected.
- OpenCode not installed: the splash links to https://opencode.ai/download.
- Folders dropped on the Dock icon open OpenCode with those folders as
  `--project PATH` arguments, as the applet did. Folders dropped while the splash
  checks for updates or asks for a project join that launch.
- The app is installed in `/Applications/Agent Guard.app` when the account can
  write `/Applications` (an administrator can), else in
  `~/Applications/Agent Guard.app`, so that it can always replace itself when it
  updates. Run from anywhere else (a disk image, App Translocation, Downloads),
  it offers to copy itself there and reopen. A release build offers Move or Quit,
  because a copy outside those folders cannot update itself; a development build
  may also run where it is. It copies, so a read-only source works; it removes the
  quarantine flag from the copy and requires the copy to pass
  `codesign --verify --strict` before it replaces anything. If a copy is already
  there, the app compares versions and signing first: it never replaces a newer
  version, and never replaces a Developer ID-signed app with an ad hoc one. It
  offers to open the installed one instead. The swap keeps the old bundle under a
  backup name and puts it back, and checks that it is back, if anything fails. A
  symbolic link at the destination, dangling or not, counts as present: it is never
  replaced or deleted. After the copy, the copy it came from goes to the Trash
  (for a translocated app, the original it was opened from); on a disk image the
  app asks you to eject the image instead.
- One copy stays. Each time a release build opens from one of the two folders it
  looks in the other. A newer copy signed by the same team opens instead (a tie
  goes to the folder a new copy would go to), and that copy then moves the other to
  the Trash: an older copy, the AppleScript applet, a development build, anything
  with the app's bundle ID. A link is left alone. What cannot be moved to the Trash,
  such as a copy in `/Applications` on an account that cannot write it, is named in
  an alert so you can remove it.

Access lists `agent-guard list --json`: one row per entry with a Can change /
Read only / Blocked menu, a remove button, and warnings for entries the engine
reports as refused, missing or overridden by a DENY entry. "+" and drag and drop
from Finder add files and folders. If several rows share a path, the line uses
`..`, or the row has changed on disk, Access leaves the list alone. Edit that
line in `~/Agent Guard/Guard List.txt` directly. The Projects choice works on the projects
folder Setup added (remembered in preferences; with none remembered, the one ALLOW
entry the list has, else the app asks). "Only the project I open" runs
`list remove <projects folder>` then `list project on`. "Everything in my projects
folder" runs `list add allow <projects folder>` then `list project off`. The
selection shown comes from the list's `project` flag and whether the projects
folder is under ALLOW (both on counts as everything; neither on selects nothing).
`list remove` removes a path from every section, so Access reads `list --json`
first and runs it only on a folder that is under ALLOW alone. If the folder is also
listed under DENY or READ ONLY, it leaves the entries alone, turns `@project` on,
and says the folder is still allowed because it is listed in another section.
"Everything" never uses `list add` on a folder listed only under DENY or READ ONLY,
because that would move it. With the projects folder unknown, "Only the project I
open" still turns `@project` on and asks for the folder in a note. Changing the
projects folder moves its grant: in Everything the old folder leaves ALLOW and the
new one joins it; in Only the project I open neither is left under ALLOW.
OpenCode Desktop also remembers the folders you opened before
(`agent-guard app-projects`). Whether those are writable follows the actual
`@project` flag in the list, not the selected mode: with `@project` on they are
writable, whatever else is listed; with it off they are not. The window says which
applies now. If granting a new projects folder is refused (it is listed under DENY
or READ ONLY), the old grant and the remembered folder stay, and the refusal is
shown.
If the latest reload failed, a banner says the list may be out of date, even while
the last list is shown. The window reloads when the Guard List changes on disk.
Changes apply the next time OpenCode opens; while OpenCode is open, "Quit and
Reopen OpenCode" does that.

Settings has "Install updates automatically" (default on), "Notify me when
something is blocked" (default on) and a Health check that runs
`agent-guard doctor --json`. The first setting is the engine's
`agent-guard update-check on|off`, which also gates OpenCode Desktop updates:
changing it runs that command, and each launch reads the engine's value back, so
a change made in Terminal shows in the app and is not overridden.

While OpenCode runs, the app watches `~/.cc-safety-net/logs/agent-guard-events.json`
and posts "Agent Guard blocked something" with an "Open Access" action for new
`path-denied`, `path-protected`, `path-not-writable` and `command-denied` events,
at most one a minute. Sessions can write that file, so it is untrusted: the app
reads it without following links, ignores anything over 256 KiB, malformed or
stamped more than 60 seconds ahead of the clock, and only compares event codes and
times. The newest time it has seen never passes the clock, so a forged future
record cannot hide later events.

## Engine interface

The app uses these engine commands and nothing else: `agent-guard list`
(`add`, `remove`, `project`), `status`, `update` (`--check`, `--no-prompt`),
`update-check`, `cloud-login`, `doctor`, the bundled `detect.zsh`, the bundled
`install.sh --archive … --gui --native-app [--projects DIR]`, and the launcher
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
  HTTPS. The download stops as soon as it passes 200 MB (checked as the bytes
  arrive) and the volume must have room for it and its expansion. Before anything
  is extracted, `zipinfo -t` reads the ZIP's central directory and the update is
  refused past 600 MB uncompressed or 20,000 entries; `ditto` then expands it into
  a scratch folder that is watched against the same caps, in case the directory
  understates the contents. Both tools run with an empty environment apart from
  `PATH` and `LC_ALL`, so `ZIPINFO` and `ZIPINFOOPT` cannot change them. It then checks, in order: the SHA-256 matches; the archive holds
  `Agent Guard.app`; the app's bundle ID is `io.github.ebrindley.agentguard` and
  its version is the release's and newer than the running one (so an older signed
  release cannot be replayed); and its code signature, checked with `SecStaticCode`
  in strict mode, satisfies
  `anchor apple generic and identifier "io.github.ebrindley.agentguard" and certificate leaf[subject.OU] = "<team id>"`.
  Only then does it swap the bundle (the old one kept under a backup name, the
  signature checked again at the final path, the old one put back and confirmed if
  anything fails) and relaunch. Any failure leaves the running app alone and the
  launch continues.
- Development build (`AGTeamIdentifier` empty): the app runs `agent-guard update
  --no-prompt`, which updates the engine only.
- Automatic updates off: the splash shows the version with Update and Not Now.

The app update's checksum comes from the same release as the archive, so it detects
a damaged download, not a replaced release. Authenticity comes from the Developer
ID signature and the Team ID in the requirement. The Team ID is a fact the app is
built with, not something it reads from the network.

The engine archive inside the app is checked differently. `scripts/release.sh`
embeds the archive's SHA-256 in `install.sh`, and the bootstrap checks
`--archive` against that embedded digest, not against a `.sha256` file.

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
`AGTeamIdentifier`, the applet's privacy usage strings, three more for the Desktop,
Documents and Downloads folders, a folder document type for Dock drops)
and `Contents/Resources/engine/` (`install.sh`, `agent-guard-<V>.tar.gz`, its
checksum and `detect.zsh`), runs `scripts/compile-icon.zsh` when it exists, signs
with the hardened runtime and `profiles/opencode/assets/AgentGuard.entitlements`,
and runs `codesign --verify --strict`. The app is assembled in a scratch folder
and copied into `--out` only after it is signed and verified. An existing app there is
renamed aside, the new one moved in, and the old one deleted last; if the move
fails the old one goes back. A backup left by an interrupted run is restored first
if it left no app at `--out`, and is deleted only after the new app is published. `install.sh` and the archive come from one `release.sh` run
and must not be changed afterwards: `install.sh` embeds the archive's digest.

Tests: `cd app && swift test`. The package has a library, `AgentGuardCore` (engine
client, parsers, event file, updater checks), with all the unit tests, and the
SwiftUI target `AgentGuard`. The Command Line Tools' SDK declares SwiftUI's
`@State` as a macro whose plugin ships only with Xcode, so the app keeps view state
in `@Observable` models. The first `swift test` after editing test files can fail
with "plugin for module TestingMacros not found"; run it again.
