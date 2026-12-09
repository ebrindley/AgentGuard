// Cloud logins for OpenCode (docs/DESIGN.md section 3, Credentials): AWS, Google
// Cloud and Azure, switched on by state/cloud-logins.json (agent-guard
// cloud-login) or, for AWS, AGENT_GUARD_AWS_AUTH=allow. Real launcher and real
// Seatbelt in a disposable home; the file keeps its name for the AWS-only test it grew from.
import assert from "node:assert/strict"
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { spawn, spawnSync } from "node:child_process"
import { stage, layoutWithChecker, isolateHarness } from "./engines/zsh.mjs"

assert.equal(process.versions.node.split(".")[0], "24")
const root = resolve(dirname(fileURLToPath(import.meta.url)), "..")
const run = realpathSync(mkdtempSync("/tmp/agentguard-aws-auth-"))
console.log(`Cloud login fixture: ${run}`)
const ok = message => console.log(`ok ${message}`)

// Per provider: the folder under the home, what the fixture puts there, what a
// session can read, the names a login lets it write (op: write, nested, atomic,
// lockfile or sqlite), and what stays locked even when the login is on.
const providers = {
  aws: {
    root: ".aws", label: "AWS",
    files: { config: "[profile fixture]\nregion=us-east-1\n", credentials: "dummy credential" },
    dirs: ["sso/cache", "login/cache", "cli/cache"],
    reads: [["credentials", "dummy credential"], ["config", "[profile fixture]\nregion=us-east-1\n"]],
    writes: [["sso/cache/fixture.json", "atomic"], ["login/cache/fixture.json", "atomic"], ["cli/cache/fixture.json", "atomic"]],
    locked: [["config", "write"], ["credentials", "write"], ["sso/other.json", "write"], ["extra", "write"]],
    pinned: ["sso/cache", "login/cache", "cli/cache"],
    config: "config", cache: "sso/cache",
  },
  gcloud: {
    root: ".config/gcloud", label: "Google Cloud",
    files: { "application_default_credentials.json": "{}", properties: "[core]\nproject = fixture\n",
             active_config: "default", "configurations/config_default": "[core]\naccount = fixture\n" },
    dirs: ["logs"],
    reads: [["application_default_credentials.json", "{}"], ["properties", "[core]\nproject = fixture\n"]],
    writes: [["logs/2026.01.01/run.log", "nested"], ["access_tokens.db-journal", "lockfile"], ["access_tokens.db", "sqlite"],
             ["credentials.db-journal", "lockfile"], ["credentials.db", "sqlite"]],
    locked: [["properties", "write"], ["configurations/config_default", "write"], ["active_config", "write"],
             ["application_default_credentials.json", "write"], ["legacy_credentials/x/adc.json", "nested"],
             [".last_update_check.json", "write"], ["extra", "write"]],
    pinned: ["logs"],
    config: "properties", cache: "logs",
  },
  azure: {
    root: ".azure", label: "Azure",
    files: { config: "[core]\ncollect_telemetry = no\n", "azureProfile.json": "{}", "msal_token_cache.json": "{\"AccessToken\":{}}",
             "service_principal_entries.json": "[]", "clouds.config": "" },
    dirs: ["logs", "commands", "telemetry", "cliextensions/ext"],
    reads: [["msal_token_cache.json", "{\"AccessToken\":{}}"], ["azureProfile.json", "{}"], ["config", "[core]\ncollect_telemetry = no\n"]],
    writes: [["msal_token_cache.json", "write"], ["msal_token_cache.json.lockfile", "lockfile"], ["az.sess", "write"],
             ["commandIndex.json", "write"], ["commands/a.log", "write"], ["logs/az.log", "write"], ["telemetry/20260101/cache", "nested"]],
    locked: [["config", "write"], ["azureProfile.json", "write"], ["clouds.config", "write"], ["service_principal_entries.json", "write"], ["msal_http_cache.bin", "write"],
             ["cliextensions/ext/x.py", "write"], ["extra", "write"]],
    pinned: ["logs", "commands", "telemetry"],
    config: "config", cache: "commands",
  },
}
const ids = Object.keys(providers)
const sqliteBin = "/usr/bin/sqlite3"

