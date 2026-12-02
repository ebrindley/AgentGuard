import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync } from 'node:fs';
import { userInfo } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = dirname(dirname(fileURLToPath(import.meta.url)));
// The repository-deletion policy exempts children of the system temp folders.
const fixture = realpathSync(mkdtempSync(join(userInfo().homedir, 'Library/Caches/agentguard-grok-checker-')));
const home = join(fixture, 'home'), release = join(fixture, 'release'), session = join(fixture, 'session');
const cwd = join(fixture, 'project');
try {
  for (const folder of [home, release, join(cwd, 'nested-repo/.git')]) mkdirSync(folder, { recursive: true });
  for (const folder of ['checker', 'vendor']) symlinkSync(join(root, 'engine', folder), join(release, folder));
  symlinkSync(join(root, 'profiles'), join(release, 'profiles'));
  const env = { HOME: home, PATH: '/usr/bin:/bin', NODE_ENV: 'test' };
  const prepared = spawnSync('/bin/zsh', ['-fc', 'source "$1/checker/snapshot.zsh" && ag_checker_snapshot "$2" "$3/checker" "$1" standard',
    '_', release, home, session], { env, encoding: 'utf8' });
  assert.equal(prepared.status, 0, prepared.stderr);
  const shell = command => ({ toolName: 'run_terminal_command', toolInput: { command }, cwd, workspaceRoot: cwd });
  for (const [event, verdict, reason, policy = session] of [
    [shell('git status'), 'allow'],
    [shell('git restore --staged .'), 'allow'],
    [shell('git restore --staged --worktree .'), 'deny', /restore-whole-tree/],
    [{ ...shell('git status'), toolInputTruncated: true }, 'deny', /truncated/],
    [shell('rm -rf nested-repo'), 'deny', /requires confirmation/],
    [shell('git status'), 'deny', /policy is missing/, join(fixture, 'missing')],
    [{ toolName: 'read_file', toolInput: { path: 'note' } }, 'allow'],
  ]) {
    const run = spawnSync(process.execPath, [join(release, 'checker/grok.mjs'), policy, 'standard'],
      { input: JSON.stringify(event), env, encoding: 'utf8' });
    const answer = JSON.parse(run.stdout);
    assert.equal(run.status, verdict === 'deny' ? 2 : 0, run.stderr);
    assert.equal(answer.decision, verdict, JSON.stringify(event));
    if (reason) assert.match(answer.reason, reason);
  }
  console.log('ok   Grok shell hook checks the session policy and refuses incomplete input and repository deletion');
} finally {
  rmSync(fixture, { recursive: true, force: true });
}
