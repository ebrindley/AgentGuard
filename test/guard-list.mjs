// agent-guard list (docs/USAGE.md, Edit the Guard List): the JSON reading, the edits and
// the refusals, on a disposable home. The launcher's own rules decide every issue, so the
// cases here are the ones its refusals name. No Seatbelt profile is applied.
import assert from 'node:assert/strict';
import { chmodSync, cpSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs';
import { spawn, spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { stage } from './engines/zsh.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const run = realpathSync(mkdtempSync(join(tmpdir(), 'agent-guard-list-')));
let passed = false;
try {
  const home = join(run, 'home');
  const source = join(run, 'source');
  const engine = join(home, 'Library/Application Support/AgentGuard');
  const release = join(engine, 'releases/0.0.0-20260101T000000Z');
  const listDir = join(home, 'Agent Guard');
  const list = join(listDir, 'Guard List.txt');
  for (const d of ['Agent Guard', 'Projects/app', 'Projects/other', 'Projects/with space', 'Projects/ref', 'Projects/esc folder',
    'Library/Application Support', '.config', 'real', 'engine-state']) mkdirSync(join(home, d), { recursive: true });
  mkdirSync(source);
  stage(root, source, home);
  mkdirSync(join(release, 'bin'), { recursive: true });
  mkdirSync(join(engine, 'state'), { recursive: true });
  for (const f of ['account.zsh', 'lookup.zsh', 'guard-list.zsh']) cpSync(join(source, 'engine', f), join(release, f));
  cpSync(join(source, 'engine/agent-guard'), join(release, 'bin/agent-guard'));
  cpSync(join(source, 'profiles/opencode/install.sh'), join(release, 'install.sh'));
  cpSync(join(source, 'installer'), join(release, 'installer'), { recursive: true });
  writeFileSync(join(release, 'RELEASE'), '0.0.0-20260101T000000Z\n');
  writeFileSync(join(release, 'VERSION'), '0.0.0\n');
  const p = (...parts) => join(home, ...parts);

  const ag = (...args) => {
    const r = spawnSync('/bin/zsh', ['-f', join(release, 'bin/agent-guard'), 'list', ...args], { encoding: 'utf8', env: { ...process.env, HOME: home } });
    let json;
    if (args.includes('--json')) {
      assert.equal(r.stdout.trim().split('\n').length, 1, `one JSON object: ${r.stdout}${r.stderr}`);
      json = JSON.parse(r.stdout);
    }
    return { status: r.status, json, stdout: r.stdout, stderr: r.stderr };
  };
  const put = (text) => writeFileSync(list, text);
  const get = () => readFileSync(list, 'utf8');
  const lock = join(engine, 'state/lock');

  // Reading: comments, quoted and Finder-escaped paths, ~, @project, a path that is missing, a
  // line the launcher refuses, and a DENY entry that holds an ALLOW entry.
  put(`Agent Guard List\n\nALLOW - agents may change things here:\n# @project is on below\n@project\n~/Projects\n"${p('Projects/with space')}"\n${p('Projects/esc\\ folder')}\n${p('gone')}\n${p('Library/Application Support')}\nrelative/path\n\nREAD ONLY\n${p('Projects/ref')}\n${p('.config')}\r\nrel/ro\nDENY\n${p('Projects/app')}\n${p('absent')}\n`);
  let r = ag('--json');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.json.ok, true);
  assert.equal(r.json.path, list);
  assert.equal(r.json.project, true);
  const e = (section, path) => r.json.entries.find((x) => x.section === section && x.path === path);
  assert.deepEqual(e('allow', p('Projects')), { section: 'allow', text: '~/Projects', path: p('Projects'), exists: true, issue: null });
  assert.equal(e('allow', p('Projects/with space')).text, `"${p('Projects/with space')}"`);
  assert.equal(e('allow', p('Projects/with space')).issue, null);
  assert.equal(e('allow', p('Projects/esc folder')).issue, null, 'Finder escapes are removed');
  assert.deepEqual(e('allow', p('gone')), { section: 'allow', text: p('gone'), path: p('gone'), exists: false, issue: 'missing' });
  assert.equal(e('allow', p('Library/Application Support')).issue, 'refused-sensitive');
  assert.deepEqual(e('allow', 'relative/path'), { section: 'allow', text: 'relative/path', path: 'relative/path', exists: false, issue: 'not-absolute' });
  assert.equal(e('readonly', p('Projects/ref')).issue, null);
  assert.equal(e('readonly', p('.config')).issue, 'refused-essential', 'a CRLF line reads like any other');
  assert.equal(e('deny', p('absent')).issue, 'missing', 'a missing DENY entry is kept with a warning');
  assert.equal(e('deny', p('Projects/app')).issue, null);
  assert.equal(r.json.entries.length, 11);
  assert.deepEqual(r.json.overrides, [], 'no listed ALLOW or READ ONLY entry sits inside a DENY entry here');
  r = ag();
  assert.equal(r.status, 0);
  assert.match(r.stdout, /^allow\t~\/Projects\t/m);
  console.log('ok   list --json reads sections, comments, quoted and escaped paths, @project and each issue');

  // A DENY entry holding a READ ONLY entry overrides it, as the launcher says.
  put(`ALLOW\nREAD ONLY\n${p('Projects/ref')}\nDENY\n${p('Projects')}\n# @project\n`);
  r = ag('--json');
  assert.equal(r.json.project, false, 'a commented @project is off');
  assert.deepEqual(r.json.overrides, [{ deny: p('Projects'), covers: p('Projects/ref') }]);
  put('ALLOW\n');
  r = ag('--json');
  assert.deepEqual([r.json.entries, r.json.overrides, r.json.project], [[], [], false]);
  console.log('ok   overrides name the READ ONLY and ALLOW entries a DENY entry holds; an empty list reads');

  // Adding: the end of each section, comments and blank lines kept, quoting by the writer's rule.
  const template = readFileSync(join(root, 'profiles/opencode/templates/Guard List.txt'), 'utf8');
  put(template);
  const before = get();
  r = ag('add', 'allow', p('Projects/app'), '--json');
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.deepEqual(r.json, { ok: true, changed: true, entry: { section: 'allow', text: p('Projects/app'), path: p('Projects/app'), exists: true, issue: null } });
  const lines = (s) => s.split('\n');
  let after = get();
  const at = lines(before).findIndex((l) => l === '# @project');
  assert.deepEqual(lines(after), [...lines(before).slice(0, at + 1), p('Projects/app'), ...lines(before).slice(at + 1)], 'ALLOW gains the line after its last non-blank line');
  r = ag('add', 'readonly', p('Projects/ref'), '--json');
  assert.equal(r.json.changed, true);
  r = ag('add', 'deny', p('Projects/other/not-yet'), '--json');
  assert.deepEqual(r.json.entry, { section: 'deny', text: p('Projects/other/not-yet'), path: p('Projects/other/not-yet'), exists: false, issue: 'missing' });
  assert.equal(r.status, 0, 'a missing DENY entry is added');
  after = get();
  assert.equal(after.endsWith(`# ~/Documents/Private\n${p('Projects/other/not-yet')}\n`), true);
  assert.ok(after.includes(`READ ONLY - agents may look but never change or delete:\n${p('Projects/ref')}\n`));
  r = ag('add', 'allow', p('Projects/app'), '--json');
  assert.deepEqual([r.status, r.json.changed], [0, false], 'already listed under the same section');
  assert.equal(r.json.entry.path, p('Projects/app'));
  console.log('ok   add puts a line at the end of ALLOW, READ ONLY and DENY and leaves a listed path alone');

  // A path with a backslash or a space is written in double quotes, which the launcher reads as is.
  put('ALLOW\n\nDENY\n');
  mkdirSync(p('Projects/back\\slash'), { recursive: true });
  r = ag('add', 'allow', p('Projects/with space'), '--json');
  assert.equal(r.json.entry.text, `"${p('Projects/with space')}"`);
  r = ag('add', 'allow', p('Projects/back\\slash'), '--json');
  assert.equal(r.json.entry.text, `"${p('Projects/back\\slash')}"`);
  r = ag('--json');
  assert.deepEqual(r.json.entries.map((x) => [x.path, x.issue, x.exists]), [[p('Projects/with space'), null, true], [p('Projects/back\\slash'), null, true]]);
  assert.equal(get(), `ALLOW\n"${p('Projects/with space')}"\n"${p('Projects/back\\slash')}"\n\nDENY\n`);
  r = ag('add', 'deny', `~/Projects/with space/`, '--json');
  assert.equal(r.json.entry.path, p('Projects/with space'), '~ is expanded and a trailing slash dropped');
  console.log('ok   add quotes a path with a backslash or whitespace, expands ~ and drops a trailing slash');

  // A move: the same path under another section leaves it.
  put(`ALLOW\n~/Projects/app\n${p('Projects/other')}/\n\nREAD ONLY\n\nDENY\n`);
  r = ag('add', 'readonly', p('Projects/app'), '--json');
  assert.deepEqual([r.status, r.json.changed], [0, true]);
  assert.equal(get(), `ALLOW\n${p('Projects/other')}/\n\nREAD ONLY\n${p('Projects/app')}\n\nDENY\n`);
  r = ag('add', 'deny', p('Projects/other'), '--json');
  assert.equal(get(), `ALLOW\n\nREAD ONLY\n${p('Projects/app')}\n\nDENY\n${p('Projects/other')}\n`);
  console.log('ok   add moves a path from the section it is in');

  // Sections that are absent are created at the end.
  put('ALLOW\n# nothing yet\n');
  r = ag('add', 'deny', p('Projects/app'), '--json');
  assert.equal(get(), `ALLOW\n# nothing yet\n\nDENY\n${p('Projects/app')}\n`);
  r = ag('add', 'readonly', p('Projects/ref'), '--json');
  assert.equal(get(), `ALLOW\n# nothing yet\n\nDENY\n${p('Projects/app')}\n\nREAD ONLY\n${p('Projects/ref')}\n`);
  put('');
  r = ag('add', 'allow', p('Projects/app'), '--json');
  assert.equal(get(), `ALLOW\n${p('Projects/app')}\n`);
  console.log('ok   add creates a missing section heading');

  // Each refusal, with the launcher's order: essential roots refuse READ ONLY and DENY, a missing
  // ALLOW entry is skipped before the sensitive roots are asked.
  put('ALLOW\n\nREAD ONLY\n\nDENY\n');
  const refuse = (section, path, code) => {
    const res = ag('add', section, path, '--json');
    assert.equal(res.status, 1, `${section} ${path}`);
    assert.equal(res.json.ok, false);
    assert.equal(res.json.code, code, `${section} ${path}: ${res.stdout}`);
    assert.equal(typeof res.json.error, 'string');
    assert.equal(get(), 'ALLOW\n\nREAD ONLY\n\nDENY\n', 'a refusal writes nothing');
  };
  refuse('readonly', home, 'refused-essential');
  refuse('deny', p('Library'), 'refused-essential');
  refuse('deny', '/', 'refused-essential');
  refuse('readonly', '/usr', 'refused-essential');
  refuse('deny', p('Projects/../.config'), 'refused-essential');
  refuse('allow', p('Library/Application Support'), 'refused-sensitive');
  refuse('allow', p('.config'), 'refused-sensitive');
  refuse('allow', p('Library/Application Support/Missing'), 'missing');
  refuse('allow', p('Projects/never'), 'missing');
  refuse('allow', 'relative/dir', 'not-absolute');
  refuse('deny', 'Projects', 'not-absolute');
  refuse('allow', p('Projects/tab\tname'), 'has-tab');
  r = ag('add', 'allow', p('Projects/never'));
  assert.equal(r.status, 1);
  assert.match(r.stderr, /needs a folder or file that exists/);
  assert.equal(ag('add', 'allow', '--json').status, 2);
  assert.equal(ag('add', 'nowhere', p('Projects'), '--json').json.code, 'usage');
  assert.equal(ag('bogus').status, 2);
  console.log('ok   add refuses with each code and writes nothing');

  // Remove: every uncommented line for the path, in any spelling; comments stay.
  put(`# ${p('Projects/app')}\nALLOW\n${p('Projects/app')}\n~/Projects/app/\n"${p('Projects/with space')}"\n\nDENY\n${p('Projects/app')}\n${p('Projects/other')}\n`);
  r = ag('remove', p('Projects/app'), '--json');
  assert.deepEqual([r.status, r.json], [0, { ok: true, changed: true }]);
  assert.equal(get(), `# ${p('Projects/app')}\nALLOW\n"${p('Projects/with space')}"\n\nDENY\n${p('Projects/other')}\n`);
  r = ag('remove', p('Projects/with space'), '--json');
  assert.equal(r.json.changed, true);
  r = ag('remove', p('Projects/app'), '--json');
  assert.deepEqual(r.json, { ok: true, changed: false });
  assert.equal(get(), `# ${p('Projects/app')}\nALLOW\n\nDENY\n${p('Projects/other')}\n`);
  assert.deepEqual(ag('remove', 'Projects', '--json').json, { ok: true, changed: false });
  console.log('ok   remove drops every uncommented line for a path');

  // A path already in the section changes nothing, even when another section also lists it.
  put(`ALLOW\n${p('Projects/app')}\n\nDENY\n${p('Projects/app')}\n`);
  r = ag('add', 'allow', p('Projects/app'), '--json');
  assert.deepEqual([r.status, r.json.changed], [0, false]);
  assert.equal(get(), `ALLOW\n${p('Projects/app')}\n\nDENY\n${p('Projects/app')}\n`, 'the DENY line is kept');
  r = ag('add', 'deny', p('Projects/app'), '--json');
  assert.equal(r.json.changed, false);
  assert.equal(get(), `ALLOW\n${p('Projects/app')}\n\nDENY\n${p('Projects/app')}\n`);
  console.log('ok   add to a section that already lists the path touches no other line');

  // Paths are compared lexically: . and .. and repeated slashes do not make a different entry.
  put(`ALLOW\n~/Projects/./app\n${p('Projects')}//other/\n`);
  r = ag('add', 'allow', p('Projects/app'), '--json');
  assert.equal(r.json.changed, false);
  assert.equal(r.json.entry.path, p('Projects/app'));
  r = ag('add', 'deny', `${p('Projects')}/ref/../app`, '--json');
  assert.deepEqual([r.status, r.json.changed], [0, true]);
  assert.equal(get(), `ALLOW\n${p('Projects')}//other/\n\nDENY\n${p('Projects')}/ref/../app\n`, 'the ALLOW spelling is the one that moved');
  r = ag('--json');
  assert.deepEqual(r.json.entries.map((x) => x.path), [p('Projects/other'), p('Projects/app')]);
  r = ag('remove', `${p('Projects')}/./other`, '--json');
  assert.equal(r.json.changed, true);
  r = ag('remove', `${p('Projects')}/x/../app`, '--json');
  assert.equal(r.json.changed, true);
  assert.equal(get(), 'ALLOW\n\nDENY\n');
  console.log('ok   add, move and remove compare paths lexically');

  // Two spellings with one lexical key that resolve differently are different entries.
  mkdirSync(p('Work/team/subdir/private'), { recursive: true });
  mkdirSync(p('Work/private'), { recursive: true });
  symlinkSync(p('Work/team/subdir'), p('Work/link'));
  put(`ALLOW\n${p('Work')}\n\nDENY\n${p('Work/private')}\n${p('Work')}/link/../private\n`);
  r = ag('remove', p('Work/private'), '--json');
  assert.equal(r.json.changed, true);
  assert.equal(get(), `ALLOW\n${p('Work')}\n\nDENY\n${p('Work')}/link/../private\n`, 'only the line that resolves there goes');
  r = ag('add', 'readonly', p('Work/private'), '--json');
  assert.equal(r.json.changed, true);
  assert.equal(get(), `ALLOW\n${p('Work')}\n\nDENY\n${p('Work')}/link/../private\n\nREAD ONLY\n${p('Work/private')}\n`, 'the other spelling is not moved');
  r = ag('add', 'deny', p('Work/private'), '--json');
  assert.equal(get(), `ALLOW\n${p('Work')}\n\nDENY\n${p('Work')}/link/../private\n${p('Work/private')}\n\nREAD ONLY\n`, 'it is a different entry, so the move happened and the DENY line was added');
  console.log('ok   remove and move leave a line that shares the key but resolves elsewhere');

  // A path already listed reports the stored line as list shows it.
  put(`DENY\n"${p('Projects/not yet')}"\n`);
  r = ag('add', 'deny', p('Projects/not yet'), '--json');
  assert.deepEqual(r.json, { ok: true, changed: false, entry: { section: 'deny', text: `"${p('Projects/not yet')}"`, path: p('Projects/not yet'), exists: false, issue: 'missing' } });
  assert.deepEqual(r.json.entry, ag('--json').json.entries[0]);
  console.log('ok   a no-op add reports the stored line as list shows it');

  // A list the launcher refuses can be repaired: remove takes a path with a tab, and a path that is not absolute.
  put(`ALLOW\n${p('Projects/tab\tname')}\nrelative/dir\n${p('Projects/app')}\n`);
  r = ag('--json');
  assert.deepEqual(r.json.entries.map((x) => x.issue), ['has-tab', 'not-absolute', null]);
  r = ag('remove', p('Projects/tab\tname'), '--json');
  assert.deepEqual([r.status, r.json.changed], [0, true]);
  r = ag('remove', 'relative/dir', '--json');
  assert.equal(r.json.changed, true);
  assert.equal(get(), `ALLOW\n${p('Projects/app')}\n`);
  console.log('ok   remove takes a path with a tab or one that is not absolute');

  // Names with characters a separator could be confused with, quotes and control characters.
  const odd2 = ['us\x1fname', 'q"uote', 'ctl\x01x', 'back\\slash2', 'braces{},:'];
  for (const n of odd2) mkdirSync(p('Projects', n), { recursive: true });
  put('ALLOW\n');
  for (const n of odd2) {
    r = ag('add', 'allow', p('Projects', n), '--json');
    assert.equal(r.status, 0, r.stdout);
    assert.equal(r.json.entry.path, p('Projects', n));
  }
  r = ag('--json');
  assert.deepEqual(r.json.entries.map((x) => [x.path, x.exists, x.issue]), odd2.map((n) => [p('Projects', n), true, null]));
  assert.equal(r.json.entries[0].path.includes('\x1f'), true);
  r = ag('remove', p('Projects', odd2[0]), '--json');
  assert.equal(r.json.changed, true);
  console.log('ok   JSON carries names with U+001F, quotes, control characters and backslashes');

  // A NUL byte in a line is escaped like any control character.
  writeFileSync(list, Buffer.concat([Buffer.from('ALLOW\n'), Buffer.from(p('Projects/app')), Buffer.from([0]), Buffer.from('\n')]));
  r = ag('--json');
  assert.equal(r.json.entries[0].text, `${p('Projects/app')}\u0000`);
  assert.equal(r.json.entries[0].path, `${p('Projects/app')}\u0000`);
  r = ag();
  assert.equal(r.status, 0);
  put('ALLOW\n');
  assert.equal(ag().stdout, '', 'an empty list prints nothing');

  // text is the line as written; only the line end goes.
  put(`ALLOW\n  ~/Projects/app \t\r\n"${p('Projects/with space')}"\n`);
  r = ag('--json');
  assert.deepEqual(r.json.entries.map((x) => x.text), ['  ~/Projects/app \t', `"${p('Projects/with space')}"`]);
  assert.deepEqual(r.json.entries.map((x) => x.path), [p('Projects/app'), p('Projects/with space')]);
  console.log('ok   text keeps the line as written');

  // @project on and off.
  put(template);
  r = ag('project', 'on', '--json');
  assert.deepEqual([r.status, r.json], [0, { ok: true, changed: true, project: true }]);
  assert.equal(get(), template.replace('\n# @project\n', '\n@project\n'));
  assert.equal(ag('--json').json.project, true);
  r = ag('project', 'on', '--json');
  assert.equal(r.json.changed, false);
  r = ag('project', 'off', '--json');
  assert.deepEqual(r.json, { ok: true, changed: true, project: false });
  assert.equal(get(), template, 'off restores the commented line');
  assert.equal(ag('project', 'off', '--json').json.changed, false);
  put(`ALLOW\n${p('Projects/app')}\n\nDENY\n`);
  ag('project', 'on', '--json');
  assert.equal(get(), `ALLOW\n@project\n${p('Projects/app')}\n\nDENY\n`, 'on adds @project at the top of ALLOW');
  put('DENY\n');
  ag('project', 'on', '--json');
  assert.equal(get(), 'DENY\n\nALLOW\n@project\n');
  put('ALLOW\n  @project  \n');
  ag('project', 'off', '--json');
  assert.equal(get(), 'ALLOW\n  # @project\n');
  console.log('ok   project on and off uncomment, comment or add the @project line');

  // Every other byte stays: CRLF endings, no final newline, odd spacing, a mode.
  const odd = `Title  \r\n\t# keep\r\nALLOW  -  notes\r\n  ${p('Projects/other')}  \r\n\r\nREAD ONLY\r\nDENY\r\n${p('Projects/app')}`;
  put(odd);
  chmodSync(list, 0o640);
  r = ag('add', 'readonly', p('Projects/ref'), '--json');
  assert.equal(get(), odd.replace('READ ONLY\r\n', `READ ONLY\r\n${p('Projects/ref')}\r\n`));
  assert.equal(statSync(list).mode & 0o777, 0o640, 'the mode is kept');
  r = ag('add', 'deny', p('Projects/other'), '--json');
  assert.equal(get(), `Title  \r\n\t# keep\r\nALLOW  -  notes\r\n\r\nREAD ONLY\r\n${p('Projects/ref')}\r\nDENY\r\n${p('Projects/app')}\n${p('Projects/other')}\n`, 'a line added after one without a CR has none');
  put(odd);
  r = ag('remove', p('Projects/app'), '--json');
  assert.equal(get(), odd.replace(`\r\n${p('Projects/app')}`, '\r\n'), 'removing the last line leaves the lines before it as they were');
  put('ALLOW\n  ~/Projects/other \nDENY');
  ag('add', 'allow', p('Projects/app'), '--json');
  assert.equal(get(), `ALLOW\n  ~/Projects/other \n${p('Projects/app')}\nDENY`, 'a list without a final newline keeps that');
  console.log('ok   untouched lines keep their bytes: CRLF, spacing, mode, no final newline');

  // A symlinked list stays a link; the target changes.
  const target = join(run, 'dotfiles-list.txt');
  writeFileSync(target, 'ALLOW\n');
  chmodSync(target, 0o600);
  rmSync(list);
  symlinkSync(target, list);
  r = ag('add', 'allow', p('Projects/app'), '--json');
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.equal(lstatSync(list).isSymbolicLink(), true);
  assert.equal(readFileSync(target, 'utf8'), `ALLOW\n${p('Projects/app')}\n`);
  assert.equal(statSync(target).mode & 0o777, 0o600);
  assert.equal(ag('--json').json.entries.length, 1);
  rmSync(list);
  symlinkSync(join(run, 'no-such-file'), list);
  r = ag('add', 'allow', p('Projects/app'), '--json');
  assert.deepEqual([r.status, r.json.code], [1, 'no-list'], 'a broken link is refused');
  rmSync(list);
  mkdirSync(list);
  r = ag('project', 'on', '--json');
  assert.deepEqual([r.status, r.json.code], [1, 'no-list'], 'a folder is not a list');
  rmSync(list, { recursive: true });
  assert.equal(ag('--json').json.code, 'no-list');
  console.log('ok   a symlinked list is written through the link; a broken link or a folder is refused');

  // The installer's lock is respected, and left clean. A live zsh holds it.
  // A file under the old fixed staging name is left alone by a write.
  put('ALLOW\n');
  writeFileSync(join(listDir, '.Guard List.txt.partial'), 'someone else\n');
  r = ag('add', 'allow', p('Projects/app'), '--json');
  assert.equal(r.status, 0);
  assert.equal(readFileSync(join(listDir, '.Guard List.txt.partial'), 'utf8'), 'someone else\n');
  rmSync(join(listDir, '.Guard List.txt.partial'));
  put('ALLOW\n');
  const holder = spawn('/bin/zsh', ['-fc', 'sleep 30; true'], { stdio: 'ignore' });
  mkdirSync(lock);
  writeFileSync(join(lock, 'pid'), `${holder.pid}\n`);
  const started = spawnSync('/bin/ps', ['-o', 'lstart=', '-p', String(holder.pid)], { encoding: 'utf8' }).stdout.trim().split(/\s+/).join(' ');
  writeFileSync(join(lock, 'start'), `${started}\n`);
  r = ag('add', 'allow', p('Projects/app'), '--json');
  assert.deepEqual([r.status, r.json.code], [1, 'busy'], r.stdout);
  assert.equal(get(), 'ALLOW\n');
  holder.kill();
  rmSync(lock, { recursive: true });
  r = ag('add', 'allow', p('Projects/app'), '--json');
  assert.equal(r.status, 0);
  assert.equal(existsSync(lock), false, 'the lock is released');
  assert.deepEqual(readdirSync(join(engine, 'state')).filter((f) => f.startsWith('list-edit') || f.startsWith('.')), [], 'no temporary file is left');
  assert.deepEqual(readdirSync(listDir).filter((f) => f !== 'Guard List.txt'), [], 'no temporary file is left in the list folder');
  console.log('ok   a write refuses while another run holds the installer lock, and releases it');

  passed = true;
} finally {
  if (passed) rmSync(run, { recursive: true, force: true });
  else console.error(`kept ${run}`);
}
