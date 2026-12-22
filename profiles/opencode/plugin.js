import { closeSync, constants, existsSync, fstatSync, lstatSync, openSync, readFileSync, readSync, realpathSync, renameSync, unlinkSync, writeFileSync } from "node:fs"
import { basename, dirname, join, resolve } from "node:path"
import { homedir, tmpdir } from "node:os"
import { randomBytes } from "node:crypto"
import { fileURLToPath, pathToFileURL } from "node:url"
import { permissionTool } from "./permissions.js"

const HOME = realpathSync(homedir())
const ENGINE = join(HOME, "Library/Application Support/AgentGuard")
const STATE = join(ENGINE, "state")
const LIST = "~/Agent Guard/Guard List.txt"
const SAFE_UNGUARDED = new Set(["invalid", "question", "todowrite", "webfetch", "websearch", "plan_exit", "agent_guard_status"])
const READS = new Set(["read", "glob", "grep", "list", "lsp"])
const CONFIG = /\/\.cc-safety-net(\/|$)/
// The fixed .env rule, mirrored from profiles/opencode/credentials.sb. Seatbelt
// matches it without regard to case on a case-insensitive volume.
const ENV_FILE = /\/\.env($|\.)/i
const ENV_TEMPLATE = /\/\.env\.(example|sample|template)$/i
const tilde = p => p === HOME || p.startsWith(HOME + "/") ? "~" + p.slice(HOME.length) : p
// The cloud login that unblocks a credential path (agent-guard cloud-login).
const CLOUD_LOGINS = { "~/.aws": "aws", "~/.config/gcloud": "gcloud", "~/.azure": "azure" }
// cc-safety-net's denial text reaches the agent under Agent Guard's name. The Rule
// line keeps cc-safety-net's rule ID.
const renamed = text => text.replace(/^BLOCKED by CC Safety Net/, "Blocked by Agent Guard").replaceAll("CC Safety Net", "Agent Guard")
// Added below a shell command's output that holds a Seatbelt denial, which names no
// guard. Every sentence holds for any guarded session; ps is setuid, and Seatbelt
// refuses such programs under any profile. The note says "may": the phrase also
// appears in output the sandbox did not cause.
const SANDBOX_DENIAL = /operation not permitted/i
const SANDBOX_NOTE = "Agent Guard: this session runs in Agent Guard's sandbox, which protects against agent mistakes. It may have blocked this path: it blocks writes outside the allowed folders, reads of credentials and .env files, and the programs ps, open, launchctl and codesign. Do not retry with workarounds."
const SANDBOX_ALLOW_APP = "The user can allow a folder by opening Agent Guard and choosing Access, or run the command in a terminal outside Agent Guard."
const SANDBOX_ALLOW_LIST = `The user can allow a folder in ${LIST}, then relaunch, or run the command in a terminal outside Agent Guard.`
const ALLOW_IN_APP = "To allow it, open Agent Guard and choose Access."
// The native app is installed when its executable exists in /Applications or
// ~/Applications; the older AppleScript app's executable is named "applet".
const nativeAppInstalled = () => ["/Applications", join(HOME, "Applications")].some((dir) => existsSync(join(dir, "Agent Guard.app/Contents/MacOS/AgentGuard")))
// Decision D18: deleting a whole repository needs the user's approval. An answer
// that comes back sooner than a person can read the request is a client approving
// by itself (opencode run --auto), which the plugin cannot otherwise see.
const CONFIRM_MIN_MS = 1500
// Keep the full command visible without rendering terminal controls or bidi marks.
const shownCommand = command => JSON.stringify(command).replace(/[\u007f-\u009f\p{Cf}\p{Zl}\p{Zp}]/gu, char =>
  char.split("").map(unit => "\\u" + unit.charCodeAt(0).toString(16).padStart(4, "0")).join(""))
