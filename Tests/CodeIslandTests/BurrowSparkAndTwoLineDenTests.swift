import SwiftUI
import XCTest
import CodeIslandCore
@testable import CodeIsland

/// design/v20: a spark by a pet whose turn finished until you open the den,
/// and two lines per conversation in the den.
@MainActor
final class BurrowSparkAndTwoLineDenTests: XCTestCase {
    private func done() -> SessionSnapshot {
        var s = SessionSnapshot()
        s.claudeDesktopSessionId = "local_fixture"
        s.status = .idle
        s.lastAssistantMessage = "做好了"
        return s
    }

    func testASparkStaysUntilTheDenHasBeenOpened() {
        let finished = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(BurrowSpark.isUnseen(done(), doneAt: finished, seenAt: .distantPast))
        XCTAssertTrue(BurrowSpark.isUnseen(done(), doneAt: finished, seenAt: finished.addingTimeInterval(-1)))
        XCTAssertFalse(BurrowSpark.isUnseen(done(), doneAt: finished, seenAt: finished.addingTimeInterval(1)))
        XCTAssertFalse(BurrowSpark.isUnseen(done(), doneAt: nil, seenAt: .distantPast),
                       "a conversation restored at launch brings no spark")
        var working = done()
        working.status = .running
        XCTAssertFalse(BurrowSpark.isUnseen(working, doneAt: finished, seenAt: .distantPast), "a new turn is under way")
        var failed = done()
        failed.lastTurnFailed = true
        XCTAssertFalse(BurrowSpark.isUnseen(failed, doneAt: finished, seenAt: .distantPast), "a failure has its ember")
    }

    func testOnlyATurnThatDidNotFailLeavesASpark() {
        let app = AppState()
        app.claudeOwnsConversation = { host, _ in host == "local_fixture" }
        app.sessions["a"] = done()
        app.enqueueCompletion("a")
        XCTAssertNotNil(app.completionNotices["a"])
        app.surface = .sessionList
        app.surface = .collapsed
        app.enqueueCompletion("a", turnFailed: true)
        XCTAssertNil(app.completionNotices["a"])
    }

    func testFullscreenCompletionSurvivesSessionCleanupUntilVisibleDenIsRead() {
        let app = AppState()
        app.claudeOwnsConversation = { host, _ in host == "local_fixture" }
        app.isIslandOnScreen = false
        app.sessions["a"] = done()
        app.enqueueCompletion("a", quietFullscreen: true)
        app.enqueueCompletion("a", quietFullscreen: true)
        XCTAssertEqual(app.completionNotices.count, 1)
        app.removeSession("a")
        XCTAssertEqual(app.noticesWithoutFinishedRows.map(\.id), ["a"])
        app.surface = .sessionList
        app.surface = .collapsed
        XCTAssertEqual(app.completionNotices.count, 1, "a hidden den is not a look")
        app.surface = .sessionList
        app.isIslandOnScreen = true
        XCTAssertEqual(app.noticesWithoutFinishedRows.count, 1)
        app.surface = .collapsed
        XCTAssertTrue(app.completionNotices.isEmpty)
    }

    func testPendingPetsKeepTheirIdentityAfterExpiryAndOnlyRunOncePerSpecies() {
        let app = AppState()
        app.claudeOwnsConversation = { host, _ in host == "local_fixture" }
        for (id, source) in [("hermes:1", "hermes"), ("test-codex", "codex"), ("hermes:3", "hermes")] {
            var session = done()
            session.source = source
            session.termBundleId = source == "codex" ? "com.openai.codex" : "com.nousresearch.hermes-bundled"
            app.sessions[id] = session
            app.enqueueCompletion(id, quietFullscreen: true)
            app.removeSession(id)
        }
        XCTAssertEqual(app.completionPets, [.hermes, .codex])
        app.surface = .sessionList
        app.surface = .collapsed
        XCTAssertTrue(app.completionPets.isEmpty)
    }

    private func resident(_ source: String, status: AgentStatus = .running) -> BurrowPeekPet {
        BurrowPeekPet(id: "agent:" + source, source: source, status: status,
                      state: MascotView.petState(status: status, reaction: nil, animating: true),
                      rows: PeekRows.forSource(source)!, sessionCount: 3, reactionSessionId: nil,
                      waitingSessionId: nil, sign: .edit, work: .edit)
    }

