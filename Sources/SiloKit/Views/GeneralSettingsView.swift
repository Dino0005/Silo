import SwiftUI
import AppKit

/// The **General** settings tab: Steam-bottle setup + tools, bottle location, and the inline updater.
struct GeneralSettingsView: View {
    @Environment(AppEnvironment.self) private var env

    /// Local "an update check is running" flag — drives the row's spinner/animation for the duration of
    /// the GitHub call.
    @ViewState private var isChecking = false
    /// The release notes shown in a sheet (What's New…), nil when none is open.
    @ViewState private var shownNotes: Updater.ReleaseNotes?
    @ViewState private var showingCaches = false

    var body: some View {
        Form {
            steamBottleSection
            bottleToolsSection
            bottlesSection
            shortcutsSection
            cachesSection
            updatesSection
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingCaches) { CacheManagerView() }
    }

    /// Cross-bottle / launcher preferences that aren't per-bottle. Retina/HiDPI is the common fix for
    /// wrong-sized game windows on Retina Macs; it's ONE preference written into every installed bottle, so
    /// it lives here rather than under either bottle. (Per-bottle Repair + Reveal are in each bottle's
    /// section above.)
    @ViewBuilder private var bottleToolsSection: some View {
        let configured = env.wineBinary != nil
        Section {
            Toggle(isOn: Binding(
                get: { env.backendSettings.config.retinaMode },
                set: { on in Task { await env.setSteamBottleRetina(on) } })) {
                Text("Retina / HiDPI mode")
                SettingsDescription("Games in the Steam bottle get the display's full Retina resolution instead of a scaled one. Try changing it if a game's window or text comes out the wrong size. Applies from the next launch.")
            }
                .disabled(!configured || env.bottleToolsBusy)
            if let message = env.bottleToolsMessage {
                Text(LocalizedStringKey(message)).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Preferences")
        }
    }

    /// Where *Create Shortcut* writes. Its own section, and deliberately not among the bottle preferences:
    /// those are disabled until Wine is configured, while writing a shortcut touches no bottle at all and
    /// the choice is meaningful from the first launch.
    @ViewBuilder private var shortcutsSection: some View {
        Section {
            Picker(selection: Binding(
                get: { env.backendSettings.config.shortcutsInApplications },
                set: { inApps in
                    env.backendSettings.config.shortcutsInApplications = inApps
                    Task { await env.backendSettings.save() }
                })) {
                Text("Desktop").tag(false)
                Text("Applications").tag(true)
            } label: {
                Text("Create shortcuts in")
                SettingsDescription("Where a game's Create Shortcut puts the app that starts it.")
            }
        } header: {
            Text("Shortcuts")
        }
    }

    /// Every game's caches in one list, uninstalled games' too (`CacheManagerView`).
    @ViewBuilder private var cachesSection: some View {
        Section {
            LabeledContent {
                Button("Manage Caches…") { showingCaches = true }
            } label: {
                Text("Game caches")
                SettingsDescription("The shaders each game compiled, and the caches left by games you uninstalled: see how much space they take and clear them.")
            }
        } header: {
            Text("Storage")
        }
    }

    /// Where Silo keeps its Wine bottles — movable to another disk / external drive.
    @ViewBuilder private var bottlesSection: some View {
        Section {
            // Like the Steam bottle's rows: what it is on the left, the current place and its buttons on the right.
            LabeledContent {
                VStack(alignment: .trailing, spacing: 8) {
                    Text(env.paths.bottlesRelocated ? env.paths.bottlesRoot.path : "Application Support (default)")
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if !env.bottles.busy {
                        HStack {
                            if env.paths.bottlesRelocated {
                                Button("Reset to Default") { Task { await env.bottles.resetBottlesLocation() } }
                            }
                            Button("Move…") {
                                if let dir = chooseDirectory(message: String(localized: "Choose a folder for Silo's bottles.")) {
                                    Task { await env.bottles.moveBottles(to: dir) }
                                }
                            }
                        }
                    }
                }
            } label: {
                Text("Location")
                SettingsDescription("Where Silo keeps every bottle: Steam, Media Foundation and those of non-Steam games. You can move them to a Silo Bottles folder wherever you choose, an external drive too (APFS or Mac OS Extended). Close games and Steam first.")
            }
            if env.paths.bottlesRelocated && !env.paths.bottlesRootReachable {
                Label("This location isn't reachable — is the drive connected?",
                      systemImage: "externaldrive.badge.exclamationmark")
                    .font(.caption).foregroundStyle(.orange)
            }
            if env.bottles.busy {
                if let fraction = env.bottles.progress, fraction > 0 {
                    ProgressView(value: fraction) {
                        Text("Moving bottles…")
                    } currentValueLabel: {
                        Text("\(Int(fraction * 100))%").foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(env.bottles.message ?? "Moving bottles…").foregroundStyle(.secondary)
                    }
                }
            } else {
                // The move action itself refuses (with a message) if a bottle is live — so the button stays
                // enabled rather than showing a nag that only refreshes on an incidental re-render.
                if let message = env.bottles.message {
                    Text(LocalizedStringKey(message)).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Bottles")
        }
    }

    /// Stand up the shared Steam bottle (real Windows Steam, signed into in-app) so Steamworks/DRM games run
    /// co-resident with a logged-in Steam client.
    @ViewBuilder private var steamBottleSection: some View {
        Section {
            SteamBottleControls(
                bottle: env.steamBottleVM,
                logWindowTitle: "Steam Bottle — Log")
            if !env.runtime.installedARM64.isEmpty { steamARM64Rows }
        } header: {
            Text("Steam bottle")
        }
    }

    /// Windows Steam on an imported ARM64 Wine (experimental): "Open Steam" and Play start the client in a bottle of its own
    /// for that Wine, copied from the Intel one the first time (`SteamClientARM64`).
    @ViewBuilder private var steamARM64Rows: some View {
        Picker(selection: Binding(
            get: { env.backendSettings.config.steamARM64Runtime },
            set: { name in
                env.backendSettings.config.steamARM64Runtime = name
                Task { await env.backendSettings.save() }
            })) {
            Text("Default Wine").tag(String?.none)
            ForEach(env.runtime.installedARM64, id: \.self) { name in
                Text("\(name.replacingOccurrences(of: "-", with: " ")) (ARM64, experimental)").tag(Optional(name))
            }
        } label: {
            Text("Windows Steam's Wine")
            if env.backendSettings.config.steamARM64Runtime.map(env.runtime.installedARM64.contains) != true {
                // The default (Intel) Wine: the ARM64 text below would describe a choice not made.
                SettingsDescription("With the default Wine, Windows Steam and its games run in the Steam bottle, translated by Rosetta. Choose an ARM64 Wine to run them in a bottle of its own on that Wine.")
            } else {
                SettingsDescription("An ARM64 Wine runs Windows Steam in a bottle of its own: copied from the Intel one the first time, when there is one (sign-in included, and that bottle stays as it is), otherwise created from scratch. Silo then starts Windows Steam games there too, on the same Wine and this x86 emulator unless a game's settings choose another (32-bit games always on FEX).")
            }
        }
        if let name = env.backendSettings.config.steamARM64Runtime, env.runtime.installedARM64.contains(name) {
            Picker("x86 emulator", selection: Binding(
                get: { env.backendSettings.config.steamARM64Emulator ?? .fex },
                set: { emulator in
                    env.backendSettings.config.steamARM64Emulator = emulator
                    Task { await env.backendSettings.save() }
                })) {
                ForEach(X86Emulator.allCases) { Text(verbatim: $0.displayName).tag($0) }
            }
        }
    }

    // MARK: - Updates

    @ViewBuilder private var updatesSection: some View {
        Section("Updates") {
            LabeledContent("Version", value: Silo.version)
            updateStatusRow
            releaseNotesRow
        }
        .sheet(item: $shownNotes) { notes in
            let isNewer = env.updates.updateCheck.map { $0.isNewer && $0.latestNotes == notes } ?? false
            ReleaseNotesSheet(notes: notes,
                              onUpdate: isNewer ? { env.updates.updateFromNotes() } : nil)
        }
    }

    /// What's New…: the new version's notes while an update is waiting, else the installed version's — so they can
    /// be read before updating, or afterwards. Hidden until a check has brought them.
    @ViewBuilder private var releaseNotesRow: some View {
        if let check = env.updates.updateCheck {
            if check.isNewer, let notes = check.latestNotes {
                LabeledContent {
                    Button("What's New…") { shownNotes = notes }
                } label: {
                    Text("What's new in version \(notes.version)")
                    SettingsDescription("Read what the new version brings before you update.")
                }
            } else if let notes = check.installedNotes {
                LabeledContent {
                    Button("What's New…") { shownNotes = notes }
                } label: {
                    Text("What's new in version \(notes.version)")
                    SettingsDescription("What changed in the version you have.")
                }
            }
        }
    }

    /// One self-contained row that morphs between states: tapping **Check Now** spins, then the result —
    /// up-to-date, or a new version with an **Update & Relaunch** action — cross-fades in.
    private var updateStatusRow: some View {
        HStack(spacing: 12) {
            phaseIcon
                .frame(width: 26, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(phase.title)
                    .fontWeight(.medium)
                    .contentTransition(.opacity)
                if let subtitle = phase.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                }
            }
            Spacer(minLength: 8)
            phaseAction
        }
        .padding(.vertical, 3)
        .animation(.smooth(duration: 0.32), value: phase)
    }

    /// A spinner while busy/checking, otherwise a hierarchical, tinted SF Symbol for the state.
    @ViewBuilder private var phaseIcon: some View {
        switch phase {
        case .busy:
            ProgressView().controlSize(.small)
        default:
            Image(systemName: phase.icon)
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(phase.tint)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    @ViewBuilder private var phaseAction: some View {
        switch phase {
        case .updateAvailable:
            Button { Task { await env.updates.installUpdate() } } label: {
                Label("Update & Relaunch", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .transition(.opacity)
        case .upToDate, .unknown:
            Button { Task { await runCheck() } } label: {
                Label("Check Now", systemImage: "arrow.clockwise")
            }
            .transition(.opacity)
        case .failed:
            Button("Retry") { Task { await env.updates.installUpdate() } }
                .transition(.opacity)
        case .busy:
            EmptyView()
        }
    }

    // MARK: - Phase

    /// The current visible state of the updater, derived from `env` + the local `isChecking`.
    private enum Phase: Equatable {
        case busy(String)                 // checking / downloading / installing — spinner + label
        case updateAvailable(String)      // a newer version is ready to install
        case upToDate                     // confirmed current
        case unknown                      // no successful check yet (e.g. offline at launch)
        case failed(String)               // an install attempt failed

        var title: LocalizedStringKey {
            switch self {
            case .busy(let label):      return LocalizedStringKey(label)
            case .updateAvailable(let v): return "Version \(v) is available"
            case .upToDate:             return "You're on the latest version"
            case .unknown:              return "Check for the latest version"
            case .failed:               return "Update failed"
            }
        }
        var subtitle: LocalizedStringKey? {
            switch self {
            case .failed(let message):  return LocalizedStringKey(message)   // crucial: why it failed
            default:                    return nil
            }
        }
        var icon: String {
            switch self {
            case .updateAvailable:      return "arrow.down.circle.fill"
            case .upToDate:             return "checkmark.circle.fill"
            case .unknown:              return "arrow.triangle.2.circlepath.circle"
            case .failed:               return "exclamationmark.triangle.fill"
            case .busy:                 return ""
            }
        }
        var tint: Color {
            switch self {
            case .updateAvailable:      return .accentColor
            case .upToDate:             return .green
            case .failed:               return .orange
            case .unknown, .busy:       return .secondary
            }
        }
    }

    private var phase: Phase {
        switch env.updates.updateState {
        case .downloading: return .busy("Downloading update…")
        case .installing:  return .busy("Installing update…")
        case .failed(let message): return .failed(message)
        case .idle:
            if isChecking { return .busy("Checking for updates…") }
            if let check = env.updates.updateCheck, check.isNewer { return .updateAvailable(check.latestVersion) }
            return env.updates.updateCheck != nil ? .upToDate : .unknown
        }
    }

    /// Run an update check; the spinner shows for exactly the real check duration, then the fresh
    /// `env.updates.updateCheck` cross-fades in. No artificial floor — nothing waits.
    private func runCheck() async {
        guard !isChecking else { return }
        isChecking = true
        await env.updates.checkForUpdate()
        isChecking = false
    }
}

/// The full control block the Steam bottle renders in Settings — Set up / Launch / Reset login / open log /
/// Repair (winecfg·regedit·control) / Reveal in Finder.
struct SteamBottleControls: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(AppEnvironment.self) private var env
    let bottle: SteamBottleViewModel
    /// Title of the log window — kept distinct so open log windows are identifiable.
    let logWindowTitle: String

    var body: some View {
        // Each row as in System Settings: what it is and what it does on the left, a short button on the right.
        LabeledContent {
            Button("Set up") { Task { await bottle.setUp() } }
                .disabled(!bottle.canSetUp)
        } label: {
            Text("Bottle setup")
            SettingsDescription("Creates the bottle and installs Steam with what games need: fonts, Visual C++, d3dcompiler. Parts already there are skipped, so it also finishes an interrupted setup.")
        }
        LabeledContent {
            Button("Launch") { Task { await bottle.launchSteam() } }
                .disabled(bottle.busy || !bottle.steamInstalled)
        } label: {
            Text("Steam")
            SettingsDescription("Opens the bottle's Steam, to sign in and install games. Games you start from the Library open it by themselves.")
        }
        LabeledContent {
            Button("Reset") { Task { await bottle.resetLogin() } }
                .disabled(bottle.busy || !bottle.steamInstalled)
        } label: {
            Text("Steam login")
            SettingsDescription("Forgets the saved login, so Steam asks you to sign in at its next start. For a login that won't go through, or to change account.")
        }
        LabeledContent {
            Button("Open") {
                openWindow(id: LogTarget.windowID, value: LogTarget(title: logWindowTitle, url: bottle.actingBottle.logURL))
            }
        } label: {
            Text("Bottle log")
            SettingsDescription("What Steam and Wine wrote while running in the bottle. Useful when something goes wrong.")
        }
        LabeledContent {
            // Two rows of two: four across truncates every label in the settings pane's width. A Grid, not two
            // HStacks, so the columns line up — and `fixedSize` makes each column as wide as its longest
            // button, which the `maxWidth: .infinity` labels then fill: both buttons of a column are equal.
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Button { Task { await env.openWineTool("winecfg") } } label: {
                        Text("Wine Config").frame(maxWidth: .infinity)
                    }
                    Button { Task { await env.openWineTool("regedit") } } label: {
                        Text("Registry").frame(maxWidth: .infinity)
                    }
                }
                GridRow {
                    Button { Task { await env.openWineTool("control") } } label: {
                        Text("Control Panel").frame(maxWidth: .infinity)
                    }
                    // Straight to joy.cpl: the panel people actually come here for, without the grid.
                    Button { Task { await env.openWineTool("control", arguments: ["joy.cpl"]) } } label: {
                        Text("Game Controllers…").frame(maxWidth: .infinity)
                    }
                }
            }
            .fixedSize()
            .disabled(!bottle.canOpenWineTools)
        } label: {
            Text("Repair")
            SettingsDescription("Settings panels opened inside the bottle: Wine's configuration, the Windows registry, the Control Panel, and the game controllers the bottle sees.")
        }
        LabeledContent {
            Button("Show in Finder") {
                // The bottle Settings acts on (the ARM64 Wine's when chosen), as the buttons above.
                NSWorkspace.shared.activateFileViewerSelecting([SteamBottleViewModel.finderTarget(for: bottle.actingBottle.prefix)])
            }
        } label: {
            Text("Bottle folder")
            SettingsDescription("Shows in the Finder the Silo folder that holds the Steam bottle.")
        }
        if bottle.busy {
            ProgressView().controlSize(.small)     // indeterminate (warm-up / install / other work)
        }
        if !bottle.status.isEmpty {
            Text(bottle.status).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The secondary line under a settings row's title: what the row does, in a sentence or two.
struct SettingsDescription: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
