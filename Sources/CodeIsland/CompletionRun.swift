import SwiftUI
import CodeIslandCore

/// A pet with a finished turn jumps in its own slot, the celebration it
/// plays when a turn ends, over and over until the conversation is seen.
/// Several pets take turns, one lap each (Jarvis, 11-19: 「一直蹦」 instead
/// of running across the notch).
@MainActor
final class CompletionRun {
    nonisolated static let lap: TimeInterval = 2.6
    nonisolated static let canvasWidth = CGFloat(PetFrame.canvasWidth) * Burrow.petCell
    /// The celebration's frames are cut at this step (its own beats are 0.125 s and 0.15 s).
    nonisolated static let beat: TimeInterval = 0.025

    enum Side: Equatable {
        case left, right
        var opposite: Side { self == .left ? .right : .left }
    }

    struct Slot: Equatable {
        let side: Side
        var index: Int = 0
    }

    struct Frame {
        let species: PetSpecies
        let home: Slot
        let centerX: CGFloat
        /// Which cut of the celebration to draw (`beat` seconds each).
        let beat: Int

        var pixelCenterX: CGFloat { (centerX * 2).rounded() / 2 }

        /// Yield the entire slot (pet, craft, light and count) before the
        /// entering sprite reaches it. At adjacent slots both pets can show.
        func opacity(at center: CGFloat, width: CGFloat) -> Double {
            let clearance = abs(center - pixelCenterX) - (CompletionRun.canvasWidth + width) / 2
            return min(1, max(0, clearance))
        }
    }

    struct Track {
        let layout: BurrowLayout
        let notchWidth: CGFloat
        let earWidth: CGFloat

        var width: CGFloat { notchWidth + 2 * earWidth }
        var overflowCenter: CGFloat {
            earWidth + notchWidth + CGFloat(layout.right.count) * BurrowLipMetrics.petSlot
                + BurrowLipMetrics.overflowSlot / 2
        }
        private var capacity: Int {
            max(1, min(BurrowLipMetrics.maxPets / 2,
                       Int((earWidth - BurrowLipMetrics.earPad) / BurrowLipMetrics.petSlot)))
        }

        fileprivate func fitting(_ slot: Slot) -> Slot {
            Slot(side: slot.side, index: min(slot.index, capacity - 1))
        }

        func center(of slot: Slot) -> CGFloat {
            let offset = earWidth < BurrowLipMetrics.petSlot ? earWidth / 2
                : (CGFloat(slot.index) + 0.5) * BurrowLipMetrics.petSlot
            return slot.side == .left ? earWidth - offset : earWidth + notchWidth + offset
        }

        func opacity(of species: PetSpecies?, while runner: Frame?) -> Double {
            guard let runner, let species else { return 1 }
            if species == runner.species { return 0 }
            guard let place = slot(of: species) else { return 1 }
            return runner.opacity(at: center(of: place), width: BurrowLipMetrics.petSlot)
        }

        func slot(of species: PetSpecies) -> Slot? {
            for side in [Side.left, .right] {
                if let index = residents(on: side).firstIndex(where: { PetSpecies.of(source: $0.source) == species }) {
                    return Slot(side: side, index: index)
                }
            }
            return nil
        }

        func home(for species: PetSpecies, previous: Slot?) -> Slot {
            if let current = slot(of: species) { return current }
            if let previous, previous.index < capacity,
               previous.index >= residents(on: previous.side).count, clearsOverflow(previous) {
                return previous
            }
            let side = previous?.side ?? .left
            return vacancy(on: side) ?? vacancy(on: side.opposite) ?? Slot(side: side)
        }

        func eligible(_ pending: [PetSpecies]) -> [PetSpecies] {
            pending.filter { species in
                !layout.pets.contains { PetSpecies.of(source: $0.source) == species && needsAttention($0) }
            }
        }

        private func needsAttention(_ pet: BurrowPeekPet) -> Bool {
            pet.status == .waitingApproval || pet.status == .waitingQuestion
        }

        private func residents(on side: Side) -> [BurrowPeekPet] { side == .left ? layout.left : layout.right }

        private func vacancy(on side: Side) -> Slot? {
            let occupied = residents(on: side).count
            return (min(occupied, capacity)..<capacity).map { Slot(side: side, index: $0) }
                .first(where: clearsOverflow)
        }

        private func clearsOverflow(_ slot: Slot) -> Bool {
            slot.side == .left || layout.overflow == 0
                || abs(center(of: slot) - overflowCenter) >= (CompletionRun.canvasWidth + BurrowLipMetrics.overflowSlot) / 2
        }

        func frame(for species: PetSpecies, home: Slot, phase: Double, reduceMotion: Bool = false) -> Frame {
            // Reduce Motion: one still, happy frame instead of the jumping.
            let t = reduceMotion ? PetFrame.celebrateAnticipation : max(0, phase) * CompletionRun.lap
            return Frame(species: species, home: home, centerX: center(of: home),
                         beat: Int(t / CompletionRun.beat))
        }
    }