const home = join(run, "home"), tree = join(run, "source"), project = join(home, "Projects/app")
const engine = join(home, "Library/Application Support/AgentGuard")
const store = join(engine, "state/cloud-logins.json")
for (const path of [tree, project, join(home, "Agent Guard"), join(engine, "state")]) mkdirSync(path, { recursive: true })
stage(root, tree, home)
isolateHarness(tree)
const release = layoutWithChecker(tree, engine)
const profilePath = join(release, "profile.sb")
writeFileSync(profilePath, readFileSync(profilePath, "utf8").replace('(subpath "/private/tmp")', '(require-all (subpath "/private/tmp") (require-not (subpath (param "HOME"))))'))
const standIn = join(home, ".grok/bin/grok")
mkdirSync(dirname(standIn), { recursive: true })
writeFileSync(standIn, "#!/bin/zsh -f\n", { mode: 0o755 })
writeFileSync(join(engine, "state/grok-executable"), `${standIn}\n`)

const sh = (p, ...rest) => join(home, p, ...rest)
function populate(id, { linkRoot = false } = {}) {
  const p = providers[id]
  let base = sh(p.root)
  if (linkRoot) {
    base = sh("dotfiles", id)
    mkdirSync(dirname(sh(p.root)), { recursive: true })
    symlinkSync(base, sh(p.root))
  }
  for (const [name, text] of Object.entries(p.files)) { mkdirSync(dirname(join(base, name)), { recursive: true }); writeFileSync(join(base, name), text) }
  for (const d of p.dirs) mkdirSync(join(base, d), { recursive: true })
  if (id === "gcloud") {
    const created = spawnSync(sqliteBin, [join(base, "access_tokens.db"), "create table access_tokens (account_id text, access_token text)"], { encoding: "utf8" })
    assert.equal(created.status, 0, created.stderr)
    const creds = spawnSync(sqliteBin, [join(base, "credentials.db"), "create table credentials (account_id text primary key, value blob); insert into credentials values ('a', 'secret')"], { encoding: "utf8" })
    assert.equal(creds.status, 0, creds.stderr)
  }
  if (id === "azure") writeFileSync(join(base, "msal_token_cache.json"), "{\"AccessToken\":{}}")
  return base
}
function reset(guardList = "") {
  for (const p of [".aws", ".config", ".azure", "dotfiles", ".pypirc", ".password-store"]) rmSync(sh(p), { recursive: true, force: true })
  rmSync(store, { force: true })
  rmSync(join(project, "linked"), { recursive: true, force: true })
  mkdirSync(project, { recursive: true })
  writeFileSync(join(home, "Agent Guard/Guard List.txt"), `ALLOW\n${project}\nREAD ONLY\n${guardList.split("|")[0] ?? ""}\nDENY\n${guardList.split("|")[1] ?? ""}\n`)
}
const writeStore = states => { mkdirSync(dirname(store), { recursive: true }); writeFileSync(store, typeof states === "string" ? states : JSON.stringify(states)) }
const baseEnv = { HOME: home, PATH: "/usr/bin:/bin:/usr/sbin:/sbin" }
function render(env = {}, harness = null) {
  const args = [join(release, "launch"), ...(harness ? ["--harness", harness] : []), "profile"]
  return spawnSync("/bin/zsh", args, { cwd: project, env: { ...baseEnv, ...env }, encoding: "utf8" })
}
let profileCount = 0
function profileFor(env = {}, harness = null) {
  const rendered = render(env, harness)
  assert.equal(rendered.status, 0, rendered.stderr)
  const file = join(run, `profile-${++profileCount}.sb`)
  writeFileSync(file, rendered.stdout)
  return file
}
function sandboxed(profile, script, env = {}, args = []) {
  return spawnSync("/usr/bin/sandbox-exec", ["-f", profile, "-D", `HOME=${home}`, "-D", `DARWIN_TEMP=${run}/temp`, "-D", `DARWIN_CACHE=${run}/temp`, "-D", "GUI=0", process.execPath, "-e", script, ...args],
    { cwd: project, env: { ...baseEnv, ...env }, encoding: "utf8" })
}
// The in-sandbox probe: each [path, op] must succeed (allowed) or fail with EPERM or EACCES (denied).
const probeScript = `
  const assert = require('node:assert/strict'), fs = require('node:fs'), path = require('node:path'), cp = require('node:child_process');
  const spec = JSON.parse(process.env.SPEC);
  const denied = fn => assert.throws(fn, e => ['EPERM', 'EACCES'].includes(e.code) || /readonly|permission|not permitted|unable to open|Operation not permitted/i.test(String(e.stderr ?? e.message)));
  const act = ([p, op]) => () => {
    if (op === 'write') fs.writeFileSync(p, 'changed');
    else if (op === 'nested') { fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, 'changed'); }
    else if (op === 'atomic') { fs.writeFileSync(p + '.tmp', 'new token'); fs.renameSync(p + '.tmp', p); }
    else if (op === 'lockfile') { fs.writeFileSync(p, 'lock'); fs.rmSync(p); }
    else if (op === 'sqlite') cp.execFileSync(spec.sqlite, [p, "insert into " + (p.endsWith('credentials.db') ? 'credentials' : 'access_tokens') + " values ('b', 'c')"], { stdio: 'pipe' });
    else if (op === 'move') fs.renameSync(p, spec.moveTo + '-' + path.basename(p));
    else throw new Error('unknown op ' + op);
  };
  for (const [p, text] of spec.reads) {
    if (spec.on) assert.equal(fs.readFileSync(p, 'utf8'), text, p); else denied(() => fs.readFileSync(p, 'utf8'));
  }
  for (const item of spec.writes) { if (spec.on && !spec.noWrites) act(item)(); else denied(act(item)); }
  for (const item of spec.locked) denied(act(item));
  for (const p of spec.pinned) denied(act([p, 'move']));
  if (spec.on && spec.sqliteRead) assert.match(cp.execFileSync(spec.sqlite, [spec.sqliteRead, "select count(*) from credentials"], { encoding: 'utf8' }), /^\\d+$/m);
`
function probe(id, { on, base = sh(providers[id].root), env = {}, profile, noWrites = false, extra = {} } = {}) {
  const p = providers[id]
  const at = name => join(base, name)
  const spec = {
    on, noWrites, sqlite: sqliteBin, moveTo: join(project, `${id}`),
    reads: p.reads.map(([name, text]) => [at(name), text]),
    writes: p.writes.map(([name, op]) => [at(name), op]),
    locked: p.locked.map(([name, op]) => [at(name), op]),
    pinned: [base, ...p.pinned.map(name => at(name))].filter(x => x !== sh(".config")),
    sqliteRead: id === "gcloud" ? at("credentials.db") : null,
    ...extra,
  }
  // A root or entry is pinned against a rename; the base itself must hold too.
  const result = sandboxed(profile ?? profileFor(env), probeScript, { SPEC: JSON.stringify(spec) })
  assert.equal(result.status, 0, `${id}: ${result.stderr}`)
}

