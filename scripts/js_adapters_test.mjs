#!/usr/bin/env node
// Verifies the real OpenCode plugin and Pi extension under Node:
// - payloads are piped strictly over stdin (ZERO secrets in argv!)
// - events are emitted in order with accurate fields.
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
  // Stub records argv and stdin JSON separately so we can assert argv carries ZERO secrets.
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
    // Re-render into tmp pointing at our stub launcher so we can execute against the same source.
    const copiedDir = path.join(tmp, "compiled-copy");
    fs.mkdirSync(copiedDir, { recursive: true });
    for (const f of ["opencode.js", "pi.js"]) {
      const text = fs.readFileSync(path.join(adapterDir, f), "utf8");
      const replaced = text.replace(/const PULSE_HOOK = .*;/, `const PULSE_HOOK = ${JSON.stringify(stubLauncher)};`);
      fs.writeFileSync(path.join(copiedDir, f), replaced, "utf8");
    }
    adapterDir = copiedDir;
  }

  // 1. Test OpenCode 2.x setup() + 1.x server()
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

  subscriber({ type: "session.execution.started", properties: { sessionID: "oc1", text: "Fix API_KEY=secret_tok" } });
  subscriber({ type: "permission.asked", properties: { sessionID: "oc1", action: "bash", message: "Run npm test" } });
  subscriber({ type: "permission.replied", properties: { sessionID: "oc1" } });
  subscriber({ type: "session.idle", properties: { sessionID: "oc1", text: "All green!" } });

  // 2. Test Pi extension
  const piMod = (await import(pathToFileURL(path.join(adapterDir, "pi.js")).href)).default;
  const handlers = new Map();
  piMod({ on(ev, fn) { handlers.set(ev, fn); } });
  const piCtx = { mode: "tui", cwd: "/tmp/pi-proj", getSessionId: () => "pi1", getSessionName: () => "Pi Refactor" };

  handlers.get("session_start")({ reason: "new" }, piCtx);
  handlers.get("tool_execution_start")({ toolCallId: "t1", toolName: "bash", args: { command: "swift test" } }, piCtx);
  handlers.get("tool_execution_end")({ toolCallId: "t1", toolName: "bash", isError: false }, piCtx);
  handlers.get("agent_end")({ messages: [{ role: "assistant", stopReason: "end_turn", content: "Refactored cleanly." }] }, piCtx);
  handlers.get("agent_settled")({}, piCtx);

  // Wait for detached child processes to drain
  const deadline = Date.now() + 5000;
  let records = [];
  while (Date.now() < deadline) {
    if (fs.existsSync(captureLog)) {
      records = fs.readFileSync(captureLog, "utf8").trim().split("\n").filter(Boolean).map((l) => JSON.parse(l));
      if (records.length >= 8) break;
    }
    await new Promise((r) => setTimeout(r, 50));
  }

  assert.equal(records.length, 8, `Expected 8 hook calls, got ${records.length}`);

  // Security invariant: EVERY call passes ONLY [agent, event] in argv — NEVER payload JSON!
  for (const r of records) {
    assert.equal(r.argv.length, 2, `argv must only have [agent, event], got ${JSON.stringify(r.argv)}`);
    assert.ok(!r.argv.join(" ").includes("secret_tok"), "secrets must never appear in argv");
    const parsed = JSON.parse(r.stdin);
    assert.ok(parsed.session_id, "stdin JSON must include session_id");
  }

  const ocEvents = records.filter((r) => r.argv[0] === "opencode").map((r) => r.argv[1]);
  assert.deepEqual(ocEvents, ["session.execution.started", "permission.asked", "permission.replied", "session.idle"]);

  const piEvents = records.filter((r) => r.argv[0] === "pi").map((r) => r.argv[1]);
  assert.deepEqual(piEvents, ["session_start", "tool_execution_start", "tool_execution_end", "agent_settled"]);

  const piSettled = JSON.parse(records.find((r) => r.argv[0] === "pi" && r.argv[1] === "agent_settled").stdin);
  assert.equal(piSettled.last_assistant_message, "Refactored cleanly.");

  console.log("js_adapters_test OK (8 ordered stdin-piped calls verified, zero argv secrets)");
} finally {
  fs.rmSync(tmp, { recursive: true, force: true });
}