const UNSAFE_NET_ENV = ["CC_SAFETY_NET_HOME", "CC_SAFETY_NET_WORKTREE", "SAFETY_NET_WORKTREE", "CC_SAFETY_NET_AUDIT_HOME"]
const releaseID = value => typeof value === "string" && value.length <= 100 && /^[0-9A-Za-z.+-]+$/.test(value) && value !== "." && value !== ".." ? value : null
const publicReleaseID = value => typeof value === "string" && /^(?:dev|\d+\.\d+\.\d+(?:\.\d+)?(?:-(?:rc|beta|alpha|pre)[.-]?\d+)?)-(?:\d{8}T\d{6}Z|fixture)$/.test(value) ? value : null
const ERRNOS = new Set(["EPERM", "EACCES", "ENOENT", "ENOTDIR", "ELOOP", "ENAMETOOLONG"])
const RULE_IDS = new Set(["guard.path.deny", "guard.path.protected", "guard.path.readonly", "guard.path.unlisted", "guard.path.invalid", "unattributed", "custom", "secret.basename.env", "git.reset-hard", "rm.recursive-force-root-or-home", "rm.recursive-force-outside-cwd"])
const EVENT_FIELDS = {
  layer: new Set(["guard", "filesystem", "sandbox", "opencode", "unknown"]),
  stage: new Set(["initialization", "sandbox-probe", "rules-load", "engine-load", "api-load", "tool-hook", "path-read", "path-write", "path-resolve", "workdir", "safety-net"]),
  code: new Set(["sandbox-unverified", "rules-unavailable", "engine-unavailable", "api-unavailable", "hooks-unavailable", "release-unavailable", "launcher-release-unavailable", "unguarded", "path-denied", "path-protected", "path-not-writable", "path-invalid", "patch-paths-missing", "filesystem-error", "safety-net-failed", "command-denied"]),
  tool: new Set(["read", "bash", "write", "other"]),
  ruleId: RULE_IDS,
  errno: new Set([...ERRNOS, "unknown"]),
  remediation: new Set(["relaunch", "reinstall", "review-guard-list", "review-policy", "review-path", "launch-guarded", "none"]),
}

function sanitizedEvent(event) {
  if (!event || !Number.isSafeInteger(event.timestamp) || event.timestamp < 0) return null
  const result = { timestamp: event.timestamp }
  for (const [key, values] of Object.entries(EVENT_FIELDS)) {
    if (!values.has(event[key])) return null
    result[key] = event[key]
  }
  result.release = publicReleaseID(event.release)
  return result
}

// Advisory support evidence, never an enforcement input. Existing writable log
// permissions suffice; failing to retain an observation cannot change a verdict.
const EVENT_LOGS = join(HOME, ".cc-safety-net/logs")
const EVENT_LOG = join(EVENT_LOGS, "agent-guard-events.json")
const EVENT_OPEN = constants.O_NOFOLLOW | constants.O_NONBLOCK
// Darwin's sys/fcntl.h. Node does not expose this flag in fs.constants.
const O_EXLOCK = 0x20
const EVENT_LIMIT = 32
const EVENT_BYTES = 65536
let pendingEvents = [], eventRetry

function readEvents() {
  let fd
  try {
    fd = openSync(EVENT_LOG, constants.O_RDONLY | EVENT_OPEN)
  } catch (error) {
    if (error.code === "ENOENT") return []
    throw error
  }
  try {
    const info = fstatSync(fd)
    if (!info.isFile() || info.nlink !== 1) throw new Error("Invalid advisory event file")
    if (info.size > EVENT_BYTES) return []
    const buffer = Buffer.alloc(EVENT_BYTES + 1)
    const bytes = readSync(fd, buffer, 0, buffer.length, 0)
    if (bytes > EVENT_BYTES) return []
    try {
      const previous = JSON.parse(buffer.toString("utf8", 0, bytes))
      if (previous.schemaVersion === 1 && previous.advisory === true && Array.isArray(previous.events))
        return previous.events.slice(-EVENT_LIMIT).map(sanitizedEvent).filter(Boolean)
    } catch { /* Discard invalid advisory history and retain future observations. */ }
    return []
  } finally { closeSync(fd) }
}

function flushEvents(retries = 8) {
  eventRetry = undefined
  let lock
  try {
    if (realpathSync(EVENT_LOGS) !== EVENT_LOGS || !lstatSync(EVENT_LOGS).isDirectory()) return
    try {
      // Keep the same lock inode across log replacements. The kernel releases
      // the lock when this descriptor closes, including after process exit.
      lock = openSync(`${EVENT_LOG}.lock`, EVENT_OPEN | constants.O_CREAT | constants.O_RDWR | O_EXLOCK, 0o600)
    } catch (error) {
      if (retries > 0 && ["EAGAIN", "EWOULDBLOCK"].includes(error.code))
        eventRetry = setTimeout(() => flushEvents(retries - 1), 25)
      return
    }
    const info = fstatSync(lock)
    if (!info.isFile() || info.nlink !== 1) return
    const events = [...readEvents(), ...pendingEvents].slice(-EVENT_LIMIT)
    const next = `${EVENT_LOG}.next`
    // Reuse one staging name even after a crash. Unlink removes only that entry.
    try { unlinkSync(next) } catch (error) { if (error.code !== "ENOENT") throw error }
    const fd = openSync(next, EVENT_OPEN | constants.O_CREAT | constants.O_EXCL | constants.O_WRONLY, 0o600)
    try { writeFileSync(fd, JSON.stringify({ schemaVersion: 1, advisory: true, events }) + "\n") }
    finally { closeSync(fd) }
    renameSync(next, EVENT_LOG)
  } catch {} finally {
    if (lock !== undefined) { try { closeSync(lock) } catch {} }
    if (!eventRetry) pendingEvents = []
  }
}