// Off by default, one provider on at a time, and nothing leaks across providers.
for (const id of ids) {
  reset()
  populate(id)
  probe(id, { on: false })
  ok(`${providers[id].label}: no store, credentials unreadable and nothing writable`)
}
for (const id of ids) {
  reset()
  for (const other of ids) populate(other)
  writeStore({ [id]: "on" })
  const profile = profileFor()
  probe(id, { on: true, profile })
  for (const other of ids.filter(i => i !== id)) probe(other, { on: false, profile })
  ok(`${providers[id].label}: store on reads credentials, writes only caches and logs, keeps configuration locked; other logins stay blocked`)
}
for (const id of ids) {
  reset()
  populate(id)
  writeStore(Object.fromEntries(ids.map(i => [i, i === id ? "off" : "on"])))
  probe(id, { on: false })
  ok(`${providers[id].label}: an explicit off stays blocked while the others are on`)
}

// A Guard List READ ONLY entry for the folder removes the writes; DENY removes the reads too.
for (const id of ids) {
  const rootPath = sh(providers[id].root)
  reset(`${rootPath}|`)
  populate(id)
  writeStore({ [id]: "on" })
  probe(id, { on: true, noWrites: true })
  reset(`|${rootPath}`)
  populate(id)
  writeStore({ [id]: "on" })
  probe(id, { on: false })
  ok(`${providers[id].label}: Guard List READ ONLY removes the writes and DENY removes the reads`)
}

// The root linked into the account home (a dotfiles folder): grants and locks follow the target.
for (const id of ids) {
  reset()
  const base = populate(id, { linkRoot: true })
  writeStore({ [id]: "on" })
  probe(id, { on: true, base })
  ok(`${providers[id].label}: a root linked to another folder in the home gets the same grants and locks`)
}

