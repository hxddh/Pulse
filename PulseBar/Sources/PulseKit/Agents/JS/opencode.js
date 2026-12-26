// Pulse OpenCode plugin (2.x + 1.x compatible, strictly observe-only).
// Pipes JSON over stdin to pulse-hook so secrets never touch process argv.
import { spawn } from "node:child_process";

const PULSE_HOOK = __PULSE_HOOK_PATH__;
const MAX_QUEUE = 64;
const CHILD_TIMEOUT_MS = 3000;

function createSender(cwd) {
  const queue = [];
  let busy = false;

  function isPriority(ev) {
    return (
      ev === "permission.asked" ||
      ev === "question.asked" ||
      ev === "form.created" ||
      ev === "session.idle" ||
      ev === "session.error" ||
      ev === "session.deleted" ||
      ev === "session.archived"
    );
  }

  function drain() {
    if (busy || queue.length === 0) return;
    const item = queue.shift();
    busy = true;
    let settled = false;
    let timer = null;
    try {
      const child = spawn(PULSE_HOOK, ["opencode", item.event], {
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

  return function emit(event, payload, eventCwd) {
    try {
      if (queue.length >= MAX_QUEUE) {
        const dropIdx = queue.findIndex((x) => !isPriority(x.event));
        queue.splice(dropIdx >= 0 ? dropIdx : 0, 1);
      }
      queue.push({ event, json: JSON.stringify(payload), cwd: eventCwd });
      drain();
    } catch {}
  };
}

function extractText(val) {
  if (typeof val === "string") return val;
  if (Array.isArray(val)) {
    return val
      .map((b) => (typeof b === "string" ? b : (b && (b.text || b.content || b.description)) || ""))
      .filter(Boolean)
      .join("\n");
  }
  return "";
}

function createEventProcessor(emit, fallbackCwd) {
  const parentOf = new Map();
  const lastAssistantBySession = new Map();
  const pendingAskIDs = new Map(); // sid -> Set<askID>

  function rootSession(sid) {
    let cur = sid;
    const seen = new Set();
    while (parentOf.has(cur) && !seen.has(cur)) {
      seen.add(cur);
      cur = parentOf.get(cur);
    }
    return cur;
  }

  function extractAskPrompt(props) {
    if (Array.isArray(props.questions) && props.questions.length > 0) {
      const q = props.questions[0];
      if (typeof q === "string") return q;
      if (q && typeof q === "object") return q.question || q.header || q.title || "";
    }
    if (Array.isArray(props.fields) && props.fields.length > 0) {
      const f = props.fields[0];
      if (f && typeof f === "object") return f.description || f.label || f.title || "";
    }
    return props.message || props.question || props.title || props.description || "";
  }

  return function handleEvent(raw) {
    if (!raw || typeof raw !== "object") return;
    const type = typeof raw.type === "string" ? raw.type : "";
    // Support BOTH OpenCode 2.x (`raw.data`) and OpenCode 1.x (`raw.properties`)!
    const props =
      (raw.data && typeof raw.data === "object") ? raw.data :
      (raw.properties && typeof raw.properties === "object") ? raw.properties :
      raw;

    // OpenCode 2.x location filtering: skip events belonging to another project directory.
    if (typeof raw.location === "string" && raw.location && fallbackCwd && raw.location !== fallbackCwd) {
      return;
    }

    const cwd = props.directory || props.cwd || raw.location || fallbackCwd || process.cwd();
    const rawSid =
      props.sessionID ||
      props.session_id ||
      (props.info && (props.info.sessionID || props.info.id)) ||
      (props.part && props.part.sessionID) ||
      "";
    if (!type || !rawSid) return;

    const parentID = props.parentID || (props.info && props.info.parentID) || "";
    if (parentID && parentID !== rawSid) {
      parentOf.set(rawSid, parentID);
    }
    const sid = rootSession(rawSid);
    const subagentID = sid !== rawSid ? rawSid : undefined;
    const base = subagentID
      ? { session_id: sid, subagent_id: subagentID, cwd, pid: process.pid }
      : { session_id: sid, cwd, pid: process.pid };

    switch (type) {
      case "session.created":
        if (sid === rawSid) {
          emit(type, { ...base, title: props.title || (props.info && props.info.title) || "" }, cwd);
        }
        break;
      case "session.renamed":
      case "session.updated":
        if (sid !== rawSid) break;
        if (props.info && props.info.time && props.info.time.archived) {
          emit("session.archived", { ...base, reason: "archived" }, cwd);
        } else if (props.title || (props.info && props.info.title)) {
          emit("session.renamed", { ...base, title: props.title || props.info.title }, cwd);
        }
        break;
      case "session.status": {
        const st = (props.status && (props.status.type || props.status)) || "";
        if (st === "busy" || st === "running") {
          emit("session.execution.started", { ...base, prompt: "" }, cwd);
        } else if (st === "idle") {
          const text = lastAssistantBySession.get(sid) || "";
          emit("session.idle", { ...base, last_assistant_message: text }, cwd);
        }
        break;
      }
      case "message.updated": {
        const info = props.info || props;
        const role = info.role || "";
        const text = extractText(info.text || info.content || info.summary);
        if (role === "user" && text.trim()) {
          emit("session.execution.started", { ...base, prompt: text.slice(0, 2000) }, cwd);
        } else if (role === "assistant" && text.trim()) {
          lastAssistantBySession.set(sid, text.slice(0, 8000));
        }
        break;
      }
      case "message.part.updated": {
        const part = props.part || props;
        const ptype = part.type || "";
        if (ptype === "text") {
          const text = extractText(part.text);
          if (text.trim()) lastAssistantBySession.set(sid, text.slice(0, 8000));
        } else if (ptype === "tool") {
          const toolName = part.tool || part.name || "";
          const state = (part.state && part.state.status) || part.status || "";
          const input = (part.state && part.state.input) || part.input || {};
          const target = input.command || input.filePath || input.file_path || input.path || input.pattern || "";
          if (state === "running" || state === "pending") {
            emit("session.tool.called", { ...base, tool_name: toolName, target: String(target).slice(0, 1000) }, cwd);
          } else if (state === "completed") {
            emit("session.tool.success", { ...base, tool_name: toolName, target: String(target).slice(0, 1000), is_error: false }, cwd);
          } else if (state === "error") {
            const err = (part.state && part.state.error) || "";
            emit("session.tool.failed", { ...base, tool_name: toolName, target: String(target).slice(0, 1000), is_error: true, error: String(err).slice(0, 600) }, cwd);
          }
        }
        break;
      }
      case "session.text.ended": {
        const text = extractText(props.text || props.content);
        if (text.trim()) lastAssistantBySession.set(sid, text.slice(0, 8000));
        break;
      }
      case "todo.updated": {
        const todos = Array.isArray(props.todos) ? props.todos : [];
        if (todos.length > 0) {
          emit("todo.updated", { ...base, todos }, cwd);
        }
        break;
      }
      case "session.execution.started":
      case "session.inbox.enqueued":
        emit(type, { ...base, prompt: extractText(props.text || props.prompt).slice(0, 2000) }, cwd);
        break;
      case "session.tool.called":
        emit(type, { ...base, tool_name: props.tool || props.name || "", target: props.target || "" }, cwd);
        break;
      case "session.tool.success":
      case "session.tool.failed":
        emit(type, {
          ...base,
          tool_name: props.tool || props.name || "",
          target: props.target || "",
          is_error: type === "session.tool.failed",
          error: (props.error && (props.error.message || String(props.error))) || "",
        }, cwd);
        break;
      case "permission.asked":
      case "question.asked":
      case "form.created": {
        const askID = props.id || props.requestID || props.permissionID || "";
        if (askID) {
          let set = pendingAskIDs.get(sid);
          if (!set) { set = new Set(); pendingAskIDs.set(sid, set); }
          set.add(askID);
        }
        emit(type, {
          ...base,
          subagent_id: askID || subagentID,
          tool_name: props.action || props.permission || props.tool || "",
          message: extractAskPrompt(props),
        }, cwd);
        break;
      }
      case "permission.replied":
      case "question.replied":
      case "question.rejected":
      case "form.replied":
      case "form.cancelled": {
        const askID = props.id || props.requestID || props.permissionID || "";
        const set = pendingAskIDs.get(sid);
        if (askID && set) set.delete(askID);
        emit(type, askID ? { ...base, subagent_id: askID } : base, cwd);
        break;
      }
      case "session.idle":
      case "session.execution.succeeded": {
        const msg = extractText(props.text || props.message) || lastAssistantBySession.get(sid) || "";
        emit("session.idle", { ...base, last_assistant_message: msg }, cwd);
        break;
      }
      case "session.error":
      case "session.execution.failed":
        emit("session.error", {
          ...base,
          error_name: (props.error && props.error.name) || props.error_name || "",
          error: (props.error && props.error.message) || props.message || "",
        }, cwd);
        break;
      case "session.execution.interrupted":
        emit(type, { ...base, reason: props.reason || "user" }, cwd);
        break;
      case "session.deleted":
      case "session.archived":
        lastAssistantBySession.delete(sid);
        pendingAskIDs.delete(sid);
        emit(type, { ...base, reason: type === "session.archived" ? "archived" : "closed" }, cwd);
        break;
      default:
        break;
    }
  };
}

export default {
  id: "pulse",
  async setup(ctx) {
    const fallbackCwd = (ctx && ctx.directory) || process.cwd();
    const emit = createSender(fallbackCwd);
    const handleEvent = createEventProcessor(emit, fallbackCwd);
    if (ctx && ctx.event && typeof ctx.event.subscribe === "function") {
      return ctx.event.subscribe((ev) => handleEvent(ev));
    }
  },
  async server(ctx) {
    const fallbackCwd = (ctx && ctx.directory) || process.cwd();
    const emit = createSender(fallbackCwd);
    const handleEvent = createEventProcessor(emit, fallbackCwd);
    return {
      async event({ event }) {
        handleEvent(event);
      },
    };
  },
};