    func testClawdJumpsInItsOwnSlotForTheWholeLapThenCodexTakesItsTurn() {
        let layout = BurrowLayout(left: [resident("codex")], right: [resident("claude", status: .idle)], overflow: 0)
        let ear = layout.collapsedEarWidth(showBar: true, hasCompletion: true)
        let track = CompletionRun.Track(layout: layout, notchWidth: 184, earWidth: ear)
        let home = CompletionRun.Slot(side: .right)
        XCTAssertEqual(track.slot(of: .clawd), home)
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let run = CompletionRun()
        let first = run.sample(at: start, pending: [.clawd], track: track, reduceMotion: false)!
        XCTAssertEqual(first.beat, 0, "it starts with the crouch")
        var changed = track
        var beats = Set<Int>()
        for i in 1...99 {
            let phase = Double(i) / 100
            // Another task starts for Clawd mid-lap; another species finishes too.
            if i == 20 {
                var busy = layout
                busy.right = [resident("claude", status: .running)]
                changed = CompletionRun.Track(layout: busy, notchWidth: 184, earWidth: ear)
            }
            let frame = run.sample(at: start.addingTimeInterval(CompletionRun.lap * phase),
                                   pending: [.codex, .clawd], track: changed, reduceMotion: false)!
            XCTAssertEqual(frame.species, .clawd)
            XCTAssertEqual(frame.centerX, ear + 184 + 16, "Clawd stays in its own slot at phase \(phase)")
            XCTAssertEqual(changed.opacity(of: .clawd, while: frame), 0, "only the jumping Clawd shows")
            XCTAssertEqual(changed.opacity(of: .codex, while: frame), 1)
            beats.insert(frame.beat)
        }
        XCTAssertGreaterThan(beats.count, 50, "the celebration keeps moving through the lap")
        let codex = run.sample(at: start.addingTimeInterval(CompletionRun.lap + 0.01),
                              pending: [.codex, .clawd], track: changed, reduceMotion: false)!
        XCTAssertEqual(codex.species, .codex)
        XCTAssertEqual(codex.centerX, ear - 16, "the next pet jumps in its own slot")
        XCTAssertEqual(codex.beat, 0, "each lap starts with the crouch")
    }

    func testACompletionPausesAtTheHomeSlotForApprovalAndRestartsAfterIt() {
        let pending: [PetSpecies] = [.clawd, .codex]
        let ready = BurrowLayout(left: [resident("codex")], right: [resident("claude")], overflow: 0)
        let track = CompletionRun.Track(layout: ready, notchWidth: 184, earWidth: 36)
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let run = CompletionRun()
        _ = run.sample(at: start, pending: track.eligible(pending), track: track, reduceMotion: false)
        let away = run.sample(at: start.addingTimeInterval(1.3), pending: track.eligible(pending),
                              track: track, reduceMotion: false)!
        XCTAssertEqual(away.species, .clawd)
        XCTAssertGreaterThan(away.beat, 0)

        var waiting = ready
        waiting.right = [resident("claude", status: .waitingApproval)]
        let approval = CompletionRun.Track(layout: waiting, notchWidth: 184, earWidth: 36)
        XCTAssertEqual(approval.eligible(pending), [.codex])
        let alternate = run.sample(at: start.addingTimeInterval(1.4), pending: approval.eligible(pending),
                                   track: approval, reduceMotion: false)!
        XCTAssertEqual(alternate.species, .codex)
        XCTAssertEqual(approval.opacity(of: .clawd, while: alternate), 1)
        XCTAssertNil(run.sample(at: start.addingTimeInterval(1.5), pending: approval.eligible([.clawd]),
                                track: approval, reduceMotion: false))

        let resumed = run.sample(at: start.addingTimeInterval(1.6), pending: track.eligible(pending),
                                 track: track, reduceMotion: false)!
        XCTAssertEqual(resumed.species, .clawd)
        XCTAssertEqual(resumed.centerX, track.center(of: CompletionRun.Slot(side: .right)))
    }

    func testOuterResidentJumpsInPlaceWithoutHidingItsNeighbours() {
        let layout = BurrowLayout(left: [resident("codex")],
                                  right: [resident("hermes"), resident("claude")], overflow: 0)
        let ear = layout.collapsedEarWidth(showBar: true, hasCompletion: true)
        let track = CompletionRun.Track(layout: layout, notchWidth: 184, earWidth: ear)
        let home = CompletionRun.Slot(side: .right, index: 1)
        XCTAssertEqual(track.slot(of: .clawd), home)
        for i in 0...100 {
            let frame = track.frame(for: .clawd, home: home, phase: Double(i) / 100)
            XCTAssertEqual(frame.centerX, ear + 184 + 48)
            XCTAssertEqual(track.opacity(of: .hermes, while: frame), 1, "the inner pet beside it stays")
            XCTAssertEqual(track.opacity(of: .codex, while: frame), 1)
        }
    }