// A link inside a granted folder's path refuses the launch; a linked configuration file's target stays locked.
for (const id of ids) {
  const p = providers[id]
  reset()
  const base = populate(id)
  const folder = join(base, p.cache)
  rmSync(folder, { recursive: true, force: true })
  mkdirSync(dirname(folder), { recursive: true })
  symlinkSync(project, folder)
  writeStore({ [id]: "on" })
  const rendered = render()
  assert.notEqual(rendered.status, 0)
  assert.match(rendered.stderr, /cache must not contain symlinks/)
  ok(`${p.label}: a redirected writable folder refuses the launch`)
  reset()
  const target = join(project, "linked-config")
  const base2 = populate(id)
  renameSync(join(base2, p.config), target)
  symlinkSync(target, join(base2, p.config))
  writeStore({ [id]: "on" })
  const profile = profileFor()
  const result = sandboxed(profile, `try { require('node:fs').writeFileSync(${JSON.stringify(target)}, 'changed'); process.exit(1) } catch (e) { process.exit(['EPERM', 'EACCES'].includes(e.code) ? 0 : 2) }`)
  assert.equal(result.status, 0, `${id}: ${result.stderr}`)
  ok(`${p.label}: the target of a linked configuration file is write-locked`)
}

// AGENT_GUARD_AWS_AUTH=allow keeps working: it turns AWS on for that launch only, with or without a store, and never turns on the others.
{
  reset()
  for (const id of ids) populate(id)
  probe("aws", { on: true, env: { AGENT_GUARD_AWS_AUTH: "allow" } })
  const profile = profileFor({ AGENT_GUARD_AWS_AUTH: "allow" })
  probe("gcloud", { on: false, profile })
  probe("azure", { on: false, profile })
  writeStore({ aws: "off", gcloud: "off", azure: "off" })
  probe("aws", { on: true, env: { AGENT_GUARD_AWS_AUTH: "allow" } })
  probe("aws", { on: false, env: { AGENT_GUARD_AWS_AUTH: "" } })
  probe("aws", { on: false, env: { AGENT_GUARD_AWS_AUTH: "deny" } })
  writeStore({ aws: "on" })
  probe("aws", { on: true, env: { AGENT_GUARD_AWS_AUTH: "" } })
  ok("AGENT_GUARD_AWS_AUTH=allow turns AWS on for one launch and nothing else")
}

// An unreadable store, a store that is not an object and a linked store turn every login off and say so.
for (const [name, write] of [["malformed", () => writeStore("{ not json")], ["array", () => writeStore("[\"aws\"]")],
                             ["linked", () => { writeFileSync(join(project, "stored.json"), JSON.stringify({ gcloud: "on" })); symlinkSync(join(project, "stored.json"), store) }]]) {
  reset()
  populate("gcloud")
  write()
  const rendered = render()
  assert.equal(rendered.status, 0, rendered.stderr)
  assert.match(rendered.stderr, /ignored, cannot read .*cloud-logins\.json; every cloud login is off/)
  probe("gcloud", { on: false, profile: (() => { const f = join(run, `bad-${name}.sb`); writeFileSync(f, rendered.stdout); return f })() })
  rmSync(store, { force: true })
  ok(`a store that is ${name} leaves every login off`)
}

// The launch log says how to turn a blocked login on, and stops saying it for one that is on.
{
  reset()
  const log = () => readFileSync(join(home, "Agent Guard/last-launch-opencode.log"), "utf8")
  render()
  assert.match(log(), /unreadable and unwritable for OpenCode: .*\.config\/gcloud.*\.azure.*\.pypirc.*\.password-store.*; the cloud logins that are off \(aws, gcloud, azure\) can be turned on with: agent-guard cloud-login <id> on/)
  writeStore({ gcloud: "on" })
  populate("gcloud")
  const rendered = render()
  assert.equal(rendered.status, 0, rendered.stderr)
  assert.doesNotMatch(rendered.stderr, /login is on: credentials readable/)
  assert.match(log(), /the cloud logins that are off \(aws, azure\) can be turned on/)
  assert.doesNotMatch(log().split("\n").find(l => l.startsWith("unreadable")), /gcloud, /)
  assert.match(log(), /Google Cloud login is on: credentials readable, token caches and logs writable, configuration locked/)
  writeStore({ aws: "on", gcloud: "on", azure: "on" })
  populate("aws"); populate("azure")
  render()
  assert.doesNotMatch(log(), /can be turned on with/)
  ok("the launch log names the command that turns a blocked cloud login on")
}

