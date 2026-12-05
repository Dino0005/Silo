import SwiftUI

/// A controller's cursor through a game's settings sheet. macOS's own keyboard focus skips switches and pop-up
/// menus unless Full Keyboard Access is on, so a controller can't just drive Tab: each option registers here
/// (`gamepadOption`), the D-pad moves a highlight from option to option in their on-screen order, A (or
/// left/right) changes the highlighted one, Options saves.
///
/// Switches and pickers only: text fields, the colour well and the buttons that open panels need a keyboard
/// or a mouse anyway.
@MainActor @Observable
final class GamepadFormCursor {
    /// What a registered option does when changed: a switch flips, a picker steps through its choices.
    struct Option {
        let change: (Int) -> Void
    }

    private(set) var current: String?
    /// The controller's button symbols while one is connected (set by the Dashboard). The highlight and the
    /// sheet's hints only show then — with a mouse, nothing changes.
    var glyphs: DashboardGamepad.Glyphs?
    /// The open sheet's Save, registered by the sheet while it's up.
    @ObservationIgnored var saveAction: (() -> Void)?

    @ObservationIgnored private var options: [String: Option] = [:]
    @ObservationIgnored private var positions: [String: CGFloat] = [:]

    var isActive: Bool { glyphs != nil }

    func register(_ id: String, _ option: Option) { options[id] = option }

    func unregister(_ id: String) {
        options[id] = nil
        positions[id] = nil
        if current == id { current = nil }
    }

    func setPosition(_ id: String, _ y: CGFloat) { positions[id] = y }

    /// The options top to bottom, as laid out (ties — same row — by id, to stay stable).
    private var ordered: [String] {
        options.keys.sorted { a, b in
            let ya = positions[a] ?? .infinity, yb = positions[b] ?? .infinity
            return ya != yb ? ya < yb : a < b
        }
    }

    func move(_ step: Int) {
        current = FormCursorOrder.next(current: current, in: ordered, step: step)
    }

    /// Left/right: a picker steps back or forward, a switch flips.
    func adjust(_ step: Int) {
        guard let current, let option = options[current] else { return }
        option.change(step)
    }

    /// A: a switch flips, a picker moves to its next choice. With nothing highlighted yet, it highlights the first.
    func activate() {
        guard let current, let option = options[current] else { move(1); return }
        option.change(1)
    }

    func save() { saveAction?() }

    /// A sheet closed: nothing stays highlighted for the next one.
    func reset() {
        current = nil
        saveAction = nil
    }
}

/// Pure helpers behind the cursor, kept apart so they can be tested without a view.
enum FormCursorOrder {
    /// The option `step` places away from `current` in `ids`, clamped to the ends. With no current one (or one
    /// that's gone), the first.
    static func next(current: String?, in ids: [String], step: Int) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let index = ids.firstIndex(of: current) else { return ids.first }
        return ids[min(max(index + step, 0), ids.count - 1)]
    }

    /// The choice `step` places away from `value`, wrapping round — a picker's left/right and A.
    static func cycle<T: Equatable>(_ choices: [T], from value: T, step: Int) -> T {
        guard !choices.isEmpty else { return value }
        let index = choices.firstIndex(of: value) ?? 0
        let count = choices.count
        return choices[((index + step) % count + count) % count]
    }
}

extension View {
    /// A switch the controller can reach and flip (see `GamepadFormCursor`).
    func gamepadOption(_ id: String, isOn: Binding<Bool>) -> some View {
        modifier(GamepadOptionModifier(id: id, revision: 0, option: .init { _ in isOn.wrappedValue.toggle() }))
    }

    /// A picker the controller can reach and step through `choices` (in the order the menu shows them).
    func gamepadOption<T: Hashable>(_ id: String, selection: Binding<T>, choices: [T]) -> some View {
        modifier(GamepadOptionModifier(id: id, revision: choices.hashValue, option: .init { step in
            selection.wrappedValue = FormCursorOrder.cycle(choices, from: selection.wrappedValue, step: step)
        }))
    }

    /// Keeps the controller's highlighted option in view: wrap the sheet's Form with it.
    func gamepadScrollsToOption() -> some View {
        modifier(GamepadScrollModifier())
    }

    /// The controller's hints at the foot of a settings sheet, while one is connected.
    func gamepadSheetHints() -> some View {
        modifier(GamepadSheetHintsModifier())
    }
}

private struct GamepadOptionModifier: ViewModifier {
    @Environment(GamepadFormCursor.self) private var cursor: GamepadFormCursor?
    let id: String
    /// Changes when a picker's choices do (an executable list arriving later), so the option registers again.
    let revision: Int
    let option: GamepadFormCursor.Option

    func body(content: Content) -> some View {
        content
            .id(id)
            .onAppear { cursor?.register(id, option) }
            .onChange(of: revision) { _, _ in cursor?.register(id, option) }
            .onDisappear { cursor?.unregister(id) }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
                cursor?.setPosition(id, y)
            }
            .overlay {
                if let cursor, cursor.isActive, cursor.current == id {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(-5)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct GamepadScrollModifier: ViewModifier {
    @Environment(GamepadFormCursor.self) private var cursor: GamepadFormCursor?

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: cursor?.current) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

private struct GamepadSheetHintsModifier: ViewModifier {
    @Environment(GamepadFormCursor.self) private var cursor: GamepadFormCursor?

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let glyphs = cursor?.glyphs {
                HStack(spacing: 16) {
                    hint("dpad.up.filled", "Move")
                    hint(glyphs.play, "Change")
                    hint(glyphs.back, "Cancel")
                    hint(glyphs.settings, "Save")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
    }

    private func hint(_ symbol: String, _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).imageScale(.large)
            Text(label)
        }
    }
}
