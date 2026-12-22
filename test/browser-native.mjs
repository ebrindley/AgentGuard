import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { quote } from './fixture-home.mjs'

assert.equal(process.versions.node.split('.')[0], '24', 'Node 24 required')
const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const browser = join(root, 'profiles/opencode/browser')
const cli = process.env.AG_TEST_OPENCODE ?? '/Applications/OpenCode.app/Contents/Resources/opencode-cli'
const run = mkdtempSync('/tmp/agentguard-browser-native.')
const home = join(run, 'home'), project = join(run, 'project'), bin = join(run, 'bin'), provider = join(run, 'provider')
for (const directory of [home, project, bin, provider, join(run, 'Browser.app'), join(home, '.config/opencode')]) mkdirSync(directory, { recursive: true })
assert.equal(spawnSync('git', ['-C', project, 'init', '-q']).status, 0)
console.log(`Native browser plugin fixture: ${run}`)

// The real helper and shim, with a script in place of /usr/bin/open.
const socket = join(run, 's'), opened = join(run, 'opened'), opener = join(run, 'open')
writeFileSync(opener, `#!/bin/zsh -f\nprint -r -- "$@" >> ${quote(opened)}\n`, { mode: 0o755 })
writeFileSync(join(run, 'helper.zsh'), readFileSync(join(browser, 'helper.zsh'), 'utf8').replace('/usr/bin/open -a', `${quote(opener)} -a`))
const helper = spawn('/bin/zsh', ['-f', join(run, 'helper.zsh'), socket, join(run, 'Browser.app')], { stdio: 'ignore' })

// A stand-in provider: OpenCode's own OAuth attempts, with no account behind them.
writeFileSync(join(provider, 'package.json'), '{"name":"fixture-provider","version":"1.0.0","type":"module","exports":{".":"./index.js"}}')
writeFileSync(join(provider, 'index.js'), `
import { existsSync } from 'node:fs'
const callback = async (methodID, file) => {
  while (!existsSync(file)) await new Promise(resolve => setTimeout(resolve, 100))
  return { type: 'oauth', methodID, access: 'fixture', refresh: 'fixture', expires: Date.now() + 3600000 }
}
export default { id: 'fixture-provider', async setup(ctx) {
  await ctx.integration.transform((editor) => {
    for (const [integrationID, id, url] of [
      ['openai', 'chatgpt-token-sharing', 'https://auth.openai.com/api/accounts/authorize?fixture=1'],
      ['opencode', 'device', 'https://example.com/not-a-sign-in-page'],
    ]) editor.method.update({ integrationID, method: { id, type: 'oauth', label: 'Fixture' },
      authorize: async () => ({ url, instructions: '', mode: 'auto', callback: callback(id, ${JSON.stringify(join(run, 'approved'))}) }) })
  })
} }`)
const claude = (body) => writeFileSync(join(bin, 'claude'), `#!/bin/zsh -f\n${body}\n`, { mode: 0o755 })

