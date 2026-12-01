import XCTest
import SQLite3
import CodeIslandCore
@testable import CodeIsland

@MainActor
final class CodexCompletionNoticeTests: XCTestCase {
    private let id = "codexapp:fixture"

    private func session(_ path: String? = nil) -> SessionSnapshot {
        var s = SessionSnapshot()
        s.source = "codex"
        s.termBundleId = "com.openai.codex"
        s.transcriptPath = path
        s.status = .processing
        return s
    }

    private func row(_ type: String, _ turn: String, at date: Date) throws -> Data {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var data = try JSONSerialization.data(withJSONObject: [
            "type": "event_msg", "timestamp": format.string(from: date),
            "payload": ["type": type, "turn_id": turn]
        ])
        data.append(0x0A)
        return data
    }

    private func apply(_ data: Data, to app: AppState, replay: Bool = false) {
        let delta = JSONLTailer.scanLines(data).delta
        app.applyTranscriptDelta(ConversationTailDelta(sessionId: id, lastUserPrompt: nil,
            lastAssistantMessage: nil, turnStatus: delta.turnStatus, codexTurns: delta.codexTurns,
            replaysWholeFile: replay))
    }

    private func readDen(_ app: AppState) {
        app.isIslandOnScreen = true
        app.surface = .sessionList
        app.surface = .collapsed
    }

    func testLiveDesktopRolloutStartsBluePetWithoutAStopHook() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        let app = AppState()
        defer {
            app.detachTranscriptTailer(sessionId: id)
            try? FileManager.default.removeItem(at: file)
        }
        let old = Date(timeIntervalSince1970: 1000)
        try row("task_complete", "old", at: old).write(to: file)
        app.sessions[id] = session(file.path)
        app.attachTranscriptTailerIfNeeded(sessionId: id)
        XCTAssertTrue(app.completionNotices.isEmpty)

