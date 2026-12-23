import Foundation

extension AgentSpec {
    /// Qwen Code (QwenLM/qwen-code, docs/users/features/hooks.md): Claude's
    /// nested shape in `~/.qwen/settings.json`. Every entry runs
    /// `async: true` — a background hook returns no decision — so even
    /// `PermissionRequest` is heard only: Qwen's own dialog answers it.
    package static let qwen = AgentSpec(
        id: .qwen,
        displayName: "Qwen Code",
        aliases: ["qwen-code"],
        // PermissionRequest fires when the permission dialog is shown, and
        // Notification `permission_prompt` with it; `idle_prompt` is a turn
        // already over, `auth_success` says nothing Pulse shows.
        waiting: .hooks,
        // The npm package's CLI (`@qwen-code/qwen-code`) runs as node with
        // its script; Homebrew and the standalone install link `qwen`.
        // `qwen -p` runs with nobody at a prompt; `qwen serve` and the ACP
        // mode serve other programs' sessions.
        process: AgentProcessRule(
            basenames: ["qwen"],
            pathNeedles: ["@qwen-code/qwen-code", "/bin/qwen", "/.local/bin/qwen"],
            promptlessFlags: ["-p", "--prompt"],
            serviceArguments: ["serve", "--acp", "--experimental-acp"]
        ),
        // Never PreToolUse, MessageDisplay, UserPromptExpansion,
        // PostToolBatch, PreCompact or the todo events: each can change what
        // Qwen does. PermissionDenied (auto mode refused a call) is a status;
        // the subagent's own start and stop carry its `agent_id`.
        hooks: HookContract(
            format: .nested(NestedFlavor(async: true)),
            path: ".qwen/settings.json",
            home: ".qwen",
            events: [
                HookEvent("SessionStart", .start),
                HookEvent("SessionEnd", .end),
                HookEvent("UserPromptSubmit", .prompt),
                HookEvent("PostToolUse", .activity),
                HookEvent("PostToolUseFailure", .activity),
                HookEvent("PermissionRequest", .blocked(.permission)),
                HookEvent("Notification", .ignore, matcher: "permission_prompt|idle_prompt"),
                HookEvent("Stop", .turn),
                // An API error or a detected loop ended the turn instead.
                HookEvent("StopFailure", .failedTurn),
                HookEvent("PermissionDenied", .status),
                HookEvent("SubagentStart", .start),
                HookEvent("SubagentStop", .turn),
                HookEvent("PostCompact", .status),
            ],
            offSwitches: [
                HookSwitch(path: ".qwen/settings.json", key: "disableAllHooks", caveat: .turnedOff),
            ]
        ),
        subagentKeys: ["agent_id"],
        singleSessionPerProcess: true,
        toolCategories: Qwen.toolCategories,
        mcpToolPrefixes: ["mcp__"],
        read: { Qwen.read($0, $1) }
    )
}

/// Qwen Code's events whose meaning is in the payload.
package enum Qwen {
    /// Qwen Code's tool names by category, lowercased (its own and the
    /// Claude-style names its docs match on).
    package static let toolCategories: [String: StepCategory] = [
        "run_shell_command": .shell, "bash": .shell,
        "read_file": .read, "read_many_files": .read,
        "write_file": .edit, "edit": .edit, "replace": .edit,
        "glob": .search, "grep_search": .search, "search_file_content": .search, "list_directory": .search,
        "web_fetch": .web, "web_search": .web,
        "task": .agent, "agent": .agent,
        "skill": .skill,
        "todo_write": .plan,
    ]

    package static func read(_ event: String, _ payload: [String: Any]) -> HookReading? {
        switch event {
        case "PostToolUseFailure":
            // The person interrupted the run; else the tool ran and failed —
            // still the answer to a block raised for it.
            if payload["is_interrupt"] as? Bool == true { return HookReading(action: .stopped) }
            let error = LineMeta.firstLine(PulseHookReceiver.string(payload, keys: ["error"]), limit: LineMeta.errLimit)
            return HookReading(action: .activity, failed: true, tookMs: Claude.took(payload), meta: LineMeta(err: error))
        case "PostToolUse":
            return HookReading(action: .activity, tookMs: Claude.took(payload))
        case "PermissionRequest":
            // A question to the person comes through the same dialog.
            let tool = PulseHookReceiver.string(payload, keys: ["tool_name"]).lowercased()
            let kind: AttentionKind = tool.contains("ask_user") ? .question : .permission
            return HookReading(action: .blocked(kind), ask: PulseHookReceiver.toolDescriptor(from: payload))
        case "Notification":
            switch PulseHookReceiver.string(payload, keys: ["notification_type"]) {
            case "permission_prompt":
                return HookReading(action: .blocked(.permission), ask: PulseHookReceiver.string(payload, keys: ["message", "title"]))
            case "idle_prompt": return HookReading(action: .idle)
            default: return HookReading(action: .ignore)
            }
        case "PermissionDenied":
            let tool = PulseHookReceiver.toolLabel(PulseHookReceiver.string(payload, keys: ["tool_name"]))
            return HookReading(action: .status, note: tool.isEmpty ? "auto mode denied a tool" : "auto mode denied \(tool)", meta: LineMeta(denied: true))
        case "PostCompact":
            guard PulseHookReceiver.string(payload, keys: ["trigger"]) == "auto" else { return HookReading(action: .ignore) }
            return HookReading(action: .status, note: "compacted")
        case "SubagentStart", "SubagentStop":
            let sub = PulseHookReceiver.string(payload, keys: ["agent_id"])
            guard !sub.isEmpty else { return HookReading(action: .ignore) }
            let agentType = PulseHookReceiver.string(payload, keys: ["agent_type"])
            return HookReading(action: event == "SubagentStart" ? .start : .turn, sub: sub, meta: LineMeta(agentType: agentType))
        default:
            return nil
        }
    }
}
