#!/usr/bin/env node
// Verifies the real OpenCode plugin (2.x + 1.x wire payloads) and Pi extension under Node:
// - payloads are piped strictly over stdin (ZERO secrets in argv!)
// - OpenCode 2.x data/location/parentID routing and 1.x properties/message/part/todo events
// - Pi structured content arrays and synchronous session_shutdown flush.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "pulse-js-test-"));

try {
  const captureLog = path.join(tmp, "captured.ndjson");
  const stubLauncher = path.join(tmp, "stub-hook.sh");
  fs.writeFileSync(
    stubLauncher,
    `#!/usr/bin/env node
const fs = require("node:fs");
let stdin = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (c) => (stdin += c));
process.stdin.on("end", () => {
  fs.appendFileSync(${JSON.stringify(captureLog)}, JSON.stringify({ argv: process.argv.slice(2), stdin }) + "\\n");
});
`,
    { mode: 0o755 }
  );

  let adapterDir = process.argv[2];
  if (!adapterDir) {
    adapterDir = path.join(tmp, "adapters");
    execFileSync("python3", [path.join(root, "scripts/render_adapters.py"), adapterDir, "--launcher", stubLauncher], {
      stdio: "inherit",
    });
  } else {
    const copiedDir = path.join(tmp, "compiled-copy");
    fs.mkdirSync(copiedDir, { recursive: true });
    for (const f of ["opencode.js", "pi.js"]) {
      const text = fs.readFileSync(path.join(adapterDir, f), "utf8");
      const replaced = text.replace(/const PULSE_HOOK = .*;/, `const PULSE_HOOK = ${JSON.stringify(stubLauncher)};`);
      fs.writeFileSync(path.join(copiedDir, f), replaced, "utf8");
    }
    adapterDir = copiedDir;
  }

  // 1. Test OpenCode 2.x setup() (raw.data, location filtering, parentID routing, question.asked)
  const ocMod = (await import(pathToFileURL(path.join(adapterDir, "opencode.js")).href)).default;
  let subscriber = null;
  await ocMod.setup({
    directory: "/tmp/oc-proj",
    event: {
      subscribe(fn) {
        subscriber = fn;
        return () => {};
      },
    },
  });
  assert.ok(typeof subscriber === "function", "OpenCode setup() must subscribe");

  // Ignore mismatched location events in 2.x
  subscriber({ type: "session.execution.started", location: "/tmp/other-proj", data: { sessionID: "wrong" } });

  // Root session + child subagent parentID routing
  subscriber({ type: "session.created", location: "/tmp/oc-proj", data: { info: { id: "oc1", title: "Root Session" } } });
  subscriber({ type: "session.created", location: "/tmp/oc-proj", data: { info: { id: "oc-sub", parentID: "oc1" } } });
  subscriber({ type: "session.execution.started", location: "/tmp/oc-proj", data: { sessionID: "oc1", text: "Fix API_KEY=secret_tok" } });
  subscriber({ type: "question.asked", location: "/tmp/oc-proj", data: { id: "q1", sessionID: "oc1", questions: [{ question: "Apply migration?" }] } });
  subscriber({ type: "question.replied", location: "/tmp/oc-proj", data: { requestID: "q1", sessionID: "oc1" } });
  subscriber({ type: "session.idle", location: "/tmp/oc-proj", data: { sessionID: "oc1", text: "All green!" } });

  // 2. Test OpenCode 1.x server() (raw.properties + message.updated / message.part.updated / session.status / todo.updated)
  const oc1Hooks = await ocMod.server({ directory: "/tmp/oc1-proj" });
  assert.ok(typeof oc1Hooks.event === "function", "OpenCode server() must return event handler");
  oc1Hooks.event({ event: { type: "session.status", properties: { sessionID: "oc1x", status: { type: "busy" } } } });
  oc1Hooks.event({ event: { type: "message.part.updated", properties: { part: { sessionID: "oc1x", type: "text", text: "Fixed parser cleanly." } } } });
  oc1Hooks.event({ event: { type: "todo.updated", properties: { sessionID: "oc1x", todos: [{ id: "1", content: "Run tests", status: "in_progress" }] } } });
  oc1Hooks.event({ event: { type: "session.status", properties: { sessionID: "oc1x", status: { type: "idle" } } } });

  // 3. Test Pi extension (structured array content + session_shutdown sync flush)
  const piMod = (await import(pathToFileURL(path.join(adapterDir, "pi.js")).href)).default;
  const handlers = new Map();
  piMod({ on(ev, fn) { handlers.set(ev, fn); } });
  const piCtx = { mode: "tui", cwd: "/tmp/pi-proj", getSessionId: () => "pi1", getSessionName: () => "Pi Refactor" };

  handlers.get("session_start")({ reason: "new" }, piCtx);
  handlers.get("tool_execution_start")({ toolCallId: "t1", toolName: "bash", args: { command: "swift test" } }, piCtx);
  handlers.get("tool_execution_end")({ toolCallId: "t1", toolName: "bash", isError: false }, piCtx);
  handlers.get("agent_end")({
    messages: [{ role: "assistant", stopReason: "end_turn", content: [{ type: "text", text: "Refactored cleanly." }] }],
  }, piCtx);
  handlers.get("agent_settled")({}, piCtx);

  // Wait for async child processes (12 events) to drain before invoking synchronous session_shutdown
  const asyncExpected = 12;
  const deadline = Date.now() + 6000;
  let records = [];
  while (Date.now() < deadline) {
    if (fs.existsSync(captureLog)) {
      records = fs.readFileSync(captureLog, "utf8").trim().split("\n").filter(Boolean).map((l) => JSON.parse(l));
      if (records.length >= asyncExpected) break;
    }
    await new Promise((r) => setTimeout(r, 50));
  }
  assert.equal(records.length, asyncExpected, `Expected ${asyncExpected} async hook calls, got ${records.length}`);

  // Now invoke session_shutdown — must flush synchronously before returning!
  handlers.get("session_shutdown")({}, piCtx);
  records = fs.readFileSync(captureLog, "utf8").trim().split("\n").filter(Boolean).map((l) => JSON.parse(l));
  const expectedCount = 13;
  assert.equal(records.length, expectedCount, `Expected ${expectedCount} total hook calls after sync shutdown, got ${records.length}`);

  // Security invariant: EVERY call passes ONLY [agent, event] in argv — NEVER payload JSON or secrets!
  for (const r of records) {
    assert.equal(r.argv.length, 2, `argv must only have [agent, event], got ${JSON.stringify(r.argv)}`);
    assert.ok(!r.argv.join(" ").includes("secret_tok"), "secrets must never appear in argv");
    const parsed = JSON.parse(r.stdin);
    assert.ok(parsed.session_id, "stdin JSON must include session_id");
    assert.notEqual(parsed.session_id, "wrong", "location-mismatched event must be ignored");
    assert.notEqual(parsed.session_id, "oc-sub", "subagent parentID session must not leak as root session");
  }

  const oc2Events = records
    .filter((r) => r.argv[0] === "opencode" && JSON.parse(r.stdin).session_id === "oc1")
    .map((r) => r.argv[1]);
  assert.deepEqual(oc2Events, ["session.created", "session.execution.started", "question.asked", "question.replied", "session.idle"]);

  const oc2Question = JSON.parse(records.find((r) => r.argv[1] === "question.asked").stdin);
  assert.equal(oc2Question.message, "Apply migration?");

  const oc1Events = records
    .filter((r) => r.argv[0] === "opencode" && JSON.parse(r.stdin).session_id === "oc1x")
    .map((r) => r.argv[1]);
  assert.deepEqual(oc1Events, ["session.execution.started", "todo.updated", "session.idle"]);
  const oc1Idle = JSON.parse(records.find((r) => r.argv[1] === "session.idle" && JSON.parse(r.stdin).session_id === "oc1x").stdin);
  assert.equal(oc1Idle.last_assistant_message, "Fixed parser cleanly.");

  const piEvents = records.filter((r) => r.argv[0] === "pi").map((r) => r.argv[1]);
  assert.deepEqual(piEvents, ["session_start", "tool_execution_start", "tool_execution_end", "agent_settled", "session_shutdown"]);

  const piSettled = JSON.parse(records.find((r) => r.argv[0] === "pi" && r.argv[1] === "agent_settled").stdin);
  assert.equal(piSettled.last_assistant_message, "Refactored cleanly.");

  console.log(`js_adapters_test OK (${expectedCount} ordered stdin-piped calls verified across OpenCode 2.x/1.x & Pi, zero argv secrets)`);
} finally {
  fs.rmSync(tmp, { recursive: true, force: true });
}
