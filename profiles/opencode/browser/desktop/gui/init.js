// The window half: three commands that start a sign-in in the server half
// (../index.js) and show its progress.
const plugin = require("@opencode/plugin")

const commands = [
  { id: "connect-openai", kind: "openai", title: "Connect ChatGPT through Agent Guard", done: "Provider connected" },
  { id: "connect-opencode", kind: "opencode", title: "Connect OpenCode through Agent Guard", done: "Provider connected" },
  {
    id: "connect-claude", kind: "claude", title: "Sign in Claude Code through Agent Guard",
    done: "Claude Code sign-in finished. Connect Claude Agent in Providers.",
    note: "Uses the shared Claude Code account. Credential saving remains subject to its sandbox permissions.",
  },
]

module.exports = plugin.defineWindow((ctx) => {
  const Server = ctx.GetService("Server")
  const Servers = ctx.GetService("Servers")
  const Toast = ctx.GetService("Toast")

  /** @param {{ kind: string, done: string, note?: string }} command */
  const signIn = async ({ kind, done, note }) => {
    // Every call goes where the sign-in started, whatever the window shows later.
    const target = { server: Servers.Current() || undefined }
    const call = async (method, input) => {
      const reply = await Server.RpcAsync("agent-guard-browser", method, input, target)
      if (!reply.ok) throw new Error(reply.error || "OpenCode's server did not answer")
      return reply.json.output
    }
    let toast = Toast.Show({ title: "Opening sign-in in your browser…", description: note, variant: "loading", persistent: true })
    let stop = async () => {}, over = false
    try {
      const { id, directory } = await call("start", { kind })
      target.directory = directory
      stop = () => call("cancel", { id })
      const waiting = {
        title: "Complete sign-in in your browser", description: note, persistent: true,
        actions: [{ label: "Cancel", run: () => { task.spawn(cancel) } }],
      }
      const cancel = () => stop().catch((error) => {
        if (over) return
        Toast.Error("Could not cancel the sign-in", error.message)
        toast = Toast.Show(waiting) // Pressing Cancel closed the last one.
      })
      let shown = "opening"
      for (;;) {
        const { state, message } = await call("status", { id })
        if (state === "complete") Toast.Success(done)
        if (state === "failed") throw new Error(message)
        if (state !== "opening" && state !== "waiting") return
        if (state !== shown) {
          shown = state
          toast.Update(waiting)
        }
        await task.wait(1)
      }
    } catch (error) {
      Toast.Error("Could not complete sign-in", error.message)
      await stop().catch(() => {}) // It may still be running when only its status was lost.
    } finally {
      over = true
      toast.Dismiss()
    }
  }

  for (const command of commands) {
    ctx.AddCommand({ id: command.id, title: command.title, keywords: "login provider account", run: () => signIn(command) })
  }
})