    func testOverflowCountStaysWhileAPetJumps() {
        let layout = BurrowLayout(left: [resident("codex"), resident("claude")],
                                  right: [resident("hermes")], overflow: 2)
        let ear = layout.collapsedEarWidth(showBar: true, hasCompletion: true)
        let track = CompletionRun.Track(layout: layout, notchWidth: 184, earWidth: ear)
        let home = CompletionRun.Slot(side: .left, index: 1)
        for i in 0...100 {
            let frame = track.frame(for: .clawd, home: home, phase: Double(i) / 100)
            XCTAssertEqual(frame.opacity(at: track.overflowCenter, width: BurrowLipMetrics.overflowSlot), 1)
        }
    }

    func testExpiredClawdKeepsItsLastSideAndStopsAfterTheDenIsRead() {
        let app = AppState()
        app.claudeOwnsConversation = { host, _ in host == "local_fixture" }
        var session = done()
        session.source = "claude"
        app.sessions["a"] = session
        app.enqueueCompletion("a", quietFullscreen: true)
        XCTAssertTrue(app.showsBurrowBar(hideWhenNoSession: true))
        let liveLayout = BurrowLayout(left: [], right: [resident("claude", status: .idle)], overflow: 0)
        let live = CompletionRun.Track(layout: liveLayout, notchWidth: 184, earWidth: 36)
        let time = Date(timeIntervalSinceReferenceDate: 100)
        XCTAssertEqual(app.completionRun.sample(at: time, pending: app.completionPets,
                                                track: live, reduceMotion: false)?.home.side, .right)

        app.removeSession("a")
        XCTAssertFalse(app.showsBurrowBar(hideWhenNoSession: true))
        XCTAssertEqual(app.completionPets, [.clawd])
        let empty = CompletionRun.Track(layout: BurrowLayout(left: [], right: [], overflow: 0),
                                        notchWidth: 184, earWidth: BurrowEmptyLip.earWidth)
        let nextLap = app.completionRun.sample(at: time.addingTimeInterval(CompletionRun.lap + 0.01),
                                               pending: app.completionPets, track: empty, reduceMotion: false)
        XCTAssertEqual(nextLap?.home.side, .right)
        XCTAssertEqual(nextLap?.centerX, empty.center(of: CompletionRun.Slot(side: .right)))

        app.surface = .sessionList
        app.surface = .collapsed
        XCTAssertNil(app.completionRun.sample(at: time.addingTimeInterval(3), pending: app.completionPets,
                                             track: empty, reduceMotion: false))
    }

