import { existsSync, readFileSync, statSync } from 'node:fs';
import { isAbsolute, join, resolve } from 'node:path';
import { repositoryDelete } from './repository.mjs';

const shellTools = new Set(['Bash', 'bash', 'Shell', 'run_terminal_command', 'run_terminal_cmd', 'monitor']);

async function check() {
  const event = JSON.parse(readFileSync(0, 'utf8'));
  if (typeof event?.toolName !== 'string' || !event.toolName) throw new Error('missing tool name');
  if (!shellTools.has(event.toolName)) return;
  if (event.toolInputTruncated === true) throw new Error('the shell tool input was truncated');
  const input = event.toolInput;
  if (typeof input?.command !== 'string' || !input.command.trim()) throw new Error('missing shell command');

  const [session, level] = process.argv.slice(2);
  const policy = join(session, 'checker');
  if (!existsSync(join(policy, 'rules/rule.json')) || !existsSync(join(policy, 'rules/agent-guard-git/rulebook.json'))) {
    throw new Error('the session policy is missing');
  }
  delete process.env.CC_SAFETY_NET_WORKTREE;
  delete process.env.SAFETY_NET_WORKTREE;
  delete process.env.CC_SAFETY_NET_AUDIT_HOME;
  process.env.CC_SAFETY_NET_HOME = policy;
  process.env.CC_SAFETY_NET_LEVEL = level;
  process.env.CC_SAFETY_NET_PROJECT_TIGHTEN_ONLY = '1';
  const { checkCommand } = await import('../vendor/cc-safety-net/dist/api.js');

  const root = event.workspaceRoot ?? event.cwd;
  if (typeof root !== 'string' || !isAbsolute(root)) throw new Error('missing workspace directory');
  const cwd = resolve(root, event.cwd ?? '.');
  const workdir = input.workdir ?? input.working_directory ?? input.cwd ?? '.';
  if (typeof workdir !== 'string' || !workdir.trim()) throw new Error('invalid shell working directory');
  const folder = resolve(cwd, workdir);
  if (!statSync(folder).isDirectory()) throw new Error('the shell working directory is unavailable');
  const probe = checkCommand({ command: 'git config core.hooksPath agent-guard-probe', cwd });
  if (probe.ruleId !== 'custom.agent-guard-git/hooks-path') throw new Error('the session policy did not load');

  // Keep the project policy anchored in the session when a tool selects a cwd.
  const quoted = "'" + folder.replaceAll("'", "'\\''") + "'";
  const command = folder === cwd ? input.command : `cd ${quoted} && ${input.command}`;
  const result = checkCommand({ command, cwd });
  if (result.kind === 'deny') return `${result.reason} (rule ${result.ruleId})`;
  if (result.kind !== 'allow') throw new Error('the checker returned an unknown decision');
  const repository = repositoryDelete(checkCommand, input.command, [folder]);
  if (repository) return `Deleting ${repository} requires confirmation. Run the command in a separate terminal.`;
}

try {
  const reason = await check();
  console.log(JSON.stringify(reason ? { decision: 'deny', reason } : { decision: 'allow' }));
  if (reason) process.exitCode = 2;
} catch (error) {
  console.log(JSON.stringify({ decision: 'deny', reason: `Agent Guard could not check this shell call: ${error.message}` }));
  process.exitCode = 2;
}
