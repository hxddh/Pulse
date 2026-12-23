import Foundation

extension AgentSpec {
    /// Google Antigravity (antigravity.google/docs/hooks): the App, the
    /// `agy` CLI and the IDE (and the ACP-based IDE integrations) read one
    /// global `~/.gemini/config/hooks.json`, which maps a hook *name* to its
    /// events. Pulse owns one named member of that shared file (`pulse`);
    /// every other byte stays as the person wrote it.
    ///
    /// Every Antigravity hook is synchronous and every one can return a
    /// decision on exit 0 (PreInvocation / PostInvocation can stop a turn,
    /// Stop can keep the loop running, PostToolUse can replace a tool's
    /// output) — an owner-approved exception to the install rule, like
    /// Copilot's: the launcher sends this hook's stdout to `/dev/null`
    /// (only a nested contract's `interactive` event may print) and exits 0,
    /// so nothing Pulse prints can decide. PreToolUse (a tool gate) and
    /// PostInvocation are never installed.
    package static let antigravity = AgentSpec(
        id: .antigravity,
        displayName: "Antigravity",
        aliases: [],
        // No Antigravity hook reports a pending approval or a question:
        // there is no notification or permission event, and PreToolUse /
        // the `ask_question` tool are not a report of the person being
        // asked. Running and your turn only — never red.
        waiting: .none,
        // The CLI's executable is `agy` (`agy acp` serves the ACP-based IDE
        // integrations). The App and the IDE are Electron programs that are
        // already terminal hosts (`HostAppKind.antigravity`): matching them
        // would turn every open window into a ghost row, so no path of
        // theirs is evidence. `agy acp` serves an IDE's sessions rather
        // than being one: it keeps no row listed by its pid. The executable
        // name is unverified (the docs name `agy acp` only).
        process: AgentProcessRule(
            basenames: ["agy"],
            pathNeedles: [],
            allowBareBasename: true,
            serviceArguments: ["acp"],
            requireTTYForProcessOnly: true
        ),
        hooks: HookContract(
            format: .namedEntry(name: "pulse"),
            path: ".gemini/config/hooks.json",
            // `~/.gemini` is shared with Gemini CLI (which Pulse does not
            // support): its presence alone installs Antigravity's hook file.
            home: ".gemini",
            events: [
                // Once per conversation, before its first model call.
                HookEvent("SessionStart", .start),
                // Before each model call: work goes on. A `tool` line that
                // names no tool (no step, like Cursor's `afterAgentResponse`)
                // — not a `status`: a status that names no tool never starts
                // a turn (`SessionBook.mainActivity`), and Antigravity sends
                // no prompt event, so this is the only line that says a done
                // or idle conversation is running again. Not `.prompt`: its
                // `lastUserInput` may be an older prompt, and a subagent's
                // calls are not the person's.
                HookEvent("PreInvocation", .activity),
                // After every tool (`*`): the steps.
                HookEvent("PostToolUse", .activity, matcher: "*"),
                // The execution loop terminated: your turn — or the person
                // cancelled it, or it ended on an error.
                HookEvent("Stop", .turn),
            ]
        ),
        // A subagent's events carry its own `conversationId` and the
        // top-level conversation's `rootConversationId`: the root is the
        // session, the child the subagent (`Antigravity.read`). Versions
        // that send no root (App before 2.38.0, CLI before 1.5.22) key each
        // conversation on its own.
        sessionKeys: ["rootConversationId", "conversationId"] + HookContext.sessionKeys,
        // Antigravity's documented tool names ("Supported tools"); an eager
        // MCP tool is `mcp_<server>_<tool>`.
        toolCategories: Antigravity.toolCategories,
        mcpToolPrefixes: ["mcp_"],
        read: { Antigravity.read($0, $1) }
    )
}

