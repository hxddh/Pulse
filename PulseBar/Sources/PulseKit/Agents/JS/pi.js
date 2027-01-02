// Pulse — Pi extension (pulse-hook). Installed by Pulse; remove it from
// Pulse Settings → Hooks. It observes lifecycle events and hands each to
// pulse-hook, one at a time and in order. It never throws, never awaits
// a child, and returns nothing to Pi.
import { spawn, spawnSync } from "node:child_process"

const PULSE_HOOK = __PULSE_HOOK_PATH__
const EVENTS = [
  "session_start",
  "session_info_changed",
  "agent_start",
  "message_start",
  "tool_execution_start",
  "tool_execution_end",
  "ui_prompt_start",
  "ui_prompt_end",
  "agent_settled",
  "session_shutdown",
]

// One child at a time: the next is spawned after the one before it
// exited, or GUARD_MS passed.
const GUARD_MS = 1500
const QUEUE_MAX = 64
// Dropped from a full queue last: a block, its answer, the turn's end.
const KEEP = new Set(["ui_prompt_start", "ui_prompt_end", "agent_settled"])
const QUEUE = []
let busy = false
let inFlight = null

// The payload goes over stdin: an argv can be read by every process.
function spawnHook(event, json, onDone) {
  let finished = false
  let timer = undefined
  const finish = () => {
    if (finished) return
    finished = true
    clearTimeout(timer)
    onDone()
  }
  timer = setTimeout(finish, GUARD_MS)
  if (typeof timer.unref === "function") timer.unref()
  try {
    const child = spawn(PULSE_HOOK, ["pi", event], { detached: true, stdio: ["pipe", "ignore", "ignore"] })
    child.on("error", finish)
    child.on("exit", finish)
    child.stdin.on("error", () => {})
    child.stdin.end(json)
    child.unref()
    if (typeof child.stdin.unref === "function") child.stdin.unref()
  } catch {
    queueMicrotask(finish)
  }
}

function pump() {
  if (busy) return
  const next = QUEUE.shift()
  if (!next) return
  busy = true
  inFlight = next
  spawnHook(next[0], next[1], () => {
    busy = false
    inFlight = null
    pump()
  })
}

function send(event, payload) {
  try {
    QUEUE.push([event, JSON.stringify(payload)])
    while (QUEUE.length > QUEUE_MAX) {
      let drop = QUEUE.findIndex((item) => !KEEP.has(item[0]))
      if (drop < 0) drop = 0
      QUEUE.splice(drop, 1)
    }
    pump()
  } catch {}
}

// Pi is going away, and a pipe may not outlive it: the turn's end, if it is
// still queued (or currently in flight asynchronously), and the shutdown are
// handed over in order before returning. Steps still queued are dropped.
function shutdown(event, payload) {
  try {
    const last = QUEUE.filter((item) => item[0] === "agent_settled").slice(-1)
    if (last.length === 0 && busy && inFlight && inFlight[0] === "agent_settled") {
      last.push(inFlight)
    }
    QUEUE.length = 0
    for (const [name, json] of [...last, [event, JSON.stringify(payload)]]) {
      spawnSync(PULSE_HOOK, ["pi", name], { input: json, stdio: ["pipe", "ignore", "ignore"], timeout: 1000 })
    }
  } catch {}
}

// A subagent (`pi --mode json -p`), a one-shot print run, or a headless RPC
// backend (`pi --mode rpc`) is nobody's interactive terminal session.
function quiet(ctx) {
  try {
    return !!ctx && (ctx.mode === "json" || ctx.mode === "print" || ctx.mode === "rpc")
  } catch {
    return false
  }
}

// The argument that says what a tool works on, by tool.
const TARGET_KEYS = new Map([
  ["bash", ["command"]],
  ["powershell", ["command"]],
  ["read", ["path", "file_path"]],
  ["edit", ["path", "file_path"]],
  ["write", ["path", "file_path"]],
  ["ls", ["path"]],
  ["grep", ["pattern"]],
  ["find", ["pattern"]],
])
const FALLBACK_KEYS = ["command", "path", "file_path", "pattern", "url", "query"]
// Tool call id → its one short argument (tool_execution_end has none).
const ARGS = new Map()
// The run's last assistant words or error, from agent_end.
let lastRun = {}

function oneArgument(toolName, args) {
  if (!args || typeof args !== "object") return undefined
  const keys = TARGET_KEYS.get(String(toolName || "").toLowerCase()) || FALLBACK_KEYS
  for (const key of keys) {
    if (typeof args[key] === "string" && args[key]) return { [key]: args[key].slice(0, 2000) }
  }
  return undefined
}

// What the agent said last, bounded: its start and its end,
// far more of each than a line keeps, so the receiver's own cut never
// lands on this one.
function lastWords(value) {
  const said = typeof value === "string" ? value.trim() : ""
  return said.length > 8000 ? said.slice(0, 3000) + "\n\u2026\n" + said.slice(-5000) : said
}

function text(content) {
  if (typeof content === "string") return content
  if (!Array.isArray(content)) return ""
  return content
    .filter((part) => part && part.type === "text" && typeof part.text === "string")
    .map((part) => part.text)
    .join("\n")
}