function recordEvent(fields) {
  if (process.platform !== "darwin") return
  const event = sanitizedEvent({ timestamp: Date.now(), tool: "other", ruleId: "unattributed", errno: "unknown", release: RELEASE ? basename(RELEASE) : null, ...fields })
  if (!event) return
  pendingEvents.push(event)
  if (pendingEvents.length > EVENT_LIMIT) pendingEvents.shift()
  if (!eventRetry) flushEvents()
}

// The release folder this file really lives in, whatever link OpenCode loaded it
// through. cc-safety-net and the version come from that release; a copy outside
// releases/ gets neither.
const SELF = realpathSync(fileURLToPath(import.meta.url))
const RELEASES = join(ENGINE, "releases") + "/"
const RELEASE = (() => {
  if (!SELF.startsWith(RELEASES)) return null
  const id = releaseID(SELF.slice(RELEASES.length).split("/")[0])
  if (!id) return null
  const dir = join(RELEASES, id)
  return existsSync(join(dir, "RELEASE")) ? dir : null
})()
const VERSION = (() => {
  try {
    const value = readFileSync(join(RELEASE, "VERSION"), "utf8").trim()
    return value.length <= 80 && /^(?:dev|\d+\.\d+\.\d+(?:\.\d+)?(?:-(?:rc|beta|alpha|pre)[.-]?\d+)?)$/.test(value) ? value : null
  } catch { return null }
})()

// The launcher names its release in AGENT_GUARD_RELEASE. After an update this file
// is loaded through current from the new release, so it hands over to the
// launcher's release: only a folder in the write-protected releases/ qualifies, and
// the module must really live there, so it does not hand over again. A named
// release that is gone or broken loads no cc-safety-net (DELEGATE false).
const WANTED = process.env.AGENT_GUARD_RELEASE ?? ""
const DELEGATE = await (async () => {
  if (!releaseID(WANTED) || WANTED === basename(RELEASE ?? "")) return null
  const dir = join(RELEASES, WANTED)
  try {
    const file = realpathSync(join(dir, "profiles/opencode/plugin.js"))
    if (!existsSync(join(dir, "RELEASE")) || !file.startsWith(dir + "/")) return false
    return (await import(pathToFileURL(file).href)).AgentGuard ?? false
  } catch {
    return false
  }
})()

const under = (p, root) => p === root || p.startsWith(root === "/" ? "/" : root + "/")

function canonical(p) {
  try {
    return realpathSync(p)
  } catch (error) {
    if (error.code !== "ENOENT") throw error
    let dangling = true
    try { lstatSync(p) } catch { dangling = false }
    if (dangling) throw new Error(`Agent Guard: dangling symlink ${p}`)
    const parent = dirname(p)
    if (parent === p) throw error
    return join(canonical(parent), basename(p))
  }
}

function sandboxed() {
  const observed = result => ({ method: "protected-state-write-probe", result, timestamp: Date.now() })
  try {
    if (lstatSync(STATE).isSymbolicLink()) return observed("unknown")
  } catch {
    return observed("unknown")
  }
  const probe = join(STATE, `.probe-${process.pid}-${randomBytes(6).toString("hex")}`)
  try {
    closeSync(openSync(probe, constants.O_CREAT | constants.O_EXCL | constants.O_WRONLY | constants.O_NOFOLLOW))
    unlinkSync(probe)
    return observed("unconfined")
  } catch (error) {
    return observed(error.code === "EPERM" ? "confined" : "unknown")
  }
}

function loadRules(onError) {
  try {
    const selected = process.env.AGENT_GUARD_CONTEXT
    const file = selected?.startsWith(join(STATE, "opencode") + "/") ? selected : join(STATE, "rules.json")
    const rules = JSON.parse(readFileSync(file, "utf8"))
    for (const key of ["allow", "readonly", "deny", "skills", "configs", "protected"])
      if (!Array.isArray(rules[key]) || rules[key].some(p => typeof p !== "string" || !p.startsWith("/"))) return null
    for (const key of ["writable", "pins", "credentials"])
      if (rules[key] !== undefined && (!Array.isArray(rules[key]) || rules[key].some(p => typeof p !== "string" || !p.startsWith("/")))) return null
    if (!rules.checker?.startsWith(join(STATE, "opencode") + "/") || !existsSync(join(rules.checker, "rules/rule.json"))) return null
    return rules
  } catch (error) {
    onError?.(ERRNOS.has(error.code) ? error.code : "unknown")
    return null
  }
}

function installedRelease() {
  try {
    const current = realpathSync(join(ENGINE, "current"))
    const id = releaseID(basename(current))
    return id && current === join(RELEASES, id) && existsSync(join(current, "RELEASE")) ? id : null
  } catch { return null }
}

const shellQuote = value => "'" + value.replaceAll("'", "'\\''") + "'"

