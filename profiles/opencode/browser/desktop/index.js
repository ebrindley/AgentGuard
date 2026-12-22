// The server half of Desktop sign-in for OpenCode 2.6 and later. It runs in
// OpenCode's server, inside the sandbox, and the window half (gui/init.js) calls
// it. Only the launcher's helper opens a page, through the shim in BROWSER.
import { execFile, spawn } from "node:child_process"
import { randomUUID } from "node:crypto"
import { setTimeout as sleep } from "node:timers/promises"

const limit = 10 * 60 * 1000
const methods = { openai: "chatgpt-token-sharing", opencode: "device" }
const attempts = new Map()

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

const openPage = (url) => new Promise((resolve, reject) => {
  if (!process.env.AGENT_GUARD_BROWSER_SOCKET || !process.env.BROWSER) return reject(new Error("The browser helper is unavailable. Reopen Agent Guard."))
  execFile(process.env.BROWSER, [url], { timeout: 15000 }, (error, _stdout, stderr) =>
    error ? reject(new Error(`Could not open the sign-in page: ${stderr.trim().replace(/^Agent Guard browser: (error: )?/, "") || "no answer from the browser helper"}`)) : resolve())
})

async function connectProvider(oauth, attempt) {
  const integrationID = attempt.kind
  const { data } = await oauth.connect({ integrationID, methodID: methods[integrationID] })
  const target = { integrationID, attemptID: data.attemptID }
  try {
    if (attempt.stop.signal.aborted) return
    if (data.mode !== "auto") throw new Error("This provider requires a different connection method")
    await openPage(data.url)
    attempt.wait()
    while (!attempt.stop.signal.aborted) {
      const { data: { status, message } } = await oauth.status(target)
      if (status === "complete") return
      if (status === "failed") throw new Error(message || "The provider refused the sign-in. Try connecting again.")
      if (status === "expired") throw new Error("Sign-in expired. Try connecting again.")
      await sleep(1000)
    }
  } finally {
    await oauth.cancel(target).catch(() => {})
  }
}

// The PTY lets Claude Code call its browser opener, which the launcher's PATH
// makes the shim. Its own process group lets a stop reach all of it.
const signInClaude = (attempt) => new Promise((resolve, reject) => {
  const child = spawn("/usr/bin/script", ["-q", "/dev/null", "claude", "auth", "login", "--claudeai"], { detached: true, stdio: "ignore" })
  attempt.stop.signal.addEventListener("abort", () => { try { process.kill(-child.pid, "SIGTERM") } catch {} })
  child.once("error", () => reject(new Error("Could not start Claude Code")))
  child.once("close", (code) => {
    if (code === 0) return resolve()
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
  attempt.stop.signal.addEventListener("abort", () => settle("cancelled"))
  const timer = setTimeout(() => { settle("failed", "Sign-in timed out after 10 minutes. Start it again."); attempt.stop.abort() }, limit)
  attempts.set(id, attempt)
  const run = kind === "claude" ? signInClaude(attempt) : connectProvider(oauth, attempt)
  run.then(() => settle("complete"), (error) => settle("failed", error.message)).finally(() => clearTimeout(timer))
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