// Azure CLI loads ~/.azure/msal_http_cache.bin with pickle, so the file stays write-locked and an Azure login
// turns the cache off in the session instead. The launcher's own environment is observed through `launch cli`.
{
  mkdirSync(join(home, "fakebin"), { recursive: true })
  writeFileSync(join(home, "fakebin/opencode"), '#!/bin/sh\nif [ "$1" = --version ]; then echo 1.19.3; exit; fi\nexec "$@"\n', { mode: 0o755 })
  mkdirSync(join(home, ".cc-safety-net/rules/agent-guard"), { recursive: true })
  cpSync(join(root, "profiles/opencode/templates/cc-safety-net/rules/agent-guard/rulebook.json"), join(home, ".cc-safety-net/rules/agent-guard/rulebook.json"))
  writeFileSync(join(home, ".cc-safety-net/rules/rule.json"), '{"version":1,"rules":["agent-guard"],"overrides":{},"transparent_wrappers":["env","timeout"]}')
  const sessionEnv = (extra = {}) => {
    const r = spawnSync("/bin/zsh", [join(release, "launch"), "cli", "/usr/bin/env"], { cwd: project, encoding: "utf8", timeout: 30000,
      env: { ...baseEnv, PATH: `${join(home, "fakebin")}:${baseEnv.PATH}`, XDG_CONFIG_HOME: join(home, ".config"), XDG_DATA_HOME: join(home, ".local/share"), XDG_STATE_HOME: join(home, ".local/state"), CC_SAFETY_NET_LEVEL: "standard", ...extra } })
    assert.equal(r.status, 0, `${r.stdout}\n${r.stderr}`)
    return r.stdout
  }
  reset()
  populate("azure")
  assert.doesNotMatch(sessionEnv({ AZURE_CORE_USE_MSAL_HTTP_CACHE: "true" }), /^AZURE_CORE_USE_MSAL_HTTP_CACHE=false$/m)
  writeStore({ azure: "on" })
  assert.match(sessionEnv({ AZURE_CORE_USE_MSAL_HTTP_CACHE: "true" }), /^AZURE_CORE_USE_MSAL_HTTP_CACHE=false$/m)
  writeStore({ azure: "off", gcloud: "on", aws: "on" })
  populate("gcloud")
  assert.doesNotMatch(sessionEnv(), /^AZURE_CORE_/m)
  ok("an Azure login keeps the MSAL HTTP cache read-only and turns it off in the session; the other logins leave the environment alone")
}

// The new built-in denies, in OpenCode and Grok sessions; Grok never reads the store or the AWS variable.
{
  reset()
  for (const id of ids) populate(id)
  writeFileSync(sh(".pypirc"), "[pypi]\npassword = x\n")
  mkdirSync(sh(".password-store"), { recursive: true })
  writeFileSync(sh(".password-store/site.gpg"), "x")
  writeStore({ aws: "on", gcloud: "on", azure: "on" })
  const secrets = [sh(".pypirc"), sh(".password-store/site.gpg")]
  const deniedAll = `
    const fs = require('node:fs'), assert = require('node:assert/strict');
    for (const p of JSON.parse(process.env.PATHS)) {
      assert.throws(() => fs.readFileSync(p), e => ['EPERM', 'EACCES'].includes(e.code), p);
      assert.throws(() => fs.writeFileSync(p, 'x'), e => ['EPERM', 'EACCES'].includes(e.code), p);
    }`
  const credentialFiles = ids.flatMap(id => providers[id].reads.map(([name]) => join(sh(providers[id].root), name)))
  const opencode = sandboxed(profileFor(), deniedAll, { PATHS: JSON.stringify(secrets) })
  assert.equal(opencode.status, 0, opencode.stderr)
  const grokProfile = profileFor({ AGENT_GUARD_AWS_AUTH: "allow" }, "grok")
  const grok = sandboxed(grokProfile, deniedAll, { PATHS: JSON.stringify([...secrets, ...credentialFiles]) })
  assert.equal(grok.status, 0, grok.stderr)
  assert.doesNotMatch(readFileSync(join(home, "Agent Guard/last-launch-grok.log"), "utf8"), /cloud login|agent-guard cloud-login/)
  ok("~/.pypirc and ~/.password-store are blocked for OpenCode and Grok; Grok keeps AWS, Google Cloud and Azure blocked whatever the store or the AWS variable says")
}

