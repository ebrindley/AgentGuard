# Using Agent Guard

This guide covers OpenCode, Pi, OMP and Grok as the current source supports them.
The copy at a release's tag describes that release.
See [release channels](OPERATIONS.md#release-channels) for installation.

## Start OpenCode

Open a new terminal after installation so it receives Agent Guard's PATH entry.
Choose a project folder permitted by the Guard List, then run:

```sh
cd ~/Projects/your-project
opencode
```

The installer adds terminal activation to `~/.zprofile` and `~/.zshrc`.
With an exported `ZDOTDIR` pointing elsewhere, add this line to that folder's
`.zprofile` and `.zshrc` yourself, then open a new terminal:

```sh
export PATH="$HOME/Library/Application Support/AgentGuard/bin:$PATH"
```

Installation and `agent-guard doctor` warn when their environment contains a
nondefault `ZDOTDIR`; they do not edit those startup files. An unexported shell
variable is not visible to them. Uninstall does not remove manually added lines.

The opencode.ai installer appends `export PATH=$HOME/.opencode/bin:$PATH` to
`~/.zshrc`, after Agent Guard's block, unless you run it with
`--no-modify-path`; a new terminal then starts that `opencode` without the
guard. `agent-guard doctor` fails and names the `opencode` it found, and
`agent-guard update` moves Agent Guard's block back to the end of the file
([details](OPERATIONS.md#commands)). Editors and other tools that pick an
executable without a shell should be given the absolute path of the shim,
`~/Library/Application Support/AgentGuard/bin/opencode`, with `~` expanded to
your home folder.

For the desktop app, open Agent Guard (in `/Applications` or `~/Applications`)
instead of `OpenCode.app`. Whether the app is the native app or the older
AppleScript applet, `opencode-gui` is what it runs. The native app sets
`AGENT_GUARD_APP=1` (and `AGENT_GUARD_APP_AUTO_UPDATE=1` with automatic updates
on). Then the launcher shows no dialog, prints `agent-guard-stage: <id>` lines
on standard output (`opencode-found`, `opencode-update-check`,
`opencode-update-install` when it starts on an update, `opencode-update-skipped`
when that update cannot be downloaded, `opening`), and ends a failure with
`agent-guard-error: <code>: <message>` as the last line on standard error, with
the code `opencode-running`, `opencode-missing`, `update-failed`, `project-off`
or `other`. The installer prints its own stages (`prepare`, `assemble`,
`selftest`, `switch`, `verify`, `finish`) the same way, and never rebuilds the
native app. To install from a downloaded archive, run the release's `install.sh
--archive agent-guard-<version>.tar.gz`; it refuses an archive of another
version or one that does not match the SHA-256 built into that `install.sh`, and
needs no `.sha256` file. The installer refuses to run when `~/Applications/Agent
Guard.app` is a link; remove the link first. Inside guarded OpenCode, the
`agent_guard_status` tool reports the loaded advisory plugin and its observed
guard release. Run `agent-guard doctor` from Terminal outside the guard;
[diagnostic coverage](OPERATIONS.md#diagnostic-coverage) explains what that
check verifies and what it skips.

The sandbox covers the agent and its child processes. Network access remains
unrestricted, and permitted project files can still be changed or deleted.
Review changes before executing them outside the guard.

## Status, update check and detection

These commands only read. Each takes
`--json`, which prints one compact JSON object on stdout; without it they print
a short summary. They are what the Agent Guard app reads.

```sh
agent-guard status [--json]
agent-guard update --check [--json]
agent-guard detect [--json]
```

`status` shows the installed version, tag and release, the installed harnesses,
whether startup update checks are on, the Guard List path, whether the Agent
Guard app is installed, where the OpenCode CLI and desktop app are with their
versions and whether the app is running, and the cloud logins (`aws`, `gcloud`
and `azure`, each `on` or `off`; off when `state/cloud-logins.json` is missing).
It makes no network request and never runs OpenCode, because the command may
sit in a folder a session can write. The CLI's version is read from files: the
app's `Info.plist` for the app's bundled CLI, the `package.json` above an npm
install's executable, or the version folder of a Homebrew `Cellar` path. It is
`null` for any other install, such as the opencode.ai installer's binary. The
`tag` is `null` when the stamp's tag is not a release tag, as in a checkout.

`update --check --json` prints `status` (`available`, `current` or `failed`),
the installed tag and the latest tag, which is `null` when the lookup failed or
the installed tag is not comparable (the installed tag is then `null` too when it
is not a release tag). A failed lookup still exits 0. Without
`--json` the output and exit status are unchanged.

`detect` lists what a first setup needs to know: the existing project folders
among `~/Developer`, `~/Projects`, `~/dev`, `~/code`, `~/src`, `~/repos`,
and `~/github` with the number of repositories one or two levels below each
(links are not followed, `node_modules` and the contents of hidden folders are
skipped, and the scan stops after 20,000 folders; `~/Documents/GitHub` is not
checked, because looking there prompts for access to Documents, but you can
choose it by hand), the folder with the most repositories, which
credential folders exist (the built-in list the guard keeps agents out of, plus
`~/.pypirc` and `~/.password-store`), and for `~/.aws`, `~/.config/gcloud` and
`~/.azure` whether the folder exists and whether OpenCode uses that provider.
OpenCode uses a provider when `opencode.json` or `opencode.jsonc` in
`~/.config/opencode` names `amazon-bedrock`, `google-vertex`,
`google-vertex-anthropic` or `azure` as a provider or in `model` or
`small_model`, or when `~/.local/share/opencode/auth.json` has that provider.
`detect` reads provider names only, never keys or other values. It reads at
most 1 MiB of a file, and a file that is not exactly one complete JSON document
(comments and trailing commas allowed) counts as not using the provider. It
looks for the CLI only in absolute `PATH` entries.

With `--json`, `status` and `detect` report a failure as
`{"ok":false,"error":"...","code":"..."}` on stdout and exit 1; a usage error
exits 2.

`engine/detect.zsh` also runs before any install, as
`/bin/zsh -f detect.zsh [--home DIR] --json`, with `$HOME` when `--home` is
absent. The installed `agent-guard detect` runs it with the account's home.

## OpenCode versions

Agent Guard targets OpenCode 1.18.33 and newer V1 releases,
plus OpenCode 2.0.32 and 2.1.1 CLI and desktop backends. The native V2
fixtures also pass with the OpenCode 2.1.4 CLI. Keep shared configuration in the V1 format
when both versions use it; V2 normalizes supported V1 settings in memory.
Native V2-only settings are not a configuration migration for V1.

Native compatibility fixtures exercise CLI tool policy and the desktop backend's
service lifecycle. They do not attest renderer behavior, first-launch onboarding,
or the desktop's stored approval mode. See [supported versions](../SECURITY.md#opencode)
for qualification limits.

| Interface | OpenCode 1 | OpenCode 2 |
|---|---|---|
| Terminal | Existing CLI runs under Seatbelt | Interactive and server-backed commands use `--standalone`; commands without that flag use a launcher-owned service |
| Desktop | App and its child backend run under Seatbelt | Guard starts the bundled CLI's service under Seatbelt, then starts the app and stops that service when the app exits |
| Plugin | V1 hooks and tool arguments | V2 hooks translate tool names and file arguments into the same Guard checks |
| Diagnostics | V1 server endpoints | V2 status RPC and plugin list; desktop bundled CLI checked separately when different |

Open the desktop through Agent Guard. If V2 already has a
shared service, close its clients and run `opencode service stop` outside the
guard before opening Agent Guard. The launcher neither adopts nor stops an
incumbent service. Quit the app, rather than only closing its window, to end its
owned service. Loss of that service closes the client; reopen Agent Guard to
start a fresh service. Restart to apply a changed Guard List.

OpenCode's service opt-out, `"disabled": true` in
`~/.config/opencode/service.json`, does not change the desktop: the app ignores
it and still uses the service Guard starts. With the opt-out on, server-backed
`mcp`, `plugin` and `debug` commands start their own private server, so Guard's
service goes unused for them, and `pair` is unavailable. `mcp add`, `plugin add`
and `plugin remove` edit local configuration without a server. Guard treats a
`service status` of `disabled`,
proposed upstream in anomalyco/opencode#53374, the same as `stopped`.

The terminal launcher uses the first native `opencode` on PATH, then its usual
fallback locations. If none exists, it can use the desktop's bundled
`Contents/Resources/opencode-cli`. The desktop always uses its own bundled V2
backend, so installing a V2 app does not select V2 for a terminal with V1 on PATH.

An explicit `--server` or V1 attachment selects a server with its own permissions;
client confinement does not establish server protection. Peer launch wrappers
refuse these attachments. V2 service start/restart and ACP login are maintenance
operations to run outside the guard; use `opencode serve` to start a foreground
guarded server. `doctor` uses a private probe, not the service attached to an
existing desktop window, and does not call a model.

### Update the OpenCode CLI

Run `opencode upgrade` from Terminal, outside any agent session. On OpenCode 2,
`opencode update` is the same command. To open an OpenCode 1 project named
`update` with `@project` enabled, use `opencode ./update` or its full path.
Also qualify V1 project names that are commands in OpenCode 2: `api`, `mini`,
`pair`, `reload` and `service`. For example, run `opencode ./api`.
An updater command is the first word after OpenCode's global options, so
`opencode --print-logs upgrade` counts and words after `--` do not.

The launcher prints `Updating OpenCode. The update runs without Agent Guard's
protection; your next session will be protected as usual.` and runs OpenCode's
own updater without Agent Guard's profile, with your arguments unchanged and
the environment you started with, not the one a session gets (for example, your
`NPM_CONFIG_USERCONFIG` and `SSH_AUTH_SOCK`, and your PATH without Agent
Guard's peer folder). It exits with the updater's status and starts no session.
The updater runs your package manager or OpenCode's installer with your
account's authority. The launcher does this only when its probe for an
enclosing sandbox succeeded; if the probe fails for another reason, the command
stays guarded and fails as it did before.

After the updater returns, whatever its status, the launcher asks a clean `zsh -l
-i` which `opencode` a new terminal window finds. OpenCode's own installer can
add `~/.opencode/bin` to the end of `.zshrc`, ahead of Agent Guard's PATH entry.
When another file is found, the launcher prints `agent-guard: new terminal
windows will start <path>, not Agent Guard's opencode, so OpenCode runs there
without protection. Run agent-guard update to fix it.` and still exits with the
updater's status. Run `agent-guard update`; it moves Agent Guard's entry back to
the end of the file. Nothing is printed when the lookup finds Agent Guard's
launcher or no `opencode`, or when `ZDOTDIR` points outside your home, which
`agent-guard doctor` reports separately.

`opencode upgrade --help` (or `-h`) stays guarded and shows OpenCode's help.

Inside an Agent Guard session, the nested `opencode` and the peer `opencode`
refuse the command with status 2: `Updates cannot run from an agent session.
Quit the session, then run opencode upgrade in Terminal. Agent Guard may also
offer the update at your next launch.` Inside another tool's sandbox the
launcher steps aside as above and runs the command under that sandbox. OpenCode's own automatic
update policy, and `/update` from inside a session, run under the guard and
cannot write the install location, so neither installs anything there.

When the OpenCode the launcher finds is the CLI bundled in OpenCode.app
(`Contents/Resources/opencode-cli`), it runs nothing and says that this
OpenCode is updated with the app, followed by the app's route
([Update offer for the desktop app](#update-offer-for-the-desktop-app)).

#### Update offer at launch

The terminal launcher also offers the update when you start a session. Before
`opencode` or `opencode <project>` starts, it asks OpenCode's update service for
the latest stable version. When that is newer than yours and has the same
major, it shows it after Agent Guard's own offer, if there is one, and asks
`Update now? [Y/n]`; an empty answer updates. The prompt adds `The update runs
without Agent Guard's protection.` because the updater is the same unconfined
run as `opencode upgrade`. After an accepted update the launcher reads the
new version again and starts the session on it. If the update fails, or the
new installation does not report the offered version, the launch stops with a
message that names the versions; run `opencode upgrade` from Terminal, then
start again. Declining, or a lookup that fails or takes longer than two
seconds, starts the session unchanged and asks again next launch.

In this release only OpenCode 2 gets the offer, installed by the opencode.ai
installer, as an npm global install that Volta and mise do not own, or by
Homebrew from the `opencode` or `opencode-v2` formula (a path under
`Cellar/opencode/` or `Cellar/opencode-v2/`). These are the installations that
OpenCode's own updater can update. Other installations, prereleases and other
majors do not get it; `opencode upgrade` still works for them, because it runs
OpenCode's own updater for whatever installed it. For a Homebrew installation
that updater runs `brew upgrade` on the formula; Agent Guard never runs `brew`
itself, and Homebrew is not needed for any other installation. Agent Guard sets
`HOMEBREW_AUTO_UPDATE_SECS=1` for the updater, so Homebrew refreshes its formula
list before it upgrades; with `HOMEBREW_NO_AUTO_UPDATE` set it does not, and an
upgrade from an old list installs nothing. Run `brew update` first in that
case. The `opencode`
formula in Homebrew's core can trail the `opencode-v2` formula in
`anomalyco/tap`, so its offer appears once Homebrew has the release.

| Your OpenCode CLI | Updated by |
|---|---|
| OpenCode 2, stable, installed by the opencode.ai installer, an npm global install, or the Homebrew `opencode` or `opencode-v2` formula | Agent Guard's offer when you run `opencode` in Terminal |
| Installed by Volta, mise, another Homebrew formula or another package manager, OpenCode 1, or a prerelease | `opencode upgrade` in Terminal, outside a session |
| The CLI inside OpenCode.app | The app; see the app's table below |

`agent-guard doctor` prints one `note` line for the CLI it runs, with its
version and path (the home folder shown as `~`) and the row that applies, with
the reason when Agent Guard offers nothing, for example `Agent Guard does not
offer updates because it was installed by Volta. To update, run opencode
upgrade in Terminal, outside a session.` It is information; it never fails
`doctor`.

Subcommands (`run`, `serve`, `auth` and the rest), help and
version requests, attached clients (`--attach`, `--server`) and nested launches
make no lookup, and the desktop app has its own offer, below. A launch without a
terminal prints the availability lines and installs nothing. `agent-guard
update-check off` turns off this offer, the desktop app's and Agent Guard's own.

#### Update offer for the desktop app

Inside the guard the desktop app's own updater cannot replace the app, so the
app never updates there. Agent Guard makes the offer instead. When you open
OpenCode through Agent Guard.app, after Agent Guard's own offer and before
OpenCode starts, the launcher asks OpenCode's update service for the latest
desktop version. When that is a stable version newer than yours with the same
major, a dialog shows the offered and installed versions and `The update runs
without Agent Guard's protection.`, with the buttons Later and Update. Later,
or a lookup that fails or takes longer than two seconds, opens the installed
app and asks again next time.

When the native Agent Guard app opens OpenCode, the launcher shows no dialog or
window of its own. It installs this update without asking when automatic updates
are on in the app, and skips it otherwise; the stored `update-check` preference
still turns the offer off.

Update runs outside the guard, with a progress window, and writes its output to
`~/Agent Guard/last-opencode-update.log`. Agent Guard downloads the macOS build
for the app's architecture from opencode.ai over HTTPS into a hidden folder
inside the folder that holds `OpenCode.app`. A connection that breaks is resumed
where it stopped, up to eight attempts in ten minutes, and the log has a line for
each break. It checks the download against the
SHA-256 the update service gave, unpacks it and checks the new app before it
replaces anything: the bundle ID and executable name match the installed app,
the version is the offered one, the signature satisfies the installed app's
designated requirement and comes from the same Team ID, and Gatekeeper accepts
it. It then swaps the new app in for the old one and removes the hidden folder.
OpenCode starts from the new app, under the guard. If any step fails, the
installed app is left as it was, the launch stops with a message that names the
log, and the log holds a one-line reason. Choose Later to open the installed
app meanwhile. The native app has no Later button, so there a download that
cannot be finished opens the installed app, says so in the launch window and is
tried again next time. A download that arrives and fails a check still stops the
launch; turn off automatic updates in the app to open OpenCode without it.

The offer covers an `OpenCode.app` at a stable version `N.N.N` that is a real
folder (not a link), in a folder you can write (`~/Applications`, or
`/Applications` when your account can write it), with a valid signature that has
a Team ID and an executable for one architecture, arm64 or x64. For any other
installation the launcher makes no lookup. Terminal launches never offer it, and
`agent-guard update-check off` turns it off. Homebrew's record of the cask keeps
the older version after Agent Guard replaces the app. That is the usual state
for this cask, which declares `auto_updates` and expects the app to replace
itself.

| Your OpenCode app | Updated by |
|---|---|
| Meets the conditions above | Agent Guard's offer when you open Agent Guard |
| In a folder this account cannot write, such as `/Applications`, or a link, a prerelease, a universal build or an app whose signature cannot be checked | Quit OpenCode, then install the download from opencode.ai |

Homebrew is not needed. The second row gains `or run brew upgrade --cask
opencode-desktop` only when Homebrew is installed on this Mac
(`/opt/homebrew/bin/brew` or `/usr/local/bin/brew`) and its `Caskroom` holds
`opencode-desktop`; Agent Guard reads those files and never runs `brew`. The
same route ends the message that stops a launch after an app update failed.
`agent-guard doctor` prints one `note` line for the app it finds, with its version, its path and the reason when
Agent Guard offers nothing, for example `Agent Guard does not offer updates
because its folder /Applications cannot be written by this account. To update,
quit OpenCode and install the download from opencode.ai.`

## OpenCode Desktop behavior

Observed with OpenCode Desktop 2.1.4 on macOS unless noted. Statements about
OpenCode's code come from reading its bundle, not from running it.

- Closing the last window does not quit OpenCode. It stays in the Dock; click
  its icon to get a window back, or quit with Cmd-Q. Opening Agent Guard while
  OpenCode is running shows "OpenCode is already open"; the launcher cannot tell
  whether that OpenCode is guarded, so the message covers both cases.
- OpenCode checks for updates at launch and every ten minutes. Inside the guard
  it cannot replace the app. On 2026-10-24, 2.1.1 staging 2.1.4 raised an
  administrator prompt; cancelling it was logged as `OSStatus error -60006`.
  Since 2026.10.25 the guard denies `com.apple.authd` to the desktop, so the
  in-app update now fails without a prompt. Agent Guard offers the update when
  you open the app (see [Update offer for the desktop
  app](#update-offer-for-the-desktop-app)). To update by hand, quit OpenCode,
  update it outside the guard, then reopen it through Agent Guard. If you
  installed the app with the Homebrew cask, run
  `brew upgrade --cask opencode-desktop`. The cask declares `auto_updates`, but
  Homebrew 7.0.10 also upgrades it with plain `brew upgrade` once the installed
  app is older than the tap's version (`Cask#outdated_version`), unless
  `HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS` is set. The other route is the
  download from opencode.ai.
- From OpenCode 2.6, links and sign-in pages open in your browser from
  OpenCode's own window, so connect providers and MCP servers as you would
  without Agent Guard. Before 2.6 its **Open browser** buttons do nothing. In
  versions 2.0 to 2.5 use the [commands Agent Guard adds](#browser-handoff). In
  version 1, or for a sign-in they do not cover, use `opencode auth login` or
  `/connect` in a guarded terminal to obtain the URL, then complete
  authorization in your browser. Device-code methods show a copyable code; the
  terminal also shows the verification URL. API-key methods need no browser
  handoff.
  Quit and reopen OpenCode through Agent Guard after connecting in another
  process if Desktop still shows the provider as disconnected. A local fixture
  checks callback, refresh and backend-restart behavior; live provider login
  and the desktop renderer are not attested by that fixture.
- Desktop loads provider variables and PATH from your interactive login shell
  under its sandbox before starting the managed backend. Shell startup cannot
  write outside the granted folders. Guard controls and filesystem selectors
  such as `HOME`, `XDG_*` and OpenCode configuration paths retain their launch
  values; changing them in shell startup does not change the generated profile.
  These imported variables are passed only to confined OpenCode processes.
  A failing shell, or one that takes longer than five seconds, leaves the
  inherited environment in place and reports a note. Shell startup receives
  no terminal input.

### Browser handoff

From OpenCode 2.6 the desktop window opens web and mail links itself, including
every sign-in page its **Connect** screens show. No Agent Guard command or plugin
is involved. The rest stays blocked: commands the agent runs, other programs the
window starts, and OpenCode's **Open in** and **Show in Finder** actions, which
run `/usr/bin/open`. Links in the window stay blocked too when `OpenCode.app`
does not have its developer's signature, or when the Guard List lets sessions
change it, for example with `~/Applications` under ALLOW.
`~/Agent Guard/last-launch-opencode.log` then normally has a line starting
`links stay blocked in the OpenCode window:`. In those cases the window also
forgets its settings, open tabs and plugin approvals when you quit.

Some things can open without a click from you. A window plugin, or the panel an
enabled MCP server shows, can open a web page. A window plugin that you approved
with permission to change workspace files can open a workspace file in its
default app, which runs outside Agent Guard. OpenCode refuses apps, files marked
executable and a list of script types there, but not every file type that can
run code. Do not put `~/Library/Application Support/rune-opencode.stable` under
ALLOW: it holds your plugin approvals.

To connect Claude Agent, run `claude auth login` in a terminal outside Agent
Guard. The sign-in page can open from OpenCode's own terminal too, but saving
the login there has not been checked.

Terminal sessions and versions 2.0 to 2.5 of the desktop app open supported
sign-in URLs through a small launcher-owned helper. They still cannot call Launch
Services directly. The helper selects the default HTTPS application at launch;
requests cannot select another application, pass launch arguments, or open files.

In OpenCode Desktop 2.0 to 2.5, open the command palette and choose **Connect
ChatGPT in browser**, **Connect OpenCode in browser**, or **Sign in to Claude
Code in browser**. Agent Guard adds these commands with a plugin. ChatGPT and
OpenCode Console use their existing backend authentication APIs. The command shows
completion or an error and offers cancellation while waiting. OpenCode Go's
API-key methods need no browser handoff.

If these commands are missing, the launch continued without the handoff.
`~/Agent Guard/last-launch-opencode.log` then has a line starting
`browser handoff unavailable:` that gives the reason.

Claude's command starts `claude auth login --claudeai` in a terminal supplied by
the plugin, inside the existing desktop sandbox. It uses the shared Claude Code
account, not an Anthropic API key. The helper forwards its browser request;
credential saving and refresh retain their existing restrictions. This change
does not attest complete Claude sign-in or credential persistence. If credential
saving fails, use Claude Code's normal sign-in outside the guard. After signing
in, connect Claude Agent in OpenCode's Providers settings.

The helper also supplies the `open` command and `BROWSER` for guarded OpenCode
terminal sessions and `opencode auth login`. It accepts the OpenAI authorization
and device pages, OpenCode's `/console/` pages, and the Claude authorization pages
on `claude.com`, `claude.ai`, `console.anthropic.com` and `platform.claude.com`. Other links,
custom URL schemes and local files are refused. The helper checks the initial
URL; it does not control subsequent browser navigation or consent decisions.
The helper ends with its launch. If a default browser cannot be resolved, or the
account path is too long for a Unix socket, the launch reports that handoff is
unavailable and leaves the existing browser restrictions in place.
- A prompt "'Agent Guard' would like to access the Microphone" appeared 155 ms
  after an agent reply finished, which is when OpenCode plays its "agent
  finished" sound. The sound is on by default (Settings, General, Sound
  effects, Agent), and OpenCode's helpers carry the audio-input entitlement.
  This version's desktop code does not capture audio. Its only `getUserMedia`
  call asks for a camera, in a web-only QR scanner. On 2026-10-25 the request
  came from `coreaudiod` as OpenCode's audio helper opened the default output,
  a virtual device with 8 input and 8 output channels. That is consistent with
  a report that macOS asks when an app with the audio-input entitlement starts
  playback on a device that has inputs
  (https://developer.apple.com/forums/thread/743077). The prompt names Agent
  Guard because Agent Guard starts OpenCode. Since 2026.10.25.1 Agent Guard
  signs its app with the hardened runtime and without the audio-input
  entitlement, so macOS
  refuses the microphone to the processes the app starts, without a prompt, and
  the sound still plays. No program those processes run can use the
  microphone, a future OpenCode voice feature included, and System Settings
  cannot grant it. OpenCode started from a terminal is not affected.

## OpenCode shared service

OpenCode 2 starts a shared background service for commands run without
`--standalone` and leaves it running after the command ends. While it runs,
`Agent Guard.app` refuses to start. The installer therefore turns the service's
automatic start off once per Mac, by setting `disabled: true` in
`~/.config/opencode/service.json`. A direct `opencode` command then runs a
private server that ends with it. The installer prints which it did: turned off,
or left as you set it when the file already had `disabled`.

- Pairing (`opencode pair`) needs the shared service and is unavailable while it
  is off.
- To turn sharing back on, run `opencode service set disabled false` outside the
  guard, or `opencode service enable` once OpenCode ships
  [anomalyco/opencode#53374](https://github.com/anomalyco/opencode/pull/53374).
  Agent Guard records that it set the value and does not set it again, even when
  you remove the key.
- The desktop app ignores the setting and still starts its own service, and so
  does `opencode service start`. Guarded launches do not depend on it.
- `agent-guard uninstall` removes the key while it is still `true`; a value you
  changed stays.
- A guarded session can write `service.json`, including its `env` and `remote`
  settings, which later guarded service launches apply; see
  [the shared service limitation](../SECURITY.md#opencode-1).

## Configure OpenCode

Inside guarded OpenCode you can maintain ordinary configuration, plugins, MCPs,
skills, agents, tools and themes. Default global roots are writable and project
configuration follows project access. Guard's own files, bootstrap entries and
`~/.opencode/bin` stay protected. Custom config paths require existing write
permission; selecting one does not expand the sandbox. See
[configuration maintenance](OPERATIONS.md#opencode-configuration-and-skills).


Edit `~/Agent Guard/Guard List.txt` in Terminal or a text editor outside the
guard. Save it, then quit and reopen OpenCode. Pi and OMP do not read this list.

```text
ALLOW
~/Projects

READ ONLY
~/Projects/reference

DENY
~/Private
```

Use folders that exist for ALLOW. A READ ONLY or DENY entry may name a path
that does not exist yet; the launcher keeps it, and logs a spelling warning for
DENY.

Paths resolve existing symlink targets before `..`, as filesystem access does.
Missing suffixes below resolved folders remain restricted. A dangling symlink is
kept at its name; its missing target is not separately restricted. A tab in a
path refuses the launch; remove it from the Guard List and reopen OpenCode.

`agent-guard list` reads and edits the list by the launcher's own rules, so a
script or app need not parse the file. A read takes no lock. An edit takes the
installer lock, so run it from Terminal, outside any guard; it fails inside a
guard or while an install runs.

```sh
agent-guard list                                  # entries, one per line, with any issue
agent-guard list --json                           # the list as one JSON object
agent-guard list add allow|readonly|deny PATH     # add at the end of a section
agent-guard list remove PATH                      # remove every line for PATH
agent-guard list project on|off                   # uncomment or comment @project
```

- `--json` prints one object. A read gives `path` (the list), `project` (whether
  `@project` is on), `entries` and `overrides`. Each entry has `section`
  (`allow`, `readonly` or `deny`), `text` (the line as written, without its line
  end), `path` (absolute, with `~`, quotes and Finder escapes read as the launcher
  reads them, `.`, `..` and repeated slashes applied without consulting the disk,
  links not resolved), `exists` and `issue`. `overrides` lists each DENY entry that holds an
  ALLOW or READ ONLY entry, as `{deny, covers}`.
- `issue` is `null` or what the launcher would do with the line: `not-absolute`
  (skipped), `refused-essential` (a READ ONLY or DENY entry that holds an
  essential root, such as `~` or `~/Library`), `refused-sensitive` (an ALLOW
  entry that holds `~/Library/Application Support`, `~/.config` or `~/.local`),
  `missing` (an ALLOW entry that does not exist is skipped; a DENY entry that
  does not exist is kept with a warning) or `has-tab` (a tab refuses the launch).
  The launcher checks ALLOW existence before the sensitive roots.
- `add` runs the same checks and refuses with exit 1 and `code` set to
  `refused-essential`, `refused-sensitive`, `not-absolute`, `missing` (ALLOW
  only) or `has-tab`; a missing DENY or READ ONLY path is added. The line goes
  after the last non-blank line of its section, and the heading is created at the
  end of the file when it is absent. Two lines are one path when `path` reads the
  same and they resolve to the same place, links followed as the launcher follows
  them, so `~/Projects/./app` and `~/Projects/app` are one path, but when
  `~/Work/link` points to `~/Other/dir`, `~/Work/link/../x` (which resolves to
  `~/Other/x`) and `~/Work/x` are two. `remove` uses the same test. A path already listed
  under the section changes nothing, and no other line is touched, even when
  another section lists it too. A path that is not in the section is moved from
  the sections that list it.
  `{"ok":true,"changed":BOOL,"entry":{...}}` reports the result. A path with a
  backslash or whitespace is written in double quotes.
- `remove` deletes every uncommented line whose path equals PATH, however it is
  spelled. It applies none of the add checks, so it also removes a line with a
  tab or one that is not absolute, which block a launch. `project on` uncomments `# @project` under ALLOW, or adds `@project`
  at the top of ALLOW; `project off` comments it out.
- Every other byte of the file, its mode and a symlink to it stay as they are.
  The new file replaces the old by one rename, like the installer's `--projects`
  edit. The command refuses a list that is not a file or a link to one
  (`no-list`), a held lock (`busy`) and a guard (`in-session`). With `--json` a
  failure prints `{"ok":false,"error":"...","code":"..."}`; usage errors exit 2.

- ALLOW permits creating, changing and deleting files inside the listed folder.
- READ ONLY removes write permission, including within an ALLOW folder. It does
  not restrict reads to listed folders; other readable paths remain readable.
- DENY blocks reads and writes and wins every overlap. Otherwise the most
  specific entry wins.

Put one absolute path or `~` path per line. You can drag a path from Finder;
quotes and Finder's backslash escapes are accepted. Heading names are
case-insensitive; READ-ONLY is also accepted. Lines starting with `#` and
lines before the first heading are ignored.

The launcher skips nonexistent ALLOW entries and keeps nonexistent READ ONLY entries. It refuses ALLOW
entries broad enough to contain `~/Library/Application Support`, `~/.config`
or `~/.local`, and refuses READ ONLY or DENY entries that cover essential
system or runtime folders. Check `~/Agent Guard/last-launch-opencode.log` for
the applied paths and any skipped or refused entries. A terminal launch prints
refusals, warnings, failures, skipped entries, overrides and environment notices.
The desktop app and `check` keep refusals and warnings in that log. A desktop
failure shows an alert. A `check` failure prints. The allow, read-only, deny and
protection summary is written only to that log. A refused or failed launch appends
a `failed:` line with the reason and an `agent-guard-stage:` line; when the
launch had not yet rewritten the log, a header ending `refused before launch`
comes first, and the earlier content stays above it. The full list of
essential folders is in [the security policy](../SECURITY.md#opencode-1).

When OpenCode refuses a path because of a DENY or READ ONLY entry, or because the
path is not under ALLOW, the message names the Guard List. When the native Agent
Guard app is installed in `/Applications` or `~/Applications` (not the older AppleScript app), it
also ends with "To allow it, open Agent Guard and choose Access." The hint is
left off for a path under a fixed protection, such as credential paths, `.env`
files and Agent Guard's own files, which Access cannot unblock. The plugin
checks for the app once per session. The message is advice; the agent has no way
to change the list.

A shell command whose output contains `Operation not permitted` gets one added
note: Agent Guard's sandbox may have blocked the path, the agent should not retry
with workarounds, and the user can allow a folder in the app (Access) or in the
Guard List, or run the command in a terminal outside Agent Guard. The phrase also
appears in output the sandbox did not cause, so the note says "may". Allowing a
folder takes effect at the next launch.

OpenCode's required data, cache and temporary folders remain writable without
list entries. Build tools that use other home folders, such as `~/.cargo` or
`~/go`, need those folders under ALLOW. An ALLOW folder itself, and folders
above a READ ONLY or DENY entry, cannot be renamed or removed.

DENY entries can break tools that need the denied files. OpenCode sessions
cannot read or write the credential paths (`~/.ssh`, `~/.gnupg`, `~/.aws`,
`~/.config/gcloud`, `~/.azure` and the others SECURITY.md lists) or `.env` files other than `.env.example`, `.env.sample`
and `.env.template`, and run without `SSH_AUTH_SOCK` and without access to
ssh-agent or gpg-agent, so Git over SSH fails inside them; use HTTPS remotes, or
set `AGENT_GUARD_SSH_AGENT=allow` outside the guard before starting OpenCode.

### Cloud logins

AWS, Google Cloud and Azure CLI sign-ins are off by default. Turn one on for
OpenCode with:

```
agent-guard cloud-login aws on
agent-guard cloud-login gcloud on
agent-guard cloud-login azure off
agent-guard cloud-login
```

The last form lists the three settings; `--json` prints one JSON object. The
setting is kept in `state/cloud-logins.json` in the engine folder and is read at
each OpenCode launch, so it applies to the next launch, including Desktop. Grok
blocks all three folders whatever the setting is. Pi and OMP do not read it; their
profile denies reads and writes of `~/.config/gcloud`, all writes to `~/.aws` and
reads of `~/.aws/config` and `~/.aws/credentials` only (the SSO token cache stays
readable). It does not deny reads of `~/.azure`; writes there fail because the
profile grants writes only to the places it lists.

`AGENT_GUARD_AWS_AUTH=allow opencode` still turns AWS on for that launch. For
Desktop, run
`AGENT_GUARD_AWS_AUTH=allow "$HOME/Library/Application Support/AgentGuard/bin/opencode-gui"`
from Terminal. Desktop opened from the app does not read `AGENT_GUARD_*` or
`CC_SAFETY_NET_*` settings from shell startup files such as `~/.zshenv`.

A login that is on permits reads under `~/.aws`, `~/.config/gcloud` or `~/.azure`
and writes only to what the tool must write to stay signed in: for AWS the
`sso/cache`, `login/cache` and `cli/cache` folders; for Google Cloud `logs` and
the `credentials.db` and `access_tokens.db` databases with their SQLite sidecar
files; for Azure the MSAL token cache and its lock file, the
session files, the command index files and the `commands`, `logs` and
`telemetry` folders. Configuration and credential files stay write-protected,
including their resolved symlink targets, so commands such as `gcloud config set`
and `az configure` fail inside a session. Folder entries cannot be replaced;
symlinks within a granted folder's path are refused. Each root must resolve
inside your account home, and a login whose folder does not exist grants nothing.
Azure's MSAL HTTP cache stays read-only, and an Azure login sets
`AZURE_CORE_USE_MSAL_HTTP_CACHE=false` in the session, because Azure CLI loads that
file with pickle. Guard List READ ONLY and DENY entries still take precedence.
Complete initial sign-in outside the guard.

The first update that installs this feature on an existing installation turns Google
Cloud and Azure on when `~/.config/gcloud` and `~/.azure` exist and the launcher would accept them, so sessions that
used them keep working. A folder that resolves outside your home, or whose `logs`,
`commands` or `telemetry` folder is a link, stays off and the install output says so.
AWS stays off, and a fresh install changes nothing.

The session can use the selected credentials with their full account
permissions, so use an appropriately scoped account. With the Google Cloud login on, a
session can also rewrite the credential definitions stored in `credentials.db`, including
an executable-sourced one that runs outside the guard when
`GOOGLE_EXTERNAL_ACCOUNT_ALLOW_EXECUTABLES=1` is set; leave the login off if you use
executable credential sources. API keys and credentials
already supplied through the environment do not need a login switch.

OpenCode sessions cannot write Git hooks, other than Git's `*.sample` files, in
any repository. The active hooks folder of a selected project is also protected
when the Guard List uses literal ALLOW entries. Run the install commands for
hook managers such as husky, lefthook and pre-commit outside the guard. A `core.hooksPath` that is home, a
system folder or contains the launch folder refuses the launch.
Inside OpenCode sessions, routine Git work is allowed: per-file `git restore` and
`git checkout -- <file>`, `git stash drop`, `git branch -D`, `git tag -d`, merge
and rebase aborts, `git push --delete` and `--force-with-lease`. Force and mirror
pushes, whole-tree discards such as `git reset --hard`, `git checkout .` and
`git restore .`, `git clean -f` and setting `core.hooksPath` are refused; run
them in a terminal outside the guard, and use `rm -r <path>` in place of a
path-scoped `git clean`. The checker runs at cc-safety-net's `standard` level,
so an interpreter that reads its program from a heredoc (`python3 - <<'PY'`),
`eval "$(pyenv init -)"` and `source <(...)` setup lines run; `rm -rf "$DIR"`
and `rm -rf *` are still refused. Still refused: a download piped to a shell and
`sh -c "$CMD"`, `. "$FILE"` and similar runs of a variable or sourced
script. Only shell commands are checked; the file tools are not. Your own
`~/.cc-safety-net` settings still apply in sessions, and take effect at the next
launch; the `paranoid` level, if you set it, stays.


### Grant only the project you start OpenCode or Grok in

`@project` is an ALLOW entry for the folder a session was started for, so one
list grants each session its own project instead of a fixed folder. It is off
by default: new lists carry it commented out. To turn it on, remove the `#` from
the `# @project` line under ALLOW, and drop a broad entry such as `~/Projects`
if you want sessions limited to their own project. Existing lists are never
rewritten by install, update or migration, so add the line yourself.

```text
ALLOW
@project
```

- `opencode [project]` takes the project argument; `opencode .`, a relative path
  and a path with spaces all work. A subcommand (`run`, `serve`, ...) or an
  option value is never taken as the project. `opencode run --dir <folder>`
  uses that folder.
- Grok takes its project from `--cwd <folder>` or `--cwd=<folder>`. Arguments
  after `--` are passed through, including a literal `--cwd`.
- With no project argument, `@project` is the Git top level of the folder you
  start in, else that folder. Symlinks are resolved first, and a protected name
  inside the project that is a symlink is handled as in the launch folder.
- A final `--help`, `-h`, `--version` or `-v` (with no `--` before it) and
  OpenCode's updater skip `@project` and can run from your home folder. Agent
  Guard reads the OpenCode version under confinement before treating bare
  `update` as V2 maintenance. Grok also skips the project for a final help or
  version flag. A flag used as a prompt value or passed after `--` keeps the
  session's project.
- Each launch uses its own rules, so two sessions in different projects each
  write only their own project.
- Linked worktrees and checkouts with a separate Git directory grant the
  checkout only. When their Git metadata lies outside every ALLOW entry,
  `git add` and commits fail on metadata writes such as `index.lock`. Run
  `git rev-parse --path-format=absolute --git-common-dir` in the checkout to
  locate the shared metadata directory, then review and add that directory
  explicitly under ALLOW outside the guard. For a linked worktree, this is
  normally the original repository's `.git` directory. This permits shared
  repository metadata changes; Git hook protection still applies. Restart
  OpenCode after changing the list.
- The launch is refused, not widened, when `@project` is `/`, your home, `/Users`,
  `/Volumes`, `/tmp`, `/private`, `/var` or their private spellings, is or is
  inside a system folder, `~/.ssh`, `~/.aws`, `~/.config`, `~/.docker`,
  `~/.gnupg`, `~/.kube`, `~/Library`, `~/Desktop`, `~/Documents` or
  `~/Downloads`, contains the guard, or is inside a protected agent folder. A
  home folder that is a Git repository therefore refuses a launch from a folder
  with no repository of its own; comment out `@project` or start in a project.
  A relative project that OpenCode 1 and 2 would read differently, through a
  symlink and `..`, is refused: give a full path. So is an option this launcher
  does not know when a word follows it, because the word could be the project;
  write `--option=value`.
- A project folder that does not exist, and `@project` under READ ONLY or DENY,
  are skipped and logged. See `last-launch-opencode.log` or
  `last-launch-grok.log` for the resolved folder and any refusal.
- Pi and OMP use their own project boundary.

#### `@project` in the desktop app

OpenCode Desktop is one process for all its projects and cannot be told which
folder to open, so the launcher cannot derive `@project` from the folder you
started in. In the app, `@project` is the set of folders you added to
`Agent Guard.app`. They are stored in `state/opencode/app-projects` in the engine folder
(one path per line), which sessions cannot write, so a session cannot add a
folder for a later launch.

- Add a folder by dropping it on `Agent Guard.app` in the Dock or Finder, or with
  Open With. Several folders can be dropped at once. The launcher takes each as
  given (no Git top-level lookup), applies the refusals above, and adds it to the
  store only when the launch goes ahead.
- If the stored projects change while the app is preparing to launch, open
  Agent Guard again to use the current list.
- The first time you open the app with `@project` on and no remembered folder, a
  chooser asks for one. Cancel quits without launching. Later opens launch
  without a prompt.
- Every launch re-resolves each stored folder. One that no longer exists is
  skipped and kept in the store. One that is now refused, or that now resolves
  through a link to a different folder than the one stored, fails the launch with
  an alert that names it and the removal command; nothing is granted or skipped
  silently.
- Dropping a folder grants it and remembers it; it does not open it in Desktop.
- A dropped path must be an absolute path to an existing folder, and must not be
  refused; otherwise the launch fails with an alert and nothing is added.
- Dropping a folder while `@project` is not under ALLOW shows an alert and does
  not launch. Remove the `#` from `@project` first. With `@project` off, the app
  keeps the fixed ALLOW folders and ignores the store.
- Dropping or opening while OpenCode is already running fails with an alert
  that says the dropped folder was not added, and changes nothing. Quit
  OpenCode, open Agent Guard, then drop the folder again.

```sh
agent-guard app-projects                 # list the remembered folders
agent-guard app-projects remove PATH     # forget one
```

`remove` matches the stored line first, then the path as typed, resolved to its
canonical form. It fails inside a guarded session, where the store is not
writable. `last-launch-opencode.log` records `@project resolves to:` followed by
the folders, or `none` when `@project` is on and no folder is remembered.

Limit: Desktop shows every project in one window under one grant, and restores
its last project from its own app data, which sessions can write. It can
therefore reopen a project you did not add. Writes there are refused unless
another ALLOW entry covers the folder. Observed with Desktop 2.2.5.

Imported OpenCode Guard lists keep their introductory text. You can update the
text above the first heading without changing the policy entries; the current
log is `last-launch-opencode.log`, not `last-launch.log`.

## Pi and OMP

Pi can read project settings that require a `settings.json.lock` directory.
Only that directory node is writable; its contents and project configuration
remain protected.

Open a new terminal and run `pi` or `omp` from a project folder. Agent Guard's
PATH block puts its entry points first. For a script or editor that supplies its
own PATH, use `~/Library/Application Support/AgentGuard/bin/pi` or
`~/Library/Application Support/AgentGuard/bin/omp`, with `~` expanded to your
home folder.

The launcher prints `OS sandbox ON` and runs the agent and its child processes
under the operating system sandbox (Seatbelt). The project is `PI_PROJECT` when
set, otherwise the Git top level, otherwise the current folder. Home, sensitive
folders such as `~/Documents` and `~/.config`, and projects that contain
`~/.local/bin` or the launcher's own folder are refused.

The Guard List does not apply. The fixed profile permits writes in the project,
temporary folders and selected runtime/cache locations. It protects agent
configuration, extensions, active Git hooks and specified credentials, and
denies reads of specified credential paths and `.env` files. The complete
policy and exceptions are in [SECURITY.md](../SECURITY.md#pi-and-omp).

Pi and OMP check shell commands with cc-safety-net, under the same policy as
OpenCode (DESIGN.md decision D13). Each verdict is allow or refuse, with one
confirmation: an `rm` command recognized as deleting a whole Git repository directly
inside the working folder, or that repository's `.git`, asks you first (DESIGN.md
decision D18). OpenCode 2 shows its permission prompt and Pi its confirm dialog.
The command is refused, with a message that you can run it outside the guard,
where no one can be asked: OpenCode 1, a session with no user interface, and an
approval that comes back within a second and a half, as `opencode run --auto`
gives. Repositories in temp folders are not asked about. At launch the guard copies `~/.cc-safety-net` into the
session and adds Agent Guard's Git rules; `~/.cc-safety-net` itself is not
changed. Routine work is allowed: `git status`, `commit`, `rebase`, `pull`,
`push` (also `--force-with-lease` and `--delete`), `stash drop`, `branch -D`,
`git restore` and `git checkout -- <path>` with a path, `rm -rf` of a literal
path below the project, package managers, builds and tests. Refused: `git push`
with `--force`, `-f` or a `+` refspec, and `--mirror`; `git reset --hard`,
`git checkout .`, `git restore .`, `git clean -f`, `git switch -f`, `git stash clear`; `git config core.hooksPath`; `rm -rf` of the project folder itself, its
parents, home, `/` or a dynamic path such as `rm -rf "$DIR"` or `rm -rf *`; and a
download piped to a shell, or a variable or sourced script run as shell (`sh -c
"$CMD"`, `. "$FILE"`). Allowed too: interpreters that read their
program from a heredoc (`python3 - <<'PY'`) and shell setup such as
`eval "$(pyenv init -)"`. The checker does not refuse a command for naming a `.env`
file; Seatbelt denies the read, and the command fails with `Operation not
permitted`. When a shell command's output holds that phrase, the guard adds a
note below it for the agent: the session runs in Agent Guard's sandbox, what the
sandbox blocks, and that you can run the command outside the guard. OpenCode
sessions get the same note. Run a refused command in a terminal outside the guard.
The refusal names the rule.

Only shell commands are checked. The file tools `read`, `write`, `edit` and
`grep`, and other tools, pass the checker; Seatbelt decides what they can read
and write, and it denies reads of `.env` files and the credential paths.

If the checker cannot run, every tool call is refused and the message says what
to fix: relaunch through `pi` or `omp` for a missing session copy, fix
`~/.cc-safety-net/rules/rule.json` (`npx cc-safety-net doctor` lists the problem)
when the Git rules did not load, or rerun the installer when cc-safety-net fails
to load. When the installed release is already the latest, `agent-guard update`
only runs `doctor` and repairs nothing; see
[Release channels](OPERATIONS.md#release-channels). Seatbelt supplies the
enforcement boundary. A direct launch of the real Pi/OMP executable runs
outside the guard. If the runtime loads the extension, its missing session copy
causes the extension to refuse tool calls. See
[unguarded execution and maintenance](OPERATIONS.md#running-pi-or-omp-without-the-guard).

Set up Pi credentials outside the guard before the first guarded session: Pi
cannot create its protected `auth.json` inside a session.
Pi OAuth logins stop at their first refresh inside a session because
`auth.json` is write-protected; log in and refresh outside the guard, or use an
API key (DESIGN.md decision D16). Pi and OMP sessions cannot reach ssh-agent or
gpg-agent, so git over SSH fails inside them; use HTTPS remotes, or set
`AGENT_GUARD_SSH_AGENT=allow` outside the guard before starting Pi or OMP.
Install packages and edit settings outside the
guard. OMP profiles must be selected before confinement; `--profile` must be
the first argument and appear only once. Active XDG-split OMP state is refused
by the current launcher.

Since stable 0.2.1, the launcher creates and pins active state-root directory
nodes before confinement, including OMP's `profiles` directory. Runtime files
below them remain writable.

After updating Pi or OMP, run `agent-guard doctor` from Terminal. With npm's
prefix at `~/.local`, updating or reinstalling Pi can replace
`~/.local/bin/pi` with the vendor's command. Starting with 2026.11.19.2,
bare `pi` and `omp` stay guarded in shells that find Agent Guard's `bin`
first. An absolute call to the
replaced path, a script that finds it first on PATH, or a custom wrapper
that hands off to it can still start the runtime without Seatbelt.
See [repairing a replaced launcher](OPERATIONS.md#running-pi-or-omp-without-the-guard),
[bindings](OPERATIONS.md#commands) for stale executable paths and
[updates and sessions](OPERATIONS.md#updates-and-sessions) for running sessions.

## Custom wrappers

A custom wrapper is a script in `~/.local/bin` that hands off to the `pi` next to
it, `PI_SHIM="${0:A:h}/pi"` and then `exec "$PI_SHIM" "$@"`;
`profiles/pi/launchers/example-custom` is the template. Its arguments reach the
launcher unchanged. The wrapper depends on `~/.local/bin/pi` even if Agent
Guard's `bin` comes first on PATH. If `agent-guard doctor` reports that the
launcher was replaced, repair it before using the wrapper.

`agent-guard wrapper add` checks every file before it installs any, as
pi-sandbox-guard's `--extra-launchers` did: a regular file, not a link; a name of
letters, digits, `.`, `_` and `-` that is not a duplicate and not reserved
(`pi`, `omp`, `opencode`, `opencode-gui` and `agent-guard`); and pi-sandbox-guard's
launcher check, which requires `#!/bin/zsh -f`, the hand-off to the `pi` next to
it and only permitted helpers before it. It installs a copy next to `pi`, keeps a
backup of a wrapper it replaces, and records the name and the copy's hash in
`state/wrappers.json`. `agent-guard wrapper remove` deletes a wrapper only when
its content still matches its recorded hash, and keeps its name as an earlier
name; a changed wrapper is reported and left in place. `agent-guard doctor`
checks each recorded hash and reports an earlier wrapper name that is still
executable.

After you edit a recorded wrapper, record it again with
`agent-guard wrapper add ~/.local/bin/NAME`. Until then `agent-guard doctor`
fails on it. Install and update report the changed content as a warning and
continue; a wrapper that is missing, a link or not a regular file still stops
them.

Helpers run before Seatbelt with the account's full authority. The check validates
the permitted wrapper syntax and helper paths; it does not prove helper arguments
safe. Review download and output destinations before installing a wrapper.

## Grok

When the installer finds Grok, `grok` in a new terminal window, `~/.local/bin/grok`
and Agent Guard's `bin/grok` start Grok inside the guard with `--sandbox off`:
Grok's own sandbox profiles block the keychain, so `gh` and `git` over https fail
under them, and Agent Guard's profile takes their place. The Guard List applies as
for OpenCode. Interactive and single-prompt Grok sessions run without Agent
Guard's command checker. The terminal prints a warning on startup.

For a local `grok agent stdio` session on Grok 1.0.97, Agent Guard adds a
process-local plugin with `--plugin-dir`. It uses a Homebrew Node installation
and the same protected session policy as the other checkers. When Grok calls
the hook, it checks shell commands, refuses incomplete input, and refuses a
repository deletion that would need human confirmation. In a disposable
1.0.97 session, an Agent Client Protocol client received a result for `pwd` and
the hook refused a `git config core.hooksPath` write. That run used the
process-local plugin and cc-safety-net 2.9.0. Grok does not confirm hook loading to
the launcher. Treat shell commands and repository
deletions in every such session as potentially unchecked. Agent Client Protocol
clients can route stderr to their own log. Check
`~/Agent Guard/last-launch-grok.log` for the latest standalone launch's checker
warning. Nested and peer launches write their warning to stderr.

The plugin and its policy copy stay in protected session state for the rest
of the current boot. Supported launches prune copies from earlier boots at most once a day.

Grok can write the folders the Guard List allows, `~/.grok` apart from the files
below, and its caches. It authors skills, agents, workflows, rules, `AGENTS.md`,
memory, plugins and sessions as usual. These stay write-protected:
`~/.grok/config.toml`, `sandbox.toml`, `requirements.toml` and `managed_config.toml`;
`hooks`, `hooks-paths` and the targets it names; `bin`,
`downloads`, `vendor`, `bundled` and `bundles`; the `grok` link; and
`~/.config/gh`, which stays readable. A setting changed inside a session, such as
`/model`, therefore applies to that session only; change `config.toml` outside the
guard. A folder-trust answer is saved.

`~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.config/gcloud`, `~/.azure`, `~/.git-credentials`,
`~/.config/git/credentials`, `~/.netrc`, `~/.npmrc`, `~/.pypirc`, `~/.password-store`,
`~/.secrets`, `~/.docker/config.json`, `~/.kube/config` and
`.env` files (but not `.env.example`, `.env.sample` or `.env.template`) can be neither
read nor written. The keychain stays usable, so a session can use the accounts
`gh` and `git` hold. Sessions run without `SSH_AUTH_SOCK` and with npm's user
configuration disabled, and cannot reach ssh-agent or gpg-agent, so git over SSH
fails inside them; use HTTPS remotes, or set `AGENT_GUARD_SSH_AGENT=allow`
outside the guard before starting Grok.

Grok sessions cannot write Git hooks, other than Git's `*.sample` files, in any
repository. The active hooks folder for the Grok working directory, including
a directory selected with `--cwd`, is also protected. Run the install commands
for hook managers such as husky, lefthook and pre-commit outside the guard. A `core.hooksPath` that is home, a system
folder or contains the launch folder refuses the launch.

Run these outside the guard, with Grok's own executable (`~/.grok/bin/grok`, or
the path the installer and the refusal message name when Grok was a regular file
at `~/.local/bin/grok`);
Agent Guard's `grok` refuses them from any terminal and says so: `grok login`,
`grok logout`, `grok update` and `grok workspace start|restart|resume`. After
`grok update`, run `agent-guard doctor`. The update can put Grok's own link back
at `~/.local/bin/grok` while a new terminal still finds Agent Guard's launcher.
Both `agent-guard doctor` and `agent-guard version` report the changed link.
Run the installer again to restore it.
Grok's updater is off in a guarded session. The launcher also refuses an explicit `--sandbox` profile other
than `off` (and `GROK_SANDBOX`), `--leader`, `use_leader = true` in the
configuration, a `GROK_HOME` other than `~/.grok`, and resuming a session that
was saved with a sandbox profile, which Grok keeps for the life of the session.
Start a new session instead.

## Peer CLIs

Peer subscription logins and OpenCode's own provider connections use different
credential stores. OpenCode 2.2.5 can save and refresh its own credentials in its
data directory. Codex's file-backed login and Claude's credential-file fallback
receive no automatic write grants. A peer may therefore read an existing login
but fail to save a refreshed token. If the provider rotates that token, a later
run may require signing in again outside the guard. Keychain refresh support is
not qualified. Use an API key for guarded peers when persistent subscription
refresh is required but unavailable; changing the whole credential directory's
permissions is not a supported remedy.

Azure CLI token-cache writes are granted only to an OpenCode session with the
Azure login on. Azure API-key connections avoid that dependency. Google
application-default credentials (`~/.config/gcloud/application_default_credentials.json`)
are readable only in an OpenCode session with the Google Cloud login on; Pi, OMP
and Grok sessions cannot read them. Initial `gcloud auth` setup belongs outside
the guard. See [Cloud logins](#cloud-logins) for each harness. A credential
under a named denied path remains inaccessible.

Inside guarded OpenCode, Pi, OMP and Grok sessions, `codex`, `claude`,
`cursor-agent`, `grok` and `opencode` use session-only launch wrappers. They
inherit the parent filesystem boundary and keep their native approvals, hooks,
models and configuration. No additional sandbox flags are needed. Launches
outside the guard use the normal CLI behavior.

An explicit inner sandbox such as `codex --sandbox read-only` is refused:
macOS cannot apply that restriction inside the existing sandbox. A read-only
consultation prompt expresses task intent; it does not remove the parent's
write permissions. Persistent sandbox defaults, including Codex profiles, are
replaced by parent confinement; native approvals remain active. Use the parent's
read-only filesystem rules when that
boundary is required.

Runtime state uses the standard user locations. Authentication and configuration
files are not copied or relocated. CLI-specific mixed state files are excluded
from the new grants. OMP launcher behavior is covered by disposable fixtures;
real OMP qualification requires an OMP installation.

Start each peer once outside the guard before first using it in a guarded
session. The runtime grants cover named subfolders and files, such as
`~/.codex/sessions`, `~/.claude/projects`, `~/.cursor/chats` and
`~/.grok/sessions`, not their parent folders `~/.codex`, `~/.claude`, `~/.cursor`
and `~/.grok`, and no launch creates `~/.codex`, `~/.claude` or `~/.cursor`. A
peer that has never run on this Mac may therefore fail on first use inside the
guard. Running it once in Terminal creates its folders and its sign-in. A Grok
session creates `~/.grok` and an OpenCode session creates
`~/.local/share/opencode` and `~/.local/state/opencode` when it starts.

## Nested launches

- `pi` or `omp` started inside an OpenCode session refuses, as it refuses under
  any sandbox it cannot verify as its own.
- Inside a Pi or OMP session, `opencode` from the session's PATH runs the real
  OpenCode under that session's sandbox, as with pi-sandbox-guard. Agent
  Guard's `opencode` called by its full path steps aside, as below.
- `omp` inside a Pi session and `pi` inside an OMP session refuse.
- A runtime started inside its own session, such as `pi` inside a Pi session,
  runs under the enclosing session's sandbox once its confinement checks pass.
  Releases before this one exited with `HOME_CANON: parameter not set`
  whenever `.guard-node` existed, which every earlier Agent Guard install
  recorded; this release does not read `.guard-node`.

### Inside another sandbox

When `opencode` starts inside a sandbox Agent Guard did not create, such as
another agent's command sandbox or a tool that wraps OpenCode in
`sandbox-exec`, macOS cannot apply Agent Guard's profile as well. The terminal
launcher then prints one note and runs the real OpenCode under the existing
sandbox, with `--standalone` on V2 as usual. That sandbox confines OpenCode, not
Agent Guard's: the Guard List is not read, nothing is written to
`~/Agent Guard` or the engine folder, and the plugin treats the session as
unguarded, refusing tools as it does for a bare `opencode` unless
`AGENT_GUARD_BYPASS=1` is set.
Commands that need a launcher-owned service (V2 server-backed `mcp`, `plugin`,
`debug` and `pair`) are refused, and so are the desktop app and the launcher's self-check. The
launcher recognizes another sandbox only by macOS refusing to apply a second
profile; any other failure of that probe stops the launch as before.

## OpenCode skills

0.2.2 permits ordinary skill maintenance in standard OpenCode and
compatible skill folders. See [skill permissions](SKILLS.md) for defaults,
explicit restrictions, first-time preparation and scoped deletion.
