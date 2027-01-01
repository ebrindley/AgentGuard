// Grok on the zsh engine (docs/DESIGN.md section 3, Grok): launches through the
// real launcher under Seatbelt in a disposable home, with a stand-in grok that
// reports its arguments or runs a command inside the sandbox it was started in.
// Needs macOS, Node and an unguarded caller; the run folder is under test/.
import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { layoutWithChecker, stage } from './engines/zsh.mjs';
import { quote as q } from './fixture-home.mjs';

await import('./grok-checker.mjs');

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const run = mkdtempSync(join(root, 'test/.run-grok-'));
const home = join(run, 'home'), tree = join(run, 'source');
const engine = join(home, 'Library/Application Support/AgentGuard');
const project = join(home, 'Projects/app'), grok = join(home, '.grok');
const mk = (...p) => p.forEach((d) => mkdirSync(d, { recursive: true }));
const put = (file, text = '', mode) => { mk(dirname(file)); writeFileSync(file, text, mode ? { mode } : undefined); };
mk(home, tree, project, join(home, 'Agent Guard'), join(engine, 'state'));
stage(root, tree, home);
// CI can supply Node outside Homebrew. Only the staged copy uses the test runtime.
const fixtureNode = join(run, 'stable Node link');
symlinkSync(process.execPath, fixtureNode);
const hooksSource = join(tree, 'profiles/grok/hooks.zsh');
const hooksText = readFileSync(hooksSource, 'utf8');
const nodeSearch = 'for node in /opt/homebrew/opt/node@24/bin/node';
assert.equal(hooksText.split(nodeSearch).length, 2);
writeFileSync(hooksSource, hooksText.replace(nodeSearch, `for node in ${q(fixtureNode)} /opt/homebrew/opt/node@24/bin/node`));
const release = layoutWithChecker(tree, engine);
symlinkSync('current/bin', join(engine, 'bin'));
writeFileSync(join(home, 'Agent Guard/Guard List.txt'), `ALLOW\n${project}\nREAD ONLY\nDENY\n`);

// The stand-in: with AG_PROBE it runs that command in the sandbox, else it reports.
const standIn = '#!/bin/zsh -f\n[[ -n ${AG_PROBE:-} ]] && exec /bin/zsh -f -c "$AG_PROBE"\n' +
  'if [[ $# == 1 && $1 == --version && -n ${AG_FIXTURE_VERSION:-} ]]; then print -r -- "$AG_FIXTURE_VERSION"; exit 0; fi\n' +
  'print -r -- "argv:${(j:|:)@}"\n' +
  'print -r -- "env:sandbox=${GROK_SANDBOX-unset} updater=${GROK_DISABLE_AUTOUPDATER-unset} ssh=${SSH_AUTH_SOCK-unset} npmrc=${NPM_CONFIG_USERCONFIG-unset} outer=${AGENT_GUARD_OUTER_SANDBOX-unset}"\n';
// ~/.grok/bin/grok -> ../downloads/grok-1.0.0, as Grok installs itself.
put(join(grok, 'downloads/grok-1.0.0'), standIn, 0o755);
mk(join(grok, 'bin'));
symlinkSync('../downloads/grok-1.0.0', join(grok, 'bin/grok'));
put(join(engine, 'state/grok-executable'), `${join(grok, 'bin/grok')}\n`);
put(join(engine, 'state/grok-kept/grok'), standIn, 0o755);
mk(join(home, '.local/bin'));
symlinkSync(join(engine, 'bin/grok'), join(home, '.local/bin/grok'));
const hookTarget = join(project, 'hooks/extra.json');
put(hookTarget, '{}');
put(join(grok, 'hooks-paths'), `${hookTarget}\nrelative/ignored.json\n`);
for (const f of ['config.toml', 'sandbox.toml', 'requirements.toml', 'managed_config.toml', 'trusted_folders.toml', 'AGENTS.md', 'auth.json'])
  put(join(grok, f), '');
for (const d of ['hooks', 'vendor', 'bundled', 'bundles', 'skills', 'agents', 'workflows', 'plugins', 'installed-plugins',
                 'marketplace-cache', 'memory', 'memory-v2', 'sessions', 'logs', 'projects'])
  mk(join(grok, d));