// agent-guard cloud-login: show, set under the installer lock, JSON output, usage errors.
{
  const cli = mkdtempSync(join(run, "cli-"))
  const chome = join(cli, "home"), ctree = join(cli, "source")
  const cengine = join(chome, "Library/Application Support/AgentGuard")
  const crelease = join(cengine, "releases/0.0.0-20260101T000000Z")
  const cstore = join(cengine, "state/cloud-logins.json")
  for (const d of [ctree, join(crelease, "bin"), join(cengine, "state"), join(chome, "Agent Guard")]) mkdirSync(d, { recursive: true })
  stage(root, ctree, chome)
  for (const f of ["account.zsh", "lookup.zsh", "updates.zsh"]) cpSync(join(ctree, "engine", f), join(crelease, f))
  cpSync(join(ctree, "engine/agent-guard"), join(crelease, "bin/agent-guard"))
  cpSync(join(ctree, "profiles/opencode/install.sh"), join(crelease, "install.sh"))
  cpSync(join(ctree, "installer"), join(crelease, "installer"), { recursive: true })
  writeFileSync(join(crelease, "RELEASE"), "0.0.0-20260101T000000Z\n")
  writeFileSync(join(crelease, "VERSION"), "0.0.0\n")
  const ag = (...args) => spawnSync("/bin/zsh", ["-f", join(crelease, "bin/agent-guard"), "cloud-login", ...args], { encoding: "utf8", env: { PATH: baseEnv.PATH, HOME: chome } })
  let out = ag()
  assert.equal(out.status, 0, out.stderr)
  assert.equal(out.stdout, "aws: off\ngcloud: off\nazure: off\n")
  assert.equal(existsSync(cstore), false)
  out = ag("gcloud", "on")
  assert.equal(out.status, 0, out.stderr)
  assert.match(out.stdout, /^Cloud login gcloud: on\. It takes effect at the next OpenCode launch\.$/m)
  assert.deepEqual(JSON.parse(readFileSync(cstore, "utf8")), { aws: "off", gcloud: "on", azure: "off" })
  out = ag("--json")
  assert.deepEqual(JSON.parse(out.stdout), { ok: true, changed: false, cloudLogins: { aws: "off", gcloud: "on", azure: "off" } })
  assert.equal(out.stdout.trim().split("\n").length, 1)
  out = ag("azure", "on", "--json")
  assert.deepEqual(JSON.parse(out.stdout), { ok: true, changed: true, cloudLogins: { aws: "off", gcloud: "on", azure: "on" } })
  out = ag("azure", "on", "--json")
  assert.equal(JSON.parse(out.stdout).changed, false)
  out = ag("gcloud", "off")
  assert.equal(out.status, 0, out.stderr)
  assert.deepEqual(JSON.parse(readFileSync(cstore, "utf8")), { aws: "off", gcloud: "off", azure: "on" })
  assert.equal(existsSync(join(cengine, "state/lock")), false)
  assert.deepEqual(readFileSync(cstore, "utf8").trim().split("\n").length, 1)
  for (const bad of [["aws"], ["aws", "maybe"], ["ibm", "on"], ["aws", "on", "extra"]]) {
    out = ag(...bad)
    assert.equal(out.status, 2, bad.join(" "))
  }
  // A launcher in the same home reads what the command wrote.
  rmSync(cstore)
  writeFileSync(cstore, "{ not json")
  out = ag("--json")
  assert.deepEqual(JSON.parse(out.stdout).cloudLogins, { aws: "off", gcloud: "off", azure: "off" })
  out = ag("aws", "on", "--json")
  assert.deepEqual(JSON.parse(out.stdout), { ok: true, changed: true, cloudLogins: { aws: "on", gcloud: "off", azure: "off" } })
  // A store that is a link or a folder is refused, and the lock is released.
  rmSync(cstore)
  symlinkSync(join(cli, "elsewhere.json"), cstore)
  out = ag("aws", "on", "--json")
  assert.equal(out.status, 1)
  assert.deepEqual(JSON.parse(out.stdout), { ok: false, error: `${cstore} is not a regular file`, code: "store-invalid" })
  assert.equal(existsSync(join(cengine, "state/lock")), false)
  rmSync(cstore)
  // Another install or update holds the lock.
  // The installer treats a lock as held only while a zsh with the recorded start time runs.
  const holder = spawn("/bin/zsh", ["-fc", "read -t 60"], { stdio: ["pipe", "ignore", "ignore"] })
  try {
    mkdirSync(join(cengine, "state/lock"))
    writeFileSync(join(cengine, "state/lock/pid"), `${holder.pid}\n`)
    writeFileSync(join(cengine, "state/lock/start"), `${spawnSync("/bin/ps", ["-o", "lstart=", "-p", String(holder.pid)], { encoding: "utf8" }).stdout.trim().replace(/\s+/g, " ")}\n`)
    out = ag("gcloud", "on", "--json")
    assert.equal(out.status, 1)
    assert.equal(JSON.parse(out.stdout).code, "install-running")
    assert.equal(existsSync(cstore), false)
  } finally {
    holder.kill()
    rmSync(join(cengine, "state/lock"), { recursive: true, force: true })
  }
  // An installer that cannot be loaded is reported as the JSON error object, not a bare exit.
  renameSync(join(crelease, "install.sh"), join(crelease, "install.sh.away"))
  out = ag("gcloud", "on", "--json")
  assert.equal(out.status, 1)
  assert.equal(out.stdout.trim().split("\n").length, 1)
  assert.equal(JSON.parse(out.stdout).code, "installer-unavailable")
  assert.equal(ag("gcloud", "on").status, 1)
  renameSync(join(crelease, "install.sh.away"), join(crelease, "install.sh"))
  ok("agent-guard cloud-login shows and sets the three logins, prints one JSON object, refuses bad usage, bad stores, a held lock and an installer it cannot load")
}

