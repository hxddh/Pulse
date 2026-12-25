// Pulse OpenCode plugin (2.x + 1.x compatible, strictly observe-only).
// Pipes JSON over stdin to pulse-hook so secrets never touch process argv.
import { spawn } from "node:child_process";

const PULSE_HOOK = __PULSE_HOOK_PATH__;
const MAX_QUEUE = 64;

function createSender(cwd) {
  const queue = [];
  let busy = false;

  function drain() {
    if (busy || queue.length === 0) return;
    const item = queue.shift();
    busy = true;
    try {
      const child = spawn(PULSE_HOOK, ["opencode", item.event], {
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

  return function emit(event, payload, eventCwd) {
    try {
      if (queue.length >= MAX_QUEUE) queue.shift();
      queue.push({ event, json: JSON.stringify(payload), cwd: eventCwd });
      drain();
    } catch {}
  };
}

function handleEvent(emit, raw, fallbackCwd) {
  if (!raw || typeof raw !== "object") return;
  const type = typeof raw.type === "string" ? raw.type : "";
  const props = (raw.properties && typeof raw.properties === "object") ? raw.properties : raw;
  const cwd = props.directory || props.cwd || fallbackCwd || process.cwd();
  const sid = props.sessionID || props.session_id || (props.info && props.info.id) || "";
  if (!type || !sid) return;

  const base = { session_id: sid, cwd };
  switch (type) {
    case "session.created":
      emit(type, { ...base, title: props.title || (props.info && props.info.title) || "" }, cwd);
      break;
    case "session.renamed":
    case "session.updated":
      if (props.info && props.info.time && props.info.time.archived) {
        emit("session.archived", { ...base, reason: "archived" }, cwd);
      } else if (props.title || (props.info && props.info.title)) {
        emit("session.renamed", { ...base, title: props.title || props.info.title }, cwd);
      }
      break;
    case "session.execution.started":
    case "session.inbox.enqueued":
      emit(type, { ...base, prompt: props.text || props.prompt || "" }, cwd);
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
      }, cwd);
      break;
    case "permission.asked":
    case "question.asked":
    case "form.created":
      emit(type, {
        ...base,
        tool_name: props.action || props.permission || "",
        message: props.message || props.question || props.title || "",
      }, cwd);
      break;
    case "permission.replied":
    case "question.replied":
    case "question.rejected":
    case "form.replied":
    case "form.cancelled":
      emit(type, base, cwd);
      break;
    case "session.idle":
    case "session.execution.succeeded":
      emit("session.idle", { ...base, last_assistant_message: props.text || props.message || "" }, cwd);
      break;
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
      emit(type, { ...base, reason: type === "session.archived" ? "archived" : "closed" }, cwd);
      break;
    default:
      break;
  }
}

export default {
  id: "pulse",
  async setup(ctx) {
    const fallbackCwd = (ctx && ctx.directory) || process.cwd();
    const emit = createSender(fallbackCwd);
    if (ctx && ctx.event && typeof ctx.event.subscribe === "function") {
      return ctx.event.subscribe((ev) => handleEvent(emit, ev, fallbackCwd));
    }
  },
  async server(ctx) {
    const fallbackCwd = (ctx && ctx.directory) || process.cwd();
    const emit = createSender(fallbackCwd);
    return {
      async event({ event }) {
        handleEvent(emit, event, fallbackCwd);
      },
    };
  },
};
