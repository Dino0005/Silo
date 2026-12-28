import SwiftUI

/// The "Wine" tab: install the latest prebuilt Wine (from Silo's CI releases) and manage installs.
struct WineDownloadView: View {
    @Environment(AppEnvironment.self) private var env
    @ViewState private var removal: WineRemoval?
    /// An import from CrossOver waiting for the licence notice's OK.
    @ViewState private var crossOverImport: CrossOverImport?

    var body: some View {
        @Bindable var vm = env.runtime
        Form {
            Section {
                Button {
                    Task { await vm.installLatest() }
                } label: {
                    Label("Install latest Wine", systemImage: "arrow.down.circle")
                }
                .disabled(vm.isInstalling)
                // Offered whenever CrossOver is installed, not just during onboarding: after a CrossOver
                // update this is how you pick the new one up. The runtime is named after the version, so
                // importing again installs alongside instead of replacing.
                if let offer = vm.crossOverWine {
                    Button {
                        crossOverImport = CrossOverImport { await vm.importFromCrossOver() }
                    } label: {
                        Label(String(localized: "Import Wine from CrossOver \(offer.version)"),
                              systemImage: "square.and.arrow.down.on.square")
                    }
                    .disabled(vm.isInstalling)
                }
                // CrossOver's preview (27): its Intel Wine is a runtime like CrossOver 26's; its ARM64 Wine is
                // kept apart (below) — Silo can't run a game with it yet.
                if let preview = vm.crossOverPreview {
                    Button {
                        crossOverImport = CrossOverImport { await vm.importFromCrossOverPreview(arm64: false) }
                    } label: {
                        Label(String(localized: "Import Intel Wine from CrossOver Preview \(preview.version)"),
                              systemImage: "square.and.arrow.down.on.square")
                    }
                    .disabled(vm.isInstalling)
                    if preview.hasARM64 {
                        Button {
                            crossOverImport = CrossOverImport { await vm.importFromCrossOverPreview(arm64: true) }
                        } label: {
                            Label(String(localized: "Import ARM64 Wine from CrossOver Preview \(preview.version)"),
                                  systemImage: "cpu")
                        }
                        .disabled(vm.isInstalling)
                    }
                }
                if vm.isInstalling { ProgressView().controlSize(.small) }
            } header: {
                Text("Wine")
            }

            RuntimeInstalledSection(title: "Installed Wine", vm: vm)

            if !vm.installedARM64.isEmpty {
                Section {
                    ForEach(vm.installedARM64, id: \.self) { name in
                        HStack {
                            Text(verbatim: name.replacingOccurrences(of: "-", with: " "))
                            Spacer()
                            Button(role: .destructive) {
                                Task {
                                    removal = await WineRemoval.ask(
                                        vm: vm, name: name, title: name.replacingOccurrences(of: "-", with: " ")
                                    ) { await vm.removeARM64(name) }
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove")
                            .disabled(vm.isInstalling)
                        }
                    }
                } header: {
                    Text("ARM64 Wine (experimental)")
                } footer: {
                    Text("Used only by the games, and the Windows Steam client, set to it in their settings.")
                }
            }

        }
        .formStyle(.grouped)
        .wineRemovalConfirmation($removal)
        .crossOverLicenceConfirmation($crossOverImport)
        .settingsStatusBar(vm.statusMessage)
        .task { await vm.refresh() }
    }
}
