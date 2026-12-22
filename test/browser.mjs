import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { createConnection, createServer } from 'node:net'
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import vm from 'node:vm'
import { createRequire } from 'node:module'
import { quote } from './fixture-home.mjs'

assert.equal(process.versions.node.split('.')[0], '24', 'Node 24 required')
const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const source = join(root, 'profiles/opencode/browser')
const nativeRequire = createRequire(import.meta.url)
function loadGUI() {
  const token = {}
  const context = { module: { exports: {} }, require(name) {
    if (name === '@opencode/plugin/gui') return { Plugin: { define: x => x }, Command: token, Ipc: { define: x => x } }
    if (name === 'effect') return { Schema: { String: {} } }
    return nativeRequire(name)
  }, setTimeout, clearTimeout, Map, Date, Promise, Error, process, Buffer }
  vm.runInNewContext(readFileSync(join(source, 'gui.cjs'), 'utf8'), context)
  return { definition: context.module.exports.default, token }
}
const run = mkdtempSync('/tmp/agentguard-browser-test.')
console.log(`Browser fixture: ${run}`)
const socket = join(run, 's'), captured = join(run, 'opened'), app = join(run, 'Browser.app')
mkdirSync(app)
const opener = join(run, 'open')
writeFileSync(opener, `#!/bin/zsh -f\nprint -r -- "$@" >> ${quote(captured)}\n`, { mode: 0o755 })
const helper = join(run, 'helper.zsh')
writeFileSync(helper, readFileSync(join(source, 'helper.zsh'), 'utf8').replace('/usr/bin/open -a', `${quote(opener)} -a`))
const child = spawn('/bin/zsh', ['-f', helper, socket, app], { stdio: ['ignore', 'ignore', 'pipe'] })
let errors = ''
child.stderr.on('data', chunk => { errors += chunk })
const closed = new Promise(resolve => child.once('close', resolve))
// The helper's listener queues one pending connection, so a connection made
// before it accepts the previous one is refused; retry while it is running.
async function request(url) {
  for (let i = 0; ; i++) {
    try { return await send(url) } catch (error) {
      if (error.code !== 'ECONNREFUSED' || i >= 40 || child.exitCode !== null) throw error
      await new Promise(resolve => setTimeout(resolve, 25))
    }
  }
}
async function send(url) {
  return await new Promise((resolve, reject) => {
    const client = createConnection(socket)
    const data = Buffer.from(url)
    let reply = ''
    client.setTimeout(5000, () => { client.destroy(); reject(new Error('helper timeout')) })
    client.on('error', reject)
    client.on('connect', () => client.write(Buffer.concat([Buffer.from(String(data.length).padStart(5, '0')), data])))
    client.on('data', chunk => {
      reply += chunk
      if (reply.includes('\n')) { client.destroy(); resolve(reply.trim()) }
    })
  })
}
try {
  // The socket file exists from bind(), before listen(); only a connection shows readiness.
  const listening = () => new Promise(resolve => {
    const probe = createConnection(socket)
    probe.once('connect', () => { probe.destroy(); resolve(true) })
    probe.once('error', () => resolve(false))
  })
  let ready = false
  for (let i = 0; i < 80 && !ready && child.exitCode === null; i++) {
    ready = await listening()
    if (!ready) await new Promise(resolve => setTimeout(resolve, 25))
  }
  assert.ok(ready, errors || 'helper did not start')
  const allowed = [
    'https://auth.openai.com/api/accounts/authorize?client_id=dynamic_agent_client&redirect_uri=http%3A%2F%2F127.0.0.1%3A45678%2Fauth%2Fcallback',
    'https://opencode.ai/console/device?user_code=dummy',
    'https://claude.ai/oauth/authorize?code_challenge=dummy',
    'https://console.anthropic.com/oauth/authorize?code_challenge=dummy',
  ]
  for (const url of allowed) assert.equal(await request(url), 'ok')
  const before = readFileSync(captured, 'utf8')
  for (const url of [
    'file:///System/Applications/Terminal.app', 'x-apple.systempreferences:foo',
    'https://example.com/', 'https://auth.openai.com.evil.test/api/accounts/authorize?x=1',
    'https://auth.openai.com@evil.test/api/accounts/authorize?x=1',
    'http://127.0.0.1:1234/', 'https://opencode.ai/console/../download',
    'https://opencode.ai/console/%2e%2e/download', 'https://opencode.ai/console/\n-a Terminal',
    'https://opencode.ai/console/\\evil', '-a Terminal',
  ]) assert.match(await request(url), /^error:/, url)
  // Oversize frames may be closed before the client finishes writing them.
  assert.match(await request('x'.repeat(8193)).catch(error => `error: ${error.code}`), /^error:/)
  assert.equal(readFileSync(captured, 'utf8'), before)
  assert.equal(await request(allowed[0]), 'ok', 'listener survives invalid requests')
  // A client that leaves before the reply is written must not end the helper.
  for (let i = 0; i < 5; i++) {
    const gone = createConnection(socket)
    await new Promise(resolve => { gone.once('connect', resolve); gone.once('error', resolve) })
    gone.destroy()
    await new Promise(resolve => setTimeout(resolve, 50))
  }
  assert.equal(child.exitCode, null, 'helper exited after clients disconnected early')
  assert.equal(await request(allowed[0]), 'ok', 'listener survives early disconnects')
  for (const partial of ['0', '00100h']) {
    const stalled = createConnection(socket)
    stalled.on('error', () => {})
    await new Promise(resolve => stalled.once('connect', resolve))
    stalled.write(partial)
    try {
      const started = Date.now()
      assert.equal(await request(allowed[0]), 'ok')
      assert.ok(Date.now() - started < 4500, 'partial frame must not wedge subsequent requests')
    } finally { stalled.destroy() }
  }
  assert.ok(before.includes(`-a ${app} -- ${allowed[0]}`))
  console.log('ok helper: provider URLs, fixed browser target, rejected file/scheme/host/path/oversize requests')

  const profile = join(run, 'caller.sb')
  writeFileSync(profile, `(version 1) (allow default) (deny lsopen) (deny process-exec (literal "/usr/bin/open")) (deny file-write* (literal "${socket}"))`)
  const probe = spawnSync('/usr/bin/sandbox-exec', ['-f', profile, '/bin/zsh', join(source, 'bin/open'), allowed[0]], {
    env: { ...process.env, AGENT_GUARD_BROWSER_SOCKET: socket }, encoding: 'utf8', timeout: 15000,
  })
  // The helper runs in this process's event loop, but is a separate shell, so
  // synchronous caller probes cannot deadlock its listener.
  assert.equal(probe.status, 0, probe.stderr)
  const denied = spawnSync('/usr/bin/sandbox-exec', ['-f', profile, '/usr/bin/open', '-h'], { encoding: 'utf8' })
  assert.notEqual(denied.status, 0)
  console.log('ok Seatbelt caller: delegated browser request succeeds while direct open remains denied')

  const fakebin = join(run, 'cli')
  mkdirSync(fakebin)
  writeFileSync(join(fakebin, 'claude'), `#!/bin/zsh -f\n[[ -t 0 && -t 1 && $* == 'auth login --claudeai' ]] || exit 1\nexec open 'https://claude.ai/oauth/authorize?code_challenge=fixture'\n`, { mode: 0o755 })
  const priorPath = process.env.PATH, priorSocket = process.env.AGENT_GUARD_BROWSER_SOCKET
  process.env.PATH = `${fakebin}:${join(source, 'bin')}:/usr/bin:/bin`
  process.env.AGENT_GUARD_BROWSER_SOCKET = socket
  let ipc, dispose
  try {
    loadGUI().definition.main({ provide: (_token, impl) => { ipc = impl }, onCleanup: fn => { dispose = fn } })
    await ipc.open(allowed[1])
    await ipc.claude()
    assert.ok(readFileSync(captured, 'utf8').includes('code_challenge=fixture'))
    await assert.rejects(ipc.open('https://example.com/'), /Could not open the sign-in page: unsupported authentication URL/)
    const slowbin = join(run, 'slow')
    mkdirSync(slowbin)
    writeFileSync(join(slowbin, 'claude'), '#!/bin/zsh -f\nexec /bin/sleep 30\n', { mode: 0o755 })
    process.env.PATH = `${slowbin}:/usr/bin:/bin`
    const waiting = ipc.claude()
    await new Promise(resolve => setTimeout(resolve, 500))
    await ipc.cancelClaude()
    await assert.rejects(waiting, /was cancelled/)
    process.env.PATH = '/usr/bin:/bin'
    await assert.rejects(ipc.claude(), /claude command was not found/)
  } finally {
    dispose?.()
    process.env.PATH = priorPath
    if (priorSocket === undefined) delete process.env.AGENT_GUARD_BROWSER_SOCKET
    else process.env.AGENT_GUARD_BROWSER_SOCKET = priorSocket
  }
  console.log('ok GUI main IPC and Claude PTY: native request framing and protected opener forwarding')
} finally {
  child.kill('SIGTERM')
  const stopped = await Promise.race([closed.then(() => true), new Promise(resolve => setTimeout(() => resolve(false), 3000))])
  if (!stopped) { child.kill('SIGKILL'); await closed }
  assert.ok(stopped, 'helper did not stop on TERM')
}

