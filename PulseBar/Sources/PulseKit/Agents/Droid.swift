import Foundation

extension AgentSpec {
    /// Factory Droid (docs.factory.ai/reference/hooks-reference): Claude's
    /// nested shape under the `hooks` key of `~/.factory/settings.json`.
    ///
    /// Droid has no background hooks: every one runs synchronously, and
    /// PostToolUse, UserPromptSubmit, Stop and SubagentStop can return a
    /// decision on exit 0 — an owner-approved exception to the install rule,
    /// like Antigravity's: the launcher sends this hook's stdout to
    /// `/dev/null` and exits 0, so nothing Pulse prints can decide or reach
    /// the model. PreToolUse and PreCompact are never installed.
    package static let droid = AgentSpec(
        id: .droid,
        displayName: "Droid",
        aliases: ["factory", "factory-droid"],
        // Notification `permission_prompt` before a tool-call approval and
        // `elicitation_dialog` before a structured question; `idle_prompt`
        // is a session at rest a minute.
        waiting: .hooks,
        // The installer links `droid` into `~/.local/bin`. `droid exec` is a
        // one-shot run with nobody at a prompt.
        process: AgentProcessRule(
            basenames: ["droid"],
            pathNeedles: ["/.local/bin/droid", "/.factory/bin/droid", "/bin/droid"],
            promptlessFlags: ["exec"],
            requireTTYForProcessOnly: true
        ),
        // A Task subagent runs in a session of its own (its own
        // `session_id`): its SessionStart names the `calling_session_id`, and
        // its turn ends with SubagentStop in place of Stop. Such a line is
        // the caller's, spoken by the subagent (`sub` = its session): the
        // book then reads the subagent's other lines as the caller's too
        // (`subagentSessions`) — one row per conversation.
        hooks: HookContract(
            format: .nested(NestedFlavor(async: false)),
            path: ".factory/settings.json",
            home: ".factory",
            events: [
                HookEvent("SessionStart", .start),
                HookEvent("SessionEnd", .end),
                HookEvent("UserPromptSubmit", .prompt),
                HookEvent("PostToolUse", .activity),
                HookEvent("Notification", .ignore, matcher: "permission_prompt|idle_prompt|elicitation_dialog"),
                HookEvent("Stop", .turn),
                HookEvent("SubagentStop", .turn),
            ],
            // `hooksDisabled: true` at the top of `hooks.json`, or inside
            // the `hooks` key of `settings.json`.
            offSwitches: [
                HookSwitch(path: ".factory/hooks.json", key: "hooksDisabled", caveat: .turnedOff),
                HookSwitch(path: ".factory/settings.json", key: "hooks.hooksDisabled", caveat: .turnedOff),
            ]
        ),
        subagentSessions: true,
        sessionKeys: ["calling_session_id"] + HookContext.sessionKeys,
        toolCategories: Droid.toolCategories,
        mcpToolPrefixes: ["mcp__"],
        read: { Droid.read($0, $1) }
    )
}

/// Droid's events whose meaning is in the payload.
package enum Droid {
    /// Droid's tool names by category, lowercased.
    package static let toolCategories: [String: StepCategory] = [
        "execute": .shell, "script": .shell,
        "read": .read,
        "edit": .edit, "multiedit": .edit, "create": .edit, "applypatch": .edit,
        "ls": .search, "glob": .search, "grep": .search,
        "fetchurl": .web, "websearch": .web,
        "task": .agent,
        "skill": .skill,
        "todowrite": .plan,
    ]

    /// Every event, read; a line from a subagent that names its caller is
    /// the caller's, spoken by the subagent's session.
    package static func read(_ event: String, _ payload: [String: Any]) -> HookReading? {
        let caller = PulseHookReceiver.string(payload, keys: ["calling_session_id"])
        let own = PulseHookReceiver.string(payload, keys: ["session_id"])
        guard !caller.isEmpty, !own.isEmpty, caller != own else { return reading(event, payload) }
        guard var reading = reading(event, payload)
            ?? AgentSpec.droid.hooks.event(named: event).map({ HookReading(action: $0.action) })
        else { return nil }
        reading.sub = own
        return reading
    }

    private static func reading(_ event: String, _ payload: [String: Any]) -> HookReading? {
        switch event {
        case "PostToolUse":
            // An MCP tool is `<server>___<tool>` in the payload.
            let name = PulseHookReceiver.string(payload, keys: ["tool_name"])
            let parts = name.components(separatedBy: "___")
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            return HookReading(action: .activity, target: "", tool: PulseHookReceiver.toolLabel("mcp__\(parts[0])__\(parts[1])"), cat: .mcp)
        case "Notification":
            let words = PulseHookReceiver.string(payload, keys: ["message"])
            switch PulseHookReceiver.string(payload, keys: ["notification_type"]) {
            case "permission_prompt": return HookReading(action: .blocked(.permission), ask: words)
            case "elicitation_dialog": return HookReading(action: .blocked(.question), ask: words)
            case "idle_prompt": return HookReading(action: .idle)
            default: return HookReading(action: .ignore)
            }
        default:
            return nil
        }
    }
}
