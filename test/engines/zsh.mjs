// Test adapter for the zsh engine. Import it from Node, or run it as
// `node zsh.mjs name|stage|isolate|launcher|release ...` from zsh.
import assert from 'node:assert/strict';
import { cpSync, existsSync, mkdirSync, readFileSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { fixtureAccount, fixtureHome, quote } from '../fixture-home.mjs';

export const name = 'zsh';

// Copies engine/, profiles/, installer/, install.sh, LICENSE and VERSION (when present) from
// source into dest, then points the copied account lookups at home, the Pi
// preamble's among them (piSeams). The source tree is not touched.
export function stage(source, dest, home) {
  const files = ['engine', 'profiles', 'installer', 'install.sh', 'LICENSE', 'VERSION'].filter((f) => f !== 'VERSION' || existsSync(join(source, f)));
  const copy = spawnSync('/bin/cp', ['-R', ...files.map((f) => join(source, f)), dest + '/'], { encoding: 'utf8' });
  assert.equal(copy.status, 0, copy.stderr);
  fixtureHome(join(dest, 'engine/launch'), home);
  fixtureAccount(join(dest, 'engine/account.zsh'), home);
  isolateInstaller(dest);
  piSeams(dest, home);
}

export function isolateApp(tree) {
  const file = join(tree, 'profiles/opencode/harness.zsh');
  replaceOnce(file, seams.appPaths, harness.appPaths);
  replaceOnce(file, seams.appBundleId, harness.appBundleId);
}

export function isolateHarness(tree) {
  replaceOnce(join(tree, 'profiles/opencode/harness.zsh'), seams.cliSearch, harness.cliSearch);
  isolateApp(tree);
}

// Lays out a staged tree as the release folder releases/<rid> in engine, with
// current pointing to it, as the installer does, without the rest of the install.
export function layout(tree, engine, rid = '0.0.0-20260101T000000Z') {
  const release = join(engine, 'releases', rid);
  mkdirSync(join(release, 'profiles'), { recursive: true });
  for (const f of ['launch', 'profile.sb', 'account.zsh', 'lookup.zsh', 'guard-list.zsh', 'updates.zsh', 'peers.zsh', 'peer-runtime.sb', 'peers', 'checker']) cpSync(join(tree, 'engine', f), join(release, f), { recursive: true });
  cpSync(join(tree, 'profiles/opencode'), join(release, 'profiles/opencode'), { recursive: true });
  cpSync(join(tree, 'profiles/grok'), join(release, 'profiles/grok'), { recursive: true });
  mkdirSync(join(release, 'bin'), { recursive: true });
  cpSync(join(tree, 'profiles/grok/grok'), join(release, 'bin/grok'));
  writeFileSync(join(release, 'RELEASE'), `${rid}\n`);
  writeFileSync(join(release, 'VERSION'), `${rid.split('-')[0]}\n`);
  replaceOnce(join(release, 'updates.zsh'), 'ag_update_lookup_agent_guard() {', 'ag_update_lookup_agent_guard() { return 2\n');
  symlinkSync(join('releases', rid), join(engine, 'current'));
  return release;
}

export function layoutWithChecker(tree, engine, rid) {
  const release = layout(tree, engine, rid);
  cpSync(join(tree, 'engine/vendor'), join(release, 'vendor'), { recursive: true });
  return release;
}

// Points the lookup addresses in file (profiles/opencode/update.zsh) at the server
// at url: the CLI feeds (npm, Homebrew tap and formula index), the desktop feed and the address its archives must start with.
// Homebrew is looked for under $home/homebrew only, so a Homebrew on the test Mac
// does not change the update routes.
export function opencodeUpdateSeams(file, url) {
  replaceOnce(file, seams.opencodeUpdateUrl, `url=${quote(`${url}/opencode-update`)}`);
  replaceOnce(file, seams.opencodeTapUrl, `url=${quote(`${url}/opencode-tap-update`)}`);
  replaceOnce(file, seams.opencodeFormulaUrl, `url=${quote(`${url}/opencode-formula`)}`);
  replaceOnce(file, seams.opencodeDesktopUrl, `url=${quote(`${url}/opencode-desktop-update`)}`);
  replaceOnce(file, seams.opencodeDesktopOrigin, `origin=${quote(`${url}/`)}`);
  replaceOnce(file, seams.opencodeBrewPrefixes, 'local -a prefixes=("$home/homebrew")');
}

// Points a laid-out release's OpenCode update offer at url: plain HTTP and the
// lookup addresses, the same seams release() applies to a built release.
export function opencodeOfferSeams(release, url) {
  replaceOnce(join(release, 'updates.zsh'), seams.updateProto, 'local -a curl_proto=()');
  opencodeUpdateSeams(join(release, 'profiles/opencode/update.zsh'), url);
}

// The argv that runs the launcher of the current release in the engine folder,
// or of the release rid when given.
export function launcher(engine, rid) {
  return ['/bin/zsh', join(engine, rid ? join('releases', rid) : 'current', 'launch')];
}

// Runs the unmodified account lookup from source/engine/launch, and the one in
// source/engine/account.zsh, with env added to the environment. The launcher
// text stops before the release check and before any profile is loaded.
export function identity(source, env) {
  const run = (script) => {
    const result = spawnSync('/bin/zsh', ['-fc', script], { encoding: 'utf8', env: { ...process.env, ...env } });
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.trim().split('\n');
  };
  const text = readFileSync(join(source, 'engine/launch'), 'utf8');
  const end = text.indexOf('release=${0:A:h}\n');
  assert.notEqual(end, -1, 'release resolution line not found in engine/launch');
  const [home, engine] = run(text.slice(0, end) + '\nprint -rl -- "$home" "$engine"');
  const [account] = run(`source ${quote(join(source, 'engine/account.zsh'))} && account_home && print -r -- "\${REPLY:A}"`);
  assert.equal(account, home, 'engine/account.zsh and engine/launch disagree on the account home');
  return { home, engine };
}

// Production seam forms (design section 9.2) and their test forms. Each production
// form must occur exactly once where it is applied; scripts/check-seams.zsh checks the same forms.
const seams = {
  downloadBase: "local repo='https://github.com/ebrindley/AgentGuard'; local -a curl_proto=(--proto '=https' --proto-redir '=https')",
  updateRepo: "local repo='https://github.com/ebrindley/AgentGuard'",
  updateProto: "local -a curl_proto=(--proto '=https' --proto-redir '=https')",
  opencodeUpdateUrl: "url='https://opencode.ai/update/api/latest/cli/npm'",
  opencodeTapUrl: "url='https://opencode.ai/update/api/latest/cli/homebrew'",
  opencodeFormulaUrl: "url='https://formulae.brew.sh/api/formula/opencode.json'",
  opencodeDesktopUrl: "url='https://opencode.ai/update/api/latest/desktop/opencode'",
  opencodeDesktopOrigin: "origin='https://opencode.ai/'",
  opencodeBrewPrefixes: 'local -a prefixes=(/opt/homebrew /usr/local)',
  testPoint: 'test_point() { : }',
  bootstrapHome: "account_home || die 'cannot resolve account home'",
  cliSearch: 'cli_search=(/opt/homebrew/bin/opencode /usr/local/bin/opencode "$home/.opencode/bin/opencode")',
  appPaths: 'app_paths=(/Applications/OpenCode.app "$home/Applications/OpenCode.app")',
  appBundleId: 'app_bundle_id=ai.opencode.desktop',
  bootTime: 'boot_time() {',
  pgrep: 'local pgrep=/usr/bin/pgrep',
  systemApp: 'system_app="/Applications/Agent Guard.app"',
  piSearch: 'pi_roots=(/opt/homebrew /usr/local) pi_path=$PATH',
  dscl: 'typeset -r DSCL_BIN="/usr/bin/dscl"',
  piPath: 'PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"',
};
// The test harness looks for the CLI on PATH and in the disposable home only, and
// for the app only at ~/Applications/OpenCode.app (a fake bundle in the tests).
const harness = {
  cliSearch: 'cli_search=("$home/.opencode/bin/opencode")',
  appPaths: 'app_paths=("$home/Applications/OpenCode.app")',
  appBundleId: 'app_bundle_id=invalid.test',
};
// AG_TEST_POINT holds one or more space-separated kill:NAME and fail:NAME entries.
const testPoint = 'test_point() { case " ${AG_TEST_POINT:-} " in (*" kill:$1 "*) kill -KILL $$ ;; (*" fail:$1 "*) return 1 ;; esac }';
// Boot time: AG_TEST_BOOT_TIME when set (a non-number is a failed lookup); else the
// production body, which follows under another name.
const bootTime = 'boot_time() { if (( ${+AG_TEST_BOOT_TIME} )); then [[ $AG_TEST_BOOT_TIME == <-> ]] || return 1; REPLY=$AG_TEST_BOOT_TIME; return 0; fi; ag_test_real_boot_time; }; ag_test_real_boot_time() {';
// The process check's pgrep: exits AG_TEST_PGREP, default 1 (no such process), so a
// real OpenCode on the test Mac does not matter; AG_TEST_PGREP=real runs pgrep.
const pgrep = 'local pgrep=ag_test_pgrep; ag_test_pgrep() { [[ ${AG_TEST_PGREP:-1} == real ]] && { /usr/bin/pgrep "$@"; return }; return ${AG_TEST_PGREP:-1} }';
// The Pi harness looks for a Pi or OMP CLI only in the folders AG_TEST_PI_ROOTS
// names and on AG_TEST_PI_PATH, none by default, besides the disposable home. The
// preamble's directory-service lookup names home, and its pinned PATH has only the
// system folders, so the launcher never finds a Pi or OMP of the test Mac.
const piSearch = 'pi_roots=(${=AG_TEST_PI_ROOTS:-}) pi_path=${AG_TEST_PI_PATH:-}';
const piPath = 'PATH="/usr/bin:/bin:/usr/sbin:/sbin"';

function isolateInstaller(tree) {
  const file = join(tree, 'installer/lib.zsh');
  replaceOnce(file, seams.pgrep, pgrep);
  replaceOnce(file, seams.systemApp, 'system_app="$home/SystemApplications/Agent Guard.app"');
}

function replaceOnce(file, from, to) {
  const text = readFileSync(file, 'utf8');
  assert.equal(text.split(from).length, 2, `${file}: seam must occur exactly once: ${from}`);
  writeFileSync(file, text.replace(from, () => to));
}

// The Pi seams of a tree: the harness's CLI search and the preamble's home and PATH.
function piSeams(tree, home) {
  replaceOnce(join(tree, 'installer/harness/pi.zsh'), seams.piSearch, piSearch);
  const preamble = join(tree, 'profiles/pi/sandbox/pi-sandbox-preamble.zsh');
  replaceOnce(preamble, seams.dscl, `ag_test_dscl() { print -r -- ${quote(`NFSHomeDirectory: ${home}`)} }; typeset -r DSCL_BIN=ag_test_dscl`);
  replaceOnce(preamble, seams.piPath, piPath);
}

// Builds a test release of source into out/<tag>. scripts/release.sh --dev builds
// from the unmodified source, so its seam check sees the production forms; then the
// archive is unpacked and the seams are applied: the installer's test points, the
// home of the launcher and of account.zsh, agent-guard's download base and the
// harness's CLI and app lookup, the installer's boot time and process check, and
// the Pi seams (piSeams).
// It is repacked with release.sh's tar options and a new .sha256. The bootstrap is
// pointed at url and at home, with its test point enabled. No test release's
// installer or uninstaller runs before the account.zsh seam is applied: both take
// home from it. Returns the asset paths.
export function release(source, out, { home, tag, version, url }) {
  assert.equal(tag, `v${version}`, 'release.sh names the tag v<version>');
  const dest = join(out, tag);
  const built = spawnSync('/bin/zsh', [join(source, 'scripts/release.sh'), '--dev', '--out', dest, version], { encoding: 'utf8' });
  assert.equal(built.status, 0, built.stderr);
  const name = `agent-guard-${version}`;
  const archive = join(dest, `${name}.tar.gz`);
  const unpacked = join(out, `.unpack-${tag}`);
  rmSync(unpacked, { recursive: true, force: true });
  mkdirSync(unpacked, { recursive: true });
  const run = (args, options = {}) => {
    const result = spawnSync(args[0], args.slice(1), { encoding: 'utf8', ...options });
    assert.equal(result.status, 0, `${args.join(' ')}: ${result.stderr}`);
    return result.stdout;
  };
  const entries = run(['/usr/bin/tar', '-tzf', archive]).split('\n').filter(Boolean);
  run(['/usr/bin/tar', '-xzf', archive, '-C', unpacked]);
  const tree = join(unpacked, name);
  replaceOnce(join(tree, 'installer/lib.zsh'), seams.testPoint, testPoint);
  replaceOnce(join(tree, 'installer/lib.zsh'), seams.bootTime, bootTime);
  isolateInstaller(tree);
  fixtureHome(join(tree, 'engine/launch'), home);
  fixtureAccount(join(tree, 'engine/account.zsh'), home);
  replaceOnce(join(tree, 'engine/agent-guard'), seams.downloadBase, `local repo=${quote(url)}; local -a curl_proto=()`);
  replaceOnce(join(tree, 'engine/updates.zsh'), seams.updateRepo, `local repo=${quote(url)}`);
  replaceOnce(join(tree, 'engine/updates.zsh'), seams.updateProto, 'local -a curl_proto=()');
  opencodeUpdateSeams(join(tree, 'profiles/opencode/update.zsh'), url);
  isolateHarness(tree);
  piSeams(tree, home);
  rmSync(archive);
  run(['/usr/bin/tar', '-czf', archive, '--no-xattrs', '--no-acls', '--no-fflags', '--uid', '0', '--gid', '0', '--uname', 'root', '--gname', 'wheel', '-C', unpacked, ...entries],
    { env: { ...process.env, COPYFILE_DISABLE: '1' } });
  writeFileSync(archive + '.sha256', run(['/usr/bin/shasum', '-a', '256', `${name}.tar.gz`], { cwd: dest }));
  rmSync(unpacked, { recursive: true, force: true });
  const bootstrap = join(dest, 'install.sh');
  // The repacked archive has a new digest, which the bootstrap embeds for --archive.
  const digest = readFileSync(archive + '.sha256', 'utf8').split(/\s+/)[0];
  replaceOnce(bootstrap, /local src= archive_sha256='[0-9a-f]{64}'/.exec(readFileSync(bootstrap, 'utf8'))[0], `local src= archive_sha256='${digest}'`);
  replaceOnce(bootstrap, seams.downloadBase, `local repo=${quote(url)}; local -a curl_proto=()`);
  replaceOnce(bootstrap, seams.bootstrapHome, `REPLY=${quote(home)}`);
  replaceOnce(bootstrap, seams.testPoint, testPoint);
  return { dir: dest, archive, sha256: archive + '.sha256', bootstrap };
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [command, ...args] = process.argv.slice(2);
  if (command === 'name') console.log(name);
  else if (command === 'release' && args.length === 6) {
    const [source, out, home, tag, version, url] = args;
    console.log(release(source, out, { home, tag, version, url }).dir);
  }
  else if (command === 'stage' && args.length === 3) stage(...args);
  else if (command === 'isolate' && args.length === 1) isolateHarness(args[0]);
  else if (command === 'launcher' && (args.length === 1 || args.length === 2)) console.log(launcher(...args).join('\n'));
  else {
    console.error('usage: zsh.mjs name | stage SOURCE DEST HOME | isolate TREE | launcher ENGINE [RID] | release SOURCE OUT HOME TAG VERSION URL');
    process.exit(2);
  }
}