// A skill invocation is said as the person typed it: /skill:name args.
const SKILL = /^<skill name="([^"]+)" location="[^"]*">\n[\s\S]*?\n<\/skill>(?:\n\n([\s\S]+))?$/
function promptText(raw) {
  const m = SKILL.exec(raw)
  if (!m) return raw
  const args = m[2] ? m[2].trim() : ""
  return args ? "/skill:" + m[1] + " " + args : "/skill:" + m[1]
}

function sessionName(ctx) {
  try {
    const name = ctx.sessionManager.getSessionName()
    return typeof name === "string" ? name.slice(0, 2000) : ""
  } catch {
    return ""
  }
}

function context(ctx) {
  const out = { session_id: "", cwd: "", pid: process.pid }
  try { out.session_id = ctx.sessionManager.getSessionId() || "" } catch {}
  try { out.cwd = ctx.cwd || "" } catch {}
  return out
}

export default function (pi) {
  // Track the active session id on this Pi process so `/new`, `/resume`, or
  // `/fork` cleanly ends the superseded session before starting the next one.
  let activeSessionId = ""
  let activeCwd = ""

  pi.on("agent_end", (event, ctx) => {
    try {
      if (quiet(ctx)) return
      lastRun = {}
      const messages = event && Array.isArray(event.messages) ? event.messages : []
      for (let i = messages.length - 1; i >= 0; i--) {
        const m = messages[i]
        if (!m || m.role !== "assistant") continue
        if (m.stopReason === "error" && typeof m.errorMessage === "string" && m.errorMessage) {
          lastRun.error = m.errorMessage.slice(0, 2000)
        } else {
          const words = text(m.content).trim()
          if (words) lastRun.last_assistant_message = lastWords(words)
        }
        break
      }
    } catch {}
  })
  for (const name of EVENTS) {
    pi.on(name, (event, ctx) => {
      try {
        if (quiet(ctx)) return
        // A reload keeps the same session running.
        if ((name === "session_start" || name === "session_shutdown") && event && event.reason === "reload") return
        // Only the person's own message is a prompt.
        if (name === "message_start" && !(event && event.message && event.message.role === "user")) return
        // A call another tool made is folded into its caller.
        if ((name === "tool_execution_start" || name === "tool_execution_end") && event && event.parentToolCallId) return
        const payload = context(ctx)
        // Skip ephemeral runs without a session id (e.g. `--no-session`).
        if (!payload.session_id) return
        if (name === "session_start") {
          if (activeSessionId && activeSessionId !== payload.session_id) {
            send("session_shutdown", {
              session_id: activeSessionId,
              cwd: activeCwd || payload.cwd,
              pid: process.pid,
              reason: "switch",
            })
          }
          activeSessionId = payload.session_id
          activeCwd = payload.cwd
        } else if (name === "session_shutdown") {
          if (activeSessionId === payload.session_id) {
            activeSessionId = ""
            activeCwd = ""
          }
        } else if (!activeSessionId) {
          activeSessionId = payload.session_id
          activeCwd = payload.cwd
        }
        if (name === "ui_prompt_start" || name === "ui_prompt_end") {
          if (event && typeof event.kind === "string") payload.kind = event.kind
          if (event && typeof event.title === "string") payload.title = event.title
        }
        if (name === "session_start") payload.session_name = sessionName(ctx)
        if (name === "session_info_changed") {
          payload.session_name = event && typeof event.name === "string" ? event.name.slice(0, 2000) : ""
        }
        if (name === "message_start") {
          const prompt = promptText(text(event.message.content).trim())
          if (prompt) payload.prompt = prompt.slice(0, 2000)
        }
        if (name === "tool_execution_start" && event) {
          if (typeof event.toolName === "string") payload.tool_name = event.toolName.slice(0, 64)
          const input = oneArgument(event.toolName, event.args)
          if (input) {
            payload.tool_input = input
            if (typeof event.toolCallId === "string") {
              ARGS.set(event.toolCallId, input)
              if (ARGS.size > 256) ARGS.delete(ARGS.keys().next().value)
            }
          }
        }
        if (name === "tool_execution_end" && event) {
          if (typeof event.toolName === "string") payload.tool_name = event.toolName.slice(0, 64)
          const input = ARGS.get(event.toolCallId)
          if (input) payload.tool_input = input
          ARGS.delete(event.toolCallId)
          payload.is_error = event.isError === true
          if (typeof event.durationMs === "number" && event.durationMs >= 0) payload.duration_ms = Math.round(event.durationMs)
        }
        if (name === "agent_start") lastRun = {}
        if (name === "agent_settled") {
          if (event && event.aborted === true) payload.aborted = true
          else Object.assign(payload, lastRun)
          lastRun = {}
        }
        // A reason is a shutdown's why, a start's source; on a prompt it is
        // not the ask.
        if (name === "session_shutdown" && event && typeof event.reason === "string") payload.reason = event.reason.slice(0, 40)
        if (name === "session_start" && event && typeof event.reason === "string") payload.source = event.reason.slice(0, 40)
        const inProcessSwitch = name === "session_shutdown" && ["new", "resume", "fork", "switch"].includes(payload.reason)
        if (name === "session_shutdown" && !inProcessSwitch) shutdown(name, payload)
        else send(name, payload)
      } catch {}
    })
  }
}
