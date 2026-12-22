import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';

// Runs inside a guarded session of peers.mjs, whose ~/.zshenv puts the native CLIs first and sets PEER_FIXTURE, unexported so that no shell inherits it.
const plugin = process.argv[2];
const { AgentGuard } = await import(pathToFileURL(plugin).href);
const release = dirname(dirname(dirname(plugin))), wrappers = join(release, 'peers'), startup = join(wrappers, 'startup');
const v1 = await AgentGuard({ directory: process.cwd() });
const v2 = await AgentGuard({ directory: process.cwd(), peerShell: true });
let calls = 0;
const check = async (hooks, command) => {
  const callID = `call-${++calls}`, args = { command, workdir: process.cwd() };
  await hooks['tool.execute.before']({ tool: 'bash', callID }, { args });
  return { callID, command: args.command };
};
const prefix = `export PATH='${wrappers}':$PATH\n`;
const oldPrefix = prefix.replace(/\/releases\/[^/]+\/peers/, '/releases/0.0.0-older/peers');
const user = "export PATH='/tmp/user-peers':$PATH\npwd";
for (const hooks of [v1, v2]) {
  assert.equal((await check(hooks, prefix + prefix + 'pwd')).command, 'pwd', 'copied current-release exports are removed');
  assert.equal((await check(hooks, oldPrefix + prefix + 'pwd')).command, 'pwd', 'copied old-release exports are removed');
  assert.equal((await check(hooks, user)).command, user, 'user exports remain intact');
}
// Each host's own order: the command is checked, the hook returns the shell's environment, the shell starts.
const hosts = {
  'OpenCode 1': async (command, shell, base) => {
    const checked = await check(v1, command), output = { env: {} };
    for (const name of ['ZDOTDIR', 'BASH_ENV']) if (base[name] === undefined) delete process.env[name]; else process.env[name] = base[name];
    await v1['shell.env']({ cwd: process.cwd(), callID: checked.callID }, output);
    return { command: checked.command, env: { ...base, ...output.env } };
  },
  'OpenCode 2': async (command, shell, base) => {
    const event = { command: (await check(v2, command)).command, cwd: process.cwd(), timeout: 0, shell, env: { ...base } };
    v2['shell.create.before'](event);
    return event;
  },
};
const lookup = 'command -v codex; echo "${ZDOTDIR-unset} ${BASH_ENV-unset} ${AGENT_GUARD_ZDOTDIR-unset} ${AGENT_GUARD_BASH_ENV-unset} ${PEER_FIXTURE-unset}"';
const custom = mkdtempSync(join(process.cwd(), 'startup-'));
// A startup file may return early and change options.
writeFileSync(join(custom, '.zshenv'), 'emulate sh\nsetopt ksh_arrays\nPEER_FIXTURE=read PATH="$HOME/.local/bin:$PATH"\nreturn 1\n');
writeFileSync(join(custom, 'bash-env'), 'set -e\nPEER_FIXTURE=read PATH="$HOME/.local/bin:$PATH"\nreturn 1\n');
const own = { ZDOTDIR: custom, BASH_ENV: '$PEER_DIR/bash-env' };
for (const [host, prepare] of Object.entries(hosts)) {
  const start = async (shell, command, extra = {}) => {
    const { command: shown, env } = await prepare(command, shell, { ...process.env, ZDOTDIR: undefined, BASH_ENV: undefined, PEER_DIR: custom, ...extra });
    assert.equal(shown, command, `${host}: the command keeps the agent's text`);
    // As OpenCode does, without a standard input: bash skips BASH_ENV for a socket.
    return spawnSync(shell, [...(shell === '/bin/zsh' ? ['+o', 'nomatch'] : []), '-c', shown], { env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  };
  for (const [shell, extra, expected] of [
    ['/bin/zsh', {}, 'unset unset unset unset home'],
    ['/bin/zsh', own, `${custom} $PEER_DIR/bash-env unset unset read`],
    ['/bin/bash', {}, 'unset unset unset unset unset'],
    ['/bin/bash', own, `${custom} $PEER_DIR/bash-env unset unset read`],
    ['/bin/bash', { BASH_ENV: '/nonexistent' }, 'unset /nonexistent unset unset unset'],
  ]) {
    const result = await start(shell, lookup, extra), label = `${host}, ${shell}, ${JSON.stringify(extra)}`;
    assert.deepEqual([result.stdout.trim().split('\n'), result.stderr], [[join(wrappers, 'codex'), expected], ''], label);
  }
  for (const shell of ['/bin/zsh', '/bin/bash']) assert.equal((await start(shell, 'set -e; (exit 5); true')).status, 5, 'exit status');
  assert.match((await start('/bin/zsh', 'no-such-command')).stderr, /^zsh:1: /, 'errors name the agent\'s own line');
  console.log(`ok ${host}: zsh and bash read the user's startup file and put the peer wrappers first without changing the command`);
}
// OpenCode 1 also calls its hook for the user's `!` commands and for terminals, which the guard never checked.
for (const info of [{ callID: 'user' }, {}]) {
  const output = { env: {} };
  await v1['shell.env']({ cwd: process.cwd(), ...info }, output);
  assert.deepEqual(output.env, {}, 'only the agent\'s own commands are changed');
}
// OpenCode 2 names the shell, so another one gets PATH alone.
for (const [shell, expected] of [
  ['/opt/homebrew/bin/zsh-5.9', { PATH: `${wrappers}:/usr/bin`, ZDOTDIR: startup, AGENT_GUARD_ZDOTDIR: undefined }],
  ['/opt/homebrew/bin/bash', { PATH: `${wrappers}:/usr/bin`, BASH_ENV: join(startup, 'bash'), AGENT_GUARD_BASH_ENV: undefined }],
  ['/opt/homebrew/bin/fish', { PATH: `${wrappers}:/usr/bin` }],
]) {
  const event = { command: 'pwd', shell, env: { PATH: '/usr/bin' } };
  v2['shell.create.before'](event);
  assert.deepEqual([event.command, event.env], ['pwd', expected], shell);
}
const remote = { command: 'pwd', shell: '/bin/zsh', env: { TERM: 'dumb' } };
v2['shell.create.before'](remote);
assert.deepEqual(remote, { command: 'pwd', shell: '/bin/zsh', env: { TERM: 'dumb' } }, 'a remote environment is left alone');
console.log('ok OpenCode shells: copied Guard exports, user commands, other shells and remote environments');
