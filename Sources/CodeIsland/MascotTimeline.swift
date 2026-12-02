import SwiftUI

/// Shared frame driver for every pixel mascot (#225 → all mascots).
///
/// Wraps `TimelineView(.periodic)` with the MascotAnimationGate plumbing that
/// PixelCharacterView pioneered, so ALL mascots — not just Clawd — stop their
/// per-frame Canvas redraws when the panel is hidden/occluded or the machine
/// is asleep, and re-anchor their schedules on wake instead of replaying every
/// missed tick in a catch-up burst.
///
/// `content` receives the mascot-local time `t` (already scaled by the user's
/// animation-speed setting), exactly like the raw pattern it replaces:
///
///     MascotTimeline(interval: 0.05) { t in workCanvas(t: t) }
///
/// The effective interval is clamped to `minInterval` (20 fps): a menu-bar-
/// sized pixel sprite gains nothing perceivable above that, and the wasted
/// wakeups were a real contributor to "CodeIsland makes my Mac warm" (#14).
struct MascotTimeline<Content: View>: View {
    /// Floor for all mascot frame intervals — 20 fps.
    static var minInterval: TimeInterval { 0.05 }

    let interval: TimeInterval
    /// Time handed to `content` for the single static frame rendered while
    /// animations are gated off.
    var staticTime: Double = 0
    @ViewBuilder let content: (Double) -> Content

    @Environment(\.mascotSpeed) private var speed
    @Environment(\.mascotAnimationsActiveOverride) private var animationsActiveOverride
    @Environment(\.mascotAnimationEpochOverride) private var animationEpochOverride
    @Environment(\.mascotStaticTime) private var staticTimeOverride
    @ObservedObject private var gate = MascotAnimationGate.shared
    @ObservedObject private var sleepClock = MascotSleepClock.shared

    var body: some View {
        let active = animationsActiveOverride ?? gate.animationsActive
        let epoch = animationEpochOverride ?? gate.epoch
        if active {
            TimelineView(.periodic(from: .now, by: max(interval, Self.minInterval))) { ctx in
                content(ctx.date.timeIntervalSinceReferenceDate * speed)
            }
            .id(epoch)
        } else {
            // Settled: the sleep clock's slow tick while it runs, else one still frame.
            content(staticTimeOverride ?? sleepClock.time.map { $0 * speed } ?? staticTime)
        }
    }
}

// MARK: - Static-frame override (render harness)

private struct MascotStaticTimeKey: EnvironmentKey {
    static let defaultValue: Double? = nil
}

extension EnvironmentValues {
    /// When set (and animations are gated off), MascotTimeline renders its
    /// single static frame at this timeline instant instead of `staticTime`.
    /// Used by the offscreen contact-sheet harness to inspect specific frames.
    var mascotStaticTime: Double? {
        get { self[MascotStaticTimeKey.self] }
        set { self[MascotStaticTimeKey.self] = newValue }
    }
}
