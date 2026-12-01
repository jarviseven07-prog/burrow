import XCTest
import CodeIslandCore
@testable import CodeIsland

@MainActor
final class DesktopCompletionTests: XCTestCase {
    private func session(_ source: String, bundle: String? = nil) -> SessionSnapshot {
        var s = SessionSnapshot()
        s.source = source
        s.termBundleId = bundle
        return s
    }

    func testOnlyTheFourDesktopConversationsRunAndEachVisitIsScopedToOneCompletion() throws {
        let app = AppState()
        app.claudeOwnsConversation = { $0 == "local_alpha" && $1 == "native" }
        let ag = UUID().uuidString.lowercased()
        var claude = session("claude")
        claude.claudeDesktopSessionId = "local_alpha"
        app.sessions["native"] = claude
        app.sessions["inherited-cli"] = claude
        app.sessions["codexapp:one"] = session("codex", bundle: "com.openai.codex")
        app.sessions["hermes:two"] = session("hermes", bundle: "com.nousresearch.hermes-bundled")
        app.sessions[ag] = session("google-antigravity", bundle: "com.google.antigravity")
        for source in ["claude", "codex", "hermes", "google-antigravity"] {
            app.sessions[source + ":cli"] = session(source, bundle: "com.apple.Terminal")
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data(#"{"type":"session_meta","payload":{"originator":"agent-bridge","source":"vscode"}}"#.utf8).write(to: tmp)
        var bridge = session("codex", bundle: "com.openai.codex")
        bridge.transcriptPath = tmp.path
        app.sessions["codexapp:bridge"] = bridge
        let end = Date()
        for key in app.sessions.keys { app.recordCompletionNotice(key, turnID: "turn", at: end) }
        XCTAssertEqual(Set(app.completionNotices.keys), ["native", "codexapp:one", "hermes:two", ag])
        app.removeSession("native")
        app.acknowledgeDesktopConversation(.claude("local_other"), at: end)
        app.acknowledgeDesktopConversation(.claude("local_alpha"), at: end.addingTimeInterval(-1))
        XCTAssertNotNil(app.completionNotices["native"])
        app.acknowledgeDesktopConversation(.claude("local_alpha"), at: end)
        XCTAssertEqual(Set(app.completionNotices.keys), ["codexapp:one", "hermes:two", ag])
    }

    func testClaudeFocusCursorIgnoresAnEarlierVisitAndSurvivesQuickReturnToVideo() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: f) }
        func line(_ id: String) -> String { "2026-11-19 12:00:00 [info] [CCD] LocalSessions.setFocusedSession: sessionId=" + id + "\n" }
        try Data((line("local_a") + line("null")).utf8).write(to: f)
        let cursor = ClaudeDesktopFocus.Cursor(file: f)
        let later = Date.distantFuture
        XCTAssertFalse(ClaudeDesktopFocus(file: f).saw("local_a", since: later, cursor: cursor, frontmost: false))
        let h = try FileHandle(forWritingTo: f)
        try h.seekToEnd()
        try h.write(contentsOf: Data((line("local_b") + line("null")).utf8))
        try h.close()
        let seen = ClaudeDesktopFocus(file: f)
        XCTAssertTrue(seen.saw("local_b", since: later, cursor: cursor, frontmost: false))
        XCTAssertFalse(seen.saw("local_a", since: later, cursor: cursor, frontmost: false))
        // In Claude Desktop, every Claude conversation counts as seen.
        XCTAssertTrue(seen.saw("local_a", since: later, cursor: cursor, frontmost: true))
    }

    func testAntigravityViewTimestampAndExplicitUnreadFlag() throws {
        let id = UUID().uuidString.lowercased()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent(".gemini/antigravity/annotations")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let f = root.appendingPathComponent(id + ".pbtxt")
        let txt = "last_user_view_time:{seconds:123 nanos:250000000}"
        try Data(txt.utf8).write(to: f)
        XCTAssertEqual(DesktopConversation.antigravity(id).lastViewed(home: home), Date(timeIntervalSince1970: 123.25))
        try Data((txt + "\nmarked_as_unread:true").utf8).write(to: f)
        XCTAssertNil(DesktopConversation.antigravity(id).lastViewed(home: home))
    }

    func testCLIStopCannotReuseACachedDesktopHost() throws {
        let app = AppState()
        let key = "hermes:resumed"
        app.sessions[key] = session("hermes", bundle: "com.nousresearch.hermes-bundled")
        let data = try JSONSerialization.data(withJSONObject: ["hook_event_name":"Stop", "_source":"hermes",
            "session_id":key, "_burrow_desktop":false])
        app.handleEvent(try XCTUnwrap(HookEvent(from: data)))
        XCTAssertTrue(app.completionNotices.isEmpty)
    }

    func testCLITurnInADesktopRolloutIsIgnoredInBothDeliveryOrders() throws {
        for hookFirst in [true, false] {
            let app = AppState()
            let id = "codexapp:resumed"
            app.sessions[id] = session("codex", bundle: "com.openai.codex")
            let raw = try JSONSerialization.data(withJSONObject: ["_source":"codex", "hook_event_name":"Stop",
                "session_id":"resumed", "turn_id":"cli-turn", "_burrow_desktop":false])
            let event = try XCTUnwrap(HookEvent(from: raw))
            if hookFirst { app.handleEvent(event) }
            app.recordCompletionNotice(id, turnID: "cli-turn")
            if !hookFirst { app.handleEvent(event) }
            XCTAssertTrue(app.completionNotices.isEmpty)
            app.recordCompletionNotice(id, turnID: "personal-turn", at: Date().addingTimeInterval(1))
            XCTAssertEqual(app.completionPets, [.codex])
        }
    }

    func testEarlyHermesVisitAcknowledgesOnlyTheTurnItCovers() throws {
        let app = AppState()
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        let key = "hermes:one"
        app.sessions[key] = session("hermes", bundle: "com.nousresearch.hermes-bundled")
        let bytes = try JSONSerialization.data(withJSONObject: ["hook_event_name":"BurrowConversationViewed",
            "_source":"hermes", "session_id":key, "_viewed_at":end.timeIntervalSince1970 * 1000])
        app.handleEvent(try XCTUnwrap(HookEvent(from: bytes)))
        app.recordCompletionNotice(key, at: end.addingTimeInterval(-1))
        XCTAssertTrue(app.completionNotices.isEmpty)
        app.recordCompletionNotice(key, at: end.addingTimeInterval(1))
        XCTAssertNotNil(app.completionNotices[key])
    }
}
