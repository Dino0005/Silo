import SwiftUI
import AppKit
import GameController

/// Game-controller input for the Dashboard: the D-pad or the left stick moves the selection (held, it repeats),
/// A plays, Y opens the details, Menu the game's settings, B closes the details or settings sheet; up/down are
/// for the settings sheet's options (`GamepadFormCursor`). GameController only delivers input to the frontmost
/// app, so a game being played never drives Silo behind it.
@MainActor @Observable
final class DashboardGamepad {
    /// `move` is left/right, `vertical` up (-1) / down (+1).
    enum Action: Equatable { case move(Int), vertical(Int), play, details, settings, back }

    /// The SF Symbols for the connected controller's own buttons (✕/△ on a DualSense, A/Y on an Xbox pad), for the
    /// on-screen hints. nil without a controller.
    struct Glyphs: Equatable {
        let play: String
        let details: String
        let settings: String
        let back: String
    }
    private(set) var glyphs: Glyphs?
    /// The connected controller's battery; nil when it reports none (wired, or no battery information).
    private(set) var battery: ControllerBattery?

    @ObservationIgnored private var handler: ((Action) -> Void)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var dpadX = 0
    @ObservationIgnored private var dpadY = 0
    @ObservationIgnored private var stickX = StickDirection.none
    @ObservationIgnored private var stickY = StickDirection.none
    @ObservationIgnored private var held: Action?
    @ObservationIgnored private var repeatTask: Task<Void, Never>?
    @ObservationIgnored private var batteryTask: Task<Void, Never>?
    /// GameController has no change callback for the battery, so it's read again this often.
    static let batteryInterval: Duration = .seconds(30)

    /// Before a held direction starts repeating, then between repeats.
    static let repeatDelay: Duration = .milliseconds(400)
    static let repeatInterval: Duration = .milliseconds(120)

    func start(_ handler: @escaping (Action) -> Void) {
        self.handler = handler
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.attachAll() }
            })
        }
        attachAll()
        batteryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.batteryInterval)
                self?.readBattery()
            }
        }
    }

    func stop() {
        batteryTask?.cancel()
        batteryTask = nil
        battery = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        for controller in GCController.controllers() { detach(controller) }
        setHeld(nil)
        handler = nil
        glyphs = nil
    }

    private func attachAll() {
        let pads = GCController.controllers().filter { $0.extendedGamepad != nil }
        pads.forEach(attach)
        glyphs = pads.first?.extendedGamepad.map { pad in
            Glyphs(play: ControllerButtonGlyph.usable(pad.buttonA.sfSymbolsName, else: "a.circle"),
                   details: ControllerButtonGlyph.usable(pad.buttonY.sfSymbolsName, else: "y.circle"),
                   settings: ControllerButtonGlyph.usable(pad.buttonMenu.sfSymbolsName, else: "line.3.horizontal.circle"),
                   back: ControllerButtonGlyph.usable(pad.buttonB.sfSymbolsName, else: "b.circle"))
        }
        readBattery()
    }

    private func readBattery() {
        let pad = GCController.controllers().first { $0.extendedGamepad != nil }
        battery = pad?.battery.flatMap { ControllerBattery(level: $0.batteryLevel, state: $0.batteryState) }
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        controller.handlerQueue = .main
        pad.dpad.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.dpadX = x < -0.5 ? -1 : (x > 0.5 ? 1 : 0)
                self.dpadY = y < -0.5 ? -1 : (y > 0.5 ? 1 : 0)
                self.updateHeld()
            }
        }
        pad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.stickX = self.stickX.next(x: x)
                self.stickY = self.stickY.next(x: y)
                self.updateHeld()
            }
        }
        pad.buttonA.pressedChangedHandler = press(.play)
        pad.buttonY.pressedChangedHandler = press(.details)
        pad.buttonMenu.pressedChangedHandler = press(.settings)
        pad.buttonB.pressedChangedHandler = press(.back)
    }

    private func detach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        pad.dpad.valueChangedHandler = nil
        pad.leftThumbstick.valueChangedHandler = nil
        pad.buttonA.pressedChangedHandler = nil
        pad.buttonY.pressedChangedHandler = nil
        pad.buttonMenu.pressedChangedHandler = nil
        pad.buttonB.pressedChangedHandler = nil
    }

    private func press(_ action: Action) -> GCControllerButtonValueChangedHandler {
        { [weak self] _, _, pressed in
            guard pressed else { return }
            MainActor.assumeIsolated { self?.handler?(action) }
        }
    }

    /// The D-pad wins over the stick, and left/right over up/down. Up on a controller is a positive y, so it's
    /// negated: `vertical(-1)` is up, towards the earlier option.
    private func updateHeld() {
        if dpadX != 0 { setHeld(.move(dpadX)) }
        else if dpadY != 0 { setHeld(.vertical(-dpadY)) }
        else if stickX != .none { setHeld(.move(stickX.step)) }
        else if stickY != .none { setHeld(.vertical(-stickY.step)) }
        else { setHeld(nil) }
    }

    /// A new direction moves at once, then repeats while it's held; letting go (or turning) stops the repeat.
    private func setHeld(_ action: Action?) {
        guard action != held else { return }
        held = action
        repeatTask?.cancel()
        repeatTask = nil
        guard let action else { return }
        handler?(action)
        repeatTask = Task { [weak self] in
            try? await Task.sleep(for: Self.repeatDelay)
            while !Task.isCancelled {
                guard let self, self.held == action else { return }
                self.handler?(action)
                try? await Task.sleep(for: Self.repeatInterval)
            }
        }
    }
}

/// A controller's charge, as the Dashboard shows it: a percentage and whether it's on the cable.
struct ControllerBattery: Equatable {
    let percent: Int
    let charging: Bool

