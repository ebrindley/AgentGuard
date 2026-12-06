// agent-guard status, update --check --json and detect, from a disposable home and
// a staged release. The release lookup goes to a local server; the system-wide
// OpenCode locations in the detect.zsh copy are removed so the host's own OpenCode
// never shows up.
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createServer } from 'node:http';
import { chmodSync, copyFileSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { fixtureAccount, quote } from './fixture-home.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const temp = realpathSync(mkdtempSync('/tmp/agentguard-status.'));
const newHome = (name) => { const h = join(temp, name); mkdirSync(h, { recursive: true }); return h; };
const home = newHome('home');
const engine = join(home, 'Library/Application Support/AgentGuard');
const release = join(engine, 'releases/2026.11.01-test');
mkdirSync(join(release, 'bin'), { recursive: true });
mkdirSync(join(engine, 'state'), { recursive: true });
const replaceOnce = (s, a, b) => { assert.equal(s.split(a).length, 2, a); return s.replace(a, () => b); };
const executable = (path, text) => { mkdirSync(dirname(path), { recursive: true }); writeFileSync(path, '#!/bin/zsh -f\n' + text, { mode: 0o755 }); };

let tag = 'v2026.11.05', response = 'redirect';
const server = createServer((req, res) => {
  if (req.url !== '/releases/latest') { res.writeHead(404).end(); return; }
  if (response === 'failure') res.writeHead(503).end();
  else res.writeHead(302, { Location: `${base}/releases/tag/${tag}` }).end();
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const base = `http://127.0.0.1:${server.address().port}`;

// The release: the files agent-guard status, update --check and detect read.
writeFileSync(join(release, 'RELEASE'), '2026.11.01-test\n');
writeFileSync(join(release, 'VERSION'), '2026.11.01\n');
copyFileSync(join(root, 'engine/account.zsh'), join(release, 'account.zsh'));
fixtureAccount(join(release, 'account.zsh'), home);
copyFileSync(join(root, 'engine/lookup.zsh'), join(release, 'lookup.zsh'));
copyFileSync(join(root, 'engine/agent-guard'), join(release, 'bin/agent-guard'));
let updates = readFileSync(join(root, 'engine/updates.zsh'), 'utf8');
updates = replaceOnce(updates, "local repo='https://github.com/ebrindley/AgentGuard'", `local repo=${quote(base)}`);
updates = replaceOnce(updates, "local -a curl_proto=(--proto '=https' --proto-redir '=https')", 'local -a curl_proto=()');
writeFileSync(join(release, 'updates.zsh'), updates);
// Seams: no system-wide OpenCode, and no Spotlight lookup of the app.
let detect = readFileSync(join(root, 'engine/detect.zsh'), 'utf8');
detect = replaceOnce(detect, '(/opt/homebrew/bin/opencode /usr/local/bin/opencode "$home/.opencode/bin/opencode")', '("$home/.opencode/bin/opencode")');
detect = replaceOnce(detect, '(/Applications/OpenCode.app "$home/Applications/OpenCode.app")', '("$home/Applications/OpenCode.app")');
detect = replaceOnce(detect, '/usr/bin/mdfind', '/usr/bin/true');
// The Mac's /Applications is replaced by a folder in the fixture home.
detect = replaceOnce(detect, '("/Applications/Agent Guard.app" "$home/Applications/Agent Guard.app")', '("$home/SystemApplications/Agent Guard.app" "$home/Applications/Agent Guard.app")');
writeFileSync(join(release, 'detect.zsh'), detect);
const standalone = join(temp, 'standalone');
mkdirSync(standalone);
writeFileSync(join(standalone, 'detect.zsh'), detect);

const stamp = (tagValue, extra = {}) => writeFileSync(join(engine, 'state/stamp.json'), JSON.stringify({ version: tagValue.slice(1), tag: tagValue, release: '2026.11.01-test', harnesses: ['opencode', 'pi'], ...extra }));
const env = { PATH: '/usr/bin:/bin', HOME: home };
const run = (args, options = {}) => new Promise((done, reject) => {
  const child = spawn('/bin/zsh', ['-f', join(release, 'bin/agent-guard'), ...args], { cwd: temp, env: options.env ?? env });
  let stdout = '', stderr = '';
  child.stdout.on('data', (b) => { stdout += b; }); child.stderr.on('data', (b) => { stderr += b; });
  child.on('error', reject); child.on('close', (status) => done({ status, stdout, stderr }));
});
const json = async (args, status = 0) => {
  const r = await run(args);
  assert.equal(r.status, status, r.stderr + r.stdout);
  assert.equal(r.stdout.trim().split('\n').length, 1, r.stdout);
  assert.doesNotMatch(r.stdout, /\x1b/);
  return JSON.parse(r.stdout);
};
const detectAlone = (args, options = {}) => spawnSync('/bin/zsh', ['-f', join(standalone, 'detect.zsh'), ...args], { cwd: temp, env: options.env ?? { PATH: '/usr/bin:/bin' }, encoding: 'utf8' });
const mkdirs = (base, ...dirs) => dirs.forEach((d) => mkdirSync(join(base, d), { recursive: true }));
const write = (path, text) => { mkdirSync(dirname(path), { recursive: true }); writeFileSync(path, text); };
const plist = (path, keys) => write(path, `<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>${Object.entries(keys).map(([k, v]) => `<key>${k}</key>${typeof v === 'boolean' ? `<${v}/>` : `<string>${v}</string>`}`).join('')}</dict></plist>\n`);

let checks = 0;
const check = async (name, fn) => { await fn(); checks++; console.log(`ok   ${name}`); };

try {
  stamp('v2026.11.01');

  await check('the twin lists in detect.zsh match the OpenCode profile', () => {
    const profile = spawnSync('/bin/zsh', ['-fc', `home=/h; source ${quote(join(root, 'profiles/opencode/harness.zsh'))}; print -rl -- $cli_search --- $app_paths --- $app_bundle_id --- $credential_paths`], { env: { PATH: '/usr/bin:/bin', HOME: '/h' }, encoding: 'utf8' });
    const twin = spawnSync('/bin/zsh', ['-fc', `home=/h; source ${quote(join(root, 'engine/detect.zsh'))}; ag_detect_setup; print -rl -- $ag_detect_cli_search --- $ag_detect_app_paths --- $ag_detect_app_bundle_id --- $ag_detect_credentials`], { env: { PATH: '/usr/bin:/bin', HOME: '/h' }, encoding: 'utf8' });
    assert.equal(profile.status, 0, profile.stderr); assert.equal(twin.status, 0, twin.stderr);
    const a = profile.stdout.trim().split('\n'), b = twin.stdout.trim().split('\n');
    assert.deepEqual(b, a);
  });

  await check('status --json without OpenCode, a native app or stored settings', async () => {
    const s = await json(['status', '--json']);
    assert.deepEqual(s, {
      ok: true, version: '2026.11.01', tag: 'v2026.11.01', release: '2026.11.01-test', harnesses: ['opencode', 'pi'], updateCheck: 'on',
      guardList: join(home, 'Agent Guard/Guard List.txt'), nativeApp: false,
      opencode: { cli: null, cliVersion: null, app: null, appVersion: null, appRunning: false },
      cloudLogins: { aws: 'off', gcloud: 'off', azure: 'off' },
    });
  });

  await check('a stamp tag that is not a release tag is null in status and in the update check', async () => {
    stamp('checkout', { version: 'checkout' });
    assert.equal((await json(['status', '--json'])).tag, null);
    assert.deepEqual(await json(['update', '--check', '--json']), { ok: true, status: 'current', installed: null, latest: null });
    assert.match((await run(['status'])).stdout, /^Agent Guard checkout \(no release tag\), release/m);
    stamp('v2026.11.01');
  });

  await check('status falls back to the release files when the stamp is missing', async () => {
    const s = await json(['status', '--json']);
    rmStamp();
    const t = await json(['status', '--json']);
    assert.equal(t.version, '2026.11.01'); assert.equal(t.tag, 'v2026.11.01'); assert.equal(t.release, '2026.11.01-test'); assert.deepEqual(t.harnesses, ['opencode']);
    stamp('v2026.11.01'); assert.deepEqual(await json(['status', '--json']), s);
  });

  await check('status derives the CLI version from files and never runs the CLI', async () => {
    const cli = join(home, '.opencode/bin/opencode');
    const ran = join(temp, 'cli-ran');
    const planted = `print -r -- ran > ${quote(ran)}; print -r -- "opencode 9.9.9"\n`;
    const cliVersion = async () => { const s = await json(['status', '--json']); assert.equal(s.opencode.cli, cli); return s.opencode.cliVersion; };
    // The opencode.ai installer's binary has no package.json: no version.
    executable(cli, planted);
    assert.equal(await cliVersion(), null);
    // An npm install: the package.json above the resolved executable.
    const pkg = join(home, 'npm/lib/node_modules/opencode-ai');
    executable(join(pkg, 'bin/opencode'), planted);
    write(join(pkg, 'package.json'), JSON.stringify({ name: 'opencode-ai', version: '2.5.1' }));
    rmFile(cli); symlinkSync(join(pkg, 'bin/opencode'), cli);
    assert.equal(await cliVersion(), '2.5.1');
    write(join(pkg, 'package.json'), JSON.stringify({ name: 'something-else', version: '2.5.1' }));
    assert.equal(await cliVersion(), null);
    write(join(pkg, 'package.json'), '{"name": "opencode-ai", "version": "2.5.1"} stray');
    assert.equal(await cliVersion(), null);
    // A Homebrew Cellar path: the version folder, without the revision suffix.
    const cellar = join(home, 'brew/Cellar/opencode/2.6.0_1/bin/opencode');
    executable(cellar, planted);
    rmFile(cli); symlinkSync(cellar, cli);
    assert.equal(await cliVersion(), '2.6.0');
    const odd = join(home, 'brew/Cellar/opencode/head/bin/opencode');
    executable(odd, planted);
    rmFile(cli); symlinkSync(odd, cli);
    assert.equal(await cliVersion(), null);
    assert.equal(spawnSync('/bin/test', ['-e', ran]).status, 1, 'status ran the CLI');
    // The app and its bundled CLI.
    const app = join(home, 'Applications/OpenCode.app');
    mkdirs(app, 'Contents/MacOS');
    plist(join(app, 'Contents/Info.plist'), { CFBundleShortVersionString: '1.18.2', CFBundleExecutable: 'OpenCode-Fixture-Never-Running' });
    let s = await json(['status', '--json']);
    assert.deepEqual(s.opencode, { cli, cliVersion: null, app, appVersion: '1.18.2', appRunning: false });
    // Without a CLI of its own, the app's bundled one is OpenCode and has the app's version.
    rmFile(cli);
    executable(join(app, 'Contents/Resources/opencode-cli'), planted);
    s = await json(['status', '--json']);
    assert.deepEqual(s.opencode, { cli: join(app, 'Contents/Resources/opencode-cli'), cliVersion: '1.18.2', app, appVersion: '1.18.2', appRunning: false });
    assert.equal(spawnSync('/bin/test', ['-e', ran]).status, 1, 'status ran the CLI');
  });

  await check('status reports an OpenCode app that is running', async () => {
    const app = join(home, 'Applications/OpenCode.app');
    // pgrep matches the process name, so the stand-in is a copy of sleep with that name. macOS kills a
    // copied system binary for an invalid signature unless it is re-signed, and a killed process inside an
    // app bundle raises a crash dialog, so the copy is signed ad hoc and runs from outside the bundle.
    const exe = join(home, 'fixture-bin/OpenCode-Fixture-Running');
    mkdirSync(dirname(exe), { recursive: true });
    copyFileSync('/bin/sleep', exe); chmodSync(exe, 0o755);
    assert.equal(spawnSync('/usr/bin/codesign', ['-s', '-', '-f', exe]).status, 0);
    plist(join(app, 'Contents/Info.plist'), { CFBundleShortVersionString: '1.18.2', CFBundleExecutable: 'OpenCode-Fixture-Running' });
    const child = spawn(exe, ['30']);
    try {
      await new Promise((done) => setTimeout(done, 300));
      const seen = (await json(['status', '--json'])).opencode.appRunning;
      // A sandboxed test shell cannot see other processes; only a visible child proves the field.
      if (spawnSync('/usr/bin/pgrep', ['-x', 'OpenCode-Fixture-Running']).status === 0) assert.equal(seen, true);
    } finally { child.kill(); }
    plist(join(app, 'Contents/Info.plist'), { CFBundleShortVersionString: '1.18.2', CFBundleExecutable: 'OpenCode-Fixture-Never-Running' });
  });

  await check('status reads the update preference, the cloud logins and the native app', async () => {
    write(join(engine, 'state/update-check'), 'off\n');
    write(join(engine, 'state/cloud-logins.json'), '{"aws":"on","gcloud":"off","azure":"yes","other":"on"}');
    let s = await json(['status', '--json']);
    assert.equal(s.updateCheck, 'off'); assert.deepEqual(s.cloudLogins, { aws: 'on', gcloud: 'off', azure: 'off' });
    write(join(engine, 'state/cloud-logins.json'), '{"aws":"on",');
    assert.deepEqual((await json(['status', '--json'])).cloudLogins, { aws: 'off', gcloud: 'off', azure: 'off' });
    write(join(engine, 'state/cloud-logins.json'), '[1]');
    assert.deepEqual((await json(['status', '--json'])).cloudLogins, { aws: 'off', gcloud: 'off', azure: 'off' });
    write(join(engine, 'state/cloud-logins.json'), '{"aws":"off","gcloud":"on","azure":"on"}');
    assert.deepEqual((await json(['status', '--json'])).cloudLogins, { aws: 'off', gcloud: 'on', azure: 'on' });
    const native = join(home, 'Applications/Agent Guard.app');
    executable(join(native, 'Contents/MacOS/AgentGuard'), 'exit 0\n');
    plist(join(native, 'Contents/Info.plist'), { AGNativeApp: false });
    assert.equal((await json(['status', '--json'])).nativeApp, false);
    plist(join(native, 'Contents/Info.plist'), { AGNativeApp: true });
    assert.equal((await json(['status', '--json'])).nativeApp, true);
    // The applet has the same bundle but a different executable.
    rmFile(join(native, 'Contents/MacOS/AgentGuard')); executable(join(native, 'Contents/MacOS/applet'), 'exit 0\n');
    assert.equal((await json(['status', '--json'])).nativeApp, false);
    // The native app in the Mac's Applications folder counts too.
    const system = join(home, 'SystemApplications/Agent Guard.app');
    executable(join(system, 'Contents/MacOS/AgentGuard'), 'exit 0\n');
    plist(join(system, 'Contents/Info.plist'), { AGNativeApp: true });
    assert.equal((await json(['status', '--json'])).nativeApp, true);
    spawnSync('/bin/rm', ['-rf', join(home, 'SystemApplications')]);
  });

  await check('status without --json prints a short summary; other arguments are usage errors', async () => {
    const r = await run(['status']);
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, /^Agent Guard 2026\.11\.01 \(v2026\.11\.01\), release 2026\.11\.01-test$/m);
    assert.match(r.stdout, /^Cloud logins: aws off, gcloud on, azure on$/m);
    assert.equal((await run(['status', '--bogus'])).status, 2);
    assert.equal((await run(['status', '--json', 'x'])).status, 2);
  });

  await check('status and detect print the JSON failure when detect.zsh is missing', async () => {
    const file = join(release, 'detect.zsh'), saved = readFileSync(file);
    rmFile(file);
    try {
      for (const args of [['status', '--json'], ['detect', '--json']]) {
        const r = await run(args);
        assert.equal(r.status, 1, args.join(' '));
        const failure = JSON.parse(r.stdout);
        assert.deepEqual(Object.keys(failure), ['ok', 'error', 'code']); assert.equal(failure.ok, false); assert.equal(failure.code, 'missing-file');
      }
      assert.equal((await run(['status'])).stdout, '');
    } finally { writeFileSync(file, saved); }
    // A release folder that is not under the engine's releases/ also answers in JSON.
    const stray = join(temp, 'stray/bin');
    mkdirs(temp, 'stray/bin'); copyFileSync(join(root, 'engine/agent-guard'), join(stray, 'agent-guard'));
    const r = spawnSync('/bin/zsh', ['-f', join(stray, 'agent-guard'), 'status', '--json'], { env, encoding: 'utf8' });
    assert.equal(r.status, 1); assert.deepEqual(JSON.parse(r.stdout).code, 'not-installed');
  });

  await check('update --check --json reports available, current and failed lookups', async () => {
    stamp('v2026.11.01');
    assert.deepEqual(await json(['update', '--check', '--json']), { ok: true, status: 'available', installed: 'v2026.11.01', latest: 'v2026.11.05' });
    assert.deepEqual(await json(['update', '--json', '--check']), { ok: true, status: 'available', installed: 'v2026.11.01', latest: 'v2026.11.05' });
    stamp('v2026.11.05');
    assert.deepEqual(await json(['update', '--check', '--json']), { ok: true, status: 'current', installed: 'v2026.11.05', latest: 'v2026.11.05' });
    stamp('v2026.12.01');
    assert.deepEqual(await json(['update', '--check', '--json']), { ok: true, status: 'current', installed: 'v2026.12.01', latest: 'v2026.11.05' });
    response = 'failure';
    assert.deepEqual(await json(['update', '--check', '--json']), { ok: true, status: 'failed', installed: 'v2026.12.01', latest: null });
    response = 'redirect'; stamp('v2026.11.01');
  });

  await check('update --check keeps its text output; --json needs --check', async () => {
    const r = await run(['update', '--check']);
    assert.equal(r.status, 0, r.stderr); assert.equal(r.stdout, 'Agent Guard 2026.11.05 is available.\n');
    stamp('v2026.11.05');
    assert.equal((await run(['update', '--check'])).stdout, 'No newer comparable stable release is available.\n');
    stamp('v2026.11.01'); response = 'failure';
    const failed = await run(['update', '--check']);
    assert.equal(failed.status, 1); assert.equal(failed.stdout, '');
    response = 'redirect';
    for (const args of [['update', '--json'], ['update', '--check', '--json', 'x'], ['update', '--json', '--check', 'x'], ['update', '--to', tag, '--json']]) assert.equal((await run(args)).status, 2, args.join(' '));
  });

  // detect
  const folder = newHome('detect');
  mkdirs(folder, 'Developer/a/.git', 'Developer/b/c/.git', 'Developer/b/c/d/e/.git', 'Developer/node_modules/x/.git', 'Developer/.hidden/y/.git', 'Developer/plain/sub',
    'Developer/b/node_modules/z/.git', 'Developer/b/.cache/w/.git', 'Developer/.dotrepo/.git', 'Developer/b/.dotrepo/.git', 'Projects/p/.git', 'Projects/q/.git', 'Projects/r/s/.git', 'Documents/GitHub/g/.git', 'elsewhere/linked/.git');
  write(join(folder, 'Developer/worktree/.git'), 'gitdir: /somewhere\n');
  symlinkSync(join(folder, 'elsewhere'), join(folder, 'Developer/link'));
  symlinkSync(join(folder, 'elsewhere/linked'), join(folder, 'Projects/linked-repo'));
  const repos = (d) => d.projects.map((p) => [p.path.slice(folder.length + 1), p.repos]);

  await check('detect finds the existing project folders in order with repo counts at depth 1 and 2', () => {
    const r = detectAlone(['--home', folder, '--json']);
    assert.equal(r.status, 0, r.stderr);
    const d = JSON.parse(r.stdout);
    // Developer: a, worktree (a .git file), b/c and the dot-named .dotrepo and b/.dotrepo = 5; node_modules, the
    // children of hidden folders, links and depth 3 do not count. ~/Documents/GitHub is not looked at.
    assert.deepEqual(repos(d), [['Developer', 5], ['Projects', 3]]);
    assert.equal(d.suggested, join(folder, 'Developer'));
    assert.equal(d.ok, true);
  });

  await check('the suggestion is the folder with most repos, first on ties, null with none', () => {
    const tied = newHome('tied');
    mkdirs(tied, 'src/a/.git', 'code/b/.git', 'repos/c/.git', 'repos/d/.git', 'dev/x');
    assert.equal(JSON.parse(detectAlone(['--home', tied, '--json']).stdout).suggested, join(tied, 'repos'));
    mkdirs(tied, 'repos/e/.git');
    mkdirs(tied, 'dev/f/.git', 'dev/g/.git', 'dev/h/.git');
    const d = JSON.parse(detectAlone(['--home', tied, '--json']).stdout);
    assert.deepEqual(d.projects.map((p) => p.path.slice(tied.length + 1)), ['dev', 'code', 'src', 'repos']);
    assert.equal(d.suggested, join(tied, 'dev'));
    const none = newHome('none');
    const e = JSON.parse(detectAlone(['--home', none, '--json']).stdout);
    assert.deepEqual(e.projects, []); assert.equal(e.suggested, null);
  });

  await check('detect lists the OpenCode profile credential folders', () => {
    const h = newHome('credentials');
    mkdirs(h, '.ssh', '.password-store', '.config/git'); write(join(h, '.pypirc'), 'x'); write(join(h, '.config/git/credentials'), 'x');
    symlinkSync(join(h, 'nowhere'), join(h, '.netrc'));
    const d = JSON.parse(detectAlone(['--home', h, '--json']).stdout);
    const expected = ['.ssh', '.gnupg', '.aws', '.git-credentials', '.netrc', '.npmrc', '.secrets', '.docker/config.json', '.kube/config', '.config/git/credentials', '.config/gcloud', '.azure', '.pypirc', '.password-store'];
    assert.deepEqual(d.credentials.map((c) => c.path), expected.map((p) => join(h, p)));
    assert.deepEqual(d.credentials.filter((c) => c.present).map((c) => c.path.slice(h.length + 1)), ['.ssh', '.netrc', '.config/git/credentials', '.pypirc', '.password-store']);
  });

  const cloudOf = (h) => JSON.parse(detectAlone(['--home', h, '--json']).stdout).cloud;
  const expectCloud = (h, want) => {
    const got = cloudOf(h);
    assert.deepEqual(got.map((c) => c.id), ['aws', 'gcloud', 'azure']);
    assert.deepEqual(got.map((c) => c.path), ['.aws', '.config/gcloud', '.azure'].map((p) => join(h, p)));
    for (const [i, [present, used]] of want.entries()) {
      assert.equal(got[i].present, present, got[i].id); assert.equal(got[i].usedByOpenCode, used, got[i].id);
      if (used) assert.match(got[i].reason, /^OpenCode's (config|login store) .*(opencode\.jsonc?|auth\.json)/); else assert.equal(got[i].reason, null);
    }
    return got;
  };

  await check('each cloud provider is detected from the OpenCode config and from its login store', () => {
    const none = newHome('cloud-none');
    expectCloud(none, [[false, false], [false, false], [false, false]]);
    const cases = [
      ['model', { model: 'amazon-bedrock/anthropic.claude' }, 0], ['small_model', { small_model: 'amazon-bedrock/x' }, 0], ['provider key', { provider: { 'amazon-bedrock': { options: { region: 'us-east-1' } } } }, 0],
      ['vertex model', { model: 'google-vertex/gemini' }, 1], ['vertex anthropic', { provider: { 'google-vertex-anthropic': {} } }, 1],
      ['azure model', { model: 'azure/gpt' }, 2], ['azure provider', { provider: { azure: {} } }, 2],
    ];
    for (const [label, config, index] of cases) {
      for (const file of ['opencode.json', 'opencode.jsonc']) {
        const h = newHome(`cloud-${label.replace(/\W/g, '-')}-${file}`);
        mkdirs(h, '.aws');
        write(join(h, '.config/opencode', file), JSON.stringify(config));
        const want = [[true, false], [false, false], [false, false]]; want[index] = [index === 0, true];
        expectCloud(h, want);
      }
    }
    for (const [id, index] of [['amazon-bedrock', 0], ['google-vertex', 1], ['google-vertex-anthropic', 1], ['azure', 2]]) {
      const h = newHome(`auth-${id}`);
      write(join(h, '.local/share/opencode/auth.json'), JSON.stringify({ [id]: { type: 'api', key: 'SECRET-VALUE' }, anthropic: { key: 'SECRET-OTHER' } }));
      const want = [[false, false], [false, false], [false, false]]; want[index] = [false, true];
      const got = expectCloud(h, want);
      assert.match(got[index].reason, /login store .*auth\.json has a /);
    }
    // Other providers do not count.
    const other = newHome('cloud-other');
    write(join(other, '.config/opencode/opencode.json'), JSON.stringify({ model: 'anthropic/claude', provider: { openai: {} } }));
    write(join(other, '.local/share/opencode/auth.json'), JSON.stringify({ anthropic: {} }));
    expectCloud(other, [[false, false], [false, false], [false, false]]);
  });

  await check('detect reads .jsonc comments and trailing commas, and never prints a value', () => {
    const h = newHome('jsonc');
    write(join(h, '.config/opencode/opencode.jsonc'), `{
  // the provider key: "azure" in a comment names nothing
  "$schema": "https://opencode.ai/config.json",
  /* block comment { "model": "azure/x" } */
  "model": "anthropic/claude",
  "provider": {
    "amazon-bedrock": { "options": { "apiKey": "SECRET-//-VALUE", "note": "has \\" quote // not a comment", }, },
  },
}
`);
    write(join(h, '.local/share/opencode/auth.json'), '{"google-vertex": {"key": "SECRET-AUTH-VALUE"}}');
    const r = detectAlone(['--home', h, '--json']);
    assert.doesNotMatch(r.stdout, /SECRET/);
    const got = JSON.parse(r.stdout).cloud;
    assert.deepEqual(got.map((c) => c.usedByOpenCode), [true, true, false]);
  });

  await check('an invalid or unreadable OpenCode config gives usedByOpenCode false', () => {
    const h = newHome('invalid');
    write(join(h, '.config/opencode/opencode.json'), '{ "model": "azure/x", ');
    write(join(h, '.config/opencode/opencode.jsonc'), '[1, 2]');
    write(join(h, '.local/share/opencode/auth.json'), 'not json at all');
    expectCloud(h, [[false, false], [false, false], [false, false]]);
    write(join(h, '.config/opencode/opencode.json'), '{"model": 7, "provider": "azure", "small_model": null}');
    write(join(h, '.local/share/opencode/auth.json'), '["azure"]');
    expectCloud(h, [[false, false], [false, false], [false, false]]);
  });

  await check('detect reports where OpenCode is', () => {
    const h = newHome('opencode');
    assert.deepEqual(JSON.parse(detectAlone(['--home', h, '--json']).stdout).opencode, { cli: null, app: null });
    executable(join(h, '.opencode/bin/opencode'), 'exit 0\n');
    mkdirs(h, 'Applications/OpenCode.app/Contents/MacOS');
    assert.deepEqual(JSON.parse(detectAlone(['--home', h, '--json']).stdout).opencode, { cli: join(h, '.opencode/bin/opencode'), app: join(h, 'Applications/OpenCode.app') });
    // The guard's own command is never OpenCode.
    const shim = join(h, 'Library/Application Support/AgentGuard/bin');
    executable(join(shim, 'opencode'), 'exit 0\n');
    const r = detectAlone(['--home', h, '--json'], { env: { PATH: `${shim}:/usr/bin:/bin` } });
    assert.equal(JSON.parse(r.stdout).opencode.cli, join(h, '.opencode/bin/opencode'));
  });

  await check('only absolute PATH entries are searched for the CLI', () => {
    const h = newHome('relative-path');
    executable(join(temp, 'relative-bin/opencode'), 'exit 0\n');
    const r = detectAlone(['--home', h, '--json'], { env: { PATH: 'relative-bin:./relative-bin:/usr/bin:/bin' } });
    assert.equal(JSON.parse(r.stdout).opencode.cli, null);
    const a = detectAlone(['--home', h, '--json'], { env: { PATH: `${join(temp, 'relative-bin')}:/usr/bin:/bin` } });
    assert.equal(JSON.parse(a.stdout).opencode.cli, join(temp, 'relative-bin/opencode'));
  });

  await check('config files are read only up to 1 MiB, through links, and only as one complete document', () => {
    const doc = '{"model": "azure/x"}';
    const used = (h) => JSON.parse(detectAlone(['--home', h, '--json']).stdout).cloud[2].usedByOpenCode;
    const h = newHome('size');
    const conf = join(h, '.config/opencode/opencode.json');
    write(conf, doc); assert.equal(used(h), true);
    write(conf, doc + ' '.repeat(1048576)); assert.equal(used(h), false, 'a file over 1 MiB');
    write(conf, doc + ' '.repeat(1048576 - doc.length)); assert.equal(used(h), true, 'a file of exactly 1 MiB');
    // The limit is on the link's target, not the link.
    write(join(h, 'dotfiles/big.json'), doc + ' '.repeat(2 * 1048576));
    rmFile(conf); symlinkSync(join(h, 'dotfiles/big.json'), conf); assert.equal(used(h), false, 'a link to a big file');
    write(join(h, 'dotfiles/small.json'), doc);
    rmFile(conf); symlinkSync(join(h, 'dotfiles/small.json'), conf); assert.equal(used(h), true, 'a link to a small file');
    for (const text of [doc + ' stray', doc + '\n// comment\n}', doc + doc, doc + ' {"model": "anthropic/x"}', '// c\n' + doc + ' ,']) {
      rmFile(conf); write(conf, text); assert.equal(used(h), false, text);
    }
    rmFile(conf); write(conf, '// c\n' + doc + '\n/* end */\n'); assert.equal(used(h), true, 'comments around one document');
    const auth = join(h, '.local/share/opencode/auth.json');
    rmFile(conf);
    write(auth, '{"azure": {}} stray'); assert.equal(used(h), false);
    write(auth, '{"azure": {}}' + ' '.repeat(1048576)); assert.equal(used(h), false);
    write(auth, '{"azure": {}}'); assert.equal(used(h), true);
  });

  await check('standalone detect uses $HOME without --home, and refuses a bad home or usage', () => {
    const r = detectAlone(['--json'], { env: { PATH: '/usr/bin:/bin', HOME: folder } });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(JSON.parse(r.stdout).suggested, join(folder, 'Developer'));
    for (const args of [['--home', 'relative', '--json'], ['--home', join(temp, 'missing'), '--json']]) {
      const bad = detectAlone(args);
      assert.equal(bad.status, 1); assert.deepEqual(JSON.parse(bad.stdout), { ok: false, error: 'no usable home folder', code: 'bad-home' });
    }
    assert.equal(detectAlone(['--bogus']).status, 2); assert.equal(detectAlone(['--home']).status, 2);
    const text = detectAlone(['--home', folder]);
    assert.equal(text.status, 0, text.stderr); assert.match(text.stdout, /^Suggested folder: .*\/Developer$/m);
  });

  await check('agent-guard detect passes the account home and rejects other arguments', async () => {
    const mine = await json(['detect', '--json']);
    const alone = JSON.parse(detectAlone(['--home', home, '--json']).stdout);
    assert.deepEqual(mine, alone);
    assert.equal(mine.ok, true);
    const text = await run(['detect']); assert.equal(text.status, 0, text.stderr); assert.match(text.stdout, /^Project folders: /m);
    for (const args of [['detect', '--home', folder], ['detect', '--json', 'x']]) assert.equal((await run(args)).status, 2, args.join(' '));
    assert.match((await run(['--help'])).stdout, /^  status .*\n  detect /m);
  });

  console.log(`${checks} status and detection checks passed; fixtures: ${temp}`);
} finally {
  server.closeAllConnections(); await new Promise((done) => server.close(done));
}

function rmStamp() { spawnSync('/bin/rm', ['-f', join(engine, 'state/stamp.json')]); }
function rmFile(path) { spawnSync('/bin/rm', ['-f', path]); }