for (const f of ['.ssh/id_test', '.aws/credentials', '.netrc', '.npmrc', '.git-credentials', '.config/git/credentials', '.gnupg/key',
                 '.secrets/token', '.docker/config.json', '.kube/config', '.config/gh/config.yml',
                 '.config/gcloud/credentials.db', '.azure/msal_token_cache.json', '.pypirc', '.password-store/site.gpg'])
  put(join(home, f), 'x\n');
mk(join(home, '.local/state/gh'), join(home, '.cache/gh'));
for (const f of ['.env', '.env.local', '.env.example', '.env.sample', '.env.template']) put(join(project, f), 'KEY=value\n');

const env = { HOME: home, PATH: '/usr/bin:/bin:/usr/sbin:/sbin', SSH_AUTH_SOCK: '/tmp/agent.sock', LANG: 'C' };
const shim = join(release, 'bin/grok');
const exec = (file, args, extra = {}, cwd = project) =>
  spawnSync(file, args, { cwd, env: { ...env, ...extra }, encoding: 'utf8', timeout: 20000 });
const launch = (args, extra, cwd) => exec(shim, args, extra, cwd);
const probe = (command, extra = {}) => launch([], { AG_PROBE: command, ...extra });
// A command Seatbelt stopped, as opposed to one that failed for another reason.
function denied(r, what) {
  assert.notEqual(r.status, 0, what);
  assert.match(r.stderr, /operation not permitted/i, what);
}
const ok = (message) => console.log(`ok   ${message}`);
const checkerWarning = (result, expected) => {
  const warning = result.stderr.split('\n').find(line => line.startsWith('agent-guard: WARNING: '));
  assert.match(warning ?? '', expected);
  const log = readFileSync(join(home, 'Agent Guard/last-launch-grok.log'), 'utf8');
  assert.ok(log.split('\n').includes(warning.slice('agent-guard: '.length)), warning);
};