    /// nil when GameController doesn't know the state — it reports a level of 0 then, which isn't a reading.
    init?(level: Float, state: GCDeviceBattery.State) {
        guard state != .unknown else { return nil }
        percent = Int((min(max(level, 0), 1) * 100).rounded())
        charging = state == .charging || state == .full
    }

    /// The SF Symbol for the level: the bolt while charging, otherwise the nearest quarter.
    var symbol: String {
        if charging { return "battery.100percent.bolt" }
        switch percent {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}

/// One axis of the left stick read as negative / positive / centred (named for the x axis; the y axis uses it
/// too), with hysteresis: it has to be pushed past `press` to count and
/// come back inside `release` to let go, so a stick resting near the threshold doesn't flicker between the two.
enum StickDirection: Equatable {
    case left, none, right

    static let press: Float = 0.6
    static let release: Float = 0.35

    var step: Int {
        switch self {
        case .left: -1
        case .none: 0
        case .right: 1
        }
    }

    func next(x: Float) -> StickDirection {
        switch self {
        case .none: x <= -Self.press ? .left : (x >= Self.press ? .right : .none)
        case .left: x > -Self.release ? (x >= Self.press ? .right : .none) : .left
        case .right: x < Self.release ? (x <= -Self.press ? .left : .none) : .right
        }
    }
}

/// The controller's battery at the Dashboard's foot: a controller, the battery, the percentage. Red at 15 % or
/// less while not charging.
struct DashboardBatteryIndicator: View {
    let battery: ControllerBattery

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "gamecontroller.fill").imageScale(.large)
            Image(systemName: battery.symbol)
                .imageScale(.large)
                .foregroundStyle(low ? Color.red : Color.white.opacity(0.8))
            Text(verbatim: "\(battery.percent)%")
                .monospacedDigit()
        }
        .font(.callout)
        .foregroundStyle(.white.opacity(0.8))
        .shadow(color: .black.opacity(0.6), radius: 6)
        .help(Text(battery.charging ? "Charging" : "Controller battery"))
    }

    private var low: Bool { !battery.charging && battery.percent <= 15 }
}

/// The on-screen hints for the connected controller's buttons, at the Dashboard's foot.
struct DashboardGamepadHints: View {
    let glyphs: DashboardGamepad.Glyphs

    var body: some View {
        HStack(spacing: 18) {
            hint(glyphs.play, "Play")
            hint(glyphs.details, "Details")
            hint(glyphs.settings, "Settings")
        }
        .font(.callout)
        .foregroundStyle(.white.opacity(0.8))
        .shadow(color: .black.opacity(0.6), radius: 6)
    }

    private func hint(_ symbol: String, _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            ControllerButtonGlyph(symbol: symbol)
            Text(label)
        }
    }
}

/// A controller button's symbol (`GCControllerElement.sfSymbolsName`). macOS draws a PlayStation pad's Options
/// button as a bare pill, but on the pad the pill has three short lines above it; those are added here, at the
/// height of the other buttons' symbols.
struct ControllerButtonGlyph: View {
    let symbol: String

    /// Whether `symbol` is the pill macOS gives a DualSense's (and DualShock 4's) Options button.
    ///
    /// The name changed under macOS 27.3: a DualSense's Options button now reports `line.3.horizontal.capsule`, a
    /// symbol the system doesn't have, so the hint drew nothing (measured 2026-12-20). Both names get the drawing.
    static func isPlayStationOptions(_ symbol: String) -> Bool {
        symbol.hasPrefix("capsule.portrait") || symbol.hasPrefix("line.3.horizontal.capsule")
    }

    /// `name` when it can be drawn — our own Options drawing, or a symbol the system has — else `fallback`.
    /// `Image(systemName:)` with an unknown name draws nothing, with no error.
    static func usable(_ name: String?, else fallback: String,
                       exists: (String) -> Bool = { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil })
        -> String {
        guard let name else { return fallback }
        return isPlayStationOptions(name) || exists(name) ? name : fallback
    }

    var body: some View {
        if Self.isPlayStationOptions(symbol) {
            // Lines AND pill drawn in ONE Canvas (the pill sized like the 12 pt `capsule.portrait` symbol), so a
            // single origin is pixel-rounded and they can't drift apart. Separate views didn't hold: SwiftUI rounds
            // each view's frame to the pixel on its own, so where the hint bar sits on a half-pixel (the Dashboard)
            // lines and pill rounded opposite ways — measured 1 px off. (The `line.3.horizontal` symbol was worse:
            // 13 px wide at 2x over a 22 px pill, odd on even.)
            // A Canvas clips to its bounds, and a bounds exactly the drawing's (19.75 pt tall) lost the pill's
            // bottom edge to pixel rounding — so it draws with a 1 pt margin that the negative padding takes back
            // out of the layout.
            let filled = symbol.hasSuffix(".fill")
            Canvas { context, _ in
                context.translateBy(x: 1, y: 1)
                for row in 0..<3 {
                    let line = CGRect(x: 2.5, y: CGFloat(row) * 1.5, width: 6, height: 0.75)
                    context.fill(Capsule().path(in: line), with: .foreground)
                }
                let pill = CGRect(x: 0, y: 5.75, width: 11, height: 14)
                if filled {
                    context.fill(Capsule().path(in: pill), with: .foreground)
                } else {
                    context.stroke(Capsule().path(in: pill.insetBy(dx: 0.5, dy: 0.5)), with: .foreground, lineWidth: 1)
                }
            }
            .frame(width: 13, height: 21.75)
            .padding(-1)
        } else {
            Image(systemName: symbol).imageScale(.large)
        }
    }
}
