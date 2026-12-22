# Development

Run development commands from a checkout outside an agent sandbox. The tests
exercise actual macOS confinement and installation; use the disposable accounts
and homes described below. For installed checks, see
[commands](OPERATIONS.md#commands).

## Tests

`node test/browser.mjs` checks the browser helper's provider URL policy, framing,
fixed application target, a real Seatbelt caller with direct `open` denied, GUI
IPC, a dummy Claude CLI with a terminal, the window half of the plugin for
OpenCode 2.6, configuration preservation and helper cleanup. All browser invocations are captured by a fixture executable; no
credentials or real provider login are used. It requires Node 24 and an
unguarded parent for the Seatbelt probe.

`node test/browser-native.mjs` additionally checks that an installed OpenCode 2.6
server loads `profiles/opencode/browser/desktop` and runs its sign-ins: the page
opened through the real shim and helper, completion, replacement, cancellation
and refusal, with a stand-in provider and Claude CLI. `AG_TEST_OPENCODE` selects
the CLI. It uses an isolated home and project and does not open the desktop
window or authenticate an account. To check the window half in the real app, run
the app's executable in an isolated home with `--plugin-dir
profiles/opencode/browser/desktop/gui --plugin-index`, which lists its commands;
that starts a background service in that home, which you must stop. The required gate and the
full matrix run `test/browser.mjs`; the version-specific native fixture is an
explicit development test that no workflow runs.

`node test/aws-auth.mjs` checks the AWS, Google Cloud and Azure cloud logins
(`agent-guard cloud-login`, its store and the update migration): reads, token-cache
writes, configuration protection, Guard List precedence and redirected-cache refusal
under the rendered macOS profile, and the `~/.pypirc` and `~/.password-store`
denies for OpenCode and Grok. It uses dummy credentials only. For a normal
unlinked `~/.aws`, the opt-in changes one recursive read/write deny into one
recursive write deny with three cache exclusions, adds three write grants and
seven unique directory-entry write denials. Without the opt-in, these totals
are unchanged. With key agents denied, the AWS socket-path outbound deny also
changes from one to zero; other credential socket denies are unchanged.
The required gate and the full matrix run this file.

### Offline checker comparison

See [Pi checker comparison](CHECKER-COMPARISON.md) for the baseline argument,
disposable fixtures, generated observations and policy dispositions. Two fresh
runs should produce identical normalized verdict records. This comparison is
not a required CI gate and does not qualify a checker replacement.

### OpenCode 1 and 2

The V1 native suites remain pinned to 1.18.33. V2 uses `@opencode/cli@2.0.32`.
`test/plugin-health.mjs` runs the same eight readiness/refusal cases through both
APIs. `test/opencode-runtime.mjs` covers command routing, the classification of
`service status` output and terminal launches inside another sandbox. Its
desktop update cases and `test/updates.mjs` use the stand-in bundles of
`test/desktop-fixture.mjs`: a test copy replaces the absolute paths of
`codesign`, `spctl` and, where the stand-in executable is a script, `od`, with
stand-ins that read the facts the bundle holds; no real application is
downloaded or opened. For native
V2 checks,
set `AG_TEST_OPENCODE` to its executable and `AG_TEST_OPENCODE_V1` to the pinned
V1 executable, then run
`node test/opencode-v2-native.mjs` with Node 24 outside an
existing sandbox. The GUI fixture follows the packaged desktop's shared-service
contract using the real bundled CLI: its stand-in client reads the address from
`service status` and connects with `--server`. It does not attest renderer
behavior.
All homes, providers and model responses are local fixtures. Native V2 homes
are under an `agentguard-v2-*` folder in the OS temporary directory, outside the
real account home. Each active project has its own Git root, so discovery does
not walk into the source repository or the account's global skill directories.
The CLI case records watched paths and checks that discovery stays outside the
real account home. Logs remain in the printed fixture folder.
Pass `cli`, `gui`, `gui-disabled`, `doctor`, `managed-cli`, `gui-signal`, `gui-server-stop`, `routing`, `plugins` or `mixed-plugins` to
select one case. The managed cases cover leading global flags, client shutdown,
SIGTERM and loss of the original service. `gui-disabled` repeats `gui` with
`"disabled": true` in the fixture's service configuration and checks that the
client still used the launcher's service.
The routing case checks command output, status release identifiers and restart
state, probe process/listener cleanup, and preservation of an incumbent service.
The plugin cases cover successful loading, failed V2 setup and installer warnings.
`mixed-plugins` also requires `AG_TEST_OPENCODE_V1` pointing to OpenCode 1.18.33;
it pairs that terminal CLI with a disposable desktop bundle containing the V2 CLI.
The ordinary V1 and Pi fixtures exclude the account's installed desktop application.

`node test/authentication.mjs` checks the rendered profile's callback access,
atomic credential replacement and reload, named credential denials, and the
Desktop service's login-shell environment and timeout, with and without a
controlling terminal. Select `storage` or `environment`
to run one scope. Its temporary grant excludes the disposable home, preserving
the write-denial behavior of a real account home outside temporary directories.
`AG_TEST_OPENCODE` pointing to OpenCode 2.2.5 enables
`node test/opencode-v2-native.mjs auth`: a local OAuth plugin exercises terminal
login, browser refusal, refresh persistence and backend restart. This explicit
case is separate from the default 2.0.32 matrix and never contacts a provider.

Desktop environment loading adds one confined login-shell execution per GUI
launch. Provider values are passed only to sandboxed host processes; the trusted
launcher retains its original environment. Filesystem grants, credential denies
and process/Launch Services restrictions are unchanged.

Each host still registers one Guard tool-before hook and uses the same command
checker and filesystem rules, and one shell-start hook that sets the peer
wrappers' environment. V2 adds one adapter registration and one read-only
RPC registration with status and permission methods. No path grants or policy
verdicts change. Runtime selection adds one major-version compatibility check;
desktop ownership checks grow from one (app) to two (app and service).
The service check and the readiness wait share one classification of
`service status`: a URL is running, `stopped` or `disabled` is inactive, and
anything else, including a failed probe, is unknown. Before the service starts,
running or unknown refuses the launch; afterwards only running ends the
readiness wait. These remain the managed launch's two status refusals; a
failed probe at the incumbent check now reports an unrecognized status instead
of a separate inspection failure.
Managed launches add one child-exit signal handler to end the client and its
original service together; the filesystem and command policy is unchanged.
Full validation runs five macOS jobs: its suites and Pi migration jobs on macOS
15 and 26, and an installers job on macOS 26 that runs `test/install.sh` and
`test/migrate.sh` apart from the macOS 26 suites, so that both finish sooner.
GitHub runs at most five macOS jobs at a time. The suites jobs include the
OpenCode V2 checks. Its `full-tests` aggregate requires all of them. Its
suites job also runs the offline scopes of `script/test`, including
`test/updates.mjs`, `test/opencode-runtime.mjs`, `test/authentication.mjs`,
`test/browser.mjs` and `test/aws-auth.mjs`.

### Fast landing and background validation

`script/test` is the required macOS gate: profile characterization,
rulebook/policy checks and real Seatbelt launch checks in disposable homes. It
requires Node 24 and an unguarded CI/orchestration process; it does not disable a
coding agent's sandbox. Installation, GUI, native OpenCode and migration suites
run in the full macOS 15/26 matrix.

The GitHub `tests` check runs this gate for pull requests. After independent
review and required checks pass, use GitHub's protected squash merge for the
reviewed head SHA. Native auto-merge is unavailable; merge normally after the
required check passes. Set the squash subject to `<PR title> (#<number>)` and
the body to blank, matching GitHub's `PR_TITLE` and `BLANK` defaults. Inspect the
exact subject and body before merging. Pass the full commit SHA from the review
to `script/land <pr-number> <reviewed-head-sha>`. The script checks that the pull
request still has that head, builds the subject from the title, checks it with
`script/check-subject` and merges at the reviewed head with an empty body. It
refuses when a local branch of the pull request's name holds commits the pull
request lacks. The
`tests` check runs the same subject check on the pull request title. Local gate execution is useful for
focused development, but is not required in addition to the hosted gate.

The gate starts with `script/check-duplicates.mjs`, which fails when 8 or more
consecutive lines, ignoring blank lines, comments and bare closers such as `}`,
`fi` and `done`, appear in two places in the tracked shell and JavaScript files
under `engine/`, `installer/`, `profiles/`, `scripts/`, `script/` and `test/`. It
prints both places. `engine/vendor/` and `test/fixtures/` are not scanned. Move a
repeated block into a shared helper such as `test/lib.zsh`; when two files must
keep separate copies, add the pair with its reason to the script's allowlist. It
needs only Node and runs in an agent sandbox: `node script/check-duplicates.mjs`.

`script/test` lists the files the gate runs, in order. `test/project.mjs` checks
`@project`, including the app's remembered projects, on a disposable home under
the real `sandbox-exec`. Run a failing file by itself during development. The
health fixture injects failures only into disposable modules and mocked probes;
the diagnostic fixture compares all file bytes and links before/after collection.
`node test/opencode-permissions-native.mjs` runs three native cases with a local
model: Explore external reads and child linkage, Plan path exceptions, and
automatic approval with Guard/secret/destructive denials. Pass `explore-default`,
`plan-paths` or `auto-protection` to run only that case. It requires Node 24,
the OpenCode CLI and an unguarded owner. Homes remain under `test/.run-*` with
a Git root only in the active fixture project; sibling directories are external.
The full hosted matrix runs these native cases on its pinned CLI. Native auto
acceptance does not attest the desktop UI's stored auto-accept state.

Build local CI is disabled. Its verification runner applies an outer macOS
sandbox, which prevents these confinement fixtures from applying their own.
Hosted CI owns landing;
no local status substitutes for the required GitHub Actions check.

`Full validation` runs automatically on pushes to main and by manual dispatch.
Documentation/backlog-only pushes do not start it, so they cannot cancel an
already-running code validation. Manual dispatch always runs it. No matching run
means full stage proof is unverified. Before publishing a
release, require a successful full run on its exact source commit and retain the
existing packaging/seam checks. Local gate success alone is not release proof.

The delivery policy declares the scopes. `build ci status --delivery` inspects
hosted background evidence; it does not relabel ordinary Local CI runs as new
stage proofs. The generated incident kit records failing matrix jobs/steps and
closes them after the originally failing steps pass in a newer run on main's
history. Resolutions name the tested commit and observed main head; later commits
do not inherit exact-SHA validation. Repair remains disabled.
No automated reviewer is declared. Independent review and the required `tests`
check remain part of landing. Cursor review is paused through its account
settings; deleting the service binding alone does not disable account triggers.
The dormant `.cursor/config/bugbot.yaml` and `.cursor/BUGBOT.md` are retained for
deliberate reactivation. Repository Autofix remains disabled.

The project provider order excludes Cursor from automatic Build selection.
Explicit provider selections, profiles and higher-precedence defaults can
override that order; inspect resolved configuration before unattended execution.

The one required check is the hosted `tests`. The full macOS jobs run in the
background on main, not on pull requests. There are three hosted workflows: the
fast gate, full validation and record-only incident intake. No local CI gate is
active.

For skill changes, run `node test/skills.mjs`, `node test/skills.mjs readonly`,
`node test/skills.mjs kernel`, `node test/skills.mjs linked`, `node test/skills.mjs stdin` and
`node test/skills-policy.mjs` sequentially.
`node test/skills-native.mjs` tests real OpenCode tools with a local model fixture;
`server` and `gui` arguments exercise project selection after startup.
`AG_TEST_OPENCODE` can select the CI-pinned CLI for this fixture. The GUI
fixture uses a test bundle with the real backend. Logs remain under `test/.run-*`.
These focused runners use disposable homes and require no additional account.

Suites that create fixture homes under the checkout and exercise write denial
or executable binding need that checkout outside temporary roots that are
sandbox-writable or refused for pinned Pi executables: `/private/tmp` (`/tmp`),
`/private/var/tmp` (`/var/tmp`), and Darwin
per-user temporary directories. Otherwise a temporary-directory grant can
invalidate a write-denial check, or Pi can refuse a fixture executable. This
does not restrict offline checks or change the native V2 runner's OS-temporary
fixture homes.

Run from a checkout, outside any agent sandbox, on macOS 15 or later:

```sh
node test/golden.mjs
zsh test/test.sh
```

Both take `--engine NAME` to choose the engine under test; the default is
`zsh`. Each engine has an adapter in `test/engines/` that stages a copy of
`engine/`, `profiles/`, `install.sh`, `LICENSE` and `VERSION` if present, lays a
staged tree out as a release folder, gives the command that runs the launcher
of the current or a named release, and runs the account lookup. An unknown name exits
non-zero, lists the known engines and runs no checks. `test.sh --source DIR`
stages those files from `DIR` instead of the checkout.

The integration test needs Node and the OpenCode CLI. It exercises the ported
installer, real Seatbelt enforcement, plugin load, permission restoration, and
uninstall in a disposable home. It also checks both nesting markers, both
bypass variables, PATH holding both guards' shim folders (with the unmodified
v1.0.3 launcher as OpenCode Guard), that OpenCode Guard's engine folder stays
write-protected when listed under ALLOW, and that uninstall leaves OpenCode
Guard's PATH blocks, rulebook and plugin file unchanged. For OpenCode's cache it
checks package, tool and catalog maintenance at the default cache and a relocated
cache inside ALLOW. It checks the default root pin, no additional access for an
ungranted relocated cache, acceptance of a missing absolute cache path, and
rejection of relative paths or existing non-directories. A
local npm fixture verifies lifecycle confinement and removal. Real OpenCode
installs and reinstalls a cold plugin from a locally served tarball, reports
missing or failing plugins, runs cached ripgrep, and reads a refreshed catalog
on the next launch. Only its copied launcher has the
account-home lookup replaced; production has no test override. The golden test checks the
real account lookup under spoofed environment values, then compares complete
generated profiles against unmodified v1.0.3 fixtures for empty and nested lists.
The v1.0.3 reference runs unmodified, without the adapter.
Only the two product path names are normalized, and the recorded differences in
`test/fixtures/differences/` are applied: step 5 adds the rule that protects
OpenCode Guard's engine folder, and step 7 the rules for OpenCode's package
stores, `bin` folder and model catalog. The original source commit is
`9242c1ad45c895efd63e903e1b27d7bab53620ad`; the bundled cc-safety-net is currently 2.9.1.

`node test/grok-checker.mjs` sends shell events directly to the Grok hook using a
session policy fixture. The native Grok 1.0.97 Agent Client Protocol observation
used a disposable home, the process-local plugin and a scripted model. It
covered the allowed `pwd` call and the shell hook denying a `core.hooksPath`
write. The native process ran outside Agent Guard's generated Seatbelt
profile. Filesystem containment requires the separate macOS launcher fixture.

`node test/grok.mjs` runs the direct hook fixture, checks the generated plugin
arguments and hook command with a stand-in Grok 1.0.97, and tests the Grok harness with a stand-in grok under the real
launcher and Seatbelt in a disposable home: plain, scripted and nested launches,
the refused arguments and resumes, the writable and write-protected `~/.grok`
paths, the credential set and the peer command. `zsh test/grok-install.sh` installs
that harness from test releases over a stand-in Grok link: the recorded
executable, a failure and a kill at each Grok test point, the update, doctor, a
link put back by Grok, a regular file at `~/.local/bin/grok`, and uninstall
restoring what was there. Both run in the full validation.

`zsh test/pi.sh` tests Pi's guard. It runs pi-sandbox-guard's launcher and profile
suites from `profiles/pi/test` and `profiles/pi/scripts` against Agent Guard's
copy, changed for recorded behavior differences and test diagnostics;
`profiles/pi/test/checker.mjs`, which tests the extension against cc-safety-net; and
`test/pi-launch.mjs`, which tests the differences recorded in
`test/fixtures/differences/pi.json` and the nested launches in disposable homes. It needs Node. `profiles/pi/test/shim.mjs` runs
the launcher's preamble against the account's real home: it creates and removes
`~/.local/share/pi-sandbox-bindable-*` folders there and creates
`~/.cache/opencode/bin` when it is missing. It also prepares active Pi/OMP roots,
including `~/.omp/agent`, `~/.omp/profiles` and named profiles. Run those shim
cases in a disposable account.

`test/golden.mjs`, `test/test.sh`, `test/pi.sh`, `test/release.sh`, `test/bootstrap.sh`, `test/install.sh`, `test/migrate.sh` and `test/plugin.mjs` are development tests.
They run in a disposable home, apart from the `shim.mjs` cases above, are not
installed, and the installer does not run them. The installed check is
`agent-guard doctor` (the release's `launch check`, plus Pi's checks under
[Commands](OPERATIONS.md#commands) when Pi's guard is installed), which the installer runs as
its self-test. The release's `launch check` checks that a protected write is
denied, a temp write is allowed and `open` is denied, then runs the profile's
`check_hook`. For OpenCode that hook confirms through `opencode serve` that the
`agent_guard_status` tool is visible and that no configured plugin failed to
install, load or start, as OpenCode reports it in its events and its log, naming
each that failed; the installer runs it with `AGENT_GUARD_GATE=1`, which reports
plugins other than the guard's that failed as warnings. It also warns when ripgrep is neither on PATH nor in OpenCode's
`bin`. `launch check staged` runs the same checks on
a release that is not current, loading that release's plugin through a config
folder inside it. The development tests may read its output; it never depends
on `test/`.

## Building a release

A release version is the UTC date, `YEAR.MONTH.DAY` without leading zeros, with a
counter for further releases on the same date: `2026.11.21`, then `2026.11.21.1`.
`scripts/next-version` prints the version for a release made now, from the
checkout's tags; fetch tags first. `agent-guard update` offers only a higher
version, so a version dated ahead of the calendar hides the dated versions before
it. `2026.11.14` to `2026.11.19` were published on 2026-11-13 and withdrawn; a
release on one of those dates takes a counter of at least 1, which the script
applies. Before building a stable release, check the release named in the
[user guide](USAGE.md), [skills guide](SKILLS.md) and [security policy](../SECURITY.md)
against the release commit, and update any affected claims.

```sh
scripts/release.sh [--dev] [--out DIR] 0.2.0
```

This writes three release assets to `dist/` (or `DIR`):
`agent-guard-0.2.0.tar.gz`, `agent-guard-0.2.0.tar.gz.sha256` and
`install.sh`. The archive holds one `agent-guard-0.2.0/` folder with the files
listed in the script, `VERSION` and `COMMIT`. Production builds also include the
tracked files under `engine/vendor/cc-safety-net`, `engine/checker`, `engine/peers`
and `profiles/opencode/templates`. The script
stops if a listed file is missing. It uses only tools that ship with macOS. The
checksum file names the archive without a folder, so check it from `dist/`:

```sh
cd dist && shasum -a 256 -c agent-guard-0.2.0.tar.gz.sha256
```

`install.sh` is the bootstrap for the one-line install, filled in from
`scripts/bootstrap.zsh` with the tag `v0.2.0`, the version and the launcher's
account lookup. It downloads that tag's archive and checksum into the engine
folder's `stage/`, verifies them, then runs the archive's installer with
`--stage <id>` and its own arguments. It refuses inside a guard or another
sandbox, and a copy cut short runs nothing.

Every build runs `scripts/check-seams.zsh` on what it packages and stops if it
fails: the production forms of the test seams must occur once each and
`AG_TEST_` must appear nowhere in the shipped files. Without `--dev` the checkout
must have no uncommitted changes and `COMMIT` holds its `HEAD`. With `--dev`,
the four folders contribute their files on disk, excluding Finder and AppleDouble
files. This mode accepts any source tree and writes `COMMIT` as `dev` unless
the checkout is clean. Do not publish a `--dev` build.

The signed, notarized native app is added to a published release by the
`Release app` workflow, not by `scripts/release.sh`. [RELEASING.md](RELEASING.md)
covers its one-time setup and how to run or retry it.

`zsh test/release.sh` builds `0.0.0-rc.0` in its own fixture directory, compares the archive listing with the
release file list, checks the checksum, `VERSION`, `COMMIT` and `install.sh`,
then runs `test/test.sh` against the unpacked archive. It needs the same
conditions as `test/test.sh`.

`zsh test/bootstrap.sh` tests the bootstrap without an installer. It starts
`test/release-server.mjs`, a local HTTP server on 127.0.0.1 that answers
GitHub's `releases/latest/download/<asset>` and `releases/download/<tag>/<asset>`
forms from a folder of tags and can cut short or corrupt one asset. The adapter's
`release` function builds each test release with `scripts/release.sh --dev` from
the unmodified source, then applies the test seams to the output: it repacks the
archive with the test points enabled and the launcher's account home fixed to a
disposable home, rewrites the checksum, and points the bootstrap at that server. It needs Node.

`zsh test/install.sh` tests the installer, `agent-guard update` and
`agent-guard uninstall` against releases from that server, in a disposable home
with a fake OpenCode CLI (`test/fake-opencode.mjs`) and a fake `OpenCode.app`.
It kills the installer at every test point, runs the next command, and checks
that recovery leaves either the previous or the new install working and every
entry point guarded or refused, then covers concurrent runs, failed gates,
uninstall order and reruns, and refusals inside a guard. It needs Node; it does
not need the OpenCode CLI.

`zsh test/migrate.sh` tests the migration. It installs OpenCode Guard v1.0.4,
v1.0.3, v1.0.1 and v1.0.0 with each tag's own `install.sh` from
`test/fixtures/installs/` (HOME set to a disposable home), and v1.0.0 upgraded in
place by v1.0.4's, edits a config as a user would, then migrates with a test
release from the same server and the fake CLI, answering the list prompt on a
terminal made by `/usr/bin/expect`. It covers a failure and a kill at every point
before, during and after the switch, reruns, uninstall and the way back to
OpenCode Guard, terminals opened before the switch, forwarder removal by boot
time, and the refusals. It needs Node; it does not need the OpenCode CLI.

## License

MIT. `LICENSE` covers Agent Guard. `engine/vendor/cc-safety-net/LICENSE` covers
cc-safety-net, and `engine/vendor/THIRD-PARTY-NOTICES` covers the effect and
`@opencode/schema` code bundled in cc-safety-net's `dist/index.js`. The
installer copies all three into each release folder. `profiles/pi/LICENSE`
covers the files in `profiles/pi/` that come from pi-sandbox-guard; the release
archive carries it.
