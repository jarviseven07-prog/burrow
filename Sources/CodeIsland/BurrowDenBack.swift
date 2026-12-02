import SwiftUI
import CodeIslandCore

/// The den's back (design/v21, Jarvis picked C): Burrow's settings. The gear
/// in the den's header turns the den over; there is no settings window. Five
/// things are left to set — whether each agent is connected, the sound, opening
/// at login, the shortcuts — and the licence line MIT asks to keep.
struct BurrowDenBack: View {
    @AppStorage(SettingsKey.soundEnabled) private var soundEnabled = SettingsDefaults.soundEnabled
    @AppStorage(SettingsKey.soundVolume) private var soundVolume = SettingsDefaults.soundVolume
    @AppStorage(SettingsKey.soundSessionStart) private var soundStart = SettingsDefaults.soundSessionStart
    @AppStorage(SettingsKey.soundTaskComplete) private var soundDone = SettingsDefaults.soundTaskComplete
    @AppStorage(SettingsKey.soundTaskError) private var soundError = SettingsDefaults.soundTaskError
    @AppStorage(SettingsKey.soundApprovalNeeded) private var soundApproval = SettingsDefaults.soundApprovalNeeded
    /// The connected agent whose "connected" was clicked: it offers to
    /// reconnect or unplug instead.
    @State private var managing: String?
    /// What was last asked for, until the login item's real state (a slow
    /// system call, ~18 ms) arrives off the main thread.
    @State private var launchAtLogin = UserDefaults.standard.bool(forKey: SettingsManager.launchAtLoginWantedKey)
    /// Counts the switch's flicks: only the latest one's outcome is shown.
    @State private var loginRequest = 0
    @State private var connected: [String: Bool] = [:]
    @State private var updatingConnection: String?
    @State private var recording: ShortcutAction?
    @State private var keyMonitor: Any?
    /// Bumped when a shortcut changes, so its keycaps are read again.
    @State private var shortcutsVersion = 0
    /// Fixed connection states, so a render test can show a pet unplugged;
    /// nil reads the installed hooks.
    private let shownConnections: [String: Bool]?

    init(shownConnections: [String: Bool]? = nil) {
        self.shownConnections = shownConnections
        _connected = State(initialValue: shownConnections ?? [:])
    }

    struct Agent: Hashable {
        let source: String
        let label: String
    }
    /// The agents Burrow is for, in the den's order.
    static let agents = [
        Agent(source: "claude", label: "Claude"), Agent(source: "codex", label: "Codex"),
        Agent(source: "opencode", label: "OpenCode"),
        Agent(source: "google-antigravity", label: "Antigravity"),
    ]
    static let shortcuts: [ShortcutAction] = [.togglePanel, .approve, .deny]

    var body: some View {
        let l10n = L10n.shared
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Self.agents, id: \.source) { agent in
                    agentColumn(agent.source, label: agent.label)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 10)

            Rectangle().fill(Burrow.line).frame(height: 1)