// Migration: an update from a release before the switches keeps the Google Cloud and Azure access it had.
{
  const mhome = join(run, "migrate", "home")
  const mengine = join(mhome, "Library/Application Support/AgentGuard"), mstate = join(mengine, "state")
  const mstore = join(mstate, "cloud-logins.json"), mstamp = join(mstate, "stamp.json")
  const migrate = (body, { journal = true } = {}) => {
    const result = spawnSync("/bin/zsh", ["-fc", `
      setopt no_unset extended_glob
      source "$1/installer/lib.zsh"
      home=$2 state=$3 stamp="$3/stamp.json" txn_dir="$3/txn" ag_tstage="$2/stage"
      /bin/mkdir -p "$txn_dir/backup" "$ag_tstage"
      ${journal ? 'touch "$txn_dir/journal"' : ""}
      ${body}`, "migrate", root, mhome, mstate], { encoding: "utf8" })
    assert.equal(result.status, 0, result.stdout + result.stderr)
    return result
  }
  const fresh = ({ stamp, gcloud = false, azure = false }) => {
    rmSync(join(run, "migrate"), { recursive: true, force: true })
    mkdirSync(mstate, { recursive: true })
    if (stamp !== undefined) writeFileSync(mstamp, JSON.stringify(stamp))
    if (gcloud) mkdirSync(join(mhome, ".config/gcloud"), { recursive: true })
    if (azure) mkdirSync(join(mhome, ".azure"), { recursive: true })
  }
  const read = () => JSON.parse(readFileSync(mstore, "utf8"))
  const earlier = { version: "0.9.0", harnesses: ["opencode"] }
  fresh({ stamp: earlier, gcloud: true, azure: true })
  migrate("do_cloud_logins")
  assert.deepEqual(read(), { aws: "off", gcloud: "on", azure: "on" })
  assert.match(readFileSync(join(mstate, "txn/journal"), "utf8"), /cloud-logins begun gcloud=on azure=on\ncloud-logins done\n/)
  const written = readFileSync(mstore, "utf8")
  migrate("do_cloud_logins", { journal: false })
  assert.equal(readFileSync(mstore, "utf8"), written)
  fresh({ stamp: earlier, azure: true })
  migrate("do_cloud_logins")
  assert.deepEqual(read(), { aws: "off", gcloud: "off", azure: "on" })
  fresh({ stamp: earlier })
  migrate("do_cloud_logins")
  assert.equal(existsSync(mstore), false)
  assert.doesNotMatch(readFileSync(join(mstate, "txn/journal"), "utf8"), /cloud-logins/)
  // A login the launcher would refuse stays off, with the reason and the command that turns it on.
  const outside = join(run, "migrate/outside")
  fresh({ stamp: earlier })
  mkdirSync(join(mhome, ".config"), { recursive: true })
  mkdirSync(join(outside, "gcloud"), { recursive: true })
  symlinkSync(join(outside, "gcloud"), join(mhome, ".config/gcloud"))
  mkdirSync(join(mhome, ".azure"), { recursive: true })
  mkdirSync(join(outside, "logs"), { recursive: true })
  symlinkSync(join(outside, "logs"), join(mhome, ".azure/logs"))
  let result = migrate("do_cloud_logins")
  assert.match(result.stdout, /Google Cloud login left off: .* resolves outside the account home\. Turn it on with: agent-guard cloud-login gcloud on/)
  assert.match(result.stdout, /Azure login left off: .*logs is or is reached through a link\. Turn it on with: agent-guard cloud-login azure on/)
  assert.equal(existsSync(mstore), false)
  // A folder linked to another place inside the home is accepted, as the launcher does.
  fresh({ stamp: earlier })
  mkdirSync(join(mhome, ".config"), { recursive: true })
  mkdirSync(join(mhome, "dotfiles/gcloud"), { recursive: true })
  symlinkSync(join(mhome, "dotfiles/gcloud"), join(mhome, ".config/gcloud"))
  result = migrate("do_cloud_logins")
  assert.doesNotMatch(result.stdout, /left off/)
  assert.deepEqual(read(), { aws: "off", gcloud: "on", azure: "off" })
  // A fresh install writes nothing, and neither does a later update of a release that has the switches.
  fresh({ gcloud: true, azure: true })
  migrate("do_cloud_logins")
  assert.equal(existsSync(mstore), false)
  fresh({ stamp: { ...earlier, cloud_logins: true }, gcloud: true, azure: true })
  migrate("do_cloud_logins")
  assert.equal(existsSync(mstore), false)
  // An existing store is the operator's and stays as it is.
  fresh({ stamp: earlier, gcloud: true, azure: true })
  writeFileSync(mstore, JSON.stringify({ aws: "off", gcloud: "off", azure: "off" }))
  migrate("do_cloud_logins")
  assert.deepEqual(read(), { aws: "off", gcloud: "off", azure: "off" })
  // A rollback removes what the step wrote, and only that.
  fresh({ stamp: earlier, gcloud: true })
  migrate("do_cloud_logins; undo_cloud_logins")
  assert.equal(existsSync(mstore), false)
  assert.match(readFileSync(join(mstate, "txn/journal"), "utf8"), /cloud-logins undone\n$/)
  fresh({ stamp: earlier, gcloud: true })
  migrate("do_cloud_logins")
  writeFileSync(mstore, JSON.stringify({ aws: "on", gcloud: "on", azure: "off" }))
  migrate("undo_cloud_logins", { journal: false })
  assert.deepEqual(read(), { aws: "on", gcloud: "on", azure: "off" })
  // An interrupted step resumes from its journal line, not from the folders as they are now.
  fresh({ stamp: earlier, gcloud: true, azure: true })
  migrate('ag_backup cloud-logins "$state/cloud-logins.json"; ag_jnl cloud-logins begun "gcloud=on azure=off"; do_cloud_logins', { journal: true })
  assert.deepEqual(read(), { aws: "off", gcloud: "on", azure: "off" })
  ok("an update from an earlier release turns Google Cloud and Azure on when their folders exist; a fresh install and later updates write nothing; the step undoes and resumes")
}

// The Grok and Pi profiles name their own credential sets; the plugin names the command to run for a cloud path.
assert.match(readFileSync(join(root, "profiles/opencode/plugin.js"), "utf8"), /CLOUD_LOGINS = \{ "~\/\.aws": "aws", "~\/\.config\/gcloud": "gcloud", "~\/\.azure": "azure" \}/)
ok("the OpenCode plugin maps each cloud path to its login")

rmSync(run, { recursive: true, force: true })
