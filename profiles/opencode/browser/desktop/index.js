// The server half of Desktop sign-in for OpenCode 2.6 and later. It runs in
// OpenCode's server, inside the sandbox, and the window half (gui/init.js) calls
// it. Only the launcher's helper opens a page, through the shim.
import { execFile, spawn } from "node:child_process"
import { randomUUID } from "node:crypto"
import { delimiter, dirname } from "node:path"
import { setTimeout as sleep } from "node:timers/promises"
import { fileURLToPath } from "node:url"

const limit = 10 * 60 * 1000
const methods = { openai: "chatgpt-token-sharing", opencode: "device" }
const attempts = new Map()
// Not BROWSER or PATH: the environment saved with `opencode service set env` replaces both.
const shim = fileURLToPath(new URL("../bin/open", import.meta.url))

const object = (properties = {}) => ({
  type: "object", properties, required: Object.keys(properties).filter((name) => name !== "message"), additionalProperties: false,
})
const text = { type: "string" }
const rpc = {
  id: "agent-guard-browser",
  events: {},
  methods: {
    start: { input: object({ kind: { type: "string", enum: [...Object.keys(methods), "claude"] } }), output: object({ id: text, directory: text }) },
    status: { input: object({ id: text }), output: object({ state: text, message: text }) },
    cancel: { input: object({ id: text }), output: object() },
  },
}

const openPage = (url, signal) => new Promise((resolve, reject) => {
  if (!process.env.AGENT_GUARD_BROWSER_SOCKET) return reject(new Error("The browser helper is unavailable. Reopen Agent Guard."))
  execFile(shim, [url], { timeout: 15000, signal }, (error, _stdout, stderr) =>
    error ? reject(new Error(`Could not open the sign-in page: ${stderr.trim().replace(/^Agent Guard browser: (error: )?/, "") || "no answer from the browser helper"}`)) : resolve())
})

function isComplete({ data: { status, message } }) {
  if (status === "failed") throw new Error(message || "The provider refused the sign-in. Try connecting again.")
  if (status === "expired") throw new Error("Sign-in expired. Try connecting again.")
  return status === "complete"
}

async function connectProvider(oauth, attempt) {
  const integrationID = attempt.kind, { signal } = attempt.stop
  const connecting = oauth.connect({ integrationID, methodID: methods[integrationID] })
  await Promise.race([connecting, new Promise((resolve) => signal.addEventListener("abort", resolve))])
  if (signal.aborted) {
    // Its page never opened, so there is no account to wait for.
    connecting.then(({ data }) => oauth.cancel({ integrationID, attemptID: data.attemptID })).catch(() => {})
    return "cancelled"
  }
  const { data } = await connecting
  const target = { integrationID, attemptID: data.attemptID }
  try {
    if (data.mode !== "auto") throw new Error("This provider requires a different connection method")
    await openPage(data.url, signal)
    attempt.wait()
    while (!signal.aborted) {
      if (isComplete(await oauth.status(target))) return "complete"
      await sleep(1000, undefined, { signal }).catch(() => {})
    }
  } catch (error) {
    if (!signal.aborted) throw error
  } finally {
    await oauth.cancel(target).catch(() => {})
  }
  // OpenCode forgets a cancelled attempt, but still finishes one it was already saving.
  for (;;) {
    const reply = await oauth.status(target).catch(() => undefined)
    if (!reply) return "cancelled"
    if (isComplete(reply)) return "complete"
    await sleep(100)
  }
}

// The PTY lets Claude Code call its browser opener, which PATH makes the shim.
// Its own process group lets a stop reach all of it.
const signInClaude = (attempt) => new Promise((resolve, reject) => {
  const { signal } = attempt.stop
  const env = { ...process.env, BROWSER: shim, PATH: `${dirname(shim)}${delimiter}${process.env.PATH ?? ""}` }
  const child = spawn("/usr/bin/script", ["-q", "/dev/null", "claude", "auth", "login", "--claudeai"], { detached: true, stdio: "ignore", env })
  const stop = () => { try { process.kill(-child.pid, "SIGTERM") } catch {} }
  signal.addEventListener("abort", stop)
  child.once("error", () => reject(new Error("Could not start Claude Code")))
  child.once("close", (code) => {
    signal.removeEventListener("abort", stop)
    if (code === 0) return resolve("complete")
    if (signal.aborted) return resolve("cancelled")
    if (code === 127) return reject(new Error("The claude command was not found. Install Claude Code, then try again."))
    reject(new Error("Claude Code exited before completing sign-in; its credential permissions may require sign-in outside Agent Guard"))
  })
  attempt.wait()
})

function begin(oauth, kind) {
  for (const other of attempts.values()) if (other.kind === kind) other.stop.abort()
  const id = randomUUID(), attempt = { kind, state: "opening", stop: new AbortController() }
  const settle = (state, message) => { if (["opening", "waiting"].includes(attempt.state)) Object.assign(attempt, { state, message }) }
  attempt.wait = () => { if (attempt.state === "opening") attempt.state = "waiting" }
  const timer = setTimeout(() => { settle("failed", "Sign-in timed out after 10 minutes. Start it again."); attempt.stop.abort() }, limit)
  attempts.set(id, attempt)
  const run = kind === "claude" ? signInClaude(attempt) : connectProvider(oauth, attempt)
  run.then(settle, (error) => settle("failed", error.message)).finally(() => clearTimeout(timer))
  return id
}

export default {
  id: "agent-guard-browser",
  async setup(ctx) {
    await ctx.rpc.register(rpc, {
      start: async ({ kind }) => ({ id: begin(ctx.integration.oauth, kind), directory: ctx.location.directory }),
      status: async ({ id }) => {
        const { state, message } = attempts.get(id) ?? { state: "failed", message: "OpenCode's server restarted. Try again." }
        return message ? { state, message } : { state }
      },
      cancel: async ({ id }) => { attempts.get(id)?.stop.abort(); return {} },
    })
    return () => { for (const attempt of attempts.values()) attempt.stop.abort() }
  },
}