// Execute the shipped GUI module against the same public plugin interfaces,
// without loading Electron or starting any authentication process.
const commands = [], messages = [], opened = [], calls = []
const { definition, token } = loadGUI()
const cleanup = definition.setup({
  main: () => ({ open: async url => opened.push(url), claude: async () => {}, cancelClaude: async () => {} }),
  client: { integration: { oauth: {
    connect: async input => { calls.push(input); return { location: { directory: '/fixture' }, data: { mode: 'auto', attemptID: input.integrationID, url: `https://provider.test/${input.integrationID}` } } },
    status: async input => { assert.equal(input.location.directory, '/fixture'); return { data: { status: 'complete' } } }, cancel: async () => {},
  } } },
  add: (kind, command) => { assert.equal(kind, token); commands.push(command) },
  toast: { show: message => { messages.push(message); return { dismiss() {} } } },
})
assert.equal(commands.length, 3)
await commands[0].run(); await commands[1].run()
assert.deepEqual(opened, ['https://provider.test/openai', 'https://provider.test/opencode'])
assert.deepEqual(calls.map(x => x.methodID), ['chatgpt-token-sharing', 'device'])
assert.equal(messages.filter(x => x.title === 'Provider connected').length, 2)
cleanup()
console.log('ok GUI commands: existing OAuth API supplies browser URLs and completion')

