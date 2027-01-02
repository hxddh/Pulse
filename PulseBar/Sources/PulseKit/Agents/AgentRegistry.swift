import Foundation

// MARK: - Declarative Hook Install Contract

package enum HookFormat: Equatable, Sendable {
    /// Splice into an existing user JSON file's `hooks` map (Claude, Codex, Qwen, Droid).
    case nestedJSON(asyncEntries: Bool, syncEvents: Set<String> = [], timeouts: [String: Int] = [:])
    /// Versioned `{"version": 1, "hooks": {...}}` JSON file (Cursor).
    case versionedJSON
    /// Dedicated JSON hook file owned whole by Pulse (Copilot CLI, exec+args without shell).
    case ownedExecJSON(timeoutSec: Int)
    /// Dedicated JS plugin/extension owned whole by Pulse (OpenCode, Pi).
    case jsModule(templateName: String)
}

package struct InstalledEventSpec: Equatable, Sendable {
    package var name: String
    package var matcher: String?

    package init(_ name: String, matcher: String? = nil) {
        self.name = name
        self.matcher = matcher
    }
}

package struct AgentContract: Sendable {
    package var id: AgentID
    /// Relative to user home directory (e.g. ".claude") to check whether agent is present on this Mac.
    package var vendorDir: String
    /// Relative to user home directory (e.g. ".claude/settings.json").
    package var configPath: String
    package var format: HookFormat
    package var events: [InstalledEventSpec]
    /// Optional shadow file (relative to home) that overrides `configPath` if present (e.g. Droid hooks.json).
    package var shadowConfigPath: String?
    /// Managed/user JSON files where `disableAllHooks` or `allowManagedHooksOnly` can silence hooks.
    package var offSwitchPaths: [String]
}

// MARK: - Parsed Event Result

package enum ParsedHookAction: Equatable, Sendable {
    case emit(
        kind: EventKind,
        tool: String? = nil,
        isError: Bool = false,
        meta: EventMeta = EventMeta(),
        message: String = ""
    )
    case ignore(reason: String)
}

// MARK: - Central Agent Registry (Tier 1 + Tier 2 Declarative)

