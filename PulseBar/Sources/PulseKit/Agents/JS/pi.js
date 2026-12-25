// Pulse Pi extension (strictly observe-only).
// Pipes JSON over stdin to pulse-hook so secrets never touch process argv.
import { spawn, spawnSync } from "node:child_process";

const PULSE_HOOK = __PULSE_HOOK_PATH__;
const MAX_QUEUE = 64;
const CHILD_TIMEOUT_MS = 3000;

export default function pulseExtension(pi) {
  if (!pi || typeof pi.on !== "function") return;
  const queue = [];
  const toolTargets = new Map();
  const sessionState = new Map(); // sid -> { lastAssistantText, lastStopError, lastAborted }
  let busy = false;

  function stateFor(sid) {
    let st = sessionState.get(sid);
    if (!st) {
      st = { lastAssistantText: "", lastStopError: "", lastAborted: false };
      sessionState.set(sid, st);
    }
    return st;
  }

  function extractContent(content) {
    if (typeof content === "string") return content;
    if (Array.isArray(content)) {
      return content
        .filter((b) => b && (b.type === "text" || typeof b.text === "string"))
        .map((b) => b.text || "")
        .filter(Boolean)
        .join("\n");
    }
    return "";
  }

  function drain() {
    if (busy || queue.length === 0) return;
    const item = queue.shift();
    busy = true;
    let settled = false;
    let timer = null;
    try {
      const child = spawn(PULSE_HOOK, ["pi", item.event], {
        stdio: ["pipe", "ignore", "ignore"],
        detached: false,
      });
      const finish = () => {
        if (settled) return;
        settled = true;
        if (timer) {
          clearTimeout(timer);
          timer = null;
        }
        busy = false;
        drain();
      };
      timer = setTimeout(() => {
        try { child.kill("SIGKILL"); } catch {}
        finish();
      }, CHILD_TIMEOUT_MS);
      if (typeof timer.unref === "function") timer.unref();
      child.once("error", finish);
      child.once("close", finish);
      child.stdin.on("error", () => {});
      child.stdin.end(item.json);
      if (typeof child.unref === "function") child.unref();
    } catch {
      if (timer) clearTimeout(timer);
      busy = false;
      drain();
    }
  }

  function sessionIdFrom(ctx, payload) {
    return (
      (ctx && typeof ctx.getSessionId === "function" && ctx.getSessionId()) ||
      (payload && payload.session_id) ||
      ""
    );
  }

  function emit(event, payload, ctx, sync = false) {
    try {
      if (ctx && (ctx.mode === "json" || ctx.mode === "print")) return;
      const sid = sessionIdFrom(ctx, payload);
      if (!sid) return;
      const cwd = (ctx && ctx.cwd) || process.cwd();
      const body = { ...payload, session_id: sid, cwd, pid: process.pid };
      const json = JSON.stringify(body);
      if (sync) {
        // Flush any pending events synchronously on shutdown so final state is never lost.
        while (queue.length > 0) {
          const pending = queue.shift();
          try {
            spawnSync(PULSE_HOOK, ["pi", pending.event], {
              input: pending.json,
              stdio: ["pipe", "ignore", "ignore"],
              timeout: 1000,
            });
          } catch {}
        }
        spawnSync(PULSE_HOOK, ["pi", event], {
          input: json,
          stdio: ["pipe", "ignore", "ignore"],
          timeout: 1000,
        });
        return;
      }
      if (queue.length >= MAX_QUEUE) queue.shift();
      queue.push({ event, json, cwd });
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
    const sid = sessionIdFrom(ctx, null);
    if (sid) {
      const st = stateFor(sid);
      st.lastAssistantText = "";
      st.lastStopError = "";
      st.lastAborted = false;
    }
    emit("agent_start", {}, ctx);
  });

  pi.on("message_start", (ev, ctx) => {
    if (!ev || !ev.message || ev.message.role !== "user") return;
    const text = extractContent(ev.message.content);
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
      error: ev.error ? String(ev.error).slice(0, 600) : "",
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

  pi.on("agent_end", (ev, ctx) => {
    try {
      const sid = sessionIdFrom(ctx, ev);
      if (!sid) return;
      const st = stateFor(sid);
      const msgs = (ev && Array.isArray(ev.messages)) ? ev.messages : [];
      const last = [...msgs].reverse().find((m) => m && m.role === "assistant");
      if (!last) return;
      st.lastAborted = last.stopReason === "aborted";
      st.lastStopError = last.stopReason === "error" ? (last.errorMessage || "Error") : "";
      st.lastAssistantText = extractContent(last.content).slice(0, 8000);
    } catch {}
  });

  pi.on("agent_settled", (_ev, ctx) => {
    const sid = sessionIdFrom(ctx, null);
    const st = sid ? stateFor(sid) : { lastAssistantText: "", lastStopError: "", lastAborted: false };
    emit("agent_settled", {
      aborted: st.lastAborted,
      error: st.lastStopError,
      last_assistant_message: st.lastAssistantText,
    }, ctx);
  });

  pi.on("session_shutdown", (ev, ctx) => {
    if (ev && ev.reason === "reload") return;
    const sid = sessionIdFrom(ctx, null);
    emit("session_shutdown", { reason: (ev && ev.reason) || "closed" }, ctx, true);
    if (sid) sessionState.delete(sid);
  });
}
