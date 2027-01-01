import assert from 'node:assert/strict';
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { spawnSync } from 'node:child_process';
import { stage, layoutWithChecker } from './engines/zsh.mjs';
import { quote } from './fixture-home.mjs';
import './peer-discovery.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const run = mkdtempSync(join(root, 'test/.run-peers-'));
const home = join(run, 'home'), tree = join(run, 'source');
const engine = join(home, 'Library/Application Support/AgentGuard');
const project = join(home, 'Projects/app'), bin = join(home, '.local/bin');
for (const p of [home, tree, project, bin, join(home, 'Agent Guard'),
                 join(home, '.config/pi-sandbox-guard'), join(home, '.pi/agent/extensions/pi-sandbox-guard'),
                 join(home, '.codex'), join(home, '.claude'), join(home, '.cursor'), join(home, '.grok')])
  mkdirSync(p, { recursive: true });
stage(root, tree, home);
const release = layoutWithChecker(tree, engine);
writeFileSync(join(home, 'Agent Guard/Guard List.txt'), `ALLOW\n${project}\nREAD ONLY\nDENY\n`);
const peers = ['codex', 'claude', 'cursor-agent', 'grok', 'opencode'];
for (const name of peers) {
  const prefix = name === 'opencode' ? 'if [[ ${1:-} == --version ]]; then print 1.19.3; exit; fi\nif [[ ${1:-} == /* ]]; then exec "$@"; fi\n' : '';
  writeFileSync(join(bin, name), '#!/bin/zsh -f\n' + prefix + 'print -l -- "$@"\n', { mode: 0o755 });
}
const standIn = join(run, 'runtime');
writeFileSync(standIn, '#!/bin/sh\nif [ "$1" = --extension ]; then shift 2; fi\nexec "$@"\n', { mode: 0o755 });
for (const name of ['pi', 'omp']) cpSync(join(tree, 'profiles/pi/launchers/pi'), join(bin, name));
cpSync(join(tree, 'profiles/pi/sandbox/pi-sandbox.sb'), join(bin, 'pi-sandbox.sb'));
cpSync(join(tree, 'profiles/pi/sandbox/pi-sandbox-preamble.zsh'), join(bin, 'pi-sandbox-preamble.zsh'));
writeFileSync(join(home, '.config/pi-sandbox-guard/executables.conf'), `pi=${standIn}\nomp=${standIn}\n`);
writeFileSync(join(home, '.pi/agent/extensions/pi-sandbox-guard/index.ts'), 'export default function () {}\n');
const env = { ...process.env, HOME: home, PATH: bin + ':/usr/bin:/bin:/usr/sbin:/sbin', PI_PROJECT: project,
              AGENT_GUARD_SANDBOXED: '', OPENCODE_SANDBOXED: '', AGENT_GUARD_PEER_PATH: '',
              XDG_CACHE_HOME: '', XDG_CONFIG_HOME: join(home, '.config') };
