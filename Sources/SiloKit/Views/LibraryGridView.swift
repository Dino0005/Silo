import SwiftUI
import AppKit

/// The Library: Steam games installed in the bottle (launched co-resident with its Steam client on the
/// backend Silo resolves per game) plus any manual non-Steam `.exe` games, or the first-run onboarding
/// until Wine + GPTK + the Steam bottle are ready.
struct LibraryGridView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openSettings) private var openSettings
    /// False while another app is frontmost: the toolbar's SF Symbols fade then, the full-colour Steam logo must too.
    @Environment(\.appearsActive) private var appearsActive
    @ViewState private var settingsTarget: SteamApp?
    @ViewState private var manualSettingsTarget: ManualGame?
    @ViewState private var manualDetailTarget: ManualGame?
    @ViewState private var detailTarget: SteamApp?
    @ViewState private var showAddGame = false
    /// The user has dismissed the first-run onboarding. Kept SEPARATE from `setupComplete` so finishing the
    /// required steps doesn't yank the user straight into the library — they click "Done" when ready.
    /// Persisted so it doesn't reappear.
    @AppStorage("onboardingDone") private var onboardingDone = false
    /// The toolbar filter (All / Steam / Non-Steam), remembered across launches.
    @AppStorage("libraryKindFilter") private var kindFilter: LibraryKindFilter = .all
    /// The tile layout (Classic / Icons / Portrait), remembered across launches.
    @AppStorage(TileStyle.storageKey) private var tileStyle: TileStyle = .classic
    /// The system's light/dark setting, for the styles other than the Dashboard (see `preferredColorScheme`).
    @ViewState private var systemScheme = SystemColorScheme()
    /// The controller's cursor through a settings sheet (Dashboard only — that's where the controller is read).
    @ViewState private var formCursor = GamepadFormCursor()
    /// "Not Now" on the Rosetta prompt — for this session only, so it asks again at the next launch.
    @ViewState private var rosettaPromptDismissed = false
    /// Steam's loading animation, read from the bottle's Steam install (never bundled — it's Valve's).
    @ViewState private var throbber: SteamThrobber.Animation?
    private static let throbberSize: CGFloat = 26
    /// The static Steam logo (`steam.pdf` has almost no margin): a little above the 16-pt SF Symbols
    /// next to it, which read as heavier than the thin-lined logo at the same size.
    private static let steamIconSize: CGFloat = 19
    /// The faint white ring around the static logo, included in `steamIconSize`.
    private static let steamRing: CGFloat = 1

    var body: some View {
        @Bindable var lib = env.gameLibrary
        @Bindable var updates = env.updates
        // Compute the filter+sort ONCE; reused by the subtitle count + the grid.
        let shown = LibraryEntry.merged(steam: lib.filtered, manual: lib.filteredManual, filter: kindFilter,
                                        lastPlayed: lib.lastPlayed)
        let showLibrary = env.setupComplete && onboardingDone
        Group {
            if env.bottlesDisconnected {
                BottlesDisconnectedView()          // a relocated drive is unplugged — reconnect, not re-setup
            } else if showLibrary {
                grid(lib, entries: shown)
                    // A waiting update's notes, opened by bootstrap once per launch (not over onboarding).
                    .sheet(item: $updates.launchNotes) { notes in
                        ReleaseNotesSheet(notes: notes, onUpdate: { env.updates.updateFromNotes() })
                    }
            } else {
                OnboardingView()
            }
        }
        .navigationTitle("Library")
        // The Dashboard is dark whatever the system setting; without this the window's title ("Library",
        // the game count) stayed black on its dark backdrop. Always an EXPLICIT scheme, never nil: going from
        // `.dark` back to nil left SwiftUI's colour scheme dark in a light window (the other styles came back
        // white on white), and setting the NSWindow's appearance directly fought SwiftUI, which owns it —
        // measured: >1300 resets in 6 s. So the other styles get the system's own scheme, followed live.
        .preferredColorScheme(showLibrary && tileStyle == .dashboard ? .dark : systemScheme.scheme)
        // Loaded ahead of the first click, and retried at each launch until Steam is installed.
        .task(id: lib.isSteamLaunching) {
            guard showLibrary, throbber == nil else { return }
            throbber = await SteamThrobber.load(steamDir: env.paths.steamBottleClientDir,
                                                pointSize: Self.throbberSize)
        }
        // Each control is a ToolbarItem rather than a bare view. The shared glass background — the capsule
        // these sit in — is given to ITEMS in the same logical grouping, and what separates one grouping
        // from the next is a ToolbarSpacer.
        //
        // The capsule going missing was NOT this code, though: the binary declared the wrong SDK, so
        // macOS drew the whole window in the compatibility appearance and never consulted any of it. See
        // `Scripts/platform-version.sh`. This form is the documented one and stays.
        .toolbar {
            if showLibrary {
                // In a group of its own, ahead of the Steam / Add / Refresh capsule.
                ToolbarItem { filterMenu }
                if #available(macOS 26, *) {
                    ToolbarSpacer(.fixed)
                }
                ToolbarItem {
                    openSteamControl(lib) {
                        Label {
                            Text("Open Steam")
                        } icon: {
                            // While Steam is starting the logo becomes Steam's own loading animation (or a
                            // spinner when it can't be read), so the click visibly took — a slow start after a
                            // runtime change otherwise looked like a missed click.
                            if lib.isSteamLaunching {
                                if let throbber {
                                    // Larger than the static logo: the animation's frame leaves room
                                    // around the logo for the arcs (the logo is 72% of it), so at 26 pt
                                    // its logo is the static icon's 19 pt and only the arcs are added.
                                    // Laid out at the static logo's size, the arcs spilling outside it: the
                                    // button keeps its width, so the capsule around it doesn't grow while
                                    // Steam starts (a box as wide as the animation would also make the hover
                                    // highlight a capsule instead of a circle).
                                    SteamThrobberView(animation: throbber)
                                        .frame(width: Self.throbberSize, height: Self.throbberSize)
                                        .frame(width: Self.steamIconSize, height: Self.steamIconSize)
                                } else {
                                    ProgressView().controlSize(.small).frame(width: 16, height: 16)
                                }
                            } else {
                                steamIcon
                                    .resizable()
                                    .interpolation(.high)
                                    .antialiased(true)
                                    .scaledToFit()
                                    // On a faint white disc a little larger than the logo: the logo's white
                                    // arm runs out of its circle on the left, and against the grey capsule
                                    // that read as a circle cut off. With the ring the circle is whole — the
                                    // same thin light ring the loading animation draws.
                                    .frame(width: Self.steamIconSize - 2 * Self.steamRing,
                                           height: Self.steamIconSize - 2 * Self.steamRing)
                                    .padding(Self.steamRing)
                                    .background(Circle().fill(.white.opacity(0.75)))
                                    // An image keeps its colours when the window goes inactive (only template
                                    // symbols are dimmed by the system), so fade it like the buttons next to it.
                                    .opacity(appearsActive ? 1 : 0.45)
                            }
                        }
                    }
                        .disabled(lib.isSteamLaunching)   // a second click while it starts would do nothing anyway
                        .help(lib.isSteamLaunching ? Text("Starting Steam…")
                              : Text("Open a Steam bottle to browse and install games"))
                }
                ToolbarItem {
                    Button { showAddGame = true } label: { Label("Add Game", systemImage: "plus") }
                        .help("Add a non-Steam .exe game")
                }
                ToolbarItem {
                    Button { Task { await lib.refresh() } } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
            } else if env.setupComplete {
                // Required steps done — let the user finish on their terms.
                ToolbarItem {
                    Button { onboardingDone = true } label: {
                        Label("Done", systemImage: "checkmark.circle.fill")
                    }
                        .buttonStyle(.borderedProminent).tint(.green)
                        .help("Finish setup and go to your library")
                }
            }
            ToolbarItem {
                Button { openSettings() } label: { Label("Settings", systemImage: "gearshape") }
                    // Quiet on its own, which is why it comes with the status line — but unlike that line
                    // it doesn't go away, so it's still there next time the app is opened.
                    // "!" rather than a count: there's one thing to do, not a number of items to tally,
                    // and a "1" makes you look for what it's counting.
                    .badge(env.updates.updateCheck?.isNewer == true ? Text("!") : nil)
            }
            // Ends the group here, so the search field sits in its own section instead of joining this one.
            // Gated: the spacer arrived with macOS 26, and Silo still runs on 15, where there is no shared
            // background for it to delimit anyway.
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed)
            }
        }
        // Onboarding and library alike: without Rosetta, setup can't boot a bottle and no game can start.
        .alert("Rosetta is required", isPresented: Binding(
            get: { env.didBootstrap && env.rosettaMissing && !env.rosettaInstalling && !rosettaPromptDismissed },
            set: { if !$0 { rosettaPromptDismissed = true } })) {
            // Re-armed after the attempt: if it failed, the prompt comes back carrying the reason.
            Button("Install") { Task { await env.installRosetta(); rosettaPromptDismissed = false } }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text(env.rosettaMessage ?? String(localized: "Silo's Wine is Intel software, and macOS needs Rosetta to translate it. Silo can install it now with Apple's own installer."))
        }
        // Back to Silo after playing from Steam for macOS: that launch wrote its play date in another process, so
        // Recently Played and "Last played" pick it up now instead of at the next Refresh.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard showLibrary else { return }
            Task { await lib.refreshPlayDates() }
        }
        // "Steam (Silo)" without its privacy grant: macOS 27.3 doesn't ask for it, so Silo guides the user.
        .sheet(isPresented: Binding(
            get: { env.didBootstrap && env.steamLauncherNeedsAccess },
            set: { if !$0 { env.steamLauncherNeedsAccess = false } })) { SteamLauncherAccessSheet() }
        .sheet(isPresented: $showAddGame) { AddGameSheet() }
        .sheet(item: $settingsTarget, onDismiss: { formCursor.reset() }) { GameSettingsSheet(game: $0) }
        .sheet(item: $manualSettingsTarget, onDismiss: { formCursor.reset() }) { ManualGameSettingsSheet(game: $0) }
        .sheet(item: $detailTarget, onDismiss: { formCursor.reset() }) { game in
            GameDetailView(game: game, onSettings: { detailTarget = nil; settingsTarget = game })
        }
        .sheet(item: $manualDetailTarget, onDismiss: { formCursor.reset() }) { game in
            ManualGameDetailView(game: game,
                                 onSettings: { manualDetailTarget = nil; manualSettingsTarget = game })
        }
        .navigationSubtitle(showLibrary ? subtitle(shown.count) : "")
        .searchable(text: $lib.searchText, placement: .toolbar, prompt: "Search games")
        // Last, so the sheets presented above get it too.
        .environment(formCursor)
    }

    /// The subtitle next to the "Library" title: the game count, plus a small "Update available" note to
    /// its right when a newer release exists (apply it in Settings → General → Updates).
    private func subtitle(_ count: Int) -> String {
        let games = gameCountLabel(count)
        guard let update = env.updates.updateCheck, update.isNewer else { return games }
        let updateText = isItalianLocale
            ? "Aggiornamento \(update.latestVersion) disponibile"
            : "Update \(update.latestVersion) available"
        return "\(games)   ·   \(updateText)"
    }

    /// "1 game" / "N games" (or "1 gioco" / "N giochi") — singular only when exactly one.
    private func gameCountLabel(_ count: Int) -> String {
        if isItalianLocale {
            return count == 1 ? "1 gioco" : "\(count) giochi"
        }
        return "\(count) \(count == 1 ? "game" : "games")"
    }

    /// Direct locale check (rather than routing through Localizable.strings) because this builds a plain
    /// String for .navigationSubtitle, not a SwiftUI Text — LocalizedStringKey's automatic %@ /%ld/%lld
    /// interpolation formatting for numeric values isn't practical to hand-verify without a compiler here.
    private var isItalianLocale: Bool {
        Locale.preferredLanguages.first?.hasPrefix("it") ?? false
    }

    /// The filter menu: which kind of game the grid shows. The icon fills in while a filter other than
    /// All is on, so a shorter list never looks like games went missing.
    private var filterMenu: some View {
        Menu {
            Picker("Show", selection: $kindFilter) {
                Text("All").tag(LibraryKindFilter.all)
                Text("Steam").tag(LibraryKindFilter.steam)
                Text("Non-Steam").tag(LibraryKindFilter.nonSteam)
                Text("Recently Played").tag(LibraryKindFilter.recent)
            }
            .pickerStyle(.inline)
            Picker("Tile Style", selection: $tileStyle) {
                Text("Classic").tag(TileStyle.classic)
                Text("Icons").tag(TileStyle.icons)
                Text("Portrait").tag(TileStyle.portrait)
                Text("Dashboard").tag(TileStyle.dashboard)
            }
            .pickerStyle(.inline)
        } label: {
            Label("Filter", systemImage: kindFilter == .all ? "line.3.horizontal.decrease"
                                                            : "line.3.horizontal.decrease.circle.fill")
        }
        .help("Filter games")
    }

    /// "Open Steam" — opens the bottle's Steam client so the user can browse + install games.
    @ViewBuilder
    private func openSteamControl<L: View>(
        _ lib: GameLibraryViewModel, @ViewBuilder label: () -> L) -> some View {
        Button { Task { await lib.openSteam() } } label: { label() }
    }

    /// The Steam logo for the toolbar button, loaded from a file URL + NSImage rather than the
    /// string-based Image(_:bundle:) lookup — that lookup is built for Asset Catalog entries and is
    /// unreliable for a loose (non-catalog) SwiftPM resource file, which is what a pure-SwiftPM package
    /// (no Xcode project, no actool) produces. PDF (not PNG): NSToolbar rasterizes bitmap toolbar icons
    /// once internally at a fixed size regardless of source resolution — a raster PNG came out pixelated
    /// even at 512x512, matching how SF Symbols (vector) stay crisp while bitmap custom icons don't.
    /// A PDF is vector data straight through, so there's no fixed-resolution rasterization step to lose
    /// quality at.
    ///
    /// Deliberately NOT `Bundle.module`. SwiftPM's generated accessor tries `Bundle.main.bundleURL +
    /// "Silo_SiloKit.bundle"` and then the absolute path of the build directory of whoever compiled — and
    /// `fatalError`s when neither exists. In a shipped app neither does: `Bundle.main.bundleURL` is
    /// `Silo.app` while the bundle sits under `Contents/Resources`, and the build path belongs to another
    /// machine. The app therefore died the moment the toolbar drew this icon — everywhere except on the
    /// Mac that built it, where the build path happened to resolve.
    ///
    /// Looking the file up directly covers every real case and cannot terminate the process.
    private var steamIcon: Image {
        if let url = Self.steamIconURL, let nsImage = NSImage(contentsOf: url) {
            return Image(nsImage: nsImage)
        }
        return Image(systemName: "cart")   // last resort; unreachable in app, local build, or swift run
    }

    /// The three places `steam.pdf` can actually be, checked in order of how the app is run.
    private static let steamIconURL: URL? = {
        let fm = FileManager.default
        // 1. A shipped app: build-app.sh copies SiloKit's resources straight into Contents/Resources.
        if let url = Bundle.main.url(forResource: "steam", withExtension: "pdf") { return url }
        // 2. The same app, via the nested SwiftPM bundle that build-app.sh also copies.
        // 3. `swift run` in development: the bundle sits next to the built executable.
        for root in [Bundle.main.resourceURL, Bundle.main.bundleURL] {
            guard let candidate = root?
                .appendingPathComponent("Silo_SiloKit.bundle/steam.pdf") else { continue }
            if fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }()

    /// Portrait covers are narrow, so more of them fit in a row.
    private var columns: [GridItem] {
        let minimum: CGFloat = switch tileStyle {
        case .portrait: 170
        case .icons: 300
        default: 250
        }
        return [GridItem(.adaptive(minimum: minimum), spacing: 16)]
    }

    /// The controller's input while a sheet is up: B closes it; in a settings sheet up/down pick an option,
    /// A or left/right change it, Options saves.
    private func handleSheetInput(_ action: DashboardGamepad.Action) {
        let inSettings = settingsTarget != nil || manualSettingsTarget != nil
        let inDetails = detailTarget != nil || manualDetailTarget != nil
        switch action {
        case .back: closeGameSheet()
        // Details: every direction walks the buttons in order, A presses the highlighted one.
        case .vertical(let step) where inDetails, .move(let step) where inDetails: formCursor.move(step)
        case .play where inDetails: formCursor.activate()
        case .vertical(let step) where inSettings: formCursor.move(step)
        case .move(let step) where inSettings: formCursor.adjust(step)
        case .play where inSettings: formCursor.activate()
        case .settings where inSettings: formCursor.save()
        default: break
        }
    }

    /// The controller's B: closes a game's details or settings — the same as their Done / Cancel, which only
    /// dismiss. Not Add Game: its Cancel also discards the bottle it may have created.
    private func closeGameSheet() {
        settingsTarget = nil
        manualSettingsTarget = nil
        detailTarget = nil
        manualDetailTarget = nil
    }

    private func openSettings(for entry: LibraryEntry) {
        switch entry {
        case .steam(let game): settingsTarget = game
        case .manual(let game): manualSettingsTarget = game
        }
    }

    /// A manual game without a Steam association has no card to show — its settings, as its tile does.
    private func openDetails(for entry: LibraryEntry) {
        switch entry {
        case .steam(let game): detailTarget = game
        case .manual(let game):
            if game.steamAppID == nil { manualSettingsTarget = game } else { manualDetailTarget = game }
        }
    }

    @ViewBuilder
    private func grid(_ lib: GameLibraryViewModel, entries: [LibraryEntry]) -> some View {
        Group {
            switch lib.loadState {
            case .notReady:
                ContentUnavailableView("Set up the Steam bottle", systemImage: "shippingbox",
                    description: Text("Open Settings → General → Steam bottle → Set up, then launch Steam and sign in."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .empty:
                ContentUnavailableView {
                    Label("No games yet", systemImage: "tray")
                } description: {
                    Text("Install games from the bottle's Steam, or add a non-Steam .exe game.")
                } actions: {
                    openSteamControl(lib) { Text("Open Steam") }
                    Button("Add Game…") { showAddGame = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .error(let message):
                ContentUnavailableView("Couldn't load the library", systemImage: "exclamationmark.triangle",
                    description: Text(LocalizedStringKey(message))).frame(maxWidth: .infinity, maxHeight: .infinity)
            case _ where tileStyle == .dashboard:
                DashboardView(entries: entries, onSettings: openSettings(for:), onDetails: openDetails(for:),
                              inputPaused: showAddGame || settingsTarget != nil || manualSettingsTarget != nil
                                  || detailTarget != nil || manualDetailTarget != nil,
                              onSheetInput: handleSheetInput)
            default:
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(entries) { entry in
                            switch entry {
                            case .steam(let game):
                                SteamGameTileView(game: game,
                                                  onSettings: { settingsTarget = game },
                                                  onDetails: { detailTarget = game })
                            case .manual(let game):
                                ManualGameTileView(game: game,
                                                   onSettings: { manualSettingsTarget = game },
                                                   onDetails: { manualDetailTarget = game })
                            }
                        }
                    }
                    .padding()
                }
            }
        }
        // The status line floats over the grid's foot on glass, so the covers show through while it's up.
        // An inset rather than a row of its own: the grid scrolls under it and its last row can still be
        // scrolled clear of it. Regular glass, not clear: the text has to stay readable over any cover.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // The Dashboard shows the status under its Play button instead.
            if tileStyle != .dashboard, let message = lib.statusMessage {
                Text(LocalizedStringKey(message)).font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tileGlass(cornerRadius: 14)
                    .padding(.horizontal, 12).padding(.bottom, 10)
            }
        }
        // Switching bottles means quitting the other one's Steam, which would take any game running
        // there down with it — so it's asked, never done silently.
        // `presenting:` hands the pending switch to the closures. Reading the property inside them
        // instead would find it already cleared: SwiftUI dismisses the dialog — which clears it — before
        // the tapped button's action runs, so "Quit and Play" would do nothing at all.
        .confirmationDialog(
            "Quit the other bottle's Steam?",
            isPresented: Binding(get: { lib.pendingBottleSwitch != nil },
                                 set: { if !$0 { lib.cancelBottleSwitch() } }),
            titleVisibility: .visible,
            presenting: lib.pendingBottleSwitch
        ) { pending in
            Button("Quit and Play") { Task { await lib.confirmBottleSwitch(pending) } }
            Button("Cancel", role: .cancel) { lib.cancelBottleSwitch() }
        } message: { pending in
            Text(pending.toMediaFoundation
                 ? "This game runs in the Media Foundation bottle, which has its own Steam. Any game still running in the normal bottle will close."
                 : "This game runs in the normal bottle. Any game still running in the Media Foundation bottle will close.")
        }
    }
}

/// Add a **non-Steam** game. Each manual game gets its **own isolated bottle** (Wine prefix): point at the
/// game's `.exe` (a portable/extracted game needs only this), or first run a setup `.exe` into the new
/// bottle. (Steam games come in through "Open Steam" instead — this is for `.exe` games you have on disk.)
struct AddGameSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    /// The draft game's id — also its bottle path — fixed for this presentation so the installer and the
    /// final Add land in the same fresh bottle.
    @ViewState private var draftID = UUID()
    @ViewState private var name = ""
    @ViewState private var chosenExe: URL?
    @ViewState private var ranInstaller = false
    @ViewState private var bottleCreated = false   // a bottle was provisioned this session (cancel → discard)
    @ViewState private var working = false
    /// The graphics-backend choice for this game — Automatic by default (Silo picks GPTK, or DXMT for 32-bit
    /// and problem titles); overridable to an explicit backend.
    @ViewState private var graphics: GraphicsChoice = .auto
    /// Shortcuts found in the bottle once the installer's wizard closes (target + args + working dir the
    /// installer itself recorded), and which of them the user chose to add. All share this one bottle.
    @ViewState private var discovered: [DiscoveredShortcut] = []
    @ViewState private var selectedShortcutIDs: Set<String> = []
    /// True while the (blocking) installer runs — its exit is our deterministic "scan now" signal.
    @ViewState private var installerRunning = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        // After running an installer the game lands in this bottle's drive_c; otherwise
                        // (a portable game) start at the last-used location, near the extracted folder.
                        if let exe = chooseExecutable(
                            message: String(localized: "Choose the game's .exe."),
                            directory: ranInstaller ? bottleDriveC : nil) {
                            chosenExe = exe
                            if name.trimmingCharacters(in: .whitespaces).isEmpty {
                                name = exe.deletingPathExtension().lastPathComponent
                            }
                        }
                    } label: {
                        Label(chosenExe == nil ? "Choose Game .exe…" : "Change .exe…",
                              systemImage: "gamecontroller")
                    }
                    .disabled(working)
                    if let chosenExe {
                        Text(chosenExe.path)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    TextField("Name", text: $name)
                } header: {
                    Text("Game")
                }

                Section {
                    Picker("Graphics", selection: $graphics) {
                        ForEach(GraphicsChoice.allCases) { option in
                            Text(LocalizedStringKey(option.displayName)).tag(option)
                        }
                    }
                    Text(LocalizedStringKey(graphics.recommendedFor))
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("Graphics Backend")
                }

                Section {
                    Button {
                        if let installer = chooseExecutable(
                            message: String(localized: "Choose an installer (setup .exe or .msi) to run in this game's new bottle."),
                            installer: true) {
                            Task {
                                installerRunning = true
                                // Blocks until the installer's window closes; on return, the install is done
                                // and its Start-Menu shortcuts exist — so we scan right then, automatically.
                                await env.gameLibrary.runInstaller(installer, forBottle: draftID)
                                bottleCreated = true
                                ranInstaller = true
                                await scanForInstalledGames()
                                installerRunning = false
                            }
                        }
                    } label: {
                        Label("Run Installer…", systemImage: "shippingbox")
                    }
                    .disabled(installerRunning || working)
                    if installerRunning {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Finish the installer's setup window — Silo lists the games when it closes.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Installer (only if needed)")
                }

                // Once the installer closes we auto-scan its Start-Menu shortcuts and pre-select them, so the
                // user just presses Add — each entry inherits the installer's own target + args + working dir
                // (no guessing an .exe). Several shortcuts → several library entries in THIS one bottle.
                if ranInstaller && !installerRunning {
                    Section {
                        ForEach(discovered) { shortcut in
                            Toggle(isOn: Binding(
                                get: { selectedShortcutIDs.contains(shortcut.id) },
                                set: { on in
                                    if on { selectedShortcutIDs.insert(shortcut.id) }
                                    else { selectedShortcutIDs.remove(shortcut.id) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(shortcut.name)
                                    Text(shortcut.executable.lastPathComponent
                                         + (shortcut.arguments.isEmpty ? ""
                                            : " " + shortcut.arguments.joined(separator: " ")))
                                        .font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                            }
                        }
                        if discovered.isEmpty {
                            Text("No installed games detected — the installer may still be finishing. Rescan, or choose the .exe above.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        // Fallback for the rare installer that exits before writing its shortcuts.
                        Button("Rescan") { Task { await scanForInstalledGames() } }
                            .font(.caption)
                    } header: {
                        Text("Installed games")
                    }
                }

                if working {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Setting up this game's bottle…").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add a Game")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if bottleCreated { Task { await env.gameLibrary.discardManualBottle(draftID) } }
                        dismiss()
                    }
                    .disabled(working || installerRunning)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        Task {
                            working = true
                            let selected = discovered.filter { selectedShortcutIDs.contains($0.id) }
                            if !selected.isEmpty {
                                // N shortcuts → N library entries co-resident in this one install bottle.
                                for s in selected {
                                    _ = await env.gameLibrary.addManualGame(
                                        bottleID: draftID, name: s.name, executable: s.executable,
                                        workingDirectory: s.workingDirectory, graphics: graphics,
                                        customArgs: s.arguments)
                                }
                                working = false
                                dismiss()
                            } else if let chosenExe {
                                let game = await env.gameLibrary.addManualGame(
                                    id: draftID, name: name, executable: chosenExe, graphics: graphics)
                                working = false
                                if game != nil { dismiss() }
                            } else {
                                working = false
                            }
                        }
                    }
                    .disabled(working || installerRunning
                              || (chosenExe == nil && selectedShortcutIDs.isEmpty))
                }
            }
        }
        .frame(width: 540, height: 500)
    }

    /// Initial folder for the "choose game .exe" panel — this game's bottle drive, where its installer lands.
    private var bottleDriveC: URL {
        env.paths.manualBottle(draftID).appendingPathComponent("drive_c", isDirectory: true)
    }

    /// Scan the just-installed bottle for the shortcuts its installer wrote and pre-select them all, so the
    /// user only has to press Add. Runs automatically the moment the installer closes; also the Rescan action.
    private func scanForInstalledGames() async {
        discovered = await env.gameLibrary.installedShortcuts(inBottle: draftID)
        selectedShortcutIDs = Set(discovered.map(\.id))
    }
}

