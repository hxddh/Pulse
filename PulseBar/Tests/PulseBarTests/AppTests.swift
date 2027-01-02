import Foundation
@testable import PulseApp
import PulseKit
import Testing

@Suite("What the app says and where it goes")
struct AppTests {
    @Test("A window is the folder's only when its title has the folder as a word", arguments: [
        ("main.swift — api — cursor", "api", true),
        ("~/code/api — zsh", "api", true),
        ("index.ts - pulse [ssh: build]", "pulse", true),
        ("my app — zed", "my app", true),
        ("rapid-api-docs — cursor", "api", false),
        ("api.v2 — cursor", "api", false),
        ("", "api", false),
    ])
    func windowTitles(title: String, folder: String, names: Bool) {
        #expect(TerminalFocus.title(title, names: folder) == names)
    }

    @Test("A window on a folder above is not surely the project's")
    func windowDocuments() {
        #expect(TerminalFocus.score(document: "/u/me/api", folder: "/u/me/api") == 100)
        #expect(TerminalFocus.score(document: "/u/me/api/", folder: "/u/me/api") == 100)
        #expect(TerminalFocus.score(document: "/u/me/api/src/a.ts", folder: "/u/me/api") == 95)
        #expect(TerminalFocus.score(document: "/u/me", folder: "/u/me/api") == 10)
        #expect(TerminalFocus.score(document: "/", folder: "/u/me/api") == 0)
        #expect(TerminalFocus.score(document: "/u/me/api-docs", folder: "/u/me/api") == 0)
    }

    @Test("A row says the conclusion in plain text, and never its title twice")
    func headlines() {
        var session = SessionRecord(
            key: SessionKey(agent: .claude, scope: .session, identifier: "s"), agent: .claude, sessionID: "s",
            explicitName: "Repair the login page"
        )
        session.lastWords = "**Fixed** the `login` page.\n\nMore below."
        #expect(headline(of: session) == "Fixed the login page.")
        session.lastWords = "Repair the login page"
        #expect(headline(of: session) == nil)
    }
}