            VStack(spacing: 0) {
                row {
                    Text(l10n["burrow_back_sound"]).font(Burrow.font(12.5, .semibold)).foregroundStyle(Burrow.ink)
                    Button { soundEnabled.toggle() } label: {
                        Image(systemName: soundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Burrow.dim)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(l10n["burrow_back_mute_help"])
                    BurrowSlider(value: Binding(get: { Double(soundVolume) / 100 }, set: { soundVolume = Int(($0 * 100).rounded()) }))
                        .opacity(soundEnabled ? 1 : 0.35)
                }
                // Which moments make a sound.
                row {
                    HStack(spacing: 6) {
                        BurrowChip(text: l10n["burrow_back_sound_start"], isOn: $soundStart, muted: !soundEnabled)
                        BurrowChip(text: l10n["burrow_back_sound_done"], isOn: $soundDone, muted: !soundEnabled)
                        BurrowChip(text: l10n["burrow_back_sound_error"], isOn: $soundError, muted: !soundEnabled)
                        BurrowChip(text: l10n["burrow_back_sound_approval"], isOn: $soundApproval, muted: !soundEnabled)
                    }
                    Spacer(minLength: 0)
                }
                row {
                    Text(l10n["burrow_back_login"]).font(Burrow.font(12.5, .semibold)).foregroundStyle(Burrow.ink)
                    Spacer(minLength: 0)
                    BurrowSwitch(isOn: Binding(get: { launchAtLogin }, set: { on in
                        launchAtLogin = on
                        loginRequest += 1
                        let request = loginRequest
                        // Started here, not in the task: flicks are written down in order.
                        let change = SettingsManager.applyLaunchAtLogin(on)
                        Task {
                            let enabled = await change.value
                            if request == loginRequest { launchAtLogin = enabled }
                        }
                    }))
                }
                row {
                    HStack(spacing: 10) {
                        ForEach(Self.shortcuts) { action in shortcut(action) }
                    }
                    Spacer(minLength: 0)
                }
                .id(shortcutsVersion)
            }
            .padding(.top, 2)

            Text("Burrow \(AppVersion.current) · \(l10n["about_based_on"])")
                .font(Burrow.font(10.5))
                .foregroundStyle(Burrow.dim.opacity(0.75))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.top, 8)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .task { await refresh() }
        .task {
            let request = loginRequest
            let enabled = await SettingsManager.launchAtLoginEnabled()
            if request == loginRequest { launchAtLogin = enabled }
        }
        .onDisappear(perform: stopRecording)
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .frame(height: 32)
            .padding(.horizontal, 2)
    }

    // MARK: Agents

    @ViewBuilder private func agentColumn(_ source: String, label: String) -> some View {
        let on = connected[source] ?? true
        VStack(spacing: 3) {
            ZStack(alignment: .bottomTrailing) {
                MascotView(source: source, status: .idle, size: Burrow.petSize)
                    .frame(width: Burrow.petSize, height: Burrow.petSize)
                    .saturation(on ? 1 : 0.5)
                    .opacity(on ? 1 : 0.55)
                if !on {
                    BurrowUnplugged().offset(x: 14, y: -1)
                }
            }
            .frame(width: 30, height: 30)
            BurrowAgentName(source: source, label: label)
                .saturation(on ? 1 : 0)
                .opacity(on ? 1 : 0.6)
            if on, managing == source {
                HStack(spacing: 4) {
                    smallButton(L10n.shared["burrow_back_reconnect"], tint: Burrow.ink) { updateConnection(source, enabled: true) }
                    smallButton(L10n.shared["burrow_back_disconnect"], tint: Burrow.ember) { updateConnection(source, enabled: false) }
                }
                .frame(height: 18)
            } else if on {
                Button { withAnimation(Burrow.settle) { managing = source } } label: {
                    HStack(spacing: 4) {
                        Circle().fill(Burrow.moss).frame(width: 5, height: 5)
                        Text(L10n.shared["burrow_back_connected"])
                            .font(Burrow.font(10.5, .semibold))
                            .foregroundStyle(Burrow.moss)
                    }
                    .frame(height: 18)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.shared["burrow_back_manage_help"])
            } else {
                Button { updateConnection(source, enabled: true) } label: {
                    Text(L10n.shared["burrow_back_connect"])
                        .font(Burrow.font(10.5, .bold))
                        .foregroundStyle(Burrow.onInk)
                        .padding(.horizontal, 9)
                        .frame(height: 18)
                        .background(Capsule().fill(Burrow.ink))
                }
                .buttonStyle(.plain)
            }
        }
        .disabled(updatingConnection != nil || connected[source] == nil)
    }

    @MainActor private func refresh() async {
        guard shownConnections == nil else { return }
        for agent in Self.agents {
            guard updatingConnection != agent.source else { continue }
            let current = await Task.detached { ConfigInstaller.isInstalled(source: agent.source) }.value
            if updatingConnection != agent.source, !Task.isCancelled { connected[agent.source] = current }
        }
    }

    private func updateConnection(_ source: String, enabled: Bool) {
        guard updatingConnection == nil else { return }
        updatingConnection = source
        Task { @MainActor in
            let current = await Task.detached {
                ConfigInstaller.setEnabled(source: source, enabled: enabled)
                return ConfigInstaller.isInstalled(source: source)
            }.value
            withAnimation(Burrow.settle) {
                managing = nil
                connected[source] = current
                updatingConnection = nil
            }
        }
    }

    private func smallButton(_ text: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(Burrow.font(10.5, .bold))
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .frame(height: 18)
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Shortcuts

    @ViewBuilder private func shortcut(_ action: ShortcutAction) -> some View {
        let l10n = L10n.shared
        Button { recording == action ? stopRecording() : startRecording(action) } label: {
            HStack(spacing: 4) {
                Text(l10n["burrow_back_shortcut_\(action.rawValue)"])
                    .font(Burrow.font(11.5))
                    .foregroundStyle(Burrow.dim)
                if recording == action {
                    keycap(l10n["burrow_back_shortcut_press"], live: true)
                } else if action.isEnabled {
                    HStack(spacing: 2) {
                        ForEach(Array(action.binding.displayString.map(String.init).enumerated()), id: \.offset) { keycap($0.element) }
                    }
                } else {
                    keycap(l10n["burrow_back_shortcut_none"])
                }
            }
        }
        .buttonStyle(.plain)
        .help(l10n["burrow_back_shortcut_help"])
    }

    private func keycap(_ text: String, live: Bool = false) -> some View {
        Text(text)
            .font(Burrow.font(10.5, .semibold))
            .foregroundStyle(live ? Burrow.ink : (text.count > 1 ? Burrow.dim : Burrow.ink))
            .padding(.horizontal, 4)
            .frame(minWidth: 18, minHeight: 18)
            .background(RoundedRectangle(cornerRadius: 5).fill(Burrow.well))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(live ? Burrow.ink.opacity(0.6) : Burrow.wellEdge))
    }

    private func startRecording(_ action: ShortcutAction) {
        stopRecording()
        recording = action
        AppDelegate.shared?.suspendGlobalShortcuts()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Escape — cancel
                stopRecording()
                return nil
            }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods.contains(.command) || mods.contains(.control) || mods.contains(.option) else { return nil }
            action.setBinding(keyCode: event.keyCode, modifiers: mods)
            if !action.isEnabled { action.setEnabled(true) }
            stopRecording()
            shortcutsVersion += 1
            return nil
        }
    }

    /// Ends a recording (a key recorded, Escape, the back closing) and puts
    /// Burrow's shortcuts back, with whatever was just recorded.
    private func stopRecording() {
        guard recording != nil || keyMonitor != nil else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recording = nil
        AppDelegate.shared?.setupGlobalShortcut()
    }
}

