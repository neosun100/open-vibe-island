import Foundation
import Testing
@testable import OpenIslandCore

/// Regression coverage for `ClaudeTranscriptDiscovery`.
///
/// The core bug fixed earlier: a plain `ISO8601DateFormatter` returns `nil`
/// for the fractional-second form Claude actually writes
/// (`2026-06-01T08:09:01.706Z`), which silently defeated transcript-derived
/// `updatedAt` and fell back to the file mtime. These tests pin both the
/// `parseTimestamp` helper and the end-to-end `updatedAt` derivation.
struct ClaudeTranscriptDiscoveryTests {
    // MARK: - parseTimestamp helper

    @Test
    func parseTimestampHandlesFractionalSeconds() throws {
        let parsed = try #require(
            ClaudeTranscriptDiscovery.parseTimestamp("2026-06-01T08:09:01.706Z")
        )

        // Reconstruct the expected instant independently of the parser under
        // test using a freshly-configured fractional formatter.
        let reference = ISO8601DateFormatter()
        reference.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expected = try #require(reference.date(from: "2026-06-01T08:09:01.706Z"))

        #expect(abs(parsed.timeIntervalSince(expected)) < 0.001)
    }

    @Test
    func parseTimestampHandlesNonFractionalSeconds() throws {
        let parsed = try #require(
            ClaudeTranscriptDiscovery.parseTimestamp("2026-06-01T08:09:01Z")
        )

        let reference = ISO8601DateFormatter()
        reference.formatOptions = [.withInternetDateTime]
        let expected = try #require(reference.date(from: "2026-06-01T08:09:01Z"))

        #expect(parsed == expected)
    }

    @Test
    func parseTimestampRejectsGarbage() {
        #expect(ClaudeTranscriptDiscovery.parseTimestamp("not-a-date") == nil)
        #expect(ClaudeTranscriptDiscovery.parseTimestamp("") == nil)
        #expect(ClaudeTranscriptDiscovery.parseTimestamp("2026-13-99") == nil)
    }

    // MARK: - End-to-end discovery

    @Test
    func discoveryUsesParsedFractionalTimestampNotFileMtime() throws {
        let fixture = try TempTranscript()
        defer { fixture.cleanup() }

        // A transcript whose latest message carries a fractional-second
        // timestamp far in the past relative to the file mtime.
        let transcriptTimestamp = "2026-06-01T08:09:01.706Z"
        let lines = [
            #"{"type":"summary","sessionId":"sess-frac","cwd":"/tmp/project-frac","timestamp":"2026-06-01T08:00:00.000Z","message":{"role":"user","content":"hello"}}"#,
            #"{"type":"summary","sessionId":"sess-frac","cwd":"/tmp/project-frac","timestamp":"\#(transcriptTimestamp)","summary":"final wrap up"}"#,
        ]
        let url = try fixture.write(name: "sess-frac.jsonl", lines: lines)

        // Force the file mtime to a wildly different, distinctly later value so
        // a regression (falling back to mtime) is unambiguous.
        let mtime = Date(timeIntervalSince1970: 5_000_000_000)
        try fixture.setModificationDate(mtime, for: url)

        let discovery = ClaudeTranscriptDiscovery(
            rootURL: fixture.root,
            fileManager: fixture.fileManager,
            maxAge: .greatestFiniteMagnitude,
            maxFiles: 40
        )

        // `now` is anchored after the mtime so the candidate survives the
        // cutoff filter regardless of the fixture's fabricated future mtime.
        let sessions = discovery.discoverRecentSessions(now: Date(timeIntervalSince1970: 6_000_000_000))
        let session = try #require(sessions.first { $0.id == "sess-frac" })

        let expected = try #require(ClaudeTranscriptDiscovery.parseTimestamp(transcriptTimestamp))
        #expect(abs(session.updatedAt.timeIntervalSince(expected)) < 0.001)
        // The bug would have set updatedAt to the file mtime.
        #expect(session.updatedAt != mtime)
    }

    @Test
    func discoverySkipsTranscriptWithNoCwd() throws {
        let fixture = try TempTranscript()
        defer { fixture.cleanup() }

        // No `cwd` key anywhere — `parseSession` returns nil and the session
        // is dropped from discovery results.
        let lines = [
            #"{"type":"summary","sessionId":"sess-nocwd","timestamp":"2026-06-01T08:09:01.706Z","summary":"no cwd here"}"#,
        ]
        let url = try fixture.write(name: "sess-nocwd.jsonl", lines: lines)
        try fixture.setModificationDate(Date(timeIntervalSince1970: 6_000_000_000), for: url)

        let discovery = ClaudeTranscriptDiscovery(
            rootURL: fixture.root,
            fileManager: fixture.fileManager,
            maxAge: .greatestFiniteMagnitude,
            maxFiles: 40
        )

        let sessions = discovery.discoverRecentSessions(now: Date(timeIntervalSince1970: 6_000_000_001))
        #expect(!sessions.contains { $0.id == "sess-nocwd" })
    }
}

// MARK: - Fixture helper

private struct TempTranscript {
    let fileManager: FileManager
    let root: URL

    init() throws {
        fileManager = FileManager.default
        root = fileManager.temporaryDirectory
            .appendingPathComponent("oi-transcript-tests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @discardableResult
    func write(name: String, lines: [String]) throws -> URL {
        let url = root.appendingPathComponent(name)
        let contents = lines.joined(separator: "\n") + "\n"
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func setModificationDate(_ date: Date, for url: URL) throws {
        try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    func cleanup() {
        try? fileManager.removeItem(at: root)
    }
}