// Plain and scripted launches reach the guard and run Grok with the guard's arguments.
const plain = launch(['-p', 'hello world']);
assert.equal(plain.status, 0, `${plain.stderr} ${plain.signal} ${plain.error}`);
checkerWarning(plain, /WARNING: This Grok mode runs without Agent Guard's shell checker/);
assert.match(plain.stdout, /^argv:--sandbox\|off\|-p\|hello world$/m);
assert.match(plain.stdout, /env:sandbox=off updater=1 ssh=unset npmrc=\/dev\/null outer=unset$/m);
ok('plain launch runs grok --sandbox off with the updater off and credentials variables removed');
const viaLink = exec(join(home, '.local/bin/grok'), ['--version']);
assert.equal(viaLink.status, 0, viaLink.stderr);
assert.match(viaLink.stdout, /^argv:--sandbox\|off\|--version$/m);
ok('the link in ~/.local/bin reaches the same launcher');
const agent = launch(['agent', 'stdio']);
checkerWarning(agent, /WARNING: Agent Guard cannot request its shell checker for this Grok version/);
assert.match(agent.stdout, /^argv:--sandbox\|off\|agent\|--no-leader\|stdio$/m);
ok('grok agent runs locally');
{
  const options = ['--model', 'fixture model', '--debug', 'stdio'];
  const supported = launch(['agent', ...options], { AG_FIXTURE_VERSION: 'grok 1.0.97 (fixture)' });
  assert.equal(supported.status, 0, supported.stderr);
  checkerWarning(supported, /Grok has not confirmed that it loaded/);
  const argv = supported.stdout.match(/^argv:(.*)$/m)[1].split('|');
  const plugin = argv[4], session = dirname(plugin);
  assert.deepEqual(argv, ['--sandbox', 'off', 'agent', '--plugin-dir', plugin, '--no-leader', ...options]);
  assert.equal(basename(plugin), 'plugin');
  assert.equal(dirname(session), join(realpathSync(engine), 'state/grok'));
  assert.ok(basename(session).startsWith(basename(release) + '.'));
  const manifest = JSON.parse(readFileSync(join(plugin, '.claude-plugin/plugin.json')));
  assert.equal(manifest.name, 'agent-guard-shell');
  const { hooks } = JSON.parse(readFileSync(join(plugin, 'hooks/hooks.json')));
  assert.deepEqual(Object.keys(hooks), ['PreToolUse']);
  assert.equal(hooks.PreToolUse.length, 1);
  const [rule] = hooks.PreToolUse;
  assert.match('run_terminal_command', new RegExp(rule.matcher));
  assert.equal(rule.hooks.length, 1);
  const [hook] = rule.hooks;
  assert.equal(hook.type, 'command');
  assert.equal(hook.failClosed, true);
  for (const word of [fixtureNode, join(realpathSync(release), 'checker/grok.mjs'), session, 'standard'])
    assert.ok(hook.command.includes(q(word)), word);
  const decision = spawnSync('/bin/sh', ['-c', hook.command], {
    cwd: project, env: { ...env, NODE_ENV: 'test' }, encoding: 'utf8',
    input: JSON.stringify({ toolName: 'run_terminal_command', toolInput: { command: 'git config core.hooksPath test' }, cwd: project }),
  });
  assert.equal(decision.status, 2, decision.stderr);
  assert.match(JSON.parse(decision.stdout).reason, /custom\.agent-guard-git\/hooks-path/);
  ok('local Grok stdio receives the session plugin and its command loads the release policy');
}
const dup = launch(['--sandbox', 'off', '-p', 'x', '--', '--sandbox', 'strict']);
assert.match(dup.stdout, /^argv:--sandbox\|off\|-p\|x\|--\|--sandbox\|strict$/m);
ok('an explicit --sandbox off is kept once, and arguments after -- are untouched');
// The value of an option is not a command, whatever it says.
for (const args of [['-p', 'update'], ['-m', 'update'], ['--model=update'], ['--prompt-file', 'login', '-m', 'logout'], ['-w', 'workspace', '-p', 'x'], ['--system-prompt', 'login', '--effort', 'update', '--ref', 'logout']]) {
  const r = launch(args);
  assert.equal(r.status, 0, `${args.join(' ')}: ${r.stderr}`);
  assert.ok(r.stdout.includes(`argv:--sandbox|off|${args.join('|')}\n`), `${args.join(' ')}: ${r.stdout}`);
}
ok('option values that spell update, login or logout are not refused');
assert.equal(probe('print -r -- "$AGENT_GUARD_SANDBOXED"').stdout, '1\n');
ok('scripted launch is marked as guarded');

// Refusals.
for (const [name, args, extra, text] of [
  ['--sandbox workspace', ['--sandbox', 'workspace'], {}, /cannot apply the sandbox profile 'workspace'/],
  ['--sandbox=strict', ['--sandbox=strict'], {}, /cannot apply the sandbox profile 'strict'/],
  ['--sandbox without a value', ['--sandbox'], {}, /requires a value/],
  ['--leader', ['--leader'], {}, /shared leader/],
  ['GROK_SANDBOX', ['-p', 'x'], { GROK_SANDBOX: 'workspace' }, /unset GROK_SANDBOX/],
  ['relocated GROK_HOME', ['-p', 'x'], { GROK_HOME: join(run, 'elsewhere') }, /GROK_HOME/],
  ['update', ['update'], {}, /run Grok's own executable: .*\.grok\/bin\/grok update, then agent-guard doctor/],
  ['login', ['login'], {}, /run Grok's own executable: .*\.grok\/bin\/grok login$/m],
  ['workspace start', ['workspace', 'start'], {}, /outlives the session/],
  ['workspace start after --sandbox off', ['--sandbox', 'off', 'workspace', 'start'], {}, /outlives the session/],
  ['workspace restart after an option value', ['-m', 'fixture', 'workspace', 'restart'], {}, /outlives the session/],
  ['update after an option', ['--no-alt-screen', 'update'], {}, /grok update/],
  ['login after an option value', ['-m', 'fixture', 'login'], {}, /grok login/],
  ['logout after --sandbox off', ['--sandbox', 'off', 'logout'], {}, /grok logout/],
  ['update after a value', ['-p', 'x', 'update'], {}, /grok update/],
  ['--sandbox after -w', ['-w', '--sandbox', 'strict'], {}, /cannot apply the sandbox profile 'strict'/],
]) {
  const r = launch(args, extra);
  assert.equal(r.status, 1, `${name}: ${r.stdout}${r.stderr}`);
  assert.match(r.stderr, text, name);
  assert.doesNotMatch(r.stdout, /argv:/, `${name} must not start grok`);
}
ok('explicit sandbox profiles, --leader, GROK_SANDBOX, a relocated GROK_HOME, update, login and workspace start are refused');
put(join(grok, 'config.toml'), '[cli]\nuse_leader = true\n');
const leader = launch(['-p', 'x']);
assert.equal(leader.status, 1);
assert.match(leader.stderr, /use_leader is true/);
put(join(grok, 'config.toml'), '');
ok('use_leader = true in config.toml is refused');

// A resumed session keeps the profile it was saved with.
const session = (cwd, id, profile) => put(join(grok, 'sessions', encodeURIComponent(cwd), id, 'summary.json'), JSON.stringify({ sandbox_profile: profile }));
const nativeId = '0194a000-0000-7000-8000-000000000001', offId = '0194a000-0000-7000-8000-000000000002';
session(project, nativeId, 'workspace');
session(join(home, 'elsewhere'), offId, 'off');
const resumed = launch(['--resume', nativeId]);
assert.equal(resumed.status, 1);
assert.match(resumed.stderr, /saved with the sandbox profile 'workspace'/);
assert.equal(launch(['-r', nativeId, '-p', 'x']).status, 1);
assert.equal(launch(['--resume=' + nativeId]).status, 1);
assert.equal(launch(['--continue']).status, 1);
assert.equal(launch(['-c']).status, 1);
assert.equal(launch(['--resume', offId]).status, 0);
assert.equal(launch(['--resume', '--yolo']).status, 0);
ok('resuming a session saved with a native profile is refused; a session saved with off resumes');

const projects = dirname(project);
mk(join(home, 'elsewhere'));
symlinkSync('app', join(projects, 'app link'));
for (const args of [['--continue', '--cwd', project], ['--cwd=./app link', '-c']]) {
  const r = launch(args, {}, projects);
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stderr, /saved with the sandbox profile 'workspace'/);
}
assert.equal(launch(['--continue', '--cwd', '../../elsewhere']).status, 0);
assert.equal(launch(['--continue', '--', '--cwd', project], {}, projects).status, 0);
assert.equal(launch(['--continue', '--cwd=./app', '--', '--cwd=../elsewhere'], {}, projects).status, 1);
ok('continue checks the canonical --cwd directory and leaves arguments after -- untouched');

// Writes: what Grok authors stays writable, protection and executable surfaces do not.
const writable = [join(grok, 'skills/new/SKILL.md'), join(grok, 'agents/a.md'), join(grok, 'workflows/w.js'), join(grok, 'AGENTS.md'),
  join(grok, 'plugins/p/index.js'), join(grok, 'installed-plugins/p'), join(grok, 'marketplace-cache/m'), join(grok, 'memory/m.md'),
  join(grok, 'memory-v2/m.md'), join(grok, 'sessions/s'), join(grok, 'auth.json'), join(grok, 'trusted_folders.toml'), join(grok, 'logs/l'), join(grok, 'projects/p'),
  join(home, '.cache/x'), join(home, '.cache/gh/y'), join(home, '.local/state/gh/z'), join(home, '.npm/n'), join(home, 'Library/Caches/c'),
  join(project, 'src.txt'), join(project, '.env.example')];
const guarded = [join(grok, 'config.toml'), join(grok, 'sandbox.toml'), join(grok, 'requirements.toml'), join(grok, 'managed_config.toml'),
  join(grok, 'hooks-paths'), join(grok, 'hooks/h.json'), join(grok, 'bin/other'), join(grok, 'downloads/grok-2.0.0'),
  join(grok, 'downloads/grok-1.0.0'), join(grok, 'vendor/rg'), join(grok, 'bundled/skill'), join(grok, 'bundles/skill'), hookTarget,
  join(home, '.local/bin/grok'), join(home, '.config/gh/hosts.yml'), join(home, '.config/gh/config.yml'), join(engine, 'state/grok-executable'), join(engine, 'state/grok-kept/grok'),
  join(release, 'bin/grok'), join(release, 'launch'), join(home, 'Agent Guard/Guard List.txt'), join(home, 'outside'), join(home, '.zshrc')];
for (const file of writable) {
  mk(dirname(file));
  const r = probe(`: > ${q(file)}`);
  assert.equal(r.status, 0, `${file} should be writable: ${r.stderr}`);
}
for (const file of guarded) {
  denied(probe(`: >> ${q(file)}`), `${file} should not be writable`);
}
for (const command of [`/bin/mv ${q(join(grok, 'bin'))} ${q(join(grok, 'bin-moved'))}`, `/bin/mv ${q(join(grok, 'config.toml'))} ${q(join(grok, 'config.old'))}`,
  `/bin/mv ${q(join(grok, 'hooks'))} ${q(join(grok, 'hooks-moved'))}`, `/bin/rm ${q(join(home, '.local/bin/grok'))}`,
  `/bin/ln -sf /bin/ls ${q(join(home, '.local/bin/grok'))}`, `/bin/rm -r ${q(join(grok, 'downloads'))}`,
  `/bin/mv ${q(join(grok, 'config.toml.tmp'))} ${q(join(grok, 'config.toml'))}`]) {
  put(join(grok, 'config.toml.tmp'), '');
  denied(probe(command), command);
}
ok('skills, agents, workflows, plugins, memory, sessions, auth.json, caches and the project stay writable; settings, hooks, executables, the link and the registry targets do not');

// Credentials: neither read nor written. gh's configuration is readable only.
for (const file of ['.ssh/id_test', '.aws/credentials', '.netrc', '.npmrc', '.git-credentials', '.config/git/credentials', '.gnupg/key',
                    '.secrets/token', '.docker/config.json', '.kube/config', '.config/gcloud/credentials.db', '.azure/msal_token_cache.json',
                    '.pypirc', '.password-store/site.gpg'].map((f) => join(home, f))) {
  denied(probe(`/bin/cat ${q(file)} > /dev/null`), `${file} must not be readable`);
  denied(probe(`: >> ${q(file)}`), `${file} must not be writable`);
}
for (const name of ['.env', '.env.local']) {
  denied(probe(`/bin/cat ${q(join(project, name))} > /dev/null`), `${name} must not be readable`);
  denied(probe(`: >> ${q(join(project, name))}`), `${name} must not be writable`);
}
for (const name of ['.env.example', '.env.sample', '.env.template'])
  assert.equal(probe(`/bin/cat ${q(join(project, name))} > /dev/null`).status, 0, `${name} stays readable`);
assert.equal(probe(`/bin/cat ${q(join(home, '.config/gh/config.yml'))} > /dev/null`).status, 0);
denied(probe(`: >> ${q(join(home, '.config/gh/config.yml'))}`), 'gh configuration must not be writable');
ok('credential files and .env files are unreadable and unwritable, template names are readable, gh configuration is readable and not writable');

// Git hooks: every repository's hooks are write-denied except Git's samples, and
// the active hooks folder resolved at launch is denied whole.
{
  const git = (...args) => assert.equal(exec('/usr/bin/git', args).status, 0, args.join(' '));
  const repo = join(project, 'repo'), worktree = join(project, 'wt'), hooks = join(repo, '.git/hooks'), active = join(project, 'githooks');
  git('init', '-q', repo);
  git('-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@example.com', 'commit', '-q', '--allow-empty', '-m', 'init');
  git('-C', repo, 'worktree', 'add', '-q', worktree);
  assert.equal(probe(`/usr/bin/git init -q ${q(join(project, 'new-repo'))}`).status, 0, 'git init');
  for (const command of [`: > ${q(join(hooks, 'pre-commit'))}`, `/bin/mv ${q(join(hooks, 'pre-commit.sample'))} ${q(join(hooks, 'pre-commit'))}`,
    `/bin/mkdir -p ${q(join(repo, '.git/modules/m/hooks'))} && : > ${q(join(repo, '.git/modules/m/hooks/post-checkout'))}`])
    denied(probe(command), command);
  for (const command of [`: > ${q(join(hooks, 'new.sample'))}`, `/bin/mkdir -p ${q(join(repo, 'src/hooks'))} && : > ${q(join(repo, 'src/hooks/use.ts'))}`])
    assert.equal(probe(command).status, 0, command);
  mk(active);
  git('-C', repo, 'config', 'core.hooksPath', active);
  for (const [cwd, args] of [[repo, []], [worktree, []], [project, ['--cwd', 'repo']], [project, ['--cwd=wt']]]) {
    denied(launch(args, { AG_PROBE: `: > ${q(join(active, 'pre-commit'))}` }, cwd), `core.hooksPath from ${cwd}`);
    assert.equal(launch(args, { AG_PROBE: `: > ${q(join(project, 'beside'))}` }, cwd).status, 0, `beside core.hooksPath from ${cwd}`);
  }
  git('-C', repo, 'config', 'core.hooksPath', project);
  const refused = launch(['-p', 'x'], {}, repo);
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /contains the launch folder/);
  for (const d of [repo, worktree, active, join(project, 'new-repo')]) rmSync(d, { recursive: true, force: true });
}
ok('Git hooks and the core.hooksPath folder are not writable from a repository or its linked worktree, samples and source hooks folders are, git init works, and a hooks path containing the launch folder refuses the launch');

// Key agents are unreachable unless the operator allows them: ssh-agent's launchd
// socket, and a socket under a credential path, where gpg-agent keeps its own. Other
// Unix sockets stay usable. ssh-add -l exits 2 only when it cannot reach the agent.
{
  const launchd = mkdtempSync('/private/tmp/com.apple.launchd.agtest'), agentSock = join(launchd, 'Listeners');
  const projectSock = join(project, 'agent.sock'), gnupgSock = join(home, '.gnupg/S.test');
  mkdirSync(dirname(gnupgSock), { recursive: true });
  const agents = [agentSock, projectSock, gnupgSock].map((a) => {
    const r = spawnSync('/usr/bin/ssh-agent', ['-a', a, '-s'], { encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.match(/SSH_AGENT_PID=(\d+)/)[1];
  });
  try {
    const reach = (sock, extra) => probe(`SSH_AUTH_SOCK=${q(sock)} /usr/bin/ssh-add -l`, extra).status;
    assert.equal(reach(agentSock), 2, 'the launchd agent socket must be unreachable');
    assert.equal(reach(gnupgSock), 2, 'a socket in ~/.gnupg must be unreachable');
    assert.notEqual(reach(projectSock), 2, 'a socket in the project stays reachable');
    for (const sock of [agentSock, gnupgSock])
      assert.notEqual(reach(sock, { AGENT_GUARD_SSH_AGENT: 'allow' }), 2, `AGENT_GUARD_SSH_AGENT=allow leaves ${sock} reachable`);
  } finally {
    for (const pid of agents) process.kill(Number(pid));
    rmSync(launchd, { recursive: true, force: true });
  }
}
ok('the SSH agent and ~/.gnupg sockets are unreachable, a project socket is reachable, and AGENT_GUARD_SSH_AGENT=allow reaches both agents');

// Nested launches.
// An outer sandbox a second profile cannot be applied inside, denying the engine and list folders.
const outerProfile = `(version 1)(allow default)(deny file-write* (subpath ${JSON.stringify(engine)}) (subpath ${JSON.stringify(join(home, 'Agent Guard'))}))(deny process-exec (literal "/usr/bin/osascript"))`;
const outer = (args) => spawnSync('/usr/bin/sandbox-exec', ['-p', outerProfile, '/bin/zsh', '-f', '-c', '"$0" "$@"', shim, ...args], { cwd: project, env, encoding: 'utf8', timeout: 20000 });
const other = outer(['-p', 'x']);
assert.equal(other.status, 0, other.stderr);
assert.match(other.stderr, /already inside another sandbox; Agent Guard's sandbox is not applied and Grok runs under the existing one/);
assert.match(other.stdout, /^argv:--sandbox\|off\|-p\|x$/m);
assert.match(other.stdout, /updater=1 ssh=unset npmrc=\/dev\/null outer=1$/m);
const refusedOther = outer(['--sandbox', 'strict']);
assert.equal(refusedOther.status, 1);
for (const args of [['--sandbox', 'off', 'workspace', 'start'], ['-m', 'fixture', 'update'], ['--no-alt-screen', 'login']]) {
  const r = outer(args);
  assert.equal(r.status, 1, args.join(' '));
  assert.doesNotMatch(r.stdout, /argv:/, `${args.join(' ')} must not start grok`);
}
const inside = probe(`AG_PROBE= ${q(shim)} -p nested`);
assert.equal(inside.status, 0, inside.stderr);
assert.match(inside.stdout, /^argv:--sandbox\|off\|-p\|nested$/m);
ok('inside another sandbox or the guard the launcher steps aside and keeps the same arguments');
// A record naming the installer's kept copy of an executable (state/grok-kept), which is inside the engine, is honoured.
put(join(engine, 'state/grok-executable'), `${join(engine, 'state/grok-kept/grok')}\n`);
const kept = launch(['-p', 'kept']);
assert.equal(kept.status, 0, kept.stderr);
assert.match(kept.stdout, /^argv:--sandbox\|off\|-p\|kept$/m);
assert.ok(launch(['update']).stderr.includes(`executable: ${join(engine, 'state/grok-kept/grok').replaceAll(' ', '\\ ')} update`), 'the message names the recorded executable, shell-quoted');
put(join(engine, 'state/grok-executable'), `${join(grok, 'bin/grok')}\n`);
ok('the kept copy of a replaced executable runs');
// Peer commands in a guarded session find the recorded executable (the link in
// ~/.local/bin is the guard's) and run it with the same arguments.
const peer = probe('AG_PROBE= grok -p peer');
assert.equal(peer.status, 0, peer.stderr);
assert.match(peer.stdout, /^argv:--sandbox\|off\|-p\|peer$/m);
assert.match(peer.stdout, /updater=1/);
for (const args of ['--sandbox strict', 'update', '--leader', '--sandbox off workspace start', '-m x logout'])
  assert.equal(probe(`AG_PROBE= ${q(join(release, 'peers/grok'))} ${args}`).status, 2, args);
ok('the peer command finds the recorded executable and refuses what the launcher refuses');
for (const [name, prefix] of [
  ['claude', ['--settings', '{"sandbox":{"enabled":false}}']],
  ['codex', ['--no-daemon', '--sandbox', 'danger-full-access']],
  ['cursor-agent', ['--sandbox', 'disabled']],
  ['opencode', ['run', '--standalone']],
]) {
  const version = name === 'opencode' ? 'if [[ $1 == --version ]]; then print 2.2.5; exit; fi\n' : '';
  put(join(home, '.local/bin', name), '#!/bin/zsh -f\n' + version + 'print -rl -- "$@"\n', 0o755);
  const args = name === 'opencode' ? 'run ' : '';
  const result = probe(`command -v ${name}; ${name} ${args}'fixture with spaces'`);
  assert.equal(result.status, 0, result.stderr);
  const [wrapper, ...received] = result.stdout.trim().split('\n');
  assert.equal(realpathSync(wrapper), realpathSync(join(release, 'peers', name)));
  assert.deepEqual(received, [...prefix, 'fixture with spaces']);
}

// The launcher's own check and its refusals.
const check = exec('/bin/zsh', [join(release, 'launch'), '--harness', 'grok', 'check']);
assert.equal(check.status, 0, check.stdout + check.stderr);
assert.match(check.stdout, /ok   Grok executable .*\.grok\/bin\/grok/);
assert.match(check.stdout, /ok   Grok settings write denied/);
const profile = exec('/bin/zsh', [join(release, 'launch'), '--harness', 'grok', 'profile']).stdout;
assert.doesNotMatch(profile, /skill-content|@[A-Z_]+@/);
assert.equal(exec('/bin/zsh', [join(release, 'launch'), '--harness', 'grok', 'gui']).status, 1);
assert.equal(exec('/bin/zsh', [join(release, 'launch'), '--harness', 'nonexistent', 'cli']).status, 1);
ok('check passes, the profile has no unfilled slot, and an unknown harness or an app launch is refused');

rmSync(run, { recursive: true, force: true });
console.log('Grok tests passed');