/// The Settings window (macOS "Settings…" / ⌘, and the Library toolbar gear), a tabbed pane:
/// **General** (Steam bottle, bottle tools + location, updates), the three runtime tabs —
/// **Wine**, **GPTK**, **DXMT** — and **Media Foundation** (the MF package + its bottle).
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView().tabItem { Label("General", systemImage: "gearshape") }
            WineDownloadView().tabItem { Label("Wine", systemImage: "wineglass") }
            GPTKManagerView().tabItem { Label("GPTK", systemImage: "cpu") }
            DXMTManagerView().tabItem { Label("DXMT", systemImage: "square.stack.3d.up") }
            MediaFoundationView().tabItem { Label("Media Foundation", systemImage: "film") }
            NativeSteamSettingsView().tabItem { Label("Steam for macOS", systemImage: "gamecontroller") }
        }
        // Definite compact size; with the scene's `.windowResizability(.contentSize)` the WINDOW becomes
        // exactly this (no grey side-columns), a fixed-size settings pane per macOS convention.
        .frame(width: 480, height: 540)
    }
}

/// Shown when the bottles live on a relocated drive that isn't mounted — a "reconnect" state distinct from
/// first-run onboarding, so an ejected external drive doesn't read as a factory reset.
struct BottlesDisconnectedView: View {
    @Environment(AppEnvironment.self) private var env
    var body: some View {
        ContentUnavailableView {
            Label("Bottles drive not connected", systemImage: "externaldrive.badge.xmark")
        } description: {
            Text("Your Silo bottles are on \(env.paths.bottlesRoot.path), which isn't mounted right now. Reconnect the drive to use your games — or move the bottles back in Settings → General.")
        } actions: {
            Button("Check Again") { Task { await env.refreshLibraryIfReady() } }
                .buttonStyle(.borderedProminent)
        }
    }
}

/// The system's light/dark setting, followed live. Read from the app, not from a view's environment: the
/// window's own scheme is the one being overridden.
@MainActor @Observable
final class SystemColorScheme {
    private(set) var scheme: ColorScheme = SystemColorScheme.current()
    @ObservationIgnored private var observation: NSKeyValueObservation?

    init() {
        observation = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.scheme = SystemColorScheme.current() }
        }
    }

    private static func current() -> ColorScheme {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
}

