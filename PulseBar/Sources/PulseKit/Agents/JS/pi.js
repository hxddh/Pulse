// Pulse Pi extension (strictly observe-only).
// Pipes JSON over stdin to pulse-hook so secrets never touch process argv.
import { spawn } from "node:child_process";

const PULSE_HOOK = __PULSE_HOOK_PATH__;
const MAX_QUEUE = 64;

export default function pulseExtension(pi) {
  if (!pi || typeof pi.on !== "function") return;
  const queue = [];
  const toolTargets = new Map();
  let lastAssistantText = "";
  let lastStopError = "";
  let lastAborted = false;
  let busy = false;

  function drain() {
    if (busy || queue.length === 0) return;
    const item = queue.shift();
    busy = true;
    try {
      const child = spawn(PULSE_HOOK, ["pi", item.event], {
        stdio: ["pipe", "ignore", "ignore"],
        detached: false,
      });
      const finish = () => {
        if (!busy) return;
        busy = false;
        drain();
      };
      child.once("error", finish);
      child.once("close", finish);
      child.stdin.on("error", () => {});
      child.stdin.end(item.json);
      if (typeof child.unref === "function") child.unref();
    } catch {
      busy = false;
      drain();
    }
  }

  function emit(event, payload, ctx) {
    try {
      if (ctx && (ctx.mode === "json" || ctx.mode === "print")) return;
      const sid = (ctx && typeof ctx.getSessionId === "function" && ctx.getSessionId())
        || (payload && payload.session_id) || "";
      if (!sid) return;
      const cwd = (ctx && ctx.cwd) || process.cwd();
      const body = { ...payload, session_id: sid, cwd, pid: process.pid };
      if (queue.length >= MAX_QUEUE) queue.shift();
      queue.push({ event, json: JSON.stringify(body), cwd });
      drain();
    } catch {}
  }

  function pickTarget(args) {
    if (!args || typeof args !== "object") return "";
    for (const key of ["command", "path", "file_path", "pattern", "url", "query"]) {
      if (typeof args[key] === "string" && args[key].trim()) {
        return args[key].slice(0, 2000);
      }
    }
    return "";
  }

  pi.on("session_start", (ev, ctx) => {
    if (ev && ev.reason === "reload") return;
    const title = (ctx && typeof ctx.getSessionName === "function" && ctx.getSessionName()) || "";
    emit("session_start", { title, source: (ev && ev.reason) || "" }, ctx);
  });

  pi.on("session_info_changed", (ev, ctx) => {
    emit("session_info_changed", { title: (ev && ev.name) || "" }, ctx);
  });

  pi.on("agent_start", (_ev, ctx) => {
    lastAssistantText = "";
    lastStopError = "";
    lastAborted = false;
    emit("agent_start", {}, ctx);
  });

  pi.on("message_start", (ev, ctx) => {
    if (!ev || !ev.message || ev.message.role !== "user") return;
    const text = typeof ev.message.content === "string" ? ev.message.content : "";
    if (text.trim()) emit("message_start", { prompt: text.slice(0, 2000) }, ctx);
  });

  pi.on("tool_execution_start", (ev, ctx) => {
    if (!ev || ev.parentToolCallId) return;
    const target = pickTarget(ev.args);
    if (ev.toolCallId && target) toolTargets.set(ev.toolCallId, target);
    emit("tool_execution_start", { tool_name: ev.toolName || "", target }, ctx);
  });

  pi.on("tool_execution_end", (ev, ctx) => {
    if (!ev || ev.parentToolCallId) return;
    const target = (ev.toolCallId && toolTargets.get(ev.toolCallId)) || "";
    if (ev.toolCallId) toolTargets.delete(ev.toolCallId);
    emit("tool_execution_end", {
      tool_name: ev.toolName || "",
      target,
      is_error: Boolean(ev.isError),
    }, ctx);
  });

  pi.on("ui_prompt_start", (ev, ctx) => {
    if (!ev || ev.kind === "custom") return;
    emit("ui_prompt_start", { kind: ev.kind || "confirm", title: ev.title || "" }, ctx);
  });

  pi.on("ui_prompt_end", (ev, ctx) => {
    if (ev && ev.kind === "custom") return;
    emit("ui_prompt_end", {}, ctx);
  });

  pi.on("agent_end", (ev) => {
    try {
      const msgs = (ev && Array.isArray(ev.messages)) ? ev.messages : [];
      const last = [...msgs].reverse().find((m) => m && m.role === "assistant");
      if (!last) return;
      lastAborted = last.stopReason === "aborted";
      lastStopError = last.stopReason === "error" ? (last.errorMessage || "Error") : "";
      if (typeof last.content === "string") {
        lastAssistantText = last.content.slice(0, 8000);
      } else if (Array.isArray(last.content)) {
        lastAssistantText = last.content
          .filter((b) => b && b.type === "text" && typeof b.text === "string")
          .map((b) => b.text)
          .join("\n")
          .slice(0, 8000);
      }
    } catch {}
  });

  pi.on("agent_settled", (_ev, ctx) => {
    emit("agent_settled", {
      aborted: lastAborted,
      error: lastStopError,
      last_assistant_message: lastAssistantText,
    }, ctx);
  });

  pi.on("session_shutdown", (ev, ctx) => {
    if (ev && ev.reason === "reload") return;
    emit("session_shutdown", { reason: (ev && ev.reason) || "closed" }, ctx);
  });
}