/// A small on/off word: filled warm white when on, an outline when off.
/// Muted (master sound off), it avoids SwiftUI's `.disabled` opacity wash so
/// both "on" and "off" labels remain crisp and distinguishable on pure black,
/// while still allowing the user to pre-configure which moments will chime.
struct BurrowChip: View {
    let text: String
    @Binding var isOn: Bool
    var muted: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    private var active: Bool { isEnabled && !muted }

    var body: some View {
        Button { withAnimation(Burrow.settle) { isOn.toggle() } } label: {
            Text(text)
                .font(Burrow.font(11, .semibold))
                .foregroundStyle(Self.textColor(isOn: isOn, enabled: active))
                .padding(.horizontal, 9)
                .frame(height: 20)
                .background(Capsule().fill(Self.fillColor(isOn: isOn, enabled: active)))
                .overlay(Capsule().strokeBorder(Self.edgeColor(isOn: isOn, enabled: active)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    static let mutedOnText = Color(red: 0.784, green: 0.761, blue: 0.722)   // #C8C2B8 (~11.5:1 on black)
    static let mutedOffText = Color(red: 0.541, green: 0.518, blue: 0.486)  // #8A847C (~5.6:1 on black)

    static func textColor(isOn: Bool, enabled: Bool) -> Color {
        switch (enabled, isOn) {
        case (true, true): return Burrow.onInk
        case (true, false): return Burrow.dim
        case (false, true): return mutedOnText
        case (false, false): return mutedOffText
        }
    }

    static func fillColor(isOn: Bool, enabled: Bool) -> Color {
        switch (enabled, isOn) {
        case (true, true): return Burrow.ink
        case (false, true): return Color.white.opacity(0.11)
        case (_, false): return Color.clear
        }
    }

    static func edgeColor(isOn: Bool, enabled: Bool) -> Color {
        switch (enabled, isOn) {
        case (true, true): return Burrow.ink
        case (true, false): return Color.white.opacity(0.22)
        case (false, true): return Color.white.opacity(0.32)
        case (false, false): return Color.white.opacity(0.16)
        }
    }
}

/// On/off in the burrow's voice: warm white when on, like a card's one filled
/// button — not amber, which in Burrow means "needs you".
struct BurrowSwitch: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { withAnimation(Burrow.settle) { isOn.toggle() } } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Burrow.ink : Burrow.well)
                    .overlay(Capsule().strokeBorder(isOn ? Burrow.ink : Burrow.wellEdge))
                Circle().fill(isOn ? Burrow.onInk : Burrow.dim)
                    .frame(width: 12, height: 12)
                    .padding(3)
            }
            .frame(width: 30, height: 18)
        }
        .buttonStyle(.plain)
    }
}