/// Antigravity's events whose meaning is in the payload. Every installed
/// event is read here: each one says which conversation spoke, and a
/// subagent's is not the person's.
package enum Antigravity {
    /// Antigravity's tools by category, lowercased.
    package static let toolCategories: [String: StepCategory] = [
        "run_command": .shell, "manage_task": .shell,
        "read_file": .read,
        "write_file": .edit, "edit_file": .edit,
        "search_web": .web,
        "call_mcp_tool": .mcp, "list_resources": .mcp, "read_resource": .mcp,
        "invoke_subagent": .agent, "define_subagent": .agent, "send_message": .agent, "manage_subagents": .agent,
    ]

    package static func read(_ event: String, _ payload: [String: Any]) -> HookReading? {
        let sub = subagent(payload)
        switch event {
        case "SessionStart":
            return HookReading(action: .start, sub: sub)
        case "PreInvocation":
            // Names no tool and carries no words: work goes on.
            return HookReading(action: .activity, sub: sub, target: "", tool: "")
        case "PostToolUse":
            let call = payload["toolCall"] as? [String: Any] ?? [:]
            let name = PulseHookReceiver.string(call, keys: ["name"])
            let args = call["args"] as? [String: Any] ?? [:]
            // `error` is empty when the call succeeded.
            let error = LineMeta.firstLine(PulseHookReceiver.string(payload, keys: ["error"]), limit: LineMeta.errLimit)
            return HookReading(
                action: .activity, sub: sub, failed: !error.isEmpty, target: target(name, args, payload),
                tool: name, meta: LineMeta(err: error)
            )
        case "Stop":
            // `terminationReason`: the person cancelled the run, or it ended
            // on a system error (`error` says which); any other reason is
            // the loop finishing — your turn.
            let reason = PulseHookReceiver.string(payload, keys: ["terminationReason"])
            if reason == "USER_CANCELED" { return HookReading(action: .stopped, sub: sub) }
            if reason == "ERROR" || !PulseHookReceiver.string(payload, keys: ["error"]).isEmpty {
                return HookReading(action: .failedTurn, sub: sub)
            }
            // `fullyIdle: false`: the loop stopped but background tasks it
            // started still run — work going on, not the person's turn.
            if payload["fullyIdle"] as? Bool == false {
                return HookReading(action: .status, sub: sub, note: "background tasks running", meta: LineMeta(background: true))
            }
            return HookReading(action: .turn, sub: sub)
        default:
            return nil
        }
    }

    /// The subagent that spoke: its own `conversationId` when it is not the
    /// top-level one; "" for the main agent, or when the payload names no
    /// root (older versions: every conversation is then its own session).
    package static func subagent(_ payload: [String: Any]) -> String {
        let root = PulseHookReceiver.string(payload, keys: ["rootConversationId"])
        let own = PulseHookReceiver.string(payload, keys: ["conversationId"])
        guard !root.isEmpty, !own.isEmpty, own != root else { return "" }
        return String(own.prefix(80))
    }

    /// A tool call's one short argument: the command line, the file (short:
    /// relative to the workspace it lies in, else its own name), the query,
    /// an MCP call's server and tool.
    package static func target(_ tool: String, _ args: [String: Any], _ payload: [String: Any]) -> String {
        switch tool {
        case "run_command":
            return PulseHookReceiver.condenseOneLine(PulseHookReceiver.string(args, keys: ["CommandLine"]), limit: 200)
        case "read_file", "write_file", "edit_file":
            return shortPath(PulseHookReceiver.string(args, keys: ["Path"]), payload)
        case "search_web":
            return PulseHookReceiver.condenseOneLine(PulseHookReceiver.string(args, keys: ["query"]), limit: 200)
        case "call_mcp_tool":
            let parts = [
                PulseHookReceiver.string(args, keys: ["ServerName"]),
                PulseHookReceiver.string(args, keys: ["ToolName"]),
            ].filter { !$0.isEmpty }
            return PulseHookReceiver.condenseOneLine(parts.joined(separator: " · "), limit: 200)
        default:
            return ""
        }
    }

    /// `path` relative to the workspace (`workspacePaths`, else `cwd`) it
    /// lies in, else its own name.
    package static func shortPath(_ path: String, _ payload: [String: Any]) -> String {
        guard !path.isEmpty else { return "" }
        var roots = (payload["workspacePaths"] as? [Any] ?? []).compactMap { $0 as? String }
        roots.append(PulseHookReceiver.string(payload, keys: ["cwd"]))
        for root in roots where !root.isEmpty {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if path.hasPrefix(prefix), path.count > prefix.count {
                return PulseHookReceiver.condenseOneLine(String(path.dropFirst(prefix.count)), limit: 200)
            }
        }
        return PulseHookReceiver.condenseOneLine((path as NSString).lastPathComponent, limit: 200)
    }
}