for (const settleOld of [
  ({ resolve }) => resolve({ data: { status: 'complete' } }),
  ({ reject }) => reject(new Error('old status request failed')),
]) {
  const pending = [], waiting = [], outcomes = [], cancelled = []
  let connectChatGPT, nextID = 0
  const dispose = definition.setup({
    main: () => ({ open: async () => {}, cancelClaude: async () => {} }),
    client: { integration: { oauth: {
      connect: async () => ({ data: { mode: 'auto', attemptID: String(++nextID), url: 'https://provider.test/openai' } }),
      status: () => new Promise((resolve, reject) => pending.push({ resolve, reject })),
      cancel: async ({ attemptID }) => { cancelled.push(attemptID) },
    } } },
    add: (_, command) => { if (command.id === 'connect-openai') connectChatGPT = command.run },
    toast: { show: message => {
      if (message.actions) waiting.push(message)
      if (['success', 'error'].includes(message.variant)) outcomes.push(message.title)
      return { dismiss() {} }
    } },
  })
  const first = connectChatGPT()
  await new Promise(setImmediate)
  assert.equal(pending.length, 1)
  await waiting[0].actions[0].run()
  const retry = connectChatGPT()
  await new Promise(setImmediate)
  assert.equal(pending.length, 2)
  await waiting[0].actions[0].run()
  settleOld(pending[0])
  await first
  assert.deepEqual(cancelled, ['1'])
  assert.deepEqual(outcomes, [])
  pending[1].resolve({ data: { status: 'complete' } })
  await retry
  assert.deepEqual(outcomes, ['Provider connected'])
  dispose()
}
console.log('ok GUI OAuth retries ignore status and cancel actions from cancelled attempts')