    private struct Journey {
        let species: PetSpecies
        let home: Slot
        let started: Date
    }

    private var journey: Journey?
    private var homes: [PetSpecies: Slot] = [:]

    func reset() {
        journey = nil
        homes.removeAll()
    }

    func sample(at date: Date, pending: [PetSpecies], track: Track, reduceMotion: Bool) -> Frame? {
        guard let first = pending.first else { journey = nil; return nil }
        let continues = journey.map { date.timeIntervalSince($0.started) < Self.lap && pending.contains($0.species) }
        if continues != true {
            let species = journey.flatMap { trip in
                pending.firstIndex(of: trip.species).map { pending[($0 + 1) % pending.count] }
            } ?? first
            let home = track.home(for: species, previous: homes[species])
            homes[species] = home
            journey = Journey(species: species, home: home, started: date)
        }
        guard let journey else { return nil }
        let phase = max(0, date.timeIntervalSince(journey.started)) / Self.lap
        // If a departure has meanwhile narrowed the original outline, fit
        // the slot into the ears that still exist.
        return track.frame(for: journey.species, home: track.fitting(journey.home), phase: phase, reduceMotion: reduceMotion)
    }

    private static var cachedBeats: [PetSpecies: [Int: CGImage]] = [:]

    /// One cut of the pet's own celebration: a crouch, then jumps under falling confetti.
    static func celebrationImage(for species: PetSpecies, beat: Int) -> CGImage {
        if let image = cachedBeats[species]?[beat] { return image }
        let pixels = PetFrame.pixels(sprite: species.sprite, state: .celebrate, t: Double(beat) * Self.beat)
        let width = PetFrame.canvasWidth, height = PetFrame.canvasHeight
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for pixel in pixels where (0..<width).contains(pixel.x) && (0..<height).contains(pixel.y) {
            let i = (pixel.y * width + pixel.x) * 4
            rgba[i] = UInt8(truncatingIfNeeded: pixel.rgb >> 16)
            rgba[i + 1] = UInt8(truncatingIfNeeded: pixel.rgb >> 8)
            rgba[i + 2] = UInt8(truncatingIfNeeded: pixel.rgb)
            rgba[i + 3] = 255
        }
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        cachedBeats[species, default: [:]][beat] = image
        return image
    }
}

/// Both hosts use the same lip and the same animation phase. The fullscreen
/// host only draws the jumping pet, while the desktop also shows residents.
struct CompletionRunLip: View {
    let run: CompletionRun
    let pending: [PetSpecies]
    let track: CompletionRun.Track
    let bandHeight: CGFloat
    let hasNotch: Bool
    var showsResidents = true
    var hoveredPetId: Binding<String?> = .constant(nil)
    var isExpanded: () -> Bool = { false }
    @ObservedObject private var gate = MascotAnimationGate.shared

    var body: some View {
        let eligible = track.eligible(pending)
        let visible = gate.isAwake && gate.isPanelVisible == showsResidents && !isExpanded()
        let paused = !visible || eligible.isEmpty || (gate.reduceMotion && eligible.count <= 1)
        let schedule = AnimationTimelineSchedule(minimumInterval: PetState.celebrate.frameInterval, paused: paused)
        TimelineView(schedule) { context in
            // The animation closure can still be called during the old lip's
            // exit transition. Consult the live surface before drawing a run.
            let frame = visible && !isExpanded() ? run.sample(at: context.date, pending: eligible, track: track,
                                                              reduceMotion: gate.reduceMotion) : nil
            BurrowLip(layout: track.layout, notchWidth: track.notchWidth, bandHeight: bandHeight,
                      earWidth: track.earWidth, runFrame: frame, hasNotch: hasNotch,
                      showsResidents: showsResidents, hoveredPetId: hoveredPetId)
        }
    }
}

/// The desktop uses its own masked view. Only a fullscreen reminder needs
/// this separate, mouse-transparent host, with the very same collapsed mask.
@MainActor
final class CompletionRunPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let shape = NotchIslandShapeDriver()
    private let hosting = NSHostingView(rootView: AnyView(EmptyView()))

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        hidesOnDeactivate = false
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        hosting.sizingOptions = []
        contentView = NotchIslandContainerView(content: hosting, driver: shape)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func show(_ lip: CompletionRunLip, on screen: NSScreen, centerX: CGFloat) {
        let width = lip.track.width, height = lip.bandHeight
        let target = CGRect(x: centerX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
        if frame != target { setFrame(target, display: true) }
        shape.apply(.collapsed(width: width, height: height), spring: nil)
        hosting.rootView = AnyView(lip)
        orderFrontRegardless()
    }

    func stop() {
        guard isVisible else { return }
        orderOut(nil)
        hosting.rootView = AnyView(EmptyView())
    }
}