function normalizedCommand(command) {
  // Exact Guard exports only, including commands copied from a pinned release.
  // Never parse or remove arbitrary user shell setup.
  const prefix = `export PATH=${shellQuote(RELEASES).slice(0, -1)}`
  while (command.startsWith(prefix)) {
    const end = command.indexOf("\n")
    if (end < 0) break
    const line = command.slice(0, end)
    const suffix = "/peers':$PATH"
    if (!line.endsWith(suffix)) break
    const id = line.slice(prefix.length, -suffix.length)
    if (!releaseID(id) || line !== `export PATH=${shellQuote(join(RELEASES, id, "peers"))}:$PATH`) break
    command = command.slice(end + 1)
  }
  return command
}

// A system .zshenv that sets ZDOTDIR replaces the one peerEnv passes.
const SYSTEM_ZDOTDIR = (() => {
  try { return /\bZDOTDIR\b/.test(readFileSync("/etc/zshenv", "utf8")) } catch (error) { return error.code !== "ENOENT" }
})()

function patchPaths(text) {
  if (typeof text !== "string") return []
  return [...text.matchAll(/^\*\*\* (?:Add File|Update File|Delete File|Move to):(.*)$/gm)].map(m => m[1].trim())
}

async function guard(input) {
  const { directory } = input
  const sandbox = sandboxed()
  // The launcher sets AGENT_GUARD_OUTER_SANDBOX=1 when it runs OpenCode under
  // another tool's sandbox without its own profile (DESIGN.md section 15, D10).
  // That sandbox can deny the probe's write too, so the session stays unguarded.
  const outer = process.env.AGENT_GUARD_OUTER_SANDBOX === "1"
  const guarded = !outer && sandbox.result === "confined"
  const selectedRules = process.env.AGENT_GUARD_CONTEXT
  const rulesSource = selectedRules?.startsWith(join(STATE, "opencode") + "/") ? "snapshot" : "global"
  const failures = []
  const failure = (stage, code, remediation, errno = "unknown") => {
    const value = { layer: "guard", stage, code, remediation, errno }
    failures.push(value)
    recordEvent(value)
  }
  let rulesErrno = "unknown"
  const rules = outer ? null : loadRules(errno => { rulesErrno = errno })
  if (sandbox.result === "unknown") failure("sandbox-probe", "sandbox-unverified", "launch-guarded")
  if (!RELEASE) failure("initialization", "release-unavailable", "reinstall")
  if (DELEGATE === false) failure("initialization", "launcher-release-unavailable", "relaunch")
  if (!rules && !outer) failure("rules-load", "rules-unavailable", "relaunch", rulesErrno)
  if (guarded) {
    for (const name of UNSAFE_NET_ENV) delete process.env[name]
    if (!["strict", "paranoid"].includes(process.env.CC_SAFETY_NET_LEVEL)) process.env.CC_SAFETY_NET_LEVEL = "standard"
    process.env.CC_SAFETY_NET_PROJECT_TIGHTEN_ONLY = "1"
    if (rules) process.env.CC_SAFETY_NET_HOME = rules.checker
  }
  const bypass = process.env.AGENT_GUARD_BYPASS === "1"
  let net = null, checkCommand = null, moduleLoaded = false, repositoryDelete = null
  if (RELEASE && DELEGATE !== false && (!guarded || rules)) {
    try {
      const module = await import(pathToFileURL(join(RELEASE, "vendor/cc-safety-net/dist/index.js")).href)
      moduleLoaded = true
      net = await module.default.server(input)
      if (!net || typeof net["tool.execute.before"] !== "function") {
        failure("engine-load", "hooks-unavailable", "reinstall")
        net = null
      }
    } catch (error) { failure("engine-load", "engine-unavailable", "reinstall", ERRNOS.has(error.code) ? error.code : "unknown") }
    try {
      checkCommand = (await import(pathToFileURL(join(RELEASE, "vendor/cc-safety-net/dist/api.js")).href)).checkCommand
      if (typeof checkCommand !== "function") checkCommand = null
    } catch {}
    if (!checkCommand) failure("api-load", "api-unavailable", "reinstall")
    // Absent from a release older than this plugin: the confirmation is then skipped.
    try { repositoryDelete = (await import(pathToFileURL(join(RELEASE, "checker/repository.mjs")).href)).repositoryDelete } catch {}
  }
  // cc-safety-net drops a rule source it cannot load and goes on allowing, so the
  // session copy must prove Agent Guard's Git rules are in force (docs/DESIGN.md
  // section 5, Command checker).
  let checkerRules = !guarded || !rules || !checkCommand
  let gitRuleCheck = "not-run"
  if (!checkerRules) {
    try {
      const probe = checkCommand({ command: "git config core.hooksPath agent-guard-probe", cwd: directory })
      checkerRules = probe.kind === "deny" && probe.ruleId === "custom.agent-guard-git/hooks-path"
    } catch {}
    gitRuleCheck = checkerRules ? "passed" : "failed"
    if (!checkerRules) failure("rules-load", "rules-unavailable", "review-policy")
  }
  const temps = [...new Set([canonical(tmpdir()), "/private/tmp"])]
  // OpenCode Guard's engine folder holds the forwarders after a migration.
  const protectedRoots = [ENGINE, join(HOME, "Library/Application Support/OpenCodeGuard"), join(HOME, "Agent Guard"),
    join(HOME, ".cc-safety-net")]
    .map(p => { try { return realpathSync(p) } catch { return p } })

  const namedSkill = p => /\/\.opencode\/skills?\/[^/]+|\/\.config\/opencode\/skills?\/[^/]+|\/\.(agents|claude)\/skills\/[^/]+/.test(p)
  const skillContent = p => namedSkill(p) || rules?.skills.some(r => p !== r && under(p, r)) ||
    configRoots.some(r => ["skill", "skills"].some(name => p !== join(r, name) && under(p, join(r, name))))
  const configRoots = [...(rules?.configs ?? []), join(directory, ".opencode")]
    .map(p => { try { return realpathSync(p) } catch { return p } })
  const toolClass = tool => READS.has(tool) ? "read" : tool === "bash" ? "bash" : ["write", "edit", "apply_patch"].includes(tool) ? "write" : "other"
  // Looked up on first use, once per session.
  let nativeApp
  const nativeAppPresent = () => nativeApp ??= nativeAppInstalled()
  // A path under a fixed protection stays blocked whatever the Guard List says, so
  // Access cannot unblock it and the hint is left off.
  const guardListMessage = (text, p) => nativeAppPresent() && !fixedProtection(p) && !protectedRoot(p) ? `${text} ${ALLOW_IN_APP}` : text
  const refuse = (tool, message, stage, code, remediation, ruleId = "unattributed", errno = "unknown") => {
    recordEvent({ layer: "guard", stage, code, remediation, ruleId, errno, tool: toolClass(tool) })
    throw new Error(message)
  }
  const configRoot = p => p.match(/^.*?\/\.cc-safety-net(?=\/|$)/)?.[0] ?? null
  // The protected root that covers p, for the refusal text.
  const protectedRoot = p => protectedRoots.find(r => under(p, r)) ?? rules?.protected.find(r => under(p, r)) ??
    (CONFIG.test(p) && !skillContent(p) ? configRoot(p) : null) ?? (rules?.pins ?? rules?.skills ?? []).find(r => r === p) ?? null
  const protectedMessage = (shown, root) =>
    `Agent Guard: ${shown} is protected (${tilde(root)}). That is a fixed Agent Guard root and cannot be unlocked from the Guard List (${LIST}).`
  // A denial Seatbelt makes under the fixed credential and .env rules. Only a
  // launch that wrote the credential paths into the rules file can attribute them.
  const fixedProtection = p => {
    if (!Array.isArray(rules?.credentials)) return null
    const root = rules.credentials.find(r => under(p, r))
    if (root) {
      const login = CLOUD_LOGINS[tilde(root)]
      return `${tilde(root)} is a credential path${login ? `; the login can be turned on with \`agent-guard cloud-login ${login} on\`` : ""}`
    }
    if (ENV_FILE.test(p) && !ENV_TEMPLATE.test(p)) return ".env files are blocked, except .env.example, .env.sample and .env.template"
    return null
  }
  const fixedMessage = (shown, reason) =>
    `Agent Guard: ${shown} is blocked by a fixed Agent Guard protection (${reason}). It cannot be changed from the Guard List; see "Configure OpenCode" in USAGE.md and SECURITY.md in the Agent Guard documentation.`
  // Shell startup files can prepend native CLIs ahead of the session wrappers.
  const peers = RELEASE && existsSync(join(RELEASE, "peers")) ? join(RELEASE, "peers") : null
  const peerCommand = command => `export PATH=${shellQuote(peers)}:$PATH\n${command}`
  // A guarded session, or a peer of another guarded session, which keeps that
  // session's wrappers first.
  const peerSession = guarded || outer && !!process.env.AGENT_GUARD_PEER_PATH
  // The host shows each command's text, so the wrappers go first through the
  // environment of the shell it starts. A user's startup file could undo that, so
  // the shell reads one from peers/startup, which runs the user's, restores these
  // variables and puts the wrappers first again. OpenCode runs a command with -c,
  // neither login nor interactive: zsh reads .zshenv and bash reads BASH_ENV, which
  // no other shell uses.
  const peerEnv = (env, zsh) => {
    const startup = join(peers, "startup")
    // Later updates can remove this release while the session runs.
    if (!existsSync(startup)) return {}
    return {
      PATH: `${peers}:${env.PATH}`,
      BASH_ENV: join(startup, "bash"), AGENT_GUARD_BASH_ENV: env.BASH_ENV,
      ...(zsh ? { ZDOTDIR: startup, AGENT_GUARD_ZDOTDIR: env.ZDOTDIR } : {}),
    }
  }
  // OpenCode 1 calls shell.env for each command, without naming the shell. It does
  // so for the user's own `!` commands too, whose login shell would not restore
  // BASH_ENV, so only the agent's calls count. Some models number their calls alike
  // in every session.
  const peerCalls = new Set()
  const peerCall = ({ sessionID, callID }) => `${sessionID} ${callID}`
  const shellEnv = async (info, output) => {
    await net?.["shell.env"]?.(info, output)
    if (peerCalls.delete(peerCall(info))) Object.assign(output.env, peerEnv({ ...process.env, ...output.env }, true))
  }
  // OpenCode 2 calls this before it starts a shell (v2.js).
  const peerShell = event => {
    // A remote environment has no PATH here, and no wrappers.
    if (!peerSession || !peers || typeof event.env?.PATH !== "string") return
    const zsh = /^zsh(-|$)/i.test(basename(event.shell))
    Object.assign(event.env, peerEnv(event.env, zsh && !SYSTEM_ZDOTDIR))
    if (zsh && SYSTEM_ZDOTDIR) event.command = peerCommand(event.command)
  }
  // The command itself carries the wrappers only where no hook can: an OpenCode 2
  // without the shell hook, or a system .zshenv that OpenCode 1's shell may read.
  // v2.js passes permissionResources; OpenCode 1 does not.
  const peerPath = (info, args) => {
    if (input.peerShell || !peers || typeof args.command !== "string") return
    if (input.permissionResources || SYSTEM_ZDOTDIR) args.command = peerCommand(args.command)
    else peerCalls.add(peerCall(info))
  }
  const target = (raw, tool) => {
    if (typeof raw !== "string" || !raw || raw.includes("\0"))
      refuse(tool, "Agent Guard: invalid path", "path-resolve", "path-invalid", "review-path", "guard.path.invalid")
    const lexical = resolve(directory, raw.replace(/^~(?=\/|$)/, HOME))
    try { return canonical(lexical) } catch (error) {
      const errno = ERRNOS.has(error.code) ? error.code : "unknown"
      // An already-refused path can be explained lexically. This never grants
      // access or asserts that EPERM, by itself, establishes a Seatbelt denial.
      if (["EPERM", "EACCES"].includes(errno)) {
        if (rules?.deny.some(r => under(lexical, r)))
          refuse(tool, guardListMessage(`Agent Guard: ${raw} is in the DENY list (${LIST}).`, lexical), "path-resolve", "path-denied", "review-guard-list", "guard.path.deny", errno)
        const root = toolClass(tool) === "write" ? protectedRoot(lexical) : null
        if (root)
          refuse(tool, protectedMessage(raw, root), "path-resolve", "path-protected", "review-policy", "guard.path.protected", errno)
        const fixed = fixedProtection(lexical)
        if (fixed)
          refuse(tool, fixedMessage(raw, fixed), "path-resolve", "path-protected", "none", "guard.path.protected", errno)
      }
      recordEvent({ layer: "filesystem", stage: "path-resolve", code: "filesystem-error", remediation: "review-path", tool: toolClass(tool), errno })
      throw error
    }
  }

  const scope = p => {
    if (rules.deny.some(r => under(p, r))) return "deny"
    let best = "", kind = "none"
    for (const k of ["allow", "readonly"])
      for (const r of rules[k]) if (under(p, r) && r.length >= best.length) [best, kind] = [r, k]
    return kind
  }

  const checkRead = (raw, tool) => {
    if (!rules) return
    const p = target(raw, tool)
    if (scope(p) !== "deny") return
    const shown = resolve(directory, raw.replace(/^~(?=\/|$)/, HOME)) === p ? raw : `${raw} (resolves to ${p})`
    refuse(tool, guardListMessage(`Agent Guard: ${shown} is in the DENY list (${LIST}).`, p), "path-read", "path-denied", "review-guard-list", "guard.path.deny")
  }

  const checkWrite = (raw, tool) => {
    const p = target(raw, tool)
    const lexical = resolve(directory, raw.replace(/^~(?=\/|$)/, HOME))
    const root = protectedRoot(p) ?? (CONFIG.test(lexical) && !namedSkill(lexical) ? configRoot(lexical) : null)
    if (root)
      refuse(tool, protectedMessage(p, root), "path-write", "path-protected", "review-policy", "guard.path.protected")
    const fixed = fixedProtection(p)
    if (fixed)
      refuse(tool, fixedMessage(p, fixed), "path-write", "path-protected", "none", "guard.path.protected")
    if (!rules) refuse(tool, "Agent Guard: rules unavailable; relaunch OpenCode.", "tool-hook", "rules-unavailable", "relaunch")
    const kind = scope(p)
    if (kind === "deny") refuse(tool, guardListMessage(`Agent Guard: ${p} is in the DENY list (${LIST}).`, p), "path-write", "path-denied", "review-guard-list", "guard.path.deny")
    if (kind === "allow" || (kind === "none" && [...temps, ...rules.skills, ...(rules.writable ?? [])].some(r => under(p, r)))) return
    const advice = kind === "readonly"
      ? `is under READ ONLY in ${LIST}. Remove or narrow that entry to make it writable, then relaunch.`
      : `is not writable. Add it under ALLOW in ${LIST}, then relaunch.`
    refuse(tool, guardListMessage(`Agent Guard: ${p} ${advice}`, p), "path-write", "path-not-writable", "review-guard-list", kind === "readonly" ? "guard.path.readonly" : "guard.path.unlisted")
  }
  // The command passed the checker and would delete a repository below the folder
  // it runs in. The host asks the user where it can; anywhere else it is refused.
  const confirmDelete = async (tool, info, repository, command) => {
    const shown = tilde(repository)
    const deny = text => refuse(tool, `Agent Guard: this command deletes the repository ${shown} or its Git data. ${text}`, "safety-net", "command-denied", "review-policy", "custom")
    if (typeof input.confirm !== "function")
      deny("Agent Guard cannot ask the user in this session, so it was not run. The user can run it in a terminal outside Agent Guard.")
    const started = Date.now()
    let approved = false
    try {
      await input.confirm({ sessionID: info.sessionID, repository, message: `Agent Guard: this command deletes the repository ${shown} or its Git data. Approve only if you asked for that.\n\nCommand: ${shownCommand(command)}` })
      approved = true
    } catch {}
    if (!approved) deny("The user did not approve it, so it was not run. Do not delete it another way; report this to the user.")
    if (Date.now() - started < CONFIRM_MIN_MS)
      deny("The approval came back at once, which Agent Guard takes as automatic, so it was not run. It needs the user's own approval; the user can also run it in a terminal outside Agent Guard.")
  }
  const before = async (info, output) => {
    const { tool } = info
    const args = output.args ?? {}
    if (tool === "agent_guard_status") return
    if (!guarded) {
      if (!bypass && !SAFE_UNGUARDED.has(tool))
        refuse(tool, "Agent Guard protects this computer from agent mistakes. OpenCode was started without it, so tools are disabled. Restart OpenCode through Agent Guard to use it with protection: quit it and open Agent Guard, or run opencode from a new terminal. If a new terminal still starts OpenCode without Agent Guard, run agent-guard doctor.", "tool-hook", "unguarded", "launch-guarded")
      if (tool !== "bash") return
      if (peerSession && typeof args.command === "string") args.command = normalizedCommand(args.command)
      await net?.["tool.execute.before"]?.(info, output)
      if (peerSession) peerPath(info, args)
      return
    }
    if (DELEGATE === false) refuse(tool, "Agent Guard was updated. Quit, then open Agent Guard again for the app, or run opencode again in a terminal.", "tool-hook", "launcher-release-unavailable", "relaunch")
    if (!rules) refuse(tool, "Agent Guard: rules unavailable; relaunch OpenCode.", "tool-hook", "rules-unavailable", "relaunch")
    if (!checkerRules) refuse(tool, `Agent Guard: cc-safety-net did not load Agent Guard's rules. Fix ${join(HOME, ".cc-safety-net/rules/rule.json")} (npx cc-safety-net doctor lists the problem), then relaunch OpenCode.`, "tool-hook", "rules-unavailable", "review-policy")
    if (!net || !checkCommand) refuse(tool, "Agent Guard: cc-safety-net failed to load; reinstall Agent Guard.", "tool-hook", !net ? "engine-unavailable" : "api-unavailable", "reinstall")
    if (tool === "bash" && typeof args.command === "string") args.command = normalizedCommand(args.command)
    if (READS.has(tool)) checkRead(args.filePath ?? args.path ?? directory, tool)
    if (tool === "edit" || tool === "write") checkWrite(args.filePath, tool)
    if (tool === "apply_patch") {
      const paths = patchPaths(args.patchText)
      if (!paths.length) refuse(tool, "Agent Guard: no file paths in patch", "tool-hook", "patch-paths-missing", "review-path")
      for (const p of paths) checkWrite(p, tool)
    }
    if (tool === "bash" && typeof args.workdir === "string") {
      const workdir = target(args.workdir, tool)
      if (!under(workdir, canonical(directory))) {
        const decision = checkCommand({ command: `cd ${shellQuote(workdir)} && ${args.command}`, cwd: directory })
        if (decision.kind === "deny") {
          const ruleId = RULE_IDS.has(decision.ruleId) ? decision.ruleId : "custom"
          refuse(tool, `Agent Guard: ${renamed(decision.reason)}`, "workdir", "command-denied", "review-policy", ruleId)
        }
      }
    }
    try { if (tool === "bash") await net["tool.execute.before"](info, output) } catch (error) {
      const matched = typeof error?.message === "string" ? error.message.slice(0, 8192).match(/^Rule: ([A-Za-z0-9._/-]{1,100})$/m)?.[1] : null
      if (matched) error.message = renamed(error.message)
      // A refusal names its rule. An error without one, or cc-safety-net's own
      // fail-closed rule, is the analysis failing, not policy.
      if (matched && matched !== "analysis.failed-closed") {
        recordEvent({ layer: "guard", stage: "safety-net", code: "command-denied", remediation: "review-policy", ruleId: RULE_IDS.has(matched) ? matched : "custom", tool: toolClass(tool) })
        throw error
      }
      const errno = ERRNOS.has(error?.code) ? error.code : "unknown"
      recordEvent({ layer: "guard", stage: "safety-net", code: "safety-net-failed", remediation: "none", tool: toolClass(tool), errno })
      if (matched) throw error
      // The raw error repeats the command text and names no remedy.
      throw new Error(`Agent Guard: cc-safety-net could not analyze this command${errno === "unknown" ? "" : ` (${errno})`}, so it was not run. This is an analysis failure, not a policy denial. Simplify or restructure the command, for example by moving long text into a file, or report this to the user.`)
    }
    if (tool === "bash" && typeof args.command === "string" && typeof repositoryDelete === "function") {
      let folder = canonical(directory)
      try { if (typeof args.workdir === "string") folder = target(args.workdir, tool) } catch {}
      const repository = repositoryDelete(checkCommand, args.command, [folder])
      if (repository) await confirmDelete(tool, info, repository, args.command)
    }
    if (tool === "bash") peerPath(info, args)
  }

  const state = !guarded ? outer || sandbox.result === "unconfined" ? "inactive" : "unknown" :
    RELEASE && DELEGATE !== false && rules && checkerRules && net && checkCommand ? "active" : "degraded"
  const list = values => Array.isArray(values) ? values.filter(p => typeof p === "string").slice(0, 100) : []
  const roots = () => ({
    allow: list(rules?.allow), readonly: list(rules?.readonly), deny: list(rules?.deny),
    protected: [...new Set([...protectedRoots, ...list(rules?.protected)])],
  })
  const health = () => {
    const loaded = RELEASE ? basename(RELEASE) : null
    const launcher = releaseID(WANTED)
    const installed = installedRelease()
    return {
      schemaVersion: 1,
      advisory: true,
      state,
      sandbox: { ...sandbox, origin: "startup-probe", freshness: "cached" },
      rules: { loaded: !!rules, source: rulesSource, semanticHealth: "not-probed" },
      // gitRuleCheck is the one Git-rule sentinel probe, not overall checker health.
      safetyNet: { moduleLoaded, apiLoaded: !!checkCommand, hooksReady: !!net, semanticHealth: "not-probed", gitRuleCheck },
      roots: roots(),
      projects: list(rules?.projects),
      preparation: { status: ["ready", "warning"].includes(rules?.preparationStatus) ? rules.preparationStatus : "not-observed", origin: "snapshot" },
      releases: { loaded: publicReleaseID(loaded), launcher: publicReleaseID(launcher), installed: publicReleaseID(installed), version: VERSION },
      restartNeeded: DELEGATE === false || !!(installed && loaded && installed !== loaded) || !!(launcher && loaded && launcher !== loaded),
      failures,
    }
  }
  const status = {
    description: `Report Agent Guard component observations. [agent-guard:${state === "active" ? "ready" : state}]`,
    args: {},
    async execute() {
      return JSON.stringify(health())
    },
  }

  const after = async (info, output) => {
    await net?.["tool.execute.after"]?.(info, output)
    if (guarded && info?.tool === "bash" && typeof output?.output === "string" && SANDBOX_DENIAL.test(output.output) && !output.output.includes(SANDBOX_NOTE))
      output.output += `\n\n${SANDBOX_NOTE} ${nativeAppPresent() ? SANDBOX_ALLOW_APP : SANDBOX_ALLOW_LIST}`
  }

  return {
    ...(net ?? {}),
    tool: { ...(net?.tool ?? {}), agent_guard_status: status, ...(state === "active" ? { agent_guard_permissions: permissionTool(input) } : {}) },
    "tool.execute.before": before,
    "tool.execute.after": after,
    "shell.env": shellEnv,
    ...(input.peerShell ? { "shell.create.before": peerShell } : {}),
  }
}

export const AgentGuard = DELEGATE || guard

// V1 selects server(); V2 selects setup(). The implementations share policy,
// while the adapter translates the host's tool and permission contracts.
export default {
  id: "agent-guard",
  server: AgentGuard,
  async setup(context) {
    const { setup } = await import("./v2.js")
    return setup(context, AgentGuard)
  },
}