// The window half of the plugin for OpenCode 2.6 and later, against stand-ins for
// the services it uses. test/browser-native.mjs runs the server half in OpenCode.
const manifest = readFileSync(join(source, 'desktop/gui/plugin.toml'), 'utf8')
assert.match(manifest, /^capabilities = \["server-rpc"\]$/m)
async function runWindow(kind, replies, { press, refuse } = {}) {
  const commands = [], toasts = [], calls = []
  const services = {
    Servers: { Current: () => 'local' },
    Server: { RpcAsync: async (rpc, method, input, target) => {
      calls.push([rpc, method, { ...input }, { ...target }])
      const reply = method !== 'cancel' ? replies.shift() : refuse ? new Error('no answer') : {}
      return reply instanceof Error ? { ok: false, error: reply.message } : { ok: true, json: { output: reply } }
    } },
    Toast: {
      Show(spec) { toasts.push(spec); return { Update: spec => { toasts.push(spec); if (press) spec.actions[0].run() }, Dismiss: () => toasts.push('dismissed') } },
      Success: title => toasts.push({ title, variant: 'success' }), Error: (title, description) => toasts.push({ title, description, variant: 'error' }),
    },
  }
  const context = { module: { exports: {} }, require: () => ({ defineWindow: setup => setup }), task: { wait: async () => {}, spawn: run => run() } }
  vm.runInNewContext(readFileSync(join(source, 'desktop/gui', manifest.match(/^entry = "(.+)"$/m)[1]), 'utf8'), context)
  context.module.exports({ GetService: name => services[name], AddCommand: command => commands.push(command) })
  assert.deepEqual(commands.map(command => command.id), ['connect-openai', 'connect-opencode', 'connect-claude'])
  await commands.find(command => command.id === `connect-${kind}`).run()
  return { toasts, calls }
}
const started = { id: 'attempt', directory: '/fixture' }
{
  const { toasts, calls } = await runWindow('openai', [started, { state: 'opening' }, { state: 'waiting' }, { state: 'waiting' }, { state: 'complete' }])
  assert.deepEqual(calls[0], ['agent-guard-browser', 'start', { kind: 'openai' }, { server: 'local' }])
  assert.deepEqual(calls[1], ['agent-guard-browser', 'status', { id: 'attempt' }, { server: 'local', directory: '/fixture' }])
  assert.deepEqual(toasts.map(toast => toast.title ?? toast), ['Opening sign-in in your browser…', 'Complete sign-in in your browser', 'Provider connected', 'dismissed'])
}
{
  const { toasts, calls } = await runWindow('claude', [started, { state: 'waiting' }, { state: 'cancelled' }], { press: true })
  assert.ok(calls.some(([, method, input]) => method === 'cancel' && input.id === 'attempt'))
  assert.equal(toasts.some(toast => ['success', 'error'].includes(toast.variant)), false)
}
{
  const { toasts } = await runWindow('openai', [started, { state: 'waiting' }, { state: 'waiting' }, { state: 'complete' }], { press: true, refuse: true })
  assert.deepEqual(toasts.map(toast => toast.title ?? toast), ['Opening sign-in in your browser…', 'Complete sign-in in your browser',
    'Could not cancel the sign-in', 'Complete sign-in in your browser', 'Provider connected', 'dismissed'])
}
{
  const { toasts, calls } = await runWindow('openai', [started, { state: 'waiting' }, new Error('connection lost')])
  assert.equal(toasts.find(toast => toast.variant === 'error').description, 'connection lost')
  assert.deepEqual(calls.at(-1).slice(1, 3), ['cancel', { id: 'attempt' }])
}
for (const [replies, wanted] of [
  [[new Error('RPC is unavailable: agent-guard-browser')], 'RPC is unavailable: agent-guard-browser'],
  [[started, { state: 'failed', message: 'refused' }], 'refused'],
]) assert.equal((await runWindow('opencode', replies)).toasts.find(toast => toast.variant === 'error').description, wanted)
console.log('ok window half: progress, completion, cancel, a failed cancel, a lost status, refusal and a server without the plugin')