    func testExpiredResidentRunsInsideTheOriginalEmptyLipsAndUsesTheCameraMask() throws {
        let layout = BurrowLayout(left: [], right: [], overflow: 0)
        let ear = layout.collapsedEarWidth(showBar: false, hasCompletion: true)
        let track = CompletionRun.Track(layout: layout, notchWidth: 184, earWidth: ear)
        let home = CompletionRun.Slot(side: .right)
        func image(_ phase: Double, hasNotch: Bool) throws -> CGImage {
            let frame = track.frame(for: .clawd, home: home, phase: phase)
            let lip = BurrowLip(layout: layout, notchWidth: track.notchWidth, bandHeight: 32,
                                earWidth: ear, runFrame: frame, hasNotch: hasNotch)
            return try XCTUnwrap(ImageRenderer(content: lip).cgImage)
        }
        func occupiedColumns(_ image: CGImage) throws -> [Int] {
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = try XCTUnwrap(CGContext(data: &pixels, width: image.width, height: image.height,
                                                 bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                                 space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return (0..<image.width).filter { x in
                (0..<image.height).contains { y in pixels[(y * image.width + x) * 4 + 3] != 0 }
            }
        }
        XCTAssertEqual(ear, BurrowLipMetrics.earWidth(pets: 1, hasOverflow: false))
        let crouch = try image(0, hasNotch: true)
        XCTAssertEqual(CGFloat(crouch.width), track.width)
        for phase in [0, 0.15, 0.3, 0.5, 0.9] {
            let columns = try occupiedColumns(image(phase, hasNotch: true))
            XCTAssertFalse(columns.isEmpty, "Clawd is visible at phase \(phase)")
            XCTAssertTrue(columns.allSatisfy { CGFloat($0) >= track.earWidth + track.notchWidth },
                          "Clawd never leaves its right ear at phase \(phase)")
        }

        let shape = NotchIslandShapeDriver()
        let container = NotchIslandContainerView(content: NSView(), driver: shape)
        container.frame.size = CGSize(width: track.width, height: 32)
        shape.apply(.collapsed(width: track.width, height: 32), spring: nil)
        XCTAssertTrue(container.layer?.mask === shape.maskLayer)
        XCTAssertEqual(shape.target?.bottomRadius, BurrowLipMetrics.bottomRadius)
        XCTAssertEqual(shape.target?.width, track.width)
    }

    func testEveryPetCrouchesThenJumps() {
        func data(_ species: PetSpecies, _ t: Double) -> Data {
            CompletionRun.celebrationImage(for: species, beat: Int(t / CompletionRun.beat)).dataProvider!.data! as Data
        }
        for species in PetSpecies.allCases {
            XCTAssertNotEqual(data(species, 0), data(species, 0.3), "crouch and jump differ")
            XCTAssertNotEqual(data(species, 0.3), data(species, 0.45), "the jump keeps moving")
        }
    }

    func testFullscreenRunCannotTakeInputAndWindowMustCoverTheCorrectDisplay() {
        let mark = CompletionRunPanel()
        XCTAssertTrue(mark.ignoresMouseEvents)
        XCTAssertFalse(mark.canBecomeKey)
        XCTAssertFalse(mark.canBecomeMain)
        let screen = CGRect(x: 1200, y: -200, width: 1536, height: 960)
        XCTAssertTrue(PanelWindowController.coversDisplay(window: screen, display: screen))
        XCTAssertFalse(PanelWindowController.coversDisplay(window: screen.offsetBy(dx: -1536, dy: 0), display: screen))
    }

    func testSafariVideoCanFillTheAreaBelowTheCamera() {
        let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let video = CGRect(x: 0, y: 33, width: 1512, height: 949)
        let zoomed = CGRect(x: 0, y: 32, width: 1512, height: 896)
        XCTAssertTrue(PanelWindowController.coversDisplay(window: video, display: display, notchInset: 32, fullscreenBelowNotch: true))
        XCTAssertFalse(PanelWindowController.coversDisplay(window: zoomed, display: display, notchInset: 32, fullscreenBelowNotch: true))
        XCTAssertFalse(PanelWindowController.coversDisplay(window: video, display: display, notchInset: 32, fullscreenBelowNotch: false))
        XCTAssertFalse(PanelWindowController.coversDisplay(window: video.offsetBy(dx: 1512, dy: 0), display: display, notchInset: 32, fullscreenBelowNotch: true))
    }

    /// The den lights what finished since the look before it was opened,
    /// while the notch's sparks go out with the opening.
    func testTheOpenDenRemembersTheLookBeforeIt() {
        let app = AppState()
        app.claudeOwnsConversation = { host, _ in host == "local_fixture" }
        app.surface = .sessionList
        let first = app.denSeenAt
        XCTAssertEqual(app.denLookBefore, .distantPast)
        app.surface = .collapsed
        let closed = app.denSeenAt
        app.surface = .sessionList
        XCTAssertEqual(app.denLookBefore, closed)
        XCTAssertGreaterThanOrEqual(closed, first)
        app.surface = .sessionList
        XCTAssertEqual(app.denLookBefore, closed, "staying open is not another look")
    }

    func testAFreshRowWearsTheSpark() {
        XCTAssertEqual(BurrowRowSign.Kind(status: .done, sign: nil, fresh: true), .spark)
        XCTAssertEqual(BurrowRowSign.Kind(status: .done, sign: nil, fresh: false), .none)
        XCTAssertEqual(BurrowRowSign.Kind(status: .error, sign: nil, fresh: true), .ember)
    }

    func testTheSparkIsAPlusAroundItsCentre() {
        for twinkling in [true, false] {
            let rows = BurrowSpark.rows(twinkling: twinkling)
            XCTAssertEqual(rows.count, 3)
            XCTAssertTrue(rows.allSatisfy { $0.count == 3 })
            XCTAssertEqual(Array(rows[1])[1], "b", "the bright centre is always lit")
        }
    }

    /// A conversation is two lines now; one alone still fits beside its pet,
    /// so its block has no gap under the row.
    func testTwoLinesStillFitBesideOnePet() {
        XCTAssertLessThanOrEqual(BurrowDenMetrics.rowHeight, BurrowDenMetrics.petBlockHeight)
        XCTAssertGreaterThan(2 * BurrowDenMetrics.rowHeight, BurrowDenMetrics.petBlockHeight)
    }
}
