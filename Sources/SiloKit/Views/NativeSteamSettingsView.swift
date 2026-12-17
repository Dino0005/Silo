import SwiftUI
import AppKit

/// The **Steam for macOS** settings tab (`NativeSteamSettingsModel`): play Windows games from macOS Steam through Silo.
struct NativeSteamSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @ViewState private var model = NativeSteamSettingsModel()
    @ViewState private var confirmingBottleRemoval = false
    /// "Use Steam for macOS in Silo" (`MacSteamHandoff`): the library's Steam actions go to macOS Steam.
    @AppStorage(MacSteamHandoff.optionKey) private var playViaMacSteam = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { model.status.enabled },
                                     set: { on in Task {
                                         await model.setEnabled(on)
                                         // Just switched on: "Steam (Silo)" has no grant yet — the library's guide
                                         // shows how to give it (macOS 27.3 no longer asks by itself).
                                         if on, model.status.enabled { await env.checkSteamLauncherAccess() }
                                     } })) {
                    Text("Use Steam for macOS")
                    SettingsDescription("Play your Windows games from Steam for macOS: Silo installs “Steam (Silo)” in your Applications folder — open Steam from there — and becomes Steam’s compatibility tool for every Windows game.")
                }
                // Off and no macOS Steam on this Mac: nothing to switch on yet. Once on, it can always be turned off.
                .disabled(model.isWorking || (!model.status.enabled && !model.status.steamInstalled))
                if !model.status.enabled && !model.status.steamInstalled {
                    LabeledContent {
                        Link("Download Steam", destination: URL(string: "https://store.steampowered.com/about/")!)
                    } label: {
                        Text("Steam for macOS isn't installed")
                        SettingsDescription("Install Steam for Mac from Valve, open it once and sign in, then turn this on.")
                    }
                }
                // Only once Steam for macOS is on: it's what the library would hand its games to.
                if model.status.enabled {
                    Toggle(isOn: $playViaMacSteam) {
                        Text("Use Steam for macOS in Silo")
                        SettingsDescription("Play, the Steam button and Uninstall in Silo's library go through Steam for macOS — opened as “Steam (Silo)” when it's closed — instead of Silo's Windows Steam. The two share one library.")
                    }
                    .disabled(model.isWorking)
                }
                if model.isWorking {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Working…").font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let message = model.message {
                    Text(LocalizedStringKey(message)).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Steam for macOS")
            } footer: {
                Text("When you turn this on, Silo shows how to allow “Steam (Silo)” under Privacy & Security → System & App Protection Override — without it the DualSense doesn’t work through Steam Input. After a Silo update that changes the app, Silo asks again. Turning this off needs Steam closed; Windows games stay protected until you remove their library from Steam.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Status") {
                statusRow("Steam (Silo)", model.status.launcherApp)
                statusRow("Compatibility tool “Silo”", model.status.tool)
                statusRow("Protection of Windows games", model.status.guardAgent)
                if let bridge = model.status.wineBridge {
                    LabeledContent("Wine for Steam games") {
                        Label(bridge ? "Installed" : "Reinstall Wine",
                              systemImage: bridge ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(bridge ? .green : .orange)
                    }
                    if !bridge {
                        Text("The installed Wine is older than the bridge Steam for macOS uses, so games started from Steam won't open. Remove Wine in Settings → Wine and install it again.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                LabeledContent("Games using Silo") { Text("\(model.status.gamesOnTool)").foregroundStyle(.secondary) }
            }

            if model.status.bottles {
                Section {
                    Button("Delete the bottles too…", role: .destructive) { confirmingBottleRemoval = true }
                        .disabled(model.status.enabled || model.isWorking)
                } header: {
                    Text("Bottles")
                } footer: {
                    Text("The bottles Silo uses for games started from Steam for macOS. They hold the saves of games without Steam Cloud. Available once Steam for macOS is off.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refresh() }
        // Installed while Settings was open (Steam's installer, then back to Silo): the switch follows.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
        .confirmationDialog("Delete the Steam for macOS bottles?", isPresented: $confirmingBottleRemoval) {
            Button("Delete", role: .destructive) { model.deleteBottles() }
        } message: {
            Text("Saves of games without Steam Cloud are lost. This can't be undone.")
        }
    }

    private func statusRow(_ title: LocalizedStringKey, _ on: Bool) -> some View {
        LabeledContent(title) {
            Label(on ? "Installed" : "Not installed", systemImage: on ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(on ? .green : .secondary)
        }
    }
}