// The server half stopped at each step, against a stand-in for OpenCode's OAuth
// API. OpenCode forgets a cancelled attempt, unless it was already saving it.
const { default: serverHalf } = await import(join(source, 'desktop/index.js'))
const stalled = join(run, 'stalled'), asked = []
const silent = createServer(connection => { asked.push(connection) }).listen(stalled)
process.env.AGENT_GUARD_BROWSER_SOCKET = stalled
const pending = { status: 'pending' }
for (const [step, after, wanted] of [
  ['connecting', [], { state: 'cancelled' }],
  ['opening the page', [], { state: 'cancelled' }],
  ['opening the page', [pending, { status: 'complete' }], { state: 'complete' }],
  ['opening the page', [pending, { status: 'failed', message: 'disk full' }], { state: 'failed', message: 'disk full' }],
]) {
  let methods, connected
  const cancelled = [], pages = asked.length
  const until = async ready => { for (let i = 0; i < 300; i++) { if (await ready()) return; await new Promise(resolve => setTimeout(resolve, 10)) } assert.fail(`${step}: ${wanted.state} not reached`) }
  const attempt = { data: { attemptID: 'fixture', mode: 'auto', url: 'https://auth.openai.com/' } }
  const dispose = await serverHalf.setup({
    location: { directory: '/fixture' },
    rpc: { register: async (_, handlers) => { methods = handlers } },
    integration: { oauth: {
      connect: () => new Promise(resolve => { connected = () => resolve(attempt) }),
      cancel: async target => { cancelled.push(target.attemptID) },
      status: async () => { if (!after.length) throw new Error('attempt not found'); return { data: after.shift() } },
    } },
  })
  const { id } = await methods.start({ kind: 'openai' })
  if (step !== 'connecting') { connected(); await until(() => asked.length > pages) }
  await methods.cancel({ id })
  let reply
  await until(async () => { reply = await methods.status({ id }); return !['opening', 'waiting'].includes(reply.state) })
  assert.deepEqual(reply, wanted)
  connected()
  await until(() => cancelled.length)
  assert.deepEqual(cancelled, ['fixture'])
  dispose()
}
for (const connection of asked) connection.destroy()
silent.close()
delete process.env.AGENT_GUARD_BROWSER_SOCKET
console.log('ok server half: a cancelled sign-in reports what OpenCode did with it')

const lifecycle = join(run, 'browser.zsh')
writeFileSync(lifecycle, readFileSync(join(source, '../browser.zsh'), 'utf8')
  .replace('/usr/bin/osascript -l JavaScript "$profile_dir/browser/default-browser.js"', `/usr/bin/printf %s ${quote(app)}`))
mkdirSync(join(run, 'engine/state'), { recursive: true })
for (const [version, inlineConfig] of [['2.6.7', undefined], ['2.6.0-beta.1', ''], ['2.5.9', ''], ['2.6.7', '{"plugins":["existing"],"theme":"preserved"}']]) {
  const plugin = join(source, version === '2.5.9' ? '' : 'desktop')
  const env = { PATH: '/usr/bin:/bin' }
  if (inlineConfig !== undefined) env.OPENCODE_CONFIG_CONTENT = inlineConfig
  const result = spawnSync('/bin/zsh', ['-fc', `
  setopt err_exit no_unset pipe_fail
  source "$1"
  source "$3/../../engine/updates.zsh"
  engine=$2 profile_dir=$3 opencode_version=$4 mode=gui
  opencode_host_env=(/usr/bin/env PATH=/usr/bin:/bin)
  note() { print -ru2 -- "$*"; }
  fail() { print -ru2 -- "$*"; exit 1; }
  opencode_browser_start
  [[ -S $AGENT_GUARD_BROWSER_SOCKET ]]
  [[ $PATH == "$profile_dir/browser/bin:"* ]]
  saved=$opencode_browser_dir
  for item in "\${opencode_host_env[@]}"; do
    [[ $item != OPENCODE_CONFIG_CONTENT=* ]] || print -r -- "\${item#*=}"
  done
  opencode_browser_stop
  [[ ! -e $saved ]]
`, 'browser', lifecycle, join(run, 'engine'), join(source, '..'), version], {
  env,
  encoding: 'utf8', timeout: 10000,
})
  assert.equal(result.status, 0, result.stderr)
  const config = JSON.parse(result.stdout)
  if (inlineConfig) {
    assert.equal(config.theme, 'preserved')
    assert.deepEqual(config.plugins, ['existing', plugin])
  } else {
    assert.deepEqual(config, { plugins: [plugin] })
  }
}
console.log('ok launcher: helper readiness, protected shim path, plugin for the OpenCode version, config preservation and cleanup')

for (const [args, wanted] of [
  [[], 0], [['/some/project'], 0], [['--model', 'fixture/model', '/some/project'], 0],
  [['--print-logs', 'auth', 'login'], 0], [['--log-level', 'error', 'auth', 'login'], 0],
  [['auth', 'logout'], 1], [['--help'], 1], [['auth', 'login', '--help'], 1],
  [['serve'], 1], [['run', 'hello'], 1], [['models'], 1],
]) {
  const routed = spawnSync('/bin/zsh', ['-fc', 'setopt extended_glob; source "$1"; source "$2"; shift 2; opencode_browser_cli_requested "$@"',
    'browser', join(source, '../runtime.zsh'), join(source, '../browser.zsh'), ...args])
  assert.equal(routed.status, wanted, JSON.stringify(args))
}
console.log('ok launcher routing: global flags, project TUI, login and noninteractive commands')
