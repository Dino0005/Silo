import SwiftUI

/// A presentational row for a single installed runtime (Wine or GPTK): a default-state checkmark, the
/// title with optional warning/subtitle, and Set-default / remove actions. Plain data + closures only.
struct RuntimeInstallRow: View {
    let title: String
    let warning: String?
    let subtitle: String?
    let isDefault: Bool
    let canSetDefault: Bool
    let onSetDefault: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isDefault ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isDefault ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let warning {
                    Text(warning).font(.caption).foregroundStyle(.orange)
                }
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            if isDefault {
                Text("Default").font(.caption2).foregroundStyle(.green)
            } else {
                Button("Set default", action: onSetDefault).disabled(!canSetDefault)
            }
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
        }
    }
}

/// The "Installed X" list shared by the Wine + DXMT settings tabs: one `RuntimeInstallRow` per install
/// (Set-default / Remove), or an empty-state row. Reads everything from the runtime VM.
struct RuntimeInstalledSection: View {
    let title: LocalizedStringKey
    @Bindable var vm: RuntimeViewModel
    @ViewState private var removal: WineRemoval?

    var body: some View {
        Section(title) {
            if vm.installed.isEmpty {
                Text("None installed.").foregroundStyle(.secondary)
            } else {
                ForEach(vm.installed) { install in
                    RuntimeInstallRow(
                        title: install.displayName,
                        warning: install.isUsable ? nil : vm.unusableWarning,
                        subtitle: nil,
                        isDefault: vm.isDefault(install),
                        canSetDefault: install.isUsable,
                        onSetDefault: { vm.setDefault(install) },
                        onRemove: {
                            Task {
                                removal = await WineRemoval.ask(vm: vm, name: install.name, title: install.displayName) {
                                    await vm.remove(install)
                                }
                            }
                        })
                }
            }
        }
        .wineRemovalConfirmation($removal)
    }
}

/// A Wine removal waiting for the user's answer: the bottles made only for that Wine go with it
/// (`RuntimeManager.bottles(ofWine:)`), and they hold saves and Steam's sign-in.
struct WineRemoval: Identifiable {
    let id = UUID()
    let title: String
    let bottles: [String]
    let perform: @MainActor () async -> Void

    /// Removes at once when the Wine has no bottles of its own (as before); otherwise returns the question to ask.
    @MainActor
    static func ask(vm: RuntimeViewModel, name: String, title: String,
                    perform: @escaping @MainActor () async -> Void) async -> WineRemoval? {
        let bottles = await vm.bottlesRemoved(with: name)
        guard !bottles.isEmpty else { await perform(); return nil }
        return WineRemoval(title: title, bottles: bottles, perform: perform)
    }
}

extension View {
    /// The question before a `WineRemoval`.
    func wineRemovalConfirmation(_ removal: Binding<WineRemoval?>) -> some View {
        // `presenting:` so the button gets the removal: SwiftUI clears the binding before a button's action runs.
        confirmationDialog(Text("Remove \(removal.wrappedValue?.title ?? "")?"),
                           isPresented: Binding(get: { removal.wrappedValue != nil },
                                                set: { if !$0 { removal.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: removal.wrappedValue) { pending in
            Button("Remove", role: .destructive) { Task { await pending.perform() } }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("These bottles were made for this Wine and are deleted with it, together with the saves of the games played there:\n\(pending.bottles.joined(separator: "\n"))")
        }
    }
}