for (const key of ['CODEX_HOME', 'CLAUDE_CONFIG_DIR', 'GROK_HOME', 'GROK_SANDBOX', 'AGENT_GUARD_RELEASE', 'AGENT_GUARD_CONTEXT']) delete env[key];
writeFileSync(join(home, '.zshenv'), 'path=("$HOME/.local/bin" $path)\nPEER_FIXTURE=home\n');
function launch(parent, command) {
  const args = parent === 'opencode' ? [join(release, 'launch'), 'cli', '/bin/zsh', '-f', '-c', command]
    : [join(bin, parent), '/bin/zsh', '-f', '-c', command];
  return spawnSync('/bin/zsh', args, { cwd: project, env, encoding: 'utf8', timeout: 15000 });
}
// A command Seatbelt stopped, as opposed to one that failed for another reason.
function denied(r, what) {
  assert.notEqual(r.status, 0, what);
  assert.match(r.stderr, /operation not permitted/i, what);
}
for (const parent of ['opencode', 'pi', 'omp']) {
  for (const name of peers) {
    const r = launch(parent, `${name} --model fixture 'prompt with spaces'`);
    assert.equal(r.status, 0, `${parent} -> ${name}: ${r.stderr}\nfixture: ${run}`);
    const argv = r.stdout.trim().split('\n');
    assert.deepEqual(argv.slice(-3), ['--model', 'fixture', 'prompt with spaces']);
    assert.ok(!argv.includes('--force') && !argv.includes('--dangerously-bypass-approvals-and-sandbox'));
    if (name === 'codex') assert.deepEqual(argv.slice(0, 3), ['--no-daemon', '--sandbox', 'danger-full-access']);
    if (name === 'claude') assert.deepEqual(argv.slice(0, 2), ['--settings', '{"sandbox":{"enabled":false}}']);
    if (name === 'grok') assert.deepEqual(argv.slice(0, 2), ['--sandbox', 'off']);
    console.log(`ok ${parent} -> ${name}: discovery, argv and approvals`);
  }
  for (const command of ['codex exec --sandbox read-only', 'codex exec -s workspace-write',
                         'codex exec -sworkspace-write', 'codex exec --full-auto',
                         'codex exec -c sandbox_mode=read-only', 'codex exec --config=sandbox_mode=read-only',
                         'codex exec -csandbox_mode=read-only', 'codex exec -c "sandbox_mode = read-only"',
                         'cursor-agent --sandbox enabled', 'grok --sandbox strict']) {
    const r = launch(parent, command);
    assert.equal(r.status, 2, `${parent}: ${command}\n${r.stderr}`);
    assert.match(r.stderr, /cannot apply/);
  }
  const explicit = launch(parent, 'codex --no-daemon --sandbox danger-full-access exec');
  assert.equal(explicit.status, 0, explicit.stderr);
  assert.equal(explicit.stdout.split('\n').filter(x => x === '--no-daemon').length, 1);
  assert.equal(explicit.stdout.split('\n').filter(x => x === '--sandbox').length, 1);
  const attached = launch(parent, 'codex exec -sdanger-full-access');
  assert.equal(attached.status, 0, attached.stderr);
  assert.equal(attached.stdout.split('\n').filter(x => x === '--sandbox').length, 0);
  const settings = launch(parent, `claude --settings '${JSON.stringify({ env: { PEER_FIXTURE: 'kept' } })}' --model fixture`);
  assert.equal(settings.status, 0, settings.stderr);
  const merged = JSON.parse(settings.stdout.split('\n')[1]);
  assert.equal(merged.env.PEER_FIXTURE, 'kept');
  assert.equal(merged.sandbox.enabled, false);
  assert.equal(launch(parent, `claude --settings '${JSON.stringify({ sandbox: { enabled: true } })}'`).status, 2);
  const literal = launch(parent, 'claude -- --settings');
  assert.equal(literal.status, 0, literal.stderr);
  assert.deepEqual(literal.stdout.trim().split('\n').slice(-2), ['--', '--settings']);
  for (const command of ['codex --remote exec', 'opencode run --attach=http://localhost:4096', 'opencode attach http://localhost:4096', 'opencode run --server=http://localhost:4096',
                         'opencode --print-logs attach http://localhost:4096', 'opencode --log-level ERROR attach http://localhost:4096',
                         'opencode --print-logs --pure attach http://localhost:4096']) {
    const r = launch(parent, command);
    assert.equal(r.status, 2, r.stderr);
    assert.match(r.stderr, /must execute locally/);
  }
  for (const relative of ['.codex/installation_id', '.codex/state_5.sqlite', '.codex/logs_2.sqlite-wal', '.codex/state_5.sqlite-journal', '.claude/debug/test', '.cursor/chats/test', '.grok/sessions/test', '.local/share/opencode/test']) {
    const path = join(home, relative);
    mkdirSync(dirname(path), { recursive: true });
    const r = launch(parent, `/usr/bin/touch ${quote(path)}`);
    assert.equal(r.status, 0, `${parent}: runtime ${relative}\n${r.stderr}`);
  }
  // Claude saves ~/.claude.json by writing .claude.json.tmp.<pid>.<hex> and renaming it over the file.
  const claudeState = join(home, '.claude.json'), claudeTemp = join(home, '.claude.json.tmp.41191.23da383e3f70');
  writeFileSync(claudeState, '{}');
  const saved = launch(parent, `/usr/bin/touch ${quote(claudeTemp)} && /bin/mv ${quote(claudeTemp)} ${quote(claudeState)}`);
  assert.equal(saved.status, 0, `${parent}: Claude's atomic save\n${saved.stderr}`);
  // It holds ~/.claude.json.lock (a folder, refreshed while held) around each save; nothing can be created inside it.
  const claudeLock = join(home, '.claude.json.lock');
  const lockMade = launch(parent, `/bin/mkdir ${quote(claudeLock)}`);
  assert.equal(lockMade.status, 0, `${parent}: Claude's lock folder\n${lockMade.stderr}`);
  const lockRefreshed = launch(parent, `/usr/bin/touch ${quote(claudeLock)}`);
  assert.equal(lockRefreshed.status, 0, `${parent}: Claude's lock refresh\n${lockRefreshed.stderr}`);
  const lockChild = launch(parent, `/bin/mkdir ${quote(claudeLock + '/x')}`);
  denied(lockChild, `${parent}: nothing may be created inside the lock folder`);
  assert.ok(!existsSync(join(claudeLock, 'x')));
  const lockReleased = launch(parent, `/bin/rmdir ${quote(claudeLock)}`);
  assert.equal(lockReleased.status, 0, `${parent}: Claude's lock release\n${lockReleased.stderr}`);
  assert.ok(!existsSync(claudeLock));
  for (const relative of ['.codex/shell_snapshots/test', '.codex/memories_1.sqlite', '.codex/archived_sessions/state_5.sqlite', '.codex/backup/.codex/state_5.sqlite', '.claude/session-env/test', '.claude/shell-snapshots/test',
                          '.claude.json.backup', '.claude.json.lock.x', '.claude.json.tmp.x', '.claude.json.tmp.1.ab/nested']) {
    mkdirSync(dirname(join(home, relative)), { recursive: true });
    denied(launch(parent, `/usr/bin/touch ${quote(join(home, relative))}`), `${parent}: ${relative} must not be writable`);
  }
  // The other harnesses' policy and executable files stay write-protected whatever they grant to runtime state.
  for (const relative of ['.claude/settings.json', '.claude/settings.local.json', '.claude/hooks/hook.sh', '.claude/commands/c.md',
                          '.codex/config.toml', '.codex/rules/default.rules', '.codex/hooks.json', '.cursor/cli-config.json', '.cursor/mcp.json',
                          '.grok/config.toml', '.grok/sandbox.toml', '.grok/requirements.toml', '.grok/managed_config.toml', '.grok/trusted_folders.toml',
                          '.grok/hooks/hook.json', '.grok/hooks-paths', '.grok/bin/grok', '.grok/downloads/grok-1', '.grok/vendor/rg', '.grok/bundled/s', '.grok/bundles/s']) {
    mkdirSync(dirname(join(home, relative)), { recursive: true });
    denied(launch(parent, `/usr/bin/touch ${quote(join(home, relative))}`), `${parent}: ${relative} must not be writable`);
  }
  for (const path of [join(release, 'peers/codex'), join(home, '.codex/config.toml'), join(home, 'outside')]) {
    denied(launch(parent, `/usr/bin/touch ${quote(path)}`), `${parent}: protected write ${path}`);
  }
  assert.equal(launch(parent, `/usr/bin/touch ${quote(join(project, 'edited'))}`).status, 0);
  const shell = launch(parent, `${quote(process.execPath)} ${quote(join(root, 'test/peer-shell.mjs'))} ${quote(join(release, 'profiles/opencode/plugin.js'))}`);
  assert.equal(shell.status, 0, shell.stdout + shell.stderr);
  process.stdout.write(shell.stdout);
  console.log(`ok ${parent}: explicit restrictions, runtime writes and containment`);
}
const opencodeFile = join(bin, 'opencode');
const v1Stub = readFileSync(opencodeFile, 'utf8');
// OpenCode's updater cannot run inside a session: upgrade on 1 and 2, update on 2 only.
const refusal = /(^|\n)agent-guard: Updates cannot run from an agent session\. Quit the session, then run opencode upgrade in Terminal\. Agent Guard may also offer the update at your next launch\.\n$/;
for (const parent of ['opencode', 'pi', 'omp']) {
  for (const command of ['opencode upgrade', 'opencode --print-logs upgrade 1.2.3']) {
    const r = launch(parent, command);
    assert.equal(r.status, 2, `${parent}: ${command}\n${r.stderr}`);
    assert.match(r.stderr, refusal);
    assert.equal(r.stdout, '');
  }
  for (const command of ['opencode update', 'opencode upgrade --help', 'opencode run upgrade']) {
    const r = launch(parent, command);
    assert.equal(r.status, 0, `${parent}: ${command}\n${r.stderr}`);
    assert.equal(r.stdout.trim().split('\n').pop(), command.split(' ').pop());
  }
}
console.log('ok V1 peer commands refuse opencode upgrade and run opencode update');
writeFileSync(opencodeFile, v1Stub.replace('print 1.19.3', 'print 2.0.32').replace('if [[ ${1:-} == /* ]]', '[[ ${1:-} == --standalone ]] && shift\nif [[ ${1:-} == /* ]]'));
for (const parent of ['opencode', 'pi', 'omp']) {
  for (const command of ['opencode upgrade', 'opencode update', 'opencode --pure update 1.2.3']) {
    const r = launch(parent, command);
    assert.equal(r.status, 2, `${parent}: ${command}\n${r.stderr}`);
    assert.match(r.stderr, refusal);
  }
  const help = launch(parent, 'opencode update --help');
  assert.equal(help.status, 0, help.stderr);
  assert.deepEqual(help.stdout.trim().split('\n'), ['update', '--help']);
  const result = launch(parent, 'opencode run --model fixture hello');
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(result.stdout.trim().split('\n'), ['run', '--standalone', '--model', 'fixture', 'hello']);
  const attach = launch(parent, 'opencode --print-logs attach http://localhost:4096');
  assert.equal(attach.status, 2, attach.stderr);
  assert.match(attach.stderr, /must execute locally/);
}
writeFileSync(opencodeFile, v1Stub);
// Outside an OpenCode session the plugin has no rules snapshot, so the peer runs it unguarded under the parent's sandbox.
writeFileSync(opencodeFile, v1Stub.replace('print -l -- "$@"', 'print -- "${AGENT_GUARD_OUTER_SANDBOX:-unset} ${AGENT_GUARD_BYPASS:-unset} ${AGENT_GUARD_CONTEXT:+context}"'));
for (const parent of ['opencode', 'pi', 'omp']) {
  const r = launch(parent, 'opencode run hello');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout.trim(), parent === 'opencode' ? 'unset unset context' : '1 1');
}
writeFileSync(opencodeFile, v1Stub);
// That unguarded plugin still puts the parent's peer wrappers first for Bash.
const outerProbe = `const { AgentGuard } = await import(process.argv[1]); const h = await AgentGuard({ directory: process.cwd() });
const args = { command: 'pwd' }, output = { env: {} }; const call = { sessionID: 'session', callID: 'call' }; await h['tool.execute.before']({ tool: 'bash', ...call }, { args }); await h['shell.env'](call, output); console.log(JSON.stringify([args.command, output.env]));`;
for (const parent of ['pi', 'omp']) {
  const r = launch(parent, `AGENT_GUARD_OUTER_SANDBOX=1 AGENT_GUARD_BYPASS=1 ${quote(process.execPath)} --input-type=module -e ${quote(outerProbe)} ${quote(pathToFileURL(join(release, 'profiles/opencode/plugin.js')).href)}`);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  const [command, shell] = JSON.parse(r.stdout.trim().split('\n').pop());
  assert.equal(command, 'pwd', parent);
  assert.ok(shell.PATH.startsWith(join(release, 'peers') + ':') && shell.ZDOTDIR === join(release, 'peers/startup'), `${parent}: peer wrappers first`);
}
console.log('ok V2 peer commands use private servers under all parent policies');
mkdirSync(join(home, '.opencode/bin'), { recursive: true });
renameSync(join(bin, 'opencode'), join(home, '.opencode/bin/opencode'));
const fallback = launch('pi', 'opencode --version');
assert.equal(fallback.status, 0, fallback.stderr);
assert.equal(fallback.stdout, '1.19.3\n');
console.log('ok OpenCode discovery outside PATH');
const outside = spawnSync(join(release, 'peers/codex'), ['--model', 'fixture'], { env, encoding: 'utf8' });
assert.equal(outside.status, 0, outside.stderr);
assert.equal(outside.stdout, '--model\nfixture\n');
console.log('ok outside-guard argv unchanged');
console.log(`Reports: ${run}`);