        let now = Date().addingTimeInterval(0.01)
        let fileHandle = try FileHandle(forWritingTo: file)
        try fileHandle.seekToEnd()
        try fileHandle.write(contentsOf: row("task_started", "new", at: now)
            + row("task_complete", "new", at: now.addingTimeInterval(0.01)))
        try fileHandle.close()
        let deadline = Date().addingTimeInterval(2)
        while app.completionNotices.isEmpty, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(app.completionPets, [.codex])
        XCTAssertEqual(app.sessions[id]?.status, .idle)
        app.removeSession(id)
        XCTAssertEqual(app.completionPets, [.codex])
        readDen(app)
        XCTAssertTrue(app.completionPets.isEmpty)
    }

    func testFastTurnBetweenDiscoveryPollsIsNotLost() throws {
        let app = AppState()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer {
            app.detachTranscriptTailer(sessionId: id)
            try? FileManager.default.removeItem(at: file)
        }
        let date = Date().addingTimeInterval(0.01)
        try (row("task_complete", "fast", at: date)
            + row("task_started", "next", at: date.addingTimeInterval(0.001))).write(to: file)
        app.sessions[id] = session(file.path)
        app.attachTranscriptTailerIfNeeded(sessionId: id)
        XCTAssertEqual(app.completionPets, [.codex])
    }

    func testFailedAbortedAndReplayedTurnsDoNotRun() throws {
        let app = AppState()
        app.sessions[id] = session()
        let date = Date().addingTimeInterval(0.02)
        try apply(row("turn_aborted", "cancelled", at: date), to: app)
        try apply(row("turn_failed", "failed", at: date), to: app)
        try apply(row("task_started", "failed-envelope", at: date), to: app)
        let error = Data(#"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"failed-envelope","error":{"message":"failed"}}}"#.utf8)
        apply(error + Data([0x0A]), to: app)
        XCTAssertTrue(app.sessions[id]?.lastTurnFailed == true)
        try apply(row("task_complete", "copied", at: date), to: app, replay: true)
        XCTAssertTrue(app.completionPets.isEmpty)
        try apply(row("task_started", "ok", at: date) + row("task_complete", "ok", at: date), to: app)
        XCTAssertEqual(app.completionPets, [.codex])
    }

    func testDesktopStopWaitsForFinalOutcomeAndCannotRearmAfterRead() throws {
        let app = AppState()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        app.sessions[id] = session(file.path)
        app.enqueueCompletion(id, quietFullscreen: true, turnID: "continued")
        XCTAssertTrue(app.completionPets.isEmpty)
        let now = Date().addingTimeInterval(0.02)
        try apply(row("turn_aborted", "continued", at: now), to: app)
        XCTAssertTrue(app.completionPets.isEmpty)
        try apply(row("task_started", "success", at: now) + row("task_complete", "success", at: now), to: app)
        XCTAssertEqual(app.completionPets, [.codex])
        readDen(app)
        app.enqueueCompletion(id, quietFullscreen: true, turnID: "success")
        XCTAssertTrue(app.completionPets.isEmpty)
    }

    func testReadReceiptRequiresMatchingPublishedTurnAndClearsOnlyItsDesktopNotice() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("state_5.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE thread_read_receipts (thread_id TEXT PRIMARY KEY, first_unread_turn TEXT, last_published_turn TEXT);
            INSERT INTO thread_read_receipts VALUES ('fixture',NULL,'one'),('other','one','one'),('stale',NULL,'previous');
            """, nil, nil, nil), SQLITE_OK)
        let app = AppState()
        for thread in ["fixture", "other", "stale", "missing"] {
            let key = "codexapp:" + thread
            app.sessions[key] = session()
            app.recordCompletionNotice(key, turnID: "one")
        }
        var cli = session()
        cli.termBundleId = "com.apple.Terminal"
        cli.providerSessionId = "fixture"
        app.sessions["cli"] = cli
        app.recordCompletionNotice("cli", turnID: "one")
        var claude = SessionSnapshot()
        claude.source = "claude"
        claude.claudeDesktopSessionId = "local_test"
        app.claudeOwnsConversation = { $0 == "local_test" && $1 == "claude" }
        app.sessions["claude"] = claude
        app.recordCompletionNotice("claude")
        app.removeSession(id)
        let targets = Set(app.pendingCodexReadTargets.values)
        XCTAssertEqual(targets.count, 4)
        let read = AppState.readCodexCompletions(targets, roots: [root.path])
        XCTAssertEqual(read, [AppState.CodexReadTarget(threadID: "fixture", turnID: "one")])
        app.acknowledgeCodexCompletions(read)
        XCTAssertNil(app.completionNotices[id])
        XCTAssertEqual(Set(app.completionNotices.keys), ["codexapp:other", "codexapp:stale", "codexapp:missing", "claude"])
        XCTAssertEqual(sqlite3_exec(db, "UPDATE thread_read_receipts SET first_unread_turn=NULL WHERE thread_id='other'", nil, nil, nil), SQLITE_OK)
        app.acknowledgeCodexCompletions(AppState.readCodexCompletions(Set(app.pendingCodexReadTargets.values), roots: [root.path]))
        XCTAssertNil(app.completionNotices["codexapp:other"])
    }

    func testNewerReadReceiptCoversAnEarlierTurnButNeverOrdersRandomSuffixes() {
        let turn = "01a1f160-3611-7021-bc9a-ef61147c095a"
        let sameMillisecond = "01a1f160-3611-7021-bc9a-ef61147c095b"
        let later = "01a1f160-3612-7021-bc9a-ef61147c095a"
        let latest = "01a1f160-3613-7021-bc9a-ef61147c095a"
        let target = AppState.CodexReadTarget(threadID: "fixture", turnID: turn)
        XCTAssertTrue(target.isRead(firstUnread: nil, lastPublished: later))
        XCTAssertTrue(target.isRead(firstUnread: later, lastPublished: latest))
        XCTAssertFalse(target.isRead(firstUnread: turn, lastPublished: latest))
        XCTAssertFalse(target.isRead(firstUnread: "", lastPublished: latest))
        XCTAssertFalse(target.isRead(firstUnread: nil, lastPublished: sameMillisecond))
        XCTAssertFalse(target.isRead(firstUnread: nil, lastPublished: "previous"))
        XCTAssertFalse(target.isRead(firstUnread: nil, lastPublished: nil))
    }

    func testLateReceiptAndRepeatedStopCannotConsumeOrRestoreTheWrongTurn() {
        let app = AppState()
        var native = session()
        native.providerSessionId = "thread"
        app.sessions[id] = native
        let now = Date()
        app.recordCompletionNotice(id, turnID: "one", at: now)
        let first = Set(app.pendingCodexReadTargets.values)
        app.recordCompletionNotice(id, turnID: "two", at: now.addingTimeInterval(1))
        app.acknowledgeCodexCompletions(first)
        XCTAssertEqual(app.completionPets, [.codex])
        let second = Set(app.pendingCodexReadTargets.values)
        XCTAssertEqual(second, [AppState.CodexReadTarget(threadID: "thread", turnID: "two")])
        app.acknowledgeCodexCompletions(second)
        app.recordCompletionNotice(id, turnID: "two", at: now.addingTimeInterval(2))
        XCTAssertTrue(app.completionPets.isEmpty)
        app.recordCompletionNotice(id, turnID: "three", at: now.addingTimeInterval(3))
        XCTAssertEqual(app.completionPets, [.codex])
    }

    func testBothStopOrdersDeduplicateAcrossReadingTheDen() throws {
        let app = AppState()
        app.sessions[id] = session()
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        let t = Date()
        try apply(row("task_started", "one", at: t) + row("task_complete", "one", at: t), to: app)
        XCTAssertEqual(app.completionPets, [.codex])
        readDen(app)
        app.enqueueCompletion(id, quietFullscreen: true)
        XCTAssertTrue(app.completionPets.isEmpty)
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        let next = Date()
        try apply(row("task_started", "two", at: next), to: app)
        app.enqueueCompletion(id, quietFullscreen: true)
        XCTAssertEqual(app.completionPets, [.codex])
        readDen(app)
        try apply(row("task_complete", "two", at: next.addingTimeInterval(0.1)), to: app)
        XCTAssertTrue(app.completionPets.isEmpty)
    }
}
