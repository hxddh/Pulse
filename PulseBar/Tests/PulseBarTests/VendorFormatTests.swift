import Foundation
import Testing
@testable import PulseKit

/// Each agent's hook payloads, rebuilt from the vendor's own source (docs/vendor-formats.json), read by the
/// code `pulse-hook` runs.
@Suite("Vendor formats")
struct VendorFormatTests {
    private struct Expected: Decodable {
        var expected: [String: String]
        var fields: [String: [String: String]]
    }

    private static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/hooks")

    private static func expectations() throws -> Expected {
        try JSONDecoder().decode(Expected.self, from: Data(contentsOf: folder.appendingPathComponent("expected.json")))
    }

    private static func read(_ name: String) throws -> PulseEvent {
        let parts = name.split(separator: "/")
        let agent = try #require(AgentID(rawValue: String(parts[0])))
        return HookReceiver.buildEvent(
            agent: agent,
            eventName: String(parts[1].split(separator: "@")[0]),
            stdin: try String(contentsOf: folder.appendingPathComponent(name + ".json"), encoding: .utf8),
            nowMs: 1_800_000_000_000, overridePID: 0, overrideLanding: LandingHandle()
        )
    }

    @Test func everyPayloadIsReadAsItsSourceSaysIt() throws {
        let want = try Self.expectations()
        for name in want.expected.keys.sorted() {
            let event = try Self.read(name)
            #expect(event.kind.rawValue == want.expected[name], "\(name): \(event.message)")
            for (field, value) in (want.fields[name] ?? [:]).sorted(by: { $0.key < $1.key }) {
                #expect(Self.field(field, of: event) == value, "\(name) \(field): \(Self.field(field, of: event) ?? "nil")")
            }
        }
    }

    /// Every event Pulse installs has a payload here, and every payload has an expectation.
    @Test func everyInstalledEventHasAPayload() throws {
        let want = try Self.expectations()
        for agent in AgentID.allCases {
            for event in AgentRegistry.contract(for: agent).events {
                #expect(want.expected["\(agent.rawValue)/\(event.name)"] != nil, "\(agent.rawValue)/\(event.name)")
            }
            let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.appendingPathComponent(agent.rawValue).path)
            for file in files where file.hasSuffix(".json") {
                #expect(want.expected["\(agent.rawValue)/\(file.dropLast(5))"] != nil, "\(file)")
            }
        }
    }

    @Test func anUnknownEventIsNeverAWait() {
        for agent in AgentID.allCases {
            for event in ["agentStop", "beforeShellExecution", "tool.execute.before", ""] {
                let kind = HookReceiver.buildEvent(
                    agent: agent, eventName: event, stdin: "{}", nowMs: 1, overridePID: 0, overrideLanding: LandingHandle()
                ).kind
                #expect(![.permission, .question].contains(kind), "\(agent.rawValue) \(event)")
            }
        }
    }

    private static func field(_ name: String, of event: PulseEvent) -> String? {
        switch name {
        case "tool": event.tool
        case "err": event.isError ? "1" : ""
        case "sub": event.subagentID ?? ""
        case "message": event.message
        case "took": event.meta.durationMs.map(String.init)
        case "plan": event.meta.plan.map { "\($0.done)/\($0.total)" }
        case "planNow": event.meta.plan?.activeStep
        case "name": event.meta.sessionName
        case "why": event.meta.endReason?.rawValue
        case "error": event.meta.errorDetail
        default: nil
        }
    }
}