package enum AgentRegistry {
    /// Whether the agent says when each question or permission was answered (OpenCode's `*.replied`, Pi's `ui_prompt_end`).
    package static func reportsAnswers(_ agent: AgentID) -> Bool {
        agent == .opencode || agent == .pi
    }

    package static func contract(for agent: AgentID) -> AgentContract {
        switch agent {
        case .claude:
            return AgentContract(
                id: .claude,
                vendorDir: ".claude",
                configPath: ".claude/settings.json",
                format: .nestedJSON(asyncEntries: true, syncEvents: ["Interrupt"], timeouts: ["Interrupt": 3]),
                events: [
                    InstalledEventSpec("SessionStart"),
                    InstalledEventSpec("UserPromptSubmit"),
                    InstalledEventSpec("PreToolUse"),
                    InstalledEventSpec("PostToolUse"),
                    InstalledEventSpec("PostToolUseFailure"),
                    InstalledEventSpec("PermissionRequest"),
                    InstalledEventSpec("PermissionDenied"),
                    InstalledEventSpec("Notification", matcher: "permission_prompt|idle_prompt|elicitation_dialog|elicitation_url_dialog|elicitation_complete|elicitation_response"),
                    InstalledEventSpec("SubagentStart"),
                    InstalledEventSpec("SubagentStop"),
                    InstalledEventSpec("PostCompact"),
                    InstalledEventSpec("Stop"),
                    InstalledEventSpec("StopFailure"),
                    InstalledEventSpec("Interrupt"),
                    InstalledEventSpec("SessionEnd"),
                ],
                shadowConfigPath: nil,
                offSwitchPaths: [
                    "~/.claude/settings.json",
                    "/Library/Application Support/ClaudeCode/managed-settings.json",
                ]
            )

        case .codex:
            return AgentContract(
                id: .codex,
                vendorDir: ".codex",
                configPath: ".codex/hooks.json",
                format: .nestedJSON(
                    asyncEntries: true,
                    syncEvents: ["SessionEnd"],
                    timeouts: ["SessionEnd": 3, "Interrupt": 3]
                ),
                events: [
                    InstalledEventSpec("SessionStart"),
                    InstalledEventSpec("UserPromptSubmit"),
                    InstalledEventSpec("PostToolUse"),
                    InstalledEventSpec("SubagentStart"),
                    InstalledEventSpec("SubagentStop"),
                    InstalledEventSpec("PostCompact"),
                    InstalledEventSpec("Interrupt"),
                    InstalledEventSpec("Stop"),
                    InstalledEventSpec("SessionEnd"),
                ],
                shadowConfigPath: nil,
                offSwitchPaths: []
            )

        case .cursor:
            return AgentContract(
                id: .cursor,
                vendorDir: ".cursor",
                configPath: ".cursor/hooks.json",
                format: .versionedJSON,
                events: [
                    InstalledEventSpec("sessionStart"),
                    InstalledEventSpec("beforeSubmitPrompt"),
                    InstalledEventSpec("afterShellExecution"),
                    InstalledEventSpec("afterFileEdit"),
                    InstalledEventSpec("afterMCPExecution"),
                    InstalledEventSpec("postToolUseFailure"),
                    InstalledEventSpec("afterAgentResponse"),
                    InstalledEventSpec("stop"),
                    InstalledEventSpec("sessionEnd"),
                ],
                shadowConfigPath: nil,
                offSwitchPaths: []
            )

        case .opencode:
            return AgentContract(
                id: .opencode,
                vendorDir: ".config/opencode",
                configPath: ".config/opencode/plugins/pulse.js",
                format: .jsModule(templateName: "opencode.js"),
                events: [
                    InstalledEventSpec("session.created"),
                    InstalledEventSpec("session.updated"),
                    InstalledEventSpec("session.deleted"),
                    InstalledEventSpec("session.status"),
                    InstalledEventSpec("session.idle"),
                    InstalledEventSpec("session.error"),
                    InstalledEventSpec("session.compacted"),
                    InstalledEventSpec("message.part.updated"),
                    InstalledEventSpec("todo.updated"),
                    InstalledEventSpec("permission.asked"),
                    InstalledEventSpec("permission.replied"),
                    InstalledEventSpec("question.asked"),
                    InstalledEventSpec("question.replied"),
                    InstalledEventSpec("question.rejected"),
                    InstalledEventSpec("session.renamed"),
                    InstalledEventSpec("session.inbox.enqueued"),
                    InstalledEventSpec("session.execution.started"),
                    InstalledEventSpec("session.execution.succeeded"),
                    InstalledEventSpec("session.execution.failed"),
                    InstalledEventSpec("session.execution.interrupted"),
                    InstalledEventSpec("session.tool.called"),
                    InstalledEventSpec("session.tool.success"),
                    InstalledEventSpec("session.tool.failed"),
                    InstalledEventSpec("session.retry.scheduled"),
                    InstalledEventSpec("session.compaction.ended"),
                    InstalledEventSpec("form.created"),
                    InstalledEventSpec("form.replied"),
                    InstalledEventSpec("form.cancelled"),
                ],
                shadowConfigPath: nil,
                offSwitchPaths: []
            )

        case .qwen:
            return AgentContract(
                id: .qwen,
                vendorDir: ".qwen",
                configPath: ".qwen/settings.json",
                format: .nestedJSON(asyncEntries: true),
                events: [
                    InstalledEventSpec("SessionStart"),
                    InstalledEventSpec("UserPromptSubmit"),
                    InstalledEventSpec("PostToolUse"),
                    InstalledEventSpec("PostToolUseFailure"),
                    InstalledEventSpec("PermissionRequest"),
                    InstalledEventSpec("PermissionDenied"),
                    InstalledEventSpec("Notification", matcher: "permission_prompt|idle_prompt"),
                    InstalledEventSpec("SubagentStart"),
                    InstalledEventSpec("SubagentStop"),
                    InstalledEventSpec("PostCompact"),
                    InstalledEventSpec("Stop"),
                    InstalledEventSpec("StopFailure"),
                    InstalledEventSpec("SessionEnd"),
                ],
                shadowConfigPath: nil,
                offSwitchPaths: ["~/.qwen/settings.json"]
            )

        case .copilot:
            return AgentContract(
                id: .copilot,
                vendorDir: ".copilot",
                configPath: ".copilot/hooks/pulse.json",
                format: .ownedExecJSON(timeoutSec: 5),
                events: [
                    InstalledEventSpec("sessionStart"),
                    InstalledEventSpec("userPromptSubmitted"),
                    InstalledEventSpec("postToolUse"),
                    InstalledEventSpec("postToolUseFailure"),
                    InstalledEventSpec("subagentStart"),
                    InstalledEventSpec("notification", matcher: "permission_prompt|elicitation_dialog"),
                    InstalledEventSpec("errorOccurred"),
                    InstalledEventSpec("preCompact", matcher: "auto"),
                    InstalledEventSpec("agentStop"),
                    InstalledEventSpec("sessionEnd"),
                ],
                shadowConfigPath: nil,
                offSwitchPaths: [
                    "~/.copilot/settings.json",
                    "/Library/Application Support/GitHubCopilot/managed-settings.json",
                ]
            )

        case .pi:
            return AgentContract(
                id: .pi,
                vendorDir: ".pi",
                configPath: ".pi/agent/extensions/pulse.js",
                format: .jsModule(templateName: "pi.js"),
                events: [
                    InstalledEventSpec("session_start"),
                    InstalledEventSpec("session_info_changed"),
                    InstalledEventSpec("agent_start"),
                    InstalledEventSpec("message_start"),
                    InstalledEventSpec("tool_execution_start"),
                    InstalledEventSpec("tool_execution_end"),
                    InstalledEventSpec("ui_prompt_start"),
                    InstalledEventSpec("ui_prompt_end"),
                    InstalledEventSpec("agent_settled"),
                    InstalledEventSpec("session_shutdown"),
                ],
                shadowConfigPath: nil,
                offSwitchPaths: []
            )

        case .droid:
            return AgentContract(
                id: .droid,
                vendorDir: ".factory",
                configPath: ".factory/settings.json",
                format: .nestedJSON(asyncEntries: false),
                events: [
                    InstalledEventSpec("SessionStart"),
                    InstalledEventSpec("UserPromptSubmit"),
                    InstalledEventSpec("PostToolUse"),
                    InstalledEventSpec("Notification", matcher: "permission_prompt|idle_prompt|elicitation_dialog"),
                    InstalledEventSpec("Stop"),
                    InstalledEventSpec("SubagentStop"),
                    InstalledEventSpec("SessionEnd"),
                ],
                shadowConfigPath: ".factory/hooks.json",
                offSwitchPaths: ["~/.factory/settings.json"]
            )
        }
    }

    // MARK: - Payload Extraction Helpers

    package static func sessionID(for agent: AgentID, payload: [String: Any]) -> String {
        let keys: [String] = agent == .cursor
            ? ["conversation_id", "session_id", "sessionId", "thread_id"]
            : ["session_id", "sessionId", "sessionID", "conversation_id", "thread_id"]
        for k in keys {
            if let v = payload[k] as? String, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return v.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    package static func subagentID(for agent: AgentID, payload: [String: Any]) -> String? {
        let keys = ["agent_id", "agentId", "subagent_id"]
        for k in keys {
            if let v = payload[k] as? String, !v.isEmpty { return v }
        }
        return nil
    }

    package static func cwd(for agent: AgentID, payload: [String: Any]) -> String {
        for k in ["cwd", "directory", "workdir", "project_dir"] {
            if let v = payload[k] as? String, v.hasPrefix("/") { return v }
        }
        if let roots = payload["workspace_roots"] as? [String], let first = roots.first, first.hasPrefix("/") {
            return first
        }
        if let roots = payload["workspacePaths"] as? [String], let first = roots.first, first.hasPrefix("/") {
            return first
        }
        return ""
    }

    // MARK: - Event Interpretation

    package static func interpret(
        agent: AgentID,
        event: String,
        payload: [String: Any]
    ) -> ParsedHookAction {
        switch agent {
        case .claude: return interpretClaude(event: event, payload: payload)
        case .codex: return interpretCodex(event: event, payload: payload)
        case .cursor: return interpretCursor(event: event, payload: payload)
        case .opencode: return interpretOpenCode(event: event, payload: payload)
        case .qwen: return interpretQwen(event: event, payload: payload)
        case .copilot: return interpretCopilot(event: event, payload: payload)
        case .pi: return interpretPi(event: event, payload: payload)
        case .droid: return interpretDroid(event: event, payload: payload)
        }
    }

    // MARK: - Claude Code (Safe foreignHost without `timestamp` time bomb!)

    private static func isForeignHostRunningClaudeHook(_ payload: [String: Any], expectedEvent: String) -> Bool {
        if payload["cursor_version"] != nil { return true }
        // Grok Build reads Claude's settings too, and spells its fields its own way.
        if payload["hookEventName"] != nil && payload["hook_event_name"] == nil { return true }
        if payload["conversation_id"] != nil && payload["generation_id"] != nil { return true }
        if let hookName = payload["hook_event_name"] as? String, !hookName.isEmpty, hookName != expectedEvent {
            return true
        }
        // VS Code runs Claude's hooks for its own chats (`chat.useClaudeHooks`) and names its own store.
        if let path = payload["transcript_path"] as? String, path.contains("/workspaceStorage/") { return true }
        // NOTE: Intentionally does NOT reject standard `timestamp` fields (fixes v46 ticking time bomb).
        return false
    }

    private static func interpretClaude(event: String, payload: [String: Any]) -> ParsedHookAction {
        if isForeignHostRunningClaudeHook(payload, expectedEvent: event) {
            return .ignore(reason: "another host ran Claude's hook")
        }
        switch event {
        case "SessionStart":
            return .emit(kind: .start, message: str(payload, "session_title"))
        case "UserPromptSubmit":
            var meta = EventMeta()
            if let title = optStr(payload, "session_title") { meta.sessionName = title }
            return .emit(kind: .working, meta: meta, message: str(payload, "prompt"))
        case "PreToolUse":
            let rawTool = str(payload, "tool_name")
            let tool = formatMCPTool(rawTool)
            let input = payload["tool_input"] as? [String: Any] ?? [:]
            let target = extractToolTarget(tool: rawTool, input: input)
            return .emit(kind: .status, tool: tool, message: target)
        case "PostToolUse", "PostToolUseFailure":
            if bool(payload, "is_interrupt") {
                return .emit(kind: .stopped)
            }
            let rawTool = str(payload, "tool_name")
            let tool = formatMCPTool(rawTool)
            let input = payload["tool_input"] as? [String: Any] ?? [:]
            let response = payload["tool_response"] as? [String: Any] ?? [:]
            let target = extractToolTarget(tool: rawTool, input: input)
            var meta = EventMeta()
            meta.exitCodeKnown = true
            meta.durationMs = int64(payload, "duration_ms") ?? int64(payload, "durationMs")
            if event == "PostToolUseFailure" {
                meta.errorDetail = optStr(payload, "error")
                    ?? optStr(payload, "error_details")
                    ?? optStr(response, "stderr")
                    ?? optStr(response, "error")
                    ?? optStr(payload, "tool_response")
            }
            if rawTool == "TodoWrite", let todos = input["todos"] as? [[String: Any]] {
                meta.plan = extractPlan(from: todos, textKey: "content")
            } else if rawTool == "TaskCreate" || rawTool == "TaskUpdate" {
                meta.taskID = optStr(input, "taskId")
                    ?? optStr(input, "id")
                    ?? optStr(response, "taskId")
                    ?? optStr(response, "id")
                    ?? optStr(input, "subject")
                meta.taskStatus = optStr(input, "status") ?? (rawTool == "TaskCreate" ? "pending" : nil)
            }
            return .emit(kind: .tool, tool: tool, isError: event == "PostToolUseFailure", meta: meta, message: target)

        case "PermissionRequest":
            if str(payload, "permission_mode").lowercased() == "dontask" {
                return .ignore(reason: "no prompt can be shown (dontAsk)")
            }
            let rawTool = str(payload, "tool_name")
            let input = payload["tool_input"] as? [String: Any] ?? [:]
            if rawTool == "AskUserQuestion" {
                let q = firstQuestion(in: input) ?? str(payload, "message")
                return .emit(kind: .question, tool: rawTool, message: q)
            }
            if rawTool == "ExitPlanMode" {
                let planLine = TurnText.firstMeaningfulLine(str(input, "plan"), maxChars: 140)
                return .emit(kind: .permission, tool: rawTool, message: planLine.isEmpty ? "ExitPlanMode" : planLine)
            }
            let ask = describeToolAsk(tool: formatMCPTool(rawTool), input: input)
            return .emit(kind: .permission, tool: formatMCPTool(rawTool), message: ask)

        case "PermissionDenied":
            let tool = formatMCPTool(str(payload, "tool_name"))
            return .emit(kind: .status, message: tool.isEmpty ? "auto mode denied" : "auto mode denied \(tool)")

        case "Notification":
            let ntype = str(payload, "notification_type")
            let msg = str(payload, "message")
            switch ntype {
            case "permission_prompt":
                return .emit(kind: .permission, message: msg)
            case "elicitation_dialog", "elicitation_url_dialog":
                return .emit(kind: .question, message: msg)
            case "elicitation_complete", "elicitation_response":
                return .emit(kind: .done)
            case "idle_prompt":
                return .emit(kind: .idle)
            case "agent_needs_input":
                return .ignore(reason: "may belong to another session")
            default:
                return .ignore(reason: "unhandled notification \(ntype)")
            }

        case "SubagentStart":
            return .emit(kind: .start)
        case "SubagentStop":
            return .emit(kind: .turn)
        case "PostCompact":
            if str(payload, "trigger").lowercased() == "auto" {
                return .emit(kind: .status, message: "compacted")
            }
            return .ignore(reason: "manual compact")
        case "Stop":
            let bgTasks = payload["background_tasks"] as? [[String: Any]] ?? []
            let waking = bgTasks.contains { task in
                let t = (task["type"] as? String ?? "").lowercased()
                let status = (task["status"] as? String ?? "running").lowercased()
                return status == "running" && (t == "subagent" || t == "workflow" || t == "mcp" || t == "mcp_task")
            }
            if waking {
                return .emit(kind: .status, message: "background tasks running")
            }
            return .emit(kind: .turn, message: str(payload, "last_assistant_message"))
        case "Interrupt":
            // Stopped by a hook, a permission check or a service: nobody asked for it, and nobody may know.
            if str(payload, "source") == "system" {
                let reason = str(payload, "reason")
                return .emit(kind: .failed, isError: true, message: "Interrupted by the system" + (reason.isEmpty ? "" : " (\(reason))"))
            }
            return .emit(kind: .stopped)
        case "StopFailure":
            let err = optStr(payload, "last_assistant_message")
                ?? optStr(payload, "error_details")
                ?? str(payload, "error")
            return .emit(kind: .failed, isError: true, message: err)
        case "SessionEnd":
            var meta = EventMeta()
            meta.endReason = EndReason.parse(optStr(payload, "reason"))
            return .emit(kind: .end, meta: meta)
        default:
            return .ignore(reason: "uninstalled event \(event)")
        }
    }

    // MARK: - Codex

    private static func interpretCodex(event: String, payload: [String: Any]) -> ParsedHookAction {
        switch event {
        case "SessionStart":
            return .emit(kind: .start)
        case "UserPromptSubmit":
            return .emit(kind: .working, message: str(payload, "prompt"))
        case "PostToolUse":
            let rawTool = str(payload, "tool_name")
            let input = payload["tool_input"] as? [String: Any] ?? [:]
            var meta = EventMeta()
            meta.durationMs = int64(payload, "duration_ms") ?? int64(payload, "durationMs")
            if rawTool == "update_plan", let planItems = input["plan"] as? [[String: Any]] {
                meta.plan = extractPlan(from: planItems, textKey: "step")
            }
            // Never fabricate green "passed" when Codex omits exit_code!
            var isErr = bool(payload, "is_error")
            if let exitCode = int64(payload, "exit_code") ?? int64(payload, "exitCode") {
                meta.exitCodeKnown = true
                if exitCode != 0 {
                    isErr = true
                    meta.errorDetail = optStr(payload, "error") ?? "exit code \(exitCode)"
                }
            } else {
                meta.exitCodeKnown = isErr ? true : false
            }
            let target = extractToolTarget(tool: rawTool, input: input)
            return .emit(kind: .tool, tool: formatMCPTool(rawTool), isError: isErr, meta: meta, message: target)
        case "SubagentStart":
            return .emit(kind: .start)
        case "SubagentStop":
            return .emit(kind: .turn)
        case "PostCompact":
            return str(payload, "trigger").lowercased() == "auto"
                ? .emit(kind: .status, message: "compacted")
                : .ignore(reason: "manual compact")
        case "Interrupt":
            return .emit(kind: .stopped)
        case "Stop":
            return .emit(kind: .turn, message: str(payload, "last_assistant_message"))
        case "SessionEnd":
            var meta = EventMeta()
            meta.endReason = EndReason.parse(optStr(payload, "reason"))
            return .emit(kind: .end, meta: meta)
        default:
            return .ignore(reason: "uninstalled event \(event)")
        }
    }

    // MARK: - Cursor

    private static func interpretCursor(event: String, payload: [String: Any]) -> ParsedHookAction {
        switch event {
        case "sessionStart":
            return .emit(kind: .start)
        case "beforeSubmitPrompt":
            return .emit(kind: .working, message: str(payload, "prompt"))
        case "afterShellExecution":
            var meta = EventMeta()
            var isErr = false
            if let exitCode = int64(payload, "exit_code") ?? int64(payload, "exitCode") {
                meta.exitCodeKnown = true
                if exitCode != 0 {
                    isErr = true
                    meta.errorDetail = optStr(payload, "stderr") ?? "exit code \(exitCode)"
                }
            } else {
                meta.exitCodeKnown = false
            }
            return .emit(kind: .tool, tool: "Shell", isError: isErr, meta: meta, message: str(payload, "command"))
        case "afterFileEdit":
            return .emit(kind: .tool, tool: "Edit", message: str(payload, "file_path"))
        case "afterMCPExecution":
            return .emit(kind: .tool, tool: str(payload, "tool_name"), message: "")
        case "postToolUseFailure":
            if bool(payload, "is_interrupt") { return .emit(kind: .stopped) }
            let tool = str(payload, "tool_name")
            let input = payload["tool_input"] as? [String: Any] ?? [:]
            var meta = EventMeta()
            meta.exitCodeKnown = true
            meta.errorDetail = optStr(payload, "error") ?? optStr(payload, "error_message")
            meta.durationMs = int64(payload, "duration")
            return .emit(kind: .tool, tool: tool, isError: true, meta: meta, message: extractToolTarget(tool: tool, input: input))
        case "afterAgentResponse":
            return .emit(kind: .tool, tool: nil, message: str(payload, "text"))
        case "stop":
            switch str(payload, "status").lowercased() {
            case "aborted": return .emit(kind: .stopped)
            case "error": return .emit(kind: .failed, isError: true, message: str(payload, "error_message"))
            default: return .emit(kind: .turn)
            }
        case "sessionEnd":
            var meta = EventMeta()
            meta.endReason = EndReason.parse(optStr(payload, "reason"))
            return .emit(kind: .end, meta: meta)
        default:
            return .ignore(reason: "uninstalled event \(event)")
        }
    }

    // MARK: - OpenCode

    /// What the plugin (`JS/opencode.js`) sends, from OpenCode 1.x and 2.x.
    private static func interpretOpenCode(event: String, payload: [String: Any]) -> ParsedHookAction {
        func step() -> ParsedHookAction {
            let code = int64(payload, "exit_code")
            let failed = bool(payload, "is_error") || (code ?? 0) != 0
            var meta = EventMeta()
            meta.exitCodeKnown = failed || code != nil || !VerificationDetector.isShellTool(str(payload, "tool_name"))
            meta.errorDetail = optStr(payload, "error")
            meta.durationMs = int64(payload, "duration_ms")
            return .emit(kind: .tool, tool: str(payload, "tool_name"), isError: failed, meta: meta, message: str(payload, "target"))
        }
        switch event {
        case "session.created":
            return .emit(kind: .start, message: str(payload, "session_name"))
        case "session.updated", "session.renamed":
            if bool(payload, "archived") {
                var meta = EventMeta()
                meta.endReason = .archived
                return .emit(kind: .end, meta: meta)
            }
            return .emit(kind: .title, message: str(payload, "session_name"))
        case "session.deleted":
            return .emit(kind: .end)
        case "session.execution.started", "session.inbox.enqueued":
            return .emit(kind: .working, message: str(payload, "prompt"))
        case "message.part.updated":
            switch str(payload, "phase") {
            case "prompt": return .emit(kind: .working, message: str(payload, "prompt"))
            case "running": return .emit(kind: .status, tool: str(payload, "tool_name"), message: str(payload, "target"))
            case "done": return step()
            default: return .ignore(reason: "says nothing Pulse shows")
            }
        case "session.tool.called":
            return .emit(kind: .status, tool: str(payload, "tool_name"), message: str(payload, "target"))
        case "session.tool.success", "session.tool.failed":
            return step()
        case "todo.updated":
            var meta = EventMeta()
            if let todos = payload["todos"] as? [[String: Any]] {
                meta.plan = extractPlan(from: todos, textKey: "content")
            }
            return .emit(kind: .status, meta: meta, message: meta.plan?.activeStep ?? "")
        case "session.status":
            return ["busy", "retry"].contains(str(payload, "status"))
                ? .emit(kind: .status)
                : .ignore(reason: "says nothing Pulse shows")
        case "session.retry.scheduled":
            return .emit(kind: .status, message: "retrying")
        case "session.compacted", "session.compaction.ended":
            return .emit(kind: .status, message: "compacted")
        case "permission.asked":
            let patterns = (payload["patterns"] as? [String] ?? []).joined(separator: " ")
            let permission = str(payload, "permission")
            return .emit(
                kind: .permission, tool: optStr(payload, "tool_name"),
                message: optStr(payload, "title") ?? (patterns.isEmpty ? permission : "\(permission): \(patterns)")
            )
        case "question.asked", "form.created":
            return .emit(kind: .question, message: firstQuestion(in: payload) ?? "")
        case "permission.replied", "question.replied", "question.rejected", "form.replied", "form.cancelled":
            // Another ask of the same session is still open: it waits until the last one closes.
            return (int64(payload, "pending") ?? 0) > 0 ? .ignore(reason: "another ask is open") : .emit(kind: .done)
        case "session.idle", "session.execution.succeeded":
            return .emit(kind: .turn, message: str(payload, "last_assistant_message"))
        case "session.error", "session.execution.failed":
            let name = str(payload, "error_name")
            if name == "MessageAbortedError" { return .emit(kind: .stopped) }
            if name == "ContextOverflowError" { return .emit(kind: .status, message: "compacting") }
            return .emit(kind: .failed, isError: true, message: optStr(payload, "error") ?? name)
        case "session.execution.interrupted":
            let reason = str(payload, "reason").lowercased()
            if reason == "user" { return .emit(kind: .stopped) }
            if reason == "inactivity" { return .emit(kind: .failed, isError: true, message: "inactivity timeout") }
            return .ignore(reason: "interrupted (\(reason))")
        default:
            return .ignore(reason: "uninstalled event \(event)")
        }
    }

    // MARK: - Qwen Code (Fixes v46 dontAsk & ask_user bugs!)

    private static func interpretQwen(event: String, payload: [String: Any]) -> ParsedHookAction {
        switch event {
        case "SessionStart":
            return .emit(kind: .start)
        case "UserPromptSubmit":
            return .emit(kind: .working, message: str(payload, "prompt"))
        case "PostToolUse", "PostToolUseFailure":
            if bool(payload, "is_interrupt") { return .emit(kind: .stopped) }
            let rawTool = str(payload, "tool_name")
            let input = payload["tool_input"] as? [String: Any] ?? [:]
            var meta = EventMeta()
            meta.exitCodeKnown = true
            meta.durationMs = int64(payload, "duration_ms")
            if event == "PostToolUseFailure" { meta.errorDetail = optStr(payload, "error") }
            return .emit(
                kind: .tool,
                tool: formatMCPTool(rawTool),
                isError: event == "PostToolUseFailure",
                meta: meta,
                message: extractToolTarget(tool: rawTool, input: input)
            )
        case "PermissionRequest":
            if str(payload, "permission_mode").lowercased() == "dontask" {
                return .ignore(reason: "no prompt can be shown (dontAsk)")
            }
            let rawTool = str(payload, "tool_name")
            let input = payload["tool_input"] as? [String: Any] ?? [:]
            if rawTool.lowercased().hasPrefix("ask_user") {
                let q = firstQuestion(in: input) ?? optStr(input, "question") ?? str(payload, "message")
                return .emit(kind: .question, tool: rawTool, message: q)
            }
            return .emit(kind: .permission, tool: formatMCPTool(rawTool), message: describeToolAsk(tool: formatMCPTool(rawTool), input: input))
        case "PermissionDenied":
            return .emit(kind: .status, message: "auto mode denied")
        case "Notification":
            let ntype = str(payload, "notification_type")
            if ntype == "permission_prompt" { return .emit(kind: .permission, message: str(payload, "message")) }
            // Done, it says `Stop` first. Idle with no such word is a turn broken off (Esc): it has no event for that.
            if ntype == "idle_prompt" { return .emit(kind: .stopped) }
            return .ignore(reason: "unhandled notification \(ntype)")
        case "SubagentStart":
            return .emit(kind: .start)
        case "SubagentStop":
            return .emit(kind: .turn)
        case "PostCompact":
            return str(payload, "trigger").lowercased() == "auto"
                ? .emit(kind: .status, message: "compacted")
                : .ignore(reason: "manual compact")
        case "Stop":
            return .emit(kind: .turn, message: str(payload, "last_assistant_message"))
        case "StopFailure":
            return .emit(kind: .failed, isError: true, message: optStr(payload, "error_details") ?? str(payload, "error"))
        case "SessionEnd":
            var meta = EventMeta()
            meta.endReason = EndReason.parse(optStr(payload, "reason"))
            return .emit(kind: .end, meta: meta)
        default:
            return .ignore(reason: "uninstalled event \(event)")
        }
    }

    // MARK: - Copilot CLI

    private static func interpretCopilot(event: String, payload: [String: Any]) -> ParsedHookAction {
        switch event {
        case "sessionStart":
            return .emit(kind: .start, message: str(payload, "initialPrompt"))
        case "userPromptSubmitted":
            return .emit(kind: .working, message: str(payload, "prompt"))
        case "subagentStart":
            // Its payload names no subagent: never a start, which would clear the session's own wait.
            return .emit(kind: .status)
        case "postToolUse", "postToolUseFailure":
            let tool = str(payload, "toolName")
            // An object, as 1.0.129 sends it; its documentation says a string of JSON.
            let args = payload["toolArgs"] as? [String: Any]
                ?? (payload["toolArgs"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
            var failed = event == "postToolUseFailure"
            var meta = EventMeta()
            if failed {
                meta.errorDetail = optStr(payload, "error")
            } else if VerificationDetector.isShellTool(tool) {
                // A command that failed is a success here too: how it ended is the last line of what it printed.
                let printed = (payload["toolResult"] as? [String: Any])?["textResultForLlm"] as? String ?? ""
                if let end = printed.range(of: #"<shellId: \S+ completed with exit code \d+>\s*$"#, options: .regularExpression),
                   let code = Int(printed[end].drop { $0 != "c" }.filter(\.isNumber))
                {
                    meta.exitCodeKnown = true
                    failed = code != 0
                    if failed { meta.errorDetail = "Exit code \(code)\n\(printed[..<end.lowerBound].suffix(500))" }
                } else {
                    meta.exitCodeKnown = false
                }
            }
            if meta.exitCodeKnown == nil { meta.exitCodeKnown = true }
            return .emit(kind: .tool, tool: tool, isError: failed, meta: meta, message: extractToolTarget(tool: tool, input: args))
        case "notification":
            let kind = str(payload, "type").isEmpty ? str(payload, "notification_type") : str(payload, "type")
            if kind == "permission_prompt" { return .emit(kind: .permission, message: str(payload, "message")) }
            if kind == "elicitation_dialog" { return .emit(kind: .question, message: str(payload, "message")) }
            return .ignore(reason: "unhandled notification \(kind)")
        case "errorOccurred":
            let errObj = payload["error"] as? [String: Any]
            let msg = (errObj?["message"] as? String) ?? str(payload, "message")
            if let recoverable = payload["recoverable"] as? Bool, recoverable {
                return .emit(kind: .status, message: "recoverable error")
            }
            return .emit(kind: .failed, isError: true, message: msg)
        case "preCompact":
            return str(payload, "trigger").lowercased() == "auto"
                ? .emit(kind: .status, message: "compacting")
                : .ignore(reason: "manual compact")
        case "agentStop":
            return .emit(kind: .turn, message: str(payload, "last_assistant_message"))
        case "sessionEnd":
            var meta = EventMeta()
            meta.endReason = EndReason.parse(optStr(payload, "reason"))
            return .emit(kind: .end, meta: meta)
        default:
            return .ignore(reason: "uninstalled event \(event)")
        }
    }

    // MARK: - Pi

    /// What the extension (`JS/pi.js`) sends.
    private static func interpretPi(event: String, payload: [String: Any]) -> ParsedHookAction {
        func target() -> String {
            extractToolTarget(tool: str(payload, "tool_name"), input: payload["tool_input"] as? [String: Any] ?? [:])
        }
        switch event {
        case "session_start":
            return .emit(kind: .start, message: str(payload, "session_name"))
        case "session_info_changed":
            return .emit(kind: .title, message: str(payload, "session_name"))
        case "agent_start":
            return .emit(kind: .working)
        case "message_start":
            return .emit(kind: .working, message: str(payload, "prompt"))
        case "tool_execution_start":
            return .emit(kind: .status, tool: str(payload, "tool_name"), message: target())
        case "tool_execution_end":
            var meta = EventMeta()
            meta.exitCodeKnown = true
            meta.durationMs = int64(payload, "duration_ms")
            return .emit(kind: .tool, tool: str(payload, "tool_name"), isError: bool(payload, "is_error"), meta: meta, message: target())
        case "ui_prompt_start":
            // As Pi's own reporter says it: a confirm is an approval; a select, input or editor is a question.
            let kind = str(payload, "kind").lowercased()
            if kind == "custom" { return .ignore(reason: "a view that does not block") }
            return .emit(kind: kind == "confirm" ? .permission : .question, message: str(payload, "title"))
        case "ui_prompt_end":
            if str(payload, "kind").lowercased() == "custom" { return .ignore(reason: "a view that does not block") }
            return .emit(kind: .done)
        case "agent_settled":
            if bool(payload, "aborted") { return .emit(kind: .stopped) }
            if let err = optStr(payload, "error") { return .emit(kind: .failed, isError: true, message: err) }
            return .emit(kind: .turn, message: str(payload, "last_assistant_message"))
        case "session_shutdown":
            var meta = EventMeta()
            meta.endReason = EndReason.parse(optStr(payload, "reason"))
            return .emit(kind: .end, meta: meta)
        default:
            return .ignore(reason: "uninstalled event \(event)")
        }
    }

    // MARK: - Factory Droid

    private static func interpretDroid(event: String, payload: [String: Any]) -> ParsedHookAction {
        var meta = EventMeta()
        if let caller = optStr(payload, "calling_session_id") {
            meta.callerSessionID = caller
        }
        switch event {
        case "SessionStart":
            return .emit(kind: .start, meta: meta)
        case "UserPromptSubmit":
            return .emit(kind: .working, meta: meta, message: str(payload, "prompt"))
        case "PostToolUse":
            let rawTool = str(payload, "tool_name")
            let tool: String
            if let range = rawTool.range(of: "___") {
                tool = "\(rawTool[..<range.lowerBound]) · \(rawTool[range.upperBound...])"
            } else {
                tool = formatMCPTool(rawTool)
            }
            var isErr = bool(payload, "is_error")
            if let exitCode = int64(payload, "exit_code") ?? int64(payload, "exitCode") {
                meta.exitCodeKnown = true
                if exitCode != 0 { isErr = true }
            } else {
                meta.exitCodeKnown = isErr ? true : false
            }
            let input = payload["tool_input"] as? [String: Any] ?? [:]
            return .emit(kind: .tool, tool: tool, isError: isErr, meta: meta, message: extractToolTarget(tool: rawTool, input: input))
        case "Notification":
            let ntype = str(payload, "notification_type")
            if ntype == "permission_prompt" { return .emit(kind: .permission, meta: meta, message: str(payload, "message")) }
            if ntype == "elicitation_dialog" { return .emit(kind: .question, meta: meta, message: str(payload, "message")) }
            if ntype == "idle_prompt" { return .emit(kind: .idle, meta: meta) }
            return .ignore(reason: "unhandled notification \(ntype)")
        case "Stop", "SubagentStop":
            return .emit(kind: .turn, meta: meta, message: str(payload, "last_assistant_message"))
        case "SessionEnd":
            meta.endReason = EndReason.parse(optStr(payload, "reason"))
            return .emit(kind: .end, meta: meta)
        default:
            return .ignore(reason: "uninstalled event \(event)")
        }
    }

    // MARK: - Shared Field Extractors

    private static func str(_ dict: [String: Any], _ key: String) -> String {
        (dict[key] as? String) ?? ""
    }

    private static func optStr(_ dict: [String: Any], _ key: String) -> String? {
        guard let v = dict[key] as? String else { return nil }
        let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func bool(_ dict: [String: Any], _ key: String) -> Bool {
        (dict[key] as? Bool) ?? false
    }

    private static func int64(_ dict: [String: Any], _ key: String) -> Int64? {
        if let n = dict[key] as? NSNumber { return n.int64Value }
        if let i = dict[key] as? Int64 { return i }
        if let i = dict[key] as? Int { return Int64(i) }
        return nil
    }

    private static func formatMCPTool(_ raw: String) -> String {
        guard raw.hasPrefix("mcp__") else { return raw }
        let rest = raw.dropFirst("mcp__".count)
        guard let sep = rest.range(of: "__") else { return raw }
        let server = String(rest[..<sep.lowerBound])
        let tool = String(rest[sep.upperBound...])
        return "\(server) · \(tool)"
    }

    private static func extractToolTarget(tool: String, input: [String: Any]) -> String {
        let lower = tool.lowercased()
        if lower == "apply_patch" {
            let patch = optStr(input, "patch") ?? optStr(input, "command") ?? optStr(input, "input") ?? ""
            let files = parseApplyPatchFiles(patch)
            if !files.isEmpty {
                return files.prefix(3).joined(separator: ", ") + (files.count > 3 ? " (+\(files.count - 3))" : "")
            }
        }
        if lower == "agent" || lower == "task" {
            return optStr(input, "description") ?? optStr(input, "subagent_type") ?? ""
        }
        if lower == "skill" {
            return optStr(input, "skill") ?? optStr(input, "name") ?? ""
        }
        if lower == "taskcreate" || lower == "taskupdate" {
            return optStr(input, "subject") ?? ""
        }
        for key in ["command", "cmd", "file_path", "path", "url", "pattern", "query"] {
            if let v = optStr(input, key) { return v }
        }
        return ""
    }

    private static func parseApplyPatchFiles(_ raw: String) -> [String] {
        var files: [String] = []
        let prefixes = ["*** Update File: ", "*** Add File: ", "*** Delete File: "]
        for line in raw.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            for p in prefixes {
                if trimmed.hasPrefix(p) {
                    let path = String(trimmed.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
                    if !path.isEmpty { files.append(URL(fileURLWithPath: path).lastPathComponent) }
                }
            }
        }
        return files
    }

    private static func describeToolAsk(tool: String, input: [String: Any]) -> String {
        let target = extractToolTarget(tool: tool, input: input)
        if target.isEmpty { return tool }
        return "\(tool): \(ContentSanitizer.flatten(target, maxChars: 140))"
    }

    private static func firstQuestion(in input: [String: Any]) -> String? {
        if let list = input["questions"] as? [[String: Any]], let first = list.first {
            return optStr(first, "question") ?? optStr(first, "header")
        }
        return optStr(input, "question")
    }

    private static func extractPlan(from items: [[String: Any]], textKey: String) -> PlanProgress? {
        guard !items.isEmpty else { return nil }
        var done = 0
        var active: String?
        for item in items {
            let status = (item["status"] as? String ?? "").lowercased()
            if status == "completed" || status == "done" {
                done += 1
            } else if active == nil && (status == "in_progress" || status == "active") {
                active = optStr(item, textKey)
            }
        }
        return PlanProgress(done: done, total: items.count, activeStep: active)
    }
}