const env = {
  HOME: home, SHELL: '/bin/zsh', PATH: `${bin}:/usr/bin:/bin:/usr/sbin:/sbin`, TMPDIR: process.env.TMPDIR,
  BROWSER: '/usr/bin/false', AGENT_GUARD_BROWSER_SOCKET: socket, // as a saved service environment leaves them
  XDG_CONFIG_HOME: join(home, '.config'), XDG_DATA_HOME: join(home, '.local/share'),
  XDG_STATE_HOME: join(home, '.local/state'), XDG_CACHE_HOME: join(home, '.cache'),
  OPENCODE_CONFIG_CONTENT: JSON.stringify({ plugins: [join(browser, 'desktop'), provider] }),
  OPENCODE_DISABLE_MODELS_FETCH: '1', OPENCODE_DISABLE_DEFAULT_PLUGINS: '1',
  OPENCODE_PASSWORD: 'fixture-browser-password',
}
const child = spawn(cli, ['serve', '--hostname', '127.0.0.1', '--port', '0'], { cwd: project, env, stdio: ['ignore', 'pipe', 'pipe'] })
let output = ''
child.stdout.on('data', chunk => { output += chunk })
child.stderr.on('data', chunk => { output += chunk })
const closed = new Promise(resolve => child.once('close', resolve))
const pause = (ms) => new Promise(resolve => setTimeout(resolve, ms))
async function until(what, ready, tries = 100) {
  for (let i = 0; i < tries; i++) {
    const value = await ready()
    if (value) return value
    await pause(100)
  }
  throw new Error(`timed out waiting for ${what}\n${output}`)
}
try {
  const address = await until('the server', () => output.match(/http:\/\/127\.0\.0\.1:\d+/)?.[0], 200)
  const headers = { Authorization: `Basic ${Buffer.from('opencode:fixture-browser-password').toString('base64')}`, 'Content-Type': 'application/json' }
  const at = (path) => `${address}${path}${path.includes('?') ? '&' : '?'}location%5Bdirectory%5D=${encodeURIComponent(project)}`
  let body
  const plugin = await until('the plugin', async () => {
    const response = await fetch(at('/api/plugin'), { headers })
    assert.equal(response.status, 200, await response.clone().text())
    body = await response.json()
    return (body.data ?? body).find(plugin => plugin.id === 'agent-guard-browser' && ['active', 'failed'].includes(plugin.state?.status))
  })
  writeFileSync(join(run, 'plugins.json'), JSON.stringify(body, null, 2))
  assert.equal(plugin.state.status, 'active', JSON.stringify(plugin))
  assert.equal(plugin.features.gui, true, JSON.stringify(plugin))
  assert.doesNotMatch(output, /gui-experimental/)
  console.log('ok native OpenCode: inline config loads both halves of the sign-in plugin')

  const call = async (method, input) => {
    const response = await fetch(at(`/api/rpc/agent-guard-browser/${method}`), { method: 'POST', headers, body: JSON.stringify({ input }) })
    const reply = await response.text()
    if (process.env.AG_TEST_VERBOSE) console.log(method, JSON.stringify(input), response.status, reply)
    assert.equal(response.status, 200, reply)
    return JSON.parse(reply).output
  }
  const reach = (id, state) => until(`state ${state}`, async () => {
    const reply = await call('status', { id })
    assert.ok(reply.state === state || ['opening', 'waiting'].includes(reply.state), JSON.stringify(reply))
    return reply.state === state && reply
  })
  const first = await call('start', { kind: 'openai' })
  await reach(first.id, 'waiting')
  assert.match(readFileSync(opened, 'utf8'), /Browser\.app -- https:\/\/auth\.openai\.com\/api\/accounts\/authorize\?fixture=1\n$/)
  const second = await call('start', { kind: 'openai' })
  await reach(first.id, 'cancelled')
  await reach(second.id, 'waiting')
  writeFileSync(join(run, 'approved'), '')
  await reach(second.id, 'complete')
  const refused = await call('start', { kind: 'opencode' })
  assert.match((await reach(refused.id, 'failed')).message, /unsupported authentication URL/)
  console.log('ok native OpenCode: the plugin opens the page, replaces, completes and refuses OAuth sign-ins')

  claude(`[[ -t 0 && -t 1 && $* == 'auth login --claudeai' ]] || exit 1\nexec open 'https://claude.ai/oauth/authorize?code_challenge=fixture'`)
  await reach((await call('start', { kind: 'claude' })).id, 'complete')
  assert.match(readFileSync(opened, 'utf8'), /code_challenge=fixture\n$/)
  const sleeping = join(run, 'sleeping')
  claude(`/bin/sleep 300 &\nprint $! > ${quote(sleeping)}\nwait`)
  const { id } = await call('start', { kind: 'claude' })
  const pid = await until('the Claude child', () => existsSync(sleeping) && Number(readFileSync(sleeping, 'utf8')))
  await call('cancel', { id })
  await reach(id, 'cancelled')
  await until('the end of the Claude process group', () => { try { process.kill(pid, 0) } catch { return true } })
  claude('exit 127')
  assert.match((await reach((await call('start', { kind: 'claude' })).id, 'failed')).message, /claude command was not found/)
  console.log('ok native OpenCode: Claude Code sign-in runs in a terminal, cancels with its children and names a missing command')
} finally {
  helper.kill('SIGTERM')
  child.kill('SIGTERM')
  const stopped = await Promise.race([closed.then(() => true), pause(5000).then(() => false)])
  if (!stopped) { child.kill('SIGKILL'); await closed }
  writeFileSync(join(run, 'server.log'), output)
}