/// A thin line with a warm white knob; 0…1.
struct BurrowSlider: View {
    @Binding var value: Double

    var body: some View {
        GeometryReader { geo in
            let r: CGFloat = 6
            let w = max(geo.size.width, r * 2)
            let span = max(w - r * 2, 1)
            let clamped = CGFloat(min(max(value, 0), 1))
            let cx = r + clamped * span
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12)).frame(height: 2).padding(.horizontal, r)
                Capsule().fill(Burrow.ink).frame(width: max(0, cx - r), height: 2).offset(x: r)
                Circle().fill(Burrow.ink).frame(width: r * 2, height: r * 2).offset(x: cx - r)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                value = Double(min(max((g.location.x - r) / span, 0), 1))
            })
        }
        .frame(height: 18)
    }
}

/// A plug pulled out, lying on the floor beside a pet that is not connected.
struct BurrowUnplugged: View {
    private static let rows = ["...bbbpp", "cccbbb..", "...bbbpp"]
    private static let colors: [Character: Color] = [
        "b": Color(red: 0.541, green: 0.518, blue: 0.486),
        "p": Color(red: 0.788, green: 0.765, blue: 0.729),
        "c": Color(red: 0.290, green: 0.275, blue: 0.259),
    ]

    var body: some View {
        Canvas { ctx, _ in
            let cell = Burrow.petCell
            for (j, row) in Self.rows.enumerated() {
                for (i, ch) in row.enumerated() {
                    guard let color = Self.colors[ch] else { continue }
                    ctx.fill(Path(CGRect(x: CGFloat(i) * cell, y: CGFloat(j) * cell, width: cell, height: cell)), with: .color(color))
                }
            }
        }
        .frame(width: 8 * Burrow.petCell, height: 3 * Burrow.petCell)
    }
}

/// Turning the den over: one continuous half turn. The face changes at the
/// edge-on moment, and the island's height follows the new face from there,
/// so nothing grows before the turn and no empty frame sits between faces
/// (the first version turned one face out, waited, then turned the other in).
enum BurrowFlip {
    static let animation = Animation.easeInOut(duration: 0.42)
}

struct BurrowFlipCard<Front: View, Back: View>: View, Animatable {
    /// 0 shows the front, 180 the back.
    var angle: Double
    let front: Front
    let back: Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        // Both faces are there while the card turns: the hidden one is built
        // as the turn starts, not edge-on (building the back took ~50 ms, and
        // the turn froze there, then jumped).
        FlipFaces(showing: angle < 90 ? 0 : 1) {
            if angle < 180 {
                front.opacity(angle < 90 ? 1 : 0)
            }
            if angle > 0 {
                // Turned once more, so the back reads the right way round.
                back.rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                    .opacity(angle < 90 ? 0 : 1)
            }
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
    }
}

/// Lays the faces over each other at the top; the card is the size of the
/// face showing, so a taller hidden back never grows the island.
private struct FlipFaces: Layout {
    /// The face showing, when both are there.
    var showing: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        return subviews[min(showing, subviews.count - 1)].sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for face in subviews {
            face.place(at: bounds.origin, anchor: .topLeading,
                       proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}
