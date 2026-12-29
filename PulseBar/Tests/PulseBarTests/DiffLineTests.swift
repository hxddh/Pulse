import Foundation
@testable import PulseKit
import Testing

@Suite("Changes as a person reads them")
struct DiffLineTests {
    private func kinds(_ patch: String) -> [DiffLine.Kind] { DiffLine.lines(of: patch).map(\.kind) }

    @Test("Git's own lines become a file name and a place in it")
    func readable() {
        let lines = DiffLine.lines(of: """
            diff --git a/Sources/Cart.swift b/Sources/Cart.swift
            index 6e0d609..1e7bc29 100644
            --- a/Sources/Cart.swift
            +++ b/Sources/Cart.swift
            @@ -2,3 +2,3 @@ struct Cart {
                 func total() {
            -        old
            +        new
                 }

            """)
        #expect(lines.map(\.kind) == [.file, .hunk, .context, .removed, .added, .context])
        #expect(lines.map(\.number) == [nil, nil, 2, 3, 3, 4])
        #expect(lines[0].text == "Sources/Cart.swift")
        #expect(lines[1].text == "struct Cart {")
        #expect(!lines.contains { $0.text.contains("diff --git") || $0.text.contains("index ") || $0.text.contains("@@") })
    }

    @Test("Code that looks like Git's own lines stays code")
    func lookalikes() {
        let patch = "diff --git a/q.sql b/q.sql\n--- a/q.sql\n+++ b/q.sql\n@@ -1,2 +1,2 @@\n--- drop it\n-diff --git\n+++ add it\n+@@ here @@\n"
        #expect(kinds(patch) == [.file, .hunk, .removed, .removed, .added, .added])
    }

    @Test("A Windows file is read line by line, without its carriage returns")
    func windows() {
        let lines = DiffLine.lines(of: "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n one\r\n-two\r\n+2\r\n")
        #expect(lines.map(\.text) == ["a.txt", "", " one", "-two", "+2"])
    }

    @Test("Names with spaces, quotes and tabs, and a deleted file, keep their name")
    func names() {
        #expect(DiffLine.lines(of: "diff --git a/my b/file.txt b/my b/file.txt\nold mode 100644\nnew mode 100755\n").map(\.text) == ["my b/file.txt", ""])
        #expect(DiffLine.lines(of: #"diff --git "a/a\tb\"\303\251" "b/a\tb\"\303\251""#).first?.text == "a\tb\"é")
        #expect(DiffLine.lines(of: "diff --git a/gone b/gone\ndeleted file mode 100644\n--- a/gone\n+++ /dev/null\n@@ -1 +0,0 @@\n-x\n").first?.text == "gone")
    }

    @Test("A file with no text to show says so, and a missing last newline is no line of code")
    func withoutText() {
        #expect(kinds("diff --git a/i.png b/i.png\nindex 1..2\nBinary files a/i.png and b/i.png differ\ndiff --git a/s b/s\nold mode 1\nnew mode 2") == [.file, .noText, .file, .noText])
        #expect(kinds("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+a\n") == [.file, .hunk, .removed, .noNewline, .added])
        #expect(DiffLine.lines(of: "").isEmpty)
    }
}
