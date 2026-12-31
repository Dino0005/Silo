import Foundation

/// Identity of a launched game across both kinds — the key for the per-launch graphics-fallback monitors.
/// A Steam game is identified by its appID; a manual (non-Steam) game by its stable id.
enum GameID: Hashable, Sendable {
    case steam(appID: Int)
    case manual(UUID)
}

/// The library: Steam games installed in the shared **Steam bottle** (a Wine prefix running a logged-in
/// Windows Steam client) — discovered from the bottle's `appmanifest_*.acf` and launched **co-resident**
/// with the Steam client (so Steamworks/DRM works) under GPTK/D3DMetal — plus user-added **manual**
/// non-Steam `.exe` games, which run in the same bottle prefix under GPTK without needing Steam. No
/// SteamCMD: the bottle's Steam is the downloader for Steam titles.
@MainActor
@Observable
public final class GameLibraryViewModel {
    public enum LoadState: Equatable { case idle, notReady, loaded, empty, error(String) }

    /// Games installed in the Steam bottle (parsed from its `appmanifest_*.acf`).
    public private(set) var games: [SteamApp] = []
    /// Per-game badge facts for the Steam tiles, keyed by appID.
    ///
    /// A `ManualGame` carries its own graphics choice, so its tile can badge itself. A `SteamApp` can't:
    /// it's what Silo reads out of Steam's manifests — appID, name, size — and the configuration lives
    /// separately in config.json. Rather than have every tile hit the store, the library caches the two
    /// facts a badge needs when it loads, and refreshes them when a game's settings are saved.
    public private(set) var steamBadges: [Int: SteamGameBadges] = [:]
    /// When each Steam game was last played, keyed by appID: the later of Silo's own record
    /// (`GameConfig.lastPlayed`, any Silo launch) and Steam's `LastPlayed` (a start from Steam itself).
    /// Refreshed with the badges and on every launch, for the Recently Played filter.
    public private(set) var steamLastPlayed: [Int: Date] = [:]

    public struct SteamGameBadges: Sendable, Equatable {
        /// The choice as SET — not what Automatic later learned. Matching the manual tiles matters more
        /// than showing the resolved backend, and a badge that changed by itself after a launch would be
        /// hard to account for.
        public let graphics: GraphicsChoice
        /// Only true when the flag is on AND the MF bottle is really there: a stale flag still launches
        /// in the normal bottle, so badging it would claim something that isn't happening.
        public let mediaFoundation: Bool
    }
    /// Non-Steam games the user added by hand (persisted in `config.json`; launched in the same bottle
    /// prefix under GPTK, without Steamworks).
    public private(set) var manualGames: [ManualGame] = []
    /// Manual games whose executable wasn't reachable at the last `load()` — typically an external drive
    /// that's unplugged. Kept as a set of ids ALONGSIDE `manualGames` rather than filtering that array:
    /// `manualGames` is also the bottle ref-count (`removeManual` only deletes a prefix when no other entry
    /// shares it), so hiding an entry from it could delete a bottle still in use by a game that exists.
    private var unavailableManualIDs: Set<UUID> = []

    /// The manual games worth showing: everything whose executable is there right now.
    public var availableManualGames: [ManualGame] {
        manualGames.filter { !unavailableManualIDs.contains($0.id) }
    }
    public private(set) var loadState: LoadState = .idle
    /// Steam games mid-launch, keyed by appID so only the launching card's button spins.
    public private(set) var busyGames: Set<Int> = []
    /// The "Use Steam for macOS in Silo" option: the hand-off to macOS Steam while it's on, nil while off. Asked at
    /// each click, so switching the option needs no restart. Set by `AppEnvironment`; off in tests unless set.
    public var macSteamRoute: @MainActor () -> MacSteamHandoff? = { nil }
    /// Whether the library's Steam actions go to macOS Steam right now (the uninstall confirmation says so).
    public var usesMacSteam: Bool { macSteamRoute() != nil }
    /// True while "Steam (Silo)" is being opened from the toolbar (the button shows the spinner meanwhile).
    private var macSteamOpening = false
    /// A Play that needs the other bottle's Steam shut down first. Non-nil puts the confirmation in
    /// front of the user; `confirmBottleSwitch` / `cancelBottleSwitch` resolve it.
    public private(set) var pendingBottleSwitch: PendingBottleSwitch?
    /// True only for the re-entry after that confirmation, so the same Play doesn't ask twice.
    private var switchingBottles = false

    /// A launch waiting on the user's go-ahead to swap which bottle's Steam is running.
    public struct PendingBottleSwitch: Identifiable, Sendable {
        public let game: SteamApp
        /// Whether we're switching TO the Media Foundation bottle (vs back to the normal one) — the
        /// confirmation reads differently in each direction.
        public let toMediaFoundation: Bool
        public var id: Int { game.appID }
    }
    public private(set) var manualBusyIDs: Set<UUID> = []

    public var searchText: String = ""
    /// The most recent action result, shown in the library's status bar. Transient: it self-clears a few
    /// seconds after it's set (see `setStatus`), so a stale "Launched …" doesn't linger once the game's
    /// closed. The next action replaces it immediately (and resets the timer).
    public private(set) var statusMessage: String?
    /// The pending auto-dismiss of `statusMessage` — cancelled/replaced by the next `setStatus` so a stale
    /// timer can never wipe a newer message.
    private var statusDismissal: Task<Void, Never>?
    /// How long a status line stays before it self-clears. A transient confirmation, not a persistent
    /// banner. Overridable so tests assert the auto-dismiss without a real-time wait.
    var statusVisibleDuration: Duration = .seconds(5)
    /// Longer window for a status the user has to ACT on — one that explains why a launch didn't
    /// happen and what to do about it. Five seconds is right for "Launched …"; for "quit Steam first"
    /// it can vanish before it's been read, leaving only a game that didn't start.
    var actionableStatusDuration: Duration = .seconds(15)

    private let bottle: SteamBottle
    private let discovery: DiscoveryEngine
    private let orchestrator: LaunchOrchestrator
    private let configStore: ConfigStore
    private let paths: AppPaths
    private var backend: BackendConfig
    /// The owner of the Steam bottle's live client (shared with the settings pane).
    private let session: SteamClientSession
    /// The client session for the Media Foundation bottle. Separate instance, not a reconfigured one:
    /// each session owns its bottle's client for the app's lifetime, and a game's flag decides which of
    /// the two it launches against.
    private let mfSession: SteamClientSession
    /// Boots the per-game isolated bottles that manual (non-Steam) games run in.
    private let provisioner: WinePrefixProvisioner
    /// Per-launch watchers that surface a silent backend→wined3d graphics fallback, keyed by `GameID`. Silo
    /// does NOT track launched games' PIDs (it launches them detached and lets them — and Steam — outlive the
    /// app, like CrossOver); this is the only per-launch state it keeps, and each monitor self-drops after it
    /// fires (or is superseded by a relaunch of the same game).
    private var monitors: [GameID: GraphicsFallbackMonitor] = [:]

    public init(
        bottle: SteamBottle,
        discovery: DiscoveryEngine,
        orchestrator: LaunchOrchestrator,
        configStore: ConfigStore,
        paths: AppPaths,
        backend: BackendConfig,
        session: SteamClientSession,
        mfSession: SteamClientSession,
        provisioner: WinePrefixProvisioner
    ) {
        self.bottle = bottle
        self.discovery = discovery
        self.orchestrator = orchestrator
        self.configStore = configStore
        self.paths = paths
        self.backend = backend
        self.session = session
        self.mfSession = mfSession
        self.provisioner = provisioner
    }

    /// Cancel any live graphics monitors so they can't outlive the VM (a process-lifetime singleton, so this
    /// normally never fires). `isolated` to touch `@MainActor` state.
    isolated deinit { monitors.values.forEach { $0.stop() } }

    public func updateBackend(_ backend: BackendConfig) { self.backend = backend }

    /// Makes the client session of the Windows Steam bottle on an imported ARM64 Wine (`SteamClientARM64`) for a
    /// runtime + emulator; AppEnvironment wires it. Unset (tests, or no factory) = no ARM64 client.
    var makeARM64Session: (@MainActor (String, X86Emulator) -> SteamClientSession)?

    /// Keeps a game's Play button on "Launching…" after a successful launch until the game's window is on screen
    /// (`GameWindowWatcher`); AppEnvironment wires it. Unset (tests) = the button returns as soon as it's spawned.
    var windowWatcher: GameWindowWatcher?

    /// Waits for game `id`'s window when a watcher is wired — called while the game's busy flag is still set.
    private func awaitGameWindow(_ id: String) async {
        guard let windowWatcher else { return }
        _ = await windowWatcher.waitForWindow(gameID: id)
    }
    private var arm64SessionCache: (key: String, session: SteamClientSession)?

    /// The ARM64 Wine's Steam client, when Settings → Steam chose one (`BackendConfig.steamARM64Runtime`) and that
    /// Wine is still installed. Kept while the choice is unchanged, so a launch in flight keeps its session.
    /// Whether Settings → Steam chose an ARM64 Wine for Windows Steam (the config alone — no session is made).
    var steamARM64Chosen: Bool { backend.steamARM64Runtime != nil }

    var arm64Session: SteamClientSession? {
        guard let runtime = backend.steamARM64Runtime, let make = makeARM64Session,
              FileManager.default.fileExists(atPath: paths.runtimesARM64Dir.appendingPathComponent(runtime).path)
        else { return nil }
        let emulator = backend.steamARM64Emulator ?? .fex
        let key = runtime + "|" + emulator.rawValue
        if let cached = arm64SessionCache, cached.key == key { return cached.session }
        let session = make(runtime, emulator)
        arm64SessionCache = (key, session)
        return session
    }

    /// True while a bottles-location move is in progress (AppEnvironment wires this to `bottles.busy`).
    /// Launches are refused then — the move copies the prefixes off-volume and deletes the originals, so
    /// launching into the old root would orphan the process onto deleted files and corrupt the copy.
    var isRelocating: () -> Bool = { false }
    /// True while an inline self-update is downloading/installing (AppEnvironment wires this to
    /// `updates.isInstalling`). The update ends in `exit(0)` with no teardown, so a game launched during it
    /// would be orphaned — refuse launches for the duration.
    var isUpdating: () -> Bool = { false }

    /// Refuse a launch when the bottles are unavailable — a move in progress, a relocated drive unplugged
    /// (launching into an unmounted prefix would silently fail, or worse write to a phantom path), or an
    /// app self-update in flight (it relaunches Silo). Sets the status and returns true if refused.
    private func launchBlockedByBottles() -> Bool {
        if isRelocating() {
            setStatus("Silo is moving your bottles — try again shortly.")
            return true
        }
        if isUpdating() {
            setStatus("Installing an update — Silo will relaunch shortly.")
            return true
        }
        if paths.bottlesRelocated, !paths.bottlesRootReachable {
            setStatus("Bottles drive not connected.")
            return true
        }
        return false
    }

    /// Whether a launch is currently in flight — a Play that has claimed a bottle but not yet spawned. Feeds
    /// the relocation/update gate so a move started in that window can't copy/delete the prefix out from under
    /// an arriving game. Games that are actually RUNNING are detected PID-free by `WineServerProbe` (a live
    /// wineserver on the bottle), NOT tracked here — Silo launches detached and lets them outlive the app.
    public var launchInFlight: Bool { !busyGames.isEmpty || !manualBusyIDs.isEmpty }

    public var canLaunch: Bool { backend.isWineConfigured }
    /// The Steam bottle has its Steam client installed.
    public var steamReady: Bool { steamInstalled }

    /// Whether the Steam bottle has a Windows Steam client installed. Cached (probed OFF the main actor by
    /// `refreshSteamInstalled`) because `bottlesRoot` can live on a slow or disconnected external volume,
    /// and `steamReady` gates SwiftUI body evaluation — a blocking `fileExists` there can stall the UI for
    /// seconds. Refreshed by every `load()` and after the bottle's Steam install.
    public private(set) var steamInstalled = false

    /// Re-probe whether the bottle has a WARMED Steam client (off the main actor), updating the cache. Keys
    /// on `hasWarmedClient` (steamui.dll + a CEF webhelper), NOT the ~2 MB bootstrapper — so a failed
    /// first-run warm-up can't read as "ready" and let onboarding finish over a non-functional bottle.
    ///
    /// With an ARM64 Wine chosen for Windows Steam, that Wine's bottle counts too: set up from scratch there (no Intel
    /// bottle), onboarding still asked for Set up over a client that was ready (2026-12-24).
    public func refreshSteamInstalled() async {
        let paths = self.paths
        let arm64Client = backend.steamARM64Runtime.map { SteamBottle.arm64ClientDir(paths: paths, runtime: $0) }
        steamInstalled = await Task.detached {
            SteamBottle.hasWarmedClient(paths: paths)
                || arm64Client.map { SteamBottle.hasWarmedClient(clientDir: $0) } == true
        }.value
    }

    /// Search filter over the installed Steam games (already name-sorted by `DiscoveryEngine`).
    public var filtered: [SteamApp] {
        searchText.isEmpty ? games
            : games.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    /// Search filter over the manual (non-Steam) games (kept name-sorted), minus any whose executable is
    /// currently unreachable — a game on an unplugged drive would otherwise sit there offering a Play
    /// button that can only fail. Steam games on that same drive vanish on their own (the library scan
    /// doesn't find them), so this keeps the two kinds behaving alike.
    public var filteredManual: [ManualGame] {
        let visible = availableManualGames
        return searchText.isEmpty ? visible
            : visible.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    /// When `entry` was last played, or nil if never — the Recently Played filter's key.
    public func lastPlayed(_ entry: LibraryEntry) -> Date? {
        switch entry {
        case .steam(let game): steamLastPlayed[game.appID]
        case .manual(let game): game.lastPlayed
        }
    }

    public func isBusy(_ game: SteamApp) -> Bool { busyGames.contains(game.appID) }
    public func isBusy(_ game: ManualGame) -> Bool { manualBusyIDs.contains(game.id) }

    /// The graphics-monitor key for a Steam game.
    private func gameID(_ game: SteamApp) -> GameID { .steam(appID: game.appID) }

    public func sizeString(_ game: SteamApp) -> String? {
        guard game.sizeOnDisk > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: game.sizeOnDisk, countStyle: .file)
    }

    /// Show a transient status line, then auto-clear it. Each call cancels the previous message's
    /// dismissal, so a fresh status resets the timer and a stale timer can never clear a newer message.
    /// Passing nil clears immediately.
    /// - Parameter actionable: use the longer window — for a status the user has to read and act on,
    ///   rather than a confirmation they can miss without consequence.
    /// `sticky`: a "…in progress" message, cleared by whatever reports the outcome rather than by a timer —
    /// a slow Steam start (after a runtime change) can outlast any fixed duration.
    func setStatus(_ message: String?, actionable: Bool = false, sticky: Bool = false) {
        statusDismissal?.cancel()
        statusMessage = message
        guard message != nil, !sticky else { statusDismissal = nil; return }
        let duration = actionable ? actionableStatusDuration : statusVisibleDuration
        statusDismissal = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }   // superseded by a newer status → leave it be
            self?.statusMessage = nil
            self?.statusDismissal = nil
        }
    }

    // MARK: - Library

    /// Re-scan the Steam bottle for installed games, plus the persisted manual games.
    public func load() async {
        await refreshSteamInstalled()
        manualGames = sortedManual(await configStore.load().manualGames)
        // Off the main actor: a path under a missing /Volumes mount answers immediately, but a stalled
        // filesystem is not something to discover by freezing the library.
        let entries = manualGames
        unavailableManualIDs = await Task.detached {
            Set(entries.filter { !FileManager.default.fileExists(atPath: $0.executablePath.path) }
                .map(\.id))
        }.value
        // Manual games also live in a bottle, so the library still gates on the Steam bottle existing
        // (notReady drives the onboarding until Steam is set up).
        guard steamReady else { loadState = .notReady; return }
        var failure: String?
        do {
            games = try await discovery.discoverGames(
                steamRoot: paths.steamBottleClientDir, bottlePrefix: paths.steamBottle)
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        } catch DiscoveryEngine.DiscoveryError.steamDirNotFound {
            games = []   // Steam installed but no library yet — drives onboarding, not alarms.
        } catch DiscoveryEngine.DiscoveryError.libraryUnreadable(let url) {
            games = []; failure = "Couldn't read the Steam library — \(url.path) isn't readable."
        } catch {
            games = []; failure = "Couldn't read the Steam library: \((error as NSError).localizedDescription)"
        }
        if let failure {
            // The library couldn't be READ (permissions/IO). With nothing else to show that's the load's
            // error state; if manual games exist, keep the library up and surface the failure as a status.
            guard !availableManualGames.isEmpty else { loadState = .error(failure); return }
            setStatus(failure)
        }
        await refreshSteamBadges()
        loadState = (games.isEmpty && availableManualGames.isEmpty) ? .empty : .loaded
    }

    /// Re-read the badge facts for every Steam game. Cheap — one config load, no disk walk per game.
    func refreshSteamBadges() async {
        let state = await configStore.load()
        let mfReady = MediaFoundationInstaller.isInstalled(inPrefix: paths.steamBottleMF)
        steamLastPlayed = steamPlayDates(state)
        steamBadges = Dictionary(uniqueKeysWithValues: games.map { game in
            let config = state.config(for: game.appID)
            return (game.appID, SteamGameBadges(
                graphics: config.graphics,
                mediaFoundation: config.envFlags.mediaFoundationNative && mfReady))
        })
    }

    /// Re-reads the play dates from config.json, without a library scan. A game started from Steam for macOS runs
    /// through Silo's own launcher (`NativeSteamLauncher`), which records its date there — in another process, so
    /// the open window only learns of it here, called when Silo comes back to the front.
    public func refreshPlayDates() async {
        let state = await configStore.load()
        steamLastPlayed = steamPlayDates(state)
        let stored = Dictionary(state.manualGames.map { ($0.id, $0.lastPlayed) }, uniquingKeysWith: { a, _ in a })
        for index in manualGames.indices {
            if let date = stored[manualGames[index].id], date != manualGames[index].lastPlayed {
                manualGames[index].lastPlayed = date
            }
        }
    }

    /// Each Steam game's last play: the later of Silo's record and Steam's own `LastPlayed`.
    private func steamPlayDates(_ state: AppState) -> [Int: Date] {
        Dictionary(uniqueKeysWithValues: games.compactMap { game in
            let dates = [state.config(for: game.appID).lastPlayed, game.lastPlayed].compactMap { $0 }
            return dates.max().map { (game.appID, $0) }
        })
    }

    private func sortedManual(_ list: [ManualGame]) -> [ManualGame] {
        list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func refresh() async { await load() }

    // MARK: - Install / uninstall (routed through the shared Steam client)

    /// Open a bottle's Steam so the user can browse + install games.
    ///
    /// Only ONE Steam client can be signed in at a time, so this never opens a second one. `ensureRunning`
    /// is idempotent against its OWN session only: with Steam live in the MF bottle, the normal bottle's
    /// `isRunning` reads false and this used to launch a second client — the very thing `play()`'s
    /// bottle-switch confirmation exists to prevent, just on a path that had no such guard.
    ///
    /// A live MF client is reported rather than replaced. Unlike a game launch, this doesn't need one
    /// specific bottle — the store is the same from either — so quitting the other client, and possibly
    /// dropping a game running alongside it, would cost more than it's worth. Silo can't raise the window
    /// itself: Wine's windows belong to `wine64`, not to an identifiable macOS app, and no Steam pid is
    /// tracked. Naming where the client is lets the user reach it with Cmd-Tab.
    public func openSteam() async {
        if let mac = macSteamRoute() {
            macSteamOpening = true
            defer { macSteamOpening = false }
            setStatus(String(localized: "Opening Steam for macOS…"), sticky: true)
            reportMacSteam(await mac.openSteam(), sent: String(localized: "Steam for macOS is open."))
            return
        }
        if launchBlockedByBottles() { return }
        if mfSession.isRunning {
            setStatus(String(localized: "Steam is already running in the Media Foundation bottle."),
                      actionable: true)
            return
        }
        if let arm = arm64Session {
            await openARM64Steam(arm)
            return
        }
        // Always say what the click did — it used to be silent, so a click on a slow start (or on a Steam
        // already up) couldn't be told from a missed one. The toolbar spinner (`isSteamLaunching`) is the
        // same signal at the button.
        if session.isRunning {
            setStatus(String(localized: "Steam is already open."))
            try? await session.sendURL("steam://open/main")   // bring its window to the front
            return
        }
        setStatus(String(localized: "Starting Steam…"), sticky: true)
        if await session.ensureRunning() {
            setStatus(String(localized: "Steam is open."))
        } else {
            setStatus(String(localized: "Couldn't start Steam: \(session.launchError ?? "")"), actionable: true)
        }
    }

    /// "Open Steam" with the ARM64 Wine's client chosen: never beside the Intel bottle's client (one account).
    private func openARM64Steam(_ arm: SteamClientSession) async {
        if session.isRunning {
            setStatus(String(localized: "Windows Steam is running on the Intel Wine. Quit it first to open it on the ARM64 Wine."),
                      actionable: true)
            return
        }
        if arm.isRunning {
            setStatus(String(localized: "Steam is already open."))
            try? await arm.sendURL("steam://open/main")
            return
        }
        setStatus(String(localized: "Starting Steam on the ARM64 Wine…"), sticky: true)
        if await arm.ensureRunning() {
            setStatus(String(localized: "Steam is open."))
        } else {
            setStatus(String(localized: "Couldn't start Steam: \(arm.launchError ?? "")"), actionable: true)
        }
    }

    /// Whether either bottle's Steam is being brought up — the Library's Steam button shows a spinner (and
    /// ignores further clicks) meanwhile. A Play that starts the client counts too: it's the same wait.
    public var isSteamLaunching: Bool {
        session.isLaunching || mfSession.isLaunching || macSteamOpening || (arm64SessionCache?.session.isLaunching ?? false)
    }

    /// Ask the bottle's Steam to uninstall the game, then refresh. (Steam itself declines to uninstall a
    /// title that's running, so no separate guard is needed now that Silo doesn't track game PIDs.)
    public func uninstall(_ game: SteamApp) async {
        if let mac = macSteamRoute() {
            reportMacSteam(await mac.uninstall(appID: game.appID),
                           sent: String(localized: "Asked Steam for macOS to uninstall \(game.name)."))
            return
        }
        do {
            try await session.sendURL("steam://uninstall/\(game.appID)")
            setStatus(String(localized: "Told Steam to uninstall \(game.name)."))
        } catch { setStatus(String(localized: "Couldn't reach Steam: \((error as NSError).localizedDescription)")) }
    }

    /// The status line for a hand-off to macOS Steam.
    private func reportMacSteam(_ outcome: MacSteamHandoff.Outcome, sent: String) {
        switch outcome {
        case .sent:
            setStatus(sent)
        case .launcherMissing:
            setStatus(String(localized: "“Steam (Silo)” isn't installed: turn Steam for macOS off and on again in Settings."),
                      actionable: true)
        case .steamDidNotStart:
            setStatus(String(localized: "Steam for macOS didn't start. Open “Steam (Silo)” and try again."), actionable: true)
        case .failed:
            setStatus(String(localized: "Couldn't reach Steam for macOS."), actionable: true)
        case .notReady:
            setStatus(String(localized: "Steam for macOS isn't ready yet. Wait for its window and try again."),
                      actionable: true)
        }
    }

    // MARK: - Launch (co-resident in the bottle)

    /// Launch a game co-resident in the Steam bottle, with the Steam client up so Steamworks works. Routes
    /// prefix + runtime through `BottleResolver`.
    /// Go ahead with a launch that needs the other bottle's Steam shut down first.
    ///
    /// Takes the pending switch as an argument rather than reading the property: SwiftUI dismisses a
    /// confirmation dialog BEFORE running the tapped button's action, and that dismissal clears the
    /// property — so re-reading it here would always find nil and silently do nothing.
    public func confirmBottleSwitch(_ pending: PendingBottleSwitch) async {
        pendingBottleSwitch = nil
        switchingBottles = true
        defer { switchingBottles = false }
        await play(pending.game)
    }

    public func cancelBottleSwitch() {
        pendingBottleSwitch = nil
    }

    public func play(_ game: SteamApp) async {
        // No-op if it's already mid-launch (its button spins) or already running.
        guard backend.isWineConfigured, !busyGames.contains(game.appID) else { return }
        if launchBlockedByBottles() { return }
        busyGames.insert(game.appID); defer { busyGames.remove(game.appID) }
        // With the option on, every Steam game starts in macOS Steam — one library, no fallback to the bottle's client.
        // Its play date is written by Silo's launcher when the game really starts; noted here too, so the library's
        // order follows the click at once.
        if let mac = macSteamRoute() {
            setStatus(String(localized: "Starting \(game.name) in Steam for macOS…"), sticky: true)
            let outcome = await mac.play(appID: game.appID)
            if outcome == .sent { steamLastPlayed[game.appID] = Date() }
            reportMacSteam(outcome, sent: String(localized: "Asked Steam for macOS to start \(game.name)."))
            if outcome == .sent { await awaitGameWindow(String(game.appID)) }
            return
        }
        let config = await configStore.load().config(for: game.appID)
        // With Windows Steam on an ARM64 Wine (Settings → Steam), its games run there too: Steamworks is
        // prefix-scoped, so a game has to share the bottle — and so the Wine — of the client it talks to.
        if let arm = arm64Session, let runtime = backend.steamARM64Runtime {
            await playWithARM64Steam(game, config: config, session: arm, runtime: runtime)
            return
        }
        let cfg = backend
        let dxmtConfigured = backend.libDir(for: .dxmt) != nil
        // Resolve the exe ONCE off-main (the install-dir scan can be a large walk) and read its bitness; pick
        // the backend from that. The SAME exe is handed to `launchInBottle` (so the decision and the launch
        // can't disagree) and to `watchGraphics` (which reads its imports only if a failure actually fires).
        let (exe, is32): (URL?, Bool) = await Task.detached { [orchestrator] in
            let exe = orchestrator.resolvedExecutable(app: game, config: config)
            return (exe, exe.map { WindowsExecutable.is32Bit($0) } ?? false)
        }.value
        // A learned hint only counts if it was learned under the CURRENT GPTK runtime — a GPTK upgrade may
        // fix the title, so a stale hint is dropped (passed as nil) and GPTK is re-probed. A hint pointing at
        // a backend whose runtime is GONE (the user removed DXMT in Settings) is dropped too — otherwise
        // Automatic would keep routing to a missing runtime and dead-end every launch on "…isn't installed",
        // even though GPTK could have served the game. Dropping it degrades to the normal forward choice; if
        // that can't drive the game either, the reactive path re-learns an installed backend.
        // (From upstream d2addb8.)
        var learned = config.learnedUnderRuntime == cfg.gptkRuntimeName ? config.learnedBackend : nil
        if let hint = learned, cfg.libDir(for: hint) == nil { learned = nil }
        let chosen = BackendChooser.choose(config.graphics, is32Bit: is32, learned: learned)
        if let refusal = Self.bitnessRefusal(
            name: game.name, choice: config.graphics, chosen: chosen,
            is32: is32, dxmtConfigured: dxmtConfigured, dxmtSupports32Bit: cfg.dxmtSupports32Bit) {
            setStatus(refusal)
            return
        }
        do {
            // Resolve the bottle prefix + prepared runtime for the chosen backend (off-main). An unconfigured
            // DXMT throws here (before Steam is brought up), surfaced via `resolveMessage`.
            // The game's bottle and its Steam client have to be the SAME prefix: Steamworks IPC is
            // prefix-scoped, so a game launched into the MF bottle against the normal bottle's client
            // fails SteamAPI_Init and quits on its own.
            // A bottle Wine changed under (another runtime, or the same one reinstalled: its prefix update
            // re-registers Wine's own modules over the recipe) is repaired first, about a minute, once. One that
            // can't be repaired falls back to the normal bottle — a KNOWN state (black videos) — said out loud,
            // because the silent version of this is what makes a runtime change look like a broken game.
            var wantsMF = false
            if config.envFlags.mediaFoundationNative, let wine = backend.wineBinaryPath {
                if case .needsRepair = MediaFoundationInstaller.health(
                    inPrefix: paths.steamBottleMF, wine: wine, currentRuntime: backend.wineRuntimeName) {
                    setStatus(String(localized: "Repairing the Media Foundation bottle for this Wine — about a minute…"))
                }
                let paths = self.paths, runtime = backend.wineRuntimeName
                let check = await MediaFoundationInstaller.readyForLaunch(
                    prefix: paths.steamBottleMF, paths: paths, wine: wine, runtimeName: runtime,
                    runner: SystemProcessRunner())
                wantsMF = check.ready
                if !check.ready, MediaFoundationInstaller.isInstalled(inPrefix: paths.steamBottleMF) {
                    setStatus(String(localized:
                        "\(game.name) started in the normal bottle: the Media Foundation bottle couldn't be repaired. Try Repair in Settings → Media Foundation."),
                        actionable: true)
                }
            }
            // The MF bottle is a CLONE, so from the first launch on that side the same game accumulates a
            // second, separate set of saves. Re-point the declared folders at the normal bottle's copy
            // before the game can write anything. Idempotent — already-correct links cost one stat each —
            // and it never deletes a populated directory (see `SharedSaveLinker`).
            if wantsMF, !config.sharedSaveFolders.isEmpty {
                let folders = config.sharedSaveFolders
                let blocked = await Task.detached { [paths] in
                    SharedSaveLinker().ensure(folders, mfPrefix: paths.steamBottleMF,
                                              canonicalPrefix: paths.steamBottle)
                }.value
                if !blocked.isEmpty {
                    setStatus(String(localized:
                        "Shared saves for \(game.name) weren't linked: the Media Foundation bottle has its own copy. Open the game's settings to resolve it."),
                        actionable: true)
                }
            }
            let session = wantsMF ? mfSession : self.session
            let other = wantsMF ? self.session : mfSession

            // Only one Steam client can be signed in at a time, so the other bottle's has to go down
            // first. Silo can do that, but not silently: the other bottle may have a game running, and
            // quitting its Steam would take that game with it. So the first Play asks; a confirmed one
            // arrives with `switchingBottles` already set.
            if other.isRunning, !switchingBottles {
                pendingBottleSwitch = PendingBottleSwitch(game: game, toMediaFoundation: wantsMF)
                return
            }
            if other.isRunning {
                guard await other.quit() else {
                    // Steam was asked to quit but the prefix is still live — something else is running
                    // in there, i.e. a game. Never force it: that would drop a match in progress.
                    setStatus("Close the game running in the other bottle first, then try again.",
                              actionable: true)
                    return
                }
            }

            let context = try await Task.detached { [paths] in
                try BottleResolver(paths: paths).steam(backend: chosen, config: cfg,
                                                       mediaFoundation: wantsMF)
            }.value
            // Steamworks IPC is prefix-scoped: the client must be up + logged in first. If it can't start,
            // surface why rather than launching against a dead Steam (which fails SteamAPI_Init silently).
            // Say so while it comes up: a cold start takes tens of seconds, and with nothing in the status
            // bar the only sign was the toolbar button's animation — it read as "Silo is doing nothing".
            if !session.isRunning || session.isLaunching {
                setStatus(String(localized: "Starting Steam for \(game.name)…"), sticky: true)
            }
            guard await session.ensureReadyForGame() else {
                let why = session.launchError.map { ": \($0)" } ?? ""
                setStatus(String(localized: "\(game.name) needs Steam, which couldn't start\(why)."))
                return
            }
            try await orchestrator.launchInBottle(
                app: game, config: config, backend: backend, graphics: chosen,
                wine: context.wineBinary, prefix: context.prefix,
                logURL: paths.log(forAppID: game.appID),
                gameExe: exe,
                altLoaderTarget: .init(gameName: game.name, gameID: String(game.appID),
                                       hostAppsDir: paths.hostAppsDir,
                                       playLink: .playSteam(appID: game.appID)))
            // NOTE (2026-07-25): `desktopGeometry: ScreenGeometry.nativeResolution()` was here as an
            // attempted fix for GPTK games not covering the real screen (menu bar/Dock visible around
            // them). REVERTED — on-device testing showed `explorer /desktop=` produces a bordered,
            // windowed macOS window sized to those pixels, NOT a real fullscreen space; it made
            // previously-fine titles (DMC5, Soulcalibur VI) regress to the same broken windowed state as
            // Tekken 8, instead of fixing Tekken 8. Don't reintroduce this without confirming, by hand,
            // that manually toggling native macOS fullscreen on that bordered virtual-desktop window
            // (green button / ⌃⌘F) actually makes the content fill the screen — if it doesn't, the
            // virtual-desktop approach is a dead end regardless of geometry.
            do {
                let now = Date()
                _ = try await configStore.updateGame(appID: game.appID) {
                    $0.lastPlayed = now
                    $0.executableIs32Bit = is32
                }
                steamLastPlayed[game.appID] = now
                setStatus(String(localized: "Launched \(game.name)."))
            } catch {
                // The game IS running, but config.json is unwritable — say so (settings won't stick either).
                setStatus(String(localized: "Launched \(game.name) — play date not saved."))
            }
            // Automatic learns: an AUTO game GPTK can't drive gets remembered as DXMT for next time. The
            // eligibility is RE-checked with fresh state when the failure actually fires (see `watchGraphics`),
            // so a pin/uninstall between now and then can't clobber the user. Last, so a detected fallback
            // overrides the "Launched" status.
            let learnAppID = config.graphics == .auto && chosen == .gptk ? game.appID : nil
            watchGraphics(gameID(game), log: paths.log(forAppID: game.appID), name: game.name,
                          backend: chosen, exe: exe, autoLearnAppID: learnAppID)
            await awaitGameWindow(String(game.appID))
        } catch {
            setStatus(String(localized: "\(game.name): \(Self.resolveMessage(error))"))
        }
    }

    /// `play` with Windows Steam on an ARM64 Wine: the game in that client's bottle (`SteamClientARM64`), on the same
    /// Wine, from its own copy of the Wine's `wine.app` (its name and icon in the Dock, as for a manual game on it).
    /// The Wine picks its own arm64 D3DMetal or DXMT (`CX_GRAPHICS_BACKEND`), 32-bit DXMT included; Valve's client
    /// in the bottle serves Steamworks, so no bridge is staged. The x86 emulator is the game's (its settings), else the
    /// client's. Not here (yet): the Media Foundation bottle, the learned DXMT hint (learned on the Intel Wine —
    /// Automatic is the pure forward choice).
    private func playWithARM64Steam(_ game: SteamApp, config: GameConfig, session arm: SteamClientSession,
                                    runtime: String) async {
        // One account, one client: never beside the Intel bottle's.
        if session.isRunning || mfSession.isRunning {
            setStatus(String(localized: "Windows Steam is running on the Intel Wine. Quit it first to play on the ARM64 Wine."),
                      actionable: true)
            return
        }
        let client = SteamClientARM64(runtime: runtime, emulator: backend.steamARM64Emulator ?? .fex,
                                      paths: paths, runner: SystemProcessRunner())
        let (exe, is32): (URL?, Bool) = await Task.detached { [orchestrator] in
            let exe = orchestrator.resolvedExecutable(app: game, config: config)
            return (exe, exe.map { WindowsExecutable.is32Bit($0) } ?? false)
        }.value
        let chosen = BackendChooser.choose(config.graphics, is32Bit: is32)
        if let refusal = Self.bitnessRefusal(
            name: game.name, choice: config.graphics, chosen: chosen,
            is32: is32, dxmtConfigured: true, dxmtSupports32Bit: true) {
            setStatus(refusal)
            return
        }
        guard let exe else {
            setStatus(String(localized: "\(game.name): \(Self.resolveMessage(LaunchOrchestrator.LaunchError.executableNotFound(game.installURL)))"))
            return
        }
        // The game's copy of the Wine, made (or brought up to date with the Wine) off-main.
        let runtimeRoot = client.runtimeRoot, gameDir = client.gameDirectory(appID: game.appID), name = game.name
        let ownDXMT = ARM64OwnDXMT.forGame(config.envFlags, is32Bit: is32, runtimesARM64Dir: paths.runtimesARM64Dir)
        let wine: URL
        do {
            wine = try await Task.detached(priority: .userInitiated) {
                try CrossOverWineImporter.adaptARM64Layout(runtimeRoot)
                let icon = (try? Data(contentsOf: exe, options: .mappedIfSafe)).flatMap(PEIcon.icoData(fromExecutable:))
                return try ARM64GameApp.prepare(runtimeRoot: runtimeRoot, at: gameDir, name: name,
                                                id: String(game.appID), iconICO: icon, ownDXMT: ownDXMT)
            }.value
        } catch {
            setStatus(String(localized:
                "Couldn't prepare \(game.name)'s ARM64 Wine: \((error as NSError).localizedDescription)"))
            return
        }
        if !arm.isRunning || arm.isLaunching {
            setStatus(String(localized: "Starting Steam for \(game.name)…"), sticky: true)
        }
        guard await arm.ensureReadyForGame() else {
            let why = arm.launchError.map { ": \($0)" } ?? ""
            setStatus(String(localized: "\(game.name) needs Steam, which couldn't start\(why)."))
            return
        }
        let launch = SteamClientARM64.gameLaunch(graphics: chosen, gameEmulator: config.x86Emulator,
                                                 clientEmulator: client.emulator, is32Bit: is32)
        var launchConfig = config
        launchConfig.envFlags = launchConfig.envFlags.withoutARM64UnsupportedFixes
        // The game's graphics proxies on CrossOver's own D3DMetal/DXMT (`ARM64ProxyFixes`), as from Steam for macOS.
        let fixLines = ARM64ProxyFixes.apply(original: config.envFlags, to: &launchConfig.envFlags, graphics: chosen,
                                             gameExe: exe, gameDirectory: gameDir,
                                             spiderMan2FilesDir: paths.spiderMan2FixDir)
        if let failure = fixLines.first(where: { $0.contains("not staged") }) {
            setStatus(String(localized: "\(game.name) runs without its graphics fix (\(failure))."))
        }
        launchConfig.envFlags.extra.merge(launch.environment) { $1 }
        launchConfig.envFlags.applyFEXx87(is32Bit: is32)
        do {
            try await orchestrator.launchInBottle(
                app: game, config: launchConfig, backend: backend.usingARM64Wine(name: runtime, binary: wine),
                graphics: chosen, wine: wine, prefix: client.prefix,
                logURL: paths.log(forAppID: game.appID), gameExe: exe,
                spawnExecutable: ARM64GameApp.loader(in: gameDir), fourKPages: launch.fourKPages)
        } catch {
            setStatus(String(localized: "\(game.name): \(Self.resolveMessage(error))"))
            return
        }
        let now = Date()
        if (try? await configStore.updateGame(appID: game.appID, {
            $0.lastPlayed = now
            $0.executableIs32Bit = is32
        })) != nil {
            steamLastPlayed[game.appID] = now
            setStatus(config.envFlags.mediaFoundationNative
                ? String(localized: "Launched \(game.name) on the ARM64 Wine, without the Media Foundation bottle (not available there yet).")
                : String(localized: "Launched \(game.name)."))
        } else {
            setStatus(String(localized: "Launched \(game.name) — play date not saved."))
        }
        watchGraphics(gameID(game), log: paths.log(forAppID: game.appID), name: game.name,
                      backend: chosen, exe: exe, autoLearnAppID: nil)
        await awaitGameWindow(String(game.appID))
    }

    /// Open `winecfg` for the Steam bottle prefix (prefix-wide, so not per-game).
    /// - Parameter appID: the game the tool was opened from. Its Media Foundation flag decides which
    ///   bottle to target — a game that RUNS in the MF bottle must be configured there too, or the
    ///   settings the user edits belong to a prefix its game never touches. Omit for a bottle-wide tool.
    public func openWinecfg(appID: Int? = nil) async {
        await openSteamWineTool("winecfg", appID: appID)
    }

    /// Wine's game-controller panel, straight to `joy.cpl` rather than by way of the Control Panel grid.
    public func openGameControllers(appID: Int? = nil) async {
        await openSteamWineTool("control", arguments: ["joy.cpl"], appID: appID)
    }

    private func openSteamWineTool(_ tool: String, arguments: [String] = [], appID: Int?) async {
        var wantsMF = false
        if let appID { wantsMF = await configStore.load().config(for: appID).envFlags.mediaFoundationNative }
        guard let ctx = try? BottleResolver(paths: paths)
            .steamTool(config: backend, mediaFoundation: wantsMF) else {
            setStatus("No Wine configured."); return
        }
        await orchestrator.runWineTool(tool, arguments: arguments,
                                       prefix: ctx.prefix, wine: ctx.wineBinary)
    }

    // MARK: - Manual (non-Steam) games — each in its OWN isolated bottle (paths.manualBottle(id))

    /// Boot a manual game's private bottle (idempotent — fast once booted). Returns whether it's ready.
    @discardableResult
    public func ensureManualBottle(_ id: UUID) async -> Bool {
        // The choke point for all manual-bottle provisioning (add/install/winecfg/play). Refuse while bottles
        // are moving or the drive is unplugged — provisioning writes into a prefix under `bottlesRoot`.
        if launchBlockedByBottles() { return false }
        guard let wine = backend.wineBinaryPath else { setStatus("Set up Wine first."); return false }
        do {
            try await provisioner.provision(prefix: paths.manualBottle(id), wine: wine)
            return true
        } catch {
            setStatus(String(localized: "Couldn't set up the game's bottle: \(Self.resolveMessage(error))"))
            return false
        }
    }

    /// Make the game's copy of its bottle for `wine` (a Wine other than the default), the first time it's needed.
    ///
    /// An APFS clone of the normal bottle (near-free: only what the other Wine then changes takes space), so
    /// the game keeps its settings and installed runtimes; the normal bottle is never opened by that Wine.
    /// Refused while the normal bottle is running — a copy taken mid-write could be inconsistent. Then the
    /// copy is booted with its own Wine (a no-op when the clone is already a booted prefix).
    /// - Parameter fresh: boot a new, empty bottle instead of copying (an ARM64 Wine: its prefix holds arm64
    ///   system files, so an Intel bottle can't become one). The game's own files stay where they are.
    func ensureManualBottleCopy(_ game: ManualGame, wine name: String, binary: URL, fresh: Bool = false) async -> Bool {
        let original = paths.manualBottle(game.bottleID)
        let copy = paths.manualBottle(game.bottleID, wine: name)
        if !fresh, !FileManager.default.fileExists(atPath: copy.path) {
            guard !WineServerProbe.isLive(prefix: original) else {
                setStatus(String(localized: "\(game.name) is running — quit it first."))
                return false
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try BottleCopier.clone(original, to: copy)
                }.value
            } catch {
                setStatus(String(localized:
                    "Couldn't copy the game's bottle for \(name): \((error as NSError).localizedDescription)"))
                return false
            }
        }
        let isNew = !FileManager.default.fileExists(atPath: copy.path)
        do {
            try await provisioner.provision(prefix: copy, wine: binary)
        } catch {
            setStatus(String(localized: "Couldn't set up the game's bottle: \(Self.resolveMessage(error))"))
            return false
        }
        // A fresh copy (an ARM64 Wine's) starts with the game's saves and settings from the normal bottle.
        if fresh, isNew, FileManager.default.fileExists(atPath: original.path) {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try BottleUserData.importProfiles(from: original, to: copy)
                }.value
            } catch {
                setStatus(String(localized:
                    "\(game.name): its saves couldn't be brought over from the game's bottle: \((error as NSError).localizedDescription)"))
            }
        }
        return true
    }

    /// Delete a draft bottle that was provisioned but never added to the library (Add sheet cancel).
    public func discardManualBottle(_ id: UUID) async {
        if await !deleteBottle(id) {
            setStatus(String(localized: "Couldn't remove the bottle. Delete it in Finder: \(paths.manualBottle(id).path)"))
        }
    }

    /// Run an installer `.exe` in a specific game's bottle (detached) so it installs into THAT bottle's
    /// `drive_c`. The bottle is booted first if needed. The user then picks the installed game `.exe`.
    public func runInstaller(_ installer: URL, forBottle id: UUID) async {
        if launchBlockedByBottles() { return }
        guard await ensureManualBottle(id) else { return }
        do {
            _ = try await orchestrator.runInstaller(
                exe: installer, backend: backend, prefix: paths.manualBottle(id), logURL: paths.manualLog(id))
            // `runInstaller` blocks until the installer window closes, so we're here once setup is done.
            // "Run finished", not "Installer finished": the same call now runs configuration tools and
            // language selectors, and it also reads right for the add-game flow where it IS an installer.
            setStatus(String(localized: "Run finished."))
        } catch { setStatus(String(localized: "Couldn't run the installer: \(Self.resolveMessage(error))")) }
    }

    /// Run a program (an installer, a configuration tool) in the bottle `game` runs in, with its Wine — its own
    /// Wine's copy of the bottle when it has one. On an ARM64 Wine an x86 program runs on the Wine's default
    /// emulator (FEX): CrossArchitecture needs a 4 KB-page spawn, which only the game's launch does.
    public func runProgram(_ program: URL, for game: ManualGame) async {
        if launchBlockedByBottles() { return }
        guard let gameWine = await resolveManualWine(game), await prepareManualBottle(game, gameWine) else { return }
        do {
            _ = try await orchestrator.runInstaller(
                exe: program, backend: gameWine.config,
                prefix: paths.manualBottle(game.bottleID, wine: gameWine.bottleWine), logURL: paths.manualLog(game.id))
            setStatus(String(localized: "Run finished."))
        } catch { setStatus(String(localized: "Couldn't run the installer: \(Self.resolveMessage(error))")) }
    }

    /// The launchable shortcuts an installer wrote into a manual bottle (off-main FS scan). Empty until the
    /// user finishes the installer's wizard — it runs detached, so nothing exists the instant `runInstaller`
    /// returns. Powers the post-install "add these games" picker so an entry inherits the installer's own
    /// correct target + args + working dir instead of the user guessing an `.exe`.
    public func installedShortcuts(inBottle id: UUID) async -> [DiscoveredShortcut] {
        let prefix = paths.manualBottle(id)
        return await Task.detached { BottleShortcuts.discover(inBottle: prefix) }.value
    }

    /// Add a non-Steam game pointing at an absolute `.exe`, provisioning its bottle. `bottleID` defaults to
    /// the game's own `id` (a portable game owns its bottle 1:1); pass a shared `bottleID` when several games
    /// come from ONE installer so they co-reside in that install's prefix. Pass the pre-Add installer's draft
    /// `id` as `bottleID` so the game adopts the already-booted bottle. `workingDirectory`/`customArgs` come
    /// from an installer shortcut when inferred. Name defaults to the exe's filename.
    @discardableResult
    public func addManualGame(
        id: UUID = UUID(), bottleID: UUID? = nil, name: String, executable: URL,
        workingDirectory: URL? = nil, graphics: GraphicsChoice = .auto, customArgs: [String] = []
    ) async -> ManualGame? {
        let bottle = bottleID ?? id
        guard await ensureManualBottle(bottle) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? executable.deletingPathExtension().lastPathComponent : trimmed
        let game = ManualGame(
            id: id, bottleID: bottle, name: finalName, executablePath: executable,
            workingDirectory: workingDirectory, graphics: graphics, customArgs: customArgs)
        do {
            _ = try await configStore.saveManualGame(game)
            manualGames = sortedManual(manualGames + [game])
            if loadState == .empty { loadState = .loaded }
            setStatus(String(localized: "Added \(finalName)."))
            return game
        } catch {
            setStatus(String(localized: "Couldn't add game: \((error as NSError).localizedDescription)"))
            return nil
        }
    }

    /// Persist edits to a manual game (rename, change exe, launch options, perf flags).
    public func updateManual(_ game: ManualGame) async {
        do {
            _ = try await configStore.saveManualGame(game)
            manualGames = sortedManual(manualGames.filter { $0.id != game.id } + [game])
        } catch { setStatus(String(localized: "Couldn't save: \((error as NSError).localizedDescription)")) }
    }

    /// Remove a manual game from the library AND delete its isolated bottle. A portable game's original
    /// files on disk (outside the bottle) are left untouched. Refuses while the game's bottle is live (a live
    /// wineserver ⇒ the game is running; deleting the prefix under it would corrupt/orphan it).
    public func removeManual(_ game: ManualGame) async {
        guard !paths.manualBottleCopies(game.bottleID).contains(where: { WineServerProbe.isLive(prefix: $0) }) else {
            setStatus(String(localized: "\(game.name) is running — quit it first."))
            return
        }
        _ = try? await configStore.removeManualGame(id: game.id)
        // The cover belongs to the entry, not to the files on disk — dropping the entry drops it too, so
        // Covers/ doesn't accumulate images for games that no longer exist.
        CoverArtStore(coversDir: paths.coversDir).remove(for: game.id)
        // Its own copies of an ARM64 Wine's `wine.app` (`ARM64GameApp`) are per entry, never shared.
        let arm64Dir = paths.runtimesARM64Dir, gameID = game.id.uuidString
        _ = await Task.detached { ARM64GameApp.removeCopies(gameID: gameID, runtimesARM64Dir: arm64Dir) }.value
        manualGames.removeAll { $0.id == game.id }
        if games.isEmpty && availableManualGames.isEmpty { loadState = .empty }
        // Ref-counted: entries installed together share a bottle — only delete the prefix when this was the
        // last entry using it. A portable game's original files (outside the bottle) are never touched.
        if manualGames.contains(where: { $0.bottleID == game.bottleID }) {
            setStatus(String(localized: "Removed \(game.name)."))
        } else if await deleteBottle(game.bottleID) {
            setStatus(String(localized: "Removed \(game.name)."))
        } else {
            setStatus(String(localized:
                "Removed \(game.name), but couldn't delete its bottle — remove it in Finder: \(paths.manualBottle(game.bottleID).path)"))
        }
    }

    /// A manual game's own Wine, resolved the same way for a launch and for its Wine tools.
    struct ManualGameWine {
        /// The backend config with the game's Wine in place of the default (`BackendConfig.usingWine` & co).
        let config: BackendConfig
        /// The game's own Wine when it isn't the default — names its copy of the bottle; nil = the normal one.
        let bottleWine: String?
        let isARM64: Bool
        /// ARM64: the loader inside the game's copy of `wine.app`, exec'd by its real path (`ARM64GameApp.loader`).
        let arm64Loader: URL?
    }

    /// Resolve `game`'s Wine (`ManualGame.wineRuntimeName`); nil after saying why in the status bar.
    func resolveManualWine(_ game: ManualGame) async -> ManualGameWine? {
        // The game's own Wine, when it isn't the default: that Wine's binary (and its own DXMT), in its own
        // copy of the bottle — see `ManualGame.wineRuntimeName`.
        let bottleWine = game.wineOverride(defaultWine: backend.wineRuntimeName)
        // An imported ARM64 Wine (experimental) lives apart from the Intel ones; it gets a fresh bottle of its
        // own (an Intel prefix can't be copied into an ARM64 one) and chooses its own graphics modules.
        let arm64Dir = bottleWine.map { paths.runtimesARM64Dir.appendingPathComponent($0, isDirectory: true) }
        let isARM64 = arm64Dir.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let cfg: BackendConfig
        // ARM64: the loader inside the game's copy of `wine.app`, exec'd by its real path (`ARM64GameApp.loader`).
        var arm64Loader: URL?
        if let bottleWine {
            let dir = isARM64 ? arm64Dir! : paths.runtimesDir.appendingPathComponent(bottleWine, isDirectory: true)
            if isARM64 { try? CrossOverWineImporter.adaptARM64Layout(dir) }
            guard let binary = RuntimeManager.locateWineBinary(in: dir) else {
                setStatus(String(localized:
                    "\(game.name): its Wine (\(bottleWine)) isn't installed any more — choose another in the game's settings."))
                return nil
            }
            if isARM64 {
                // The game runs in its own copy of the Wine's signed `wine.app`, named after it (`ARM64GameApp`).
                let gameDir = ARM64GameApp.directory(
                    runtimesARM64Dir: paths.runtimesARM64Dir, runtime: bottleWine, gameID: game.id.uuidString)
                let exe = game.executablePath, name = game.name, id = game.id.uuidString
                let flags = game.envFlags, arm64Dir = paths.runtimesARM64Dir
                do {
                    let loader = try await Task.detached(priority: .userInitiated) {
                        let ownDXMT = ARM64OwnDXMT.forGame(flags, is32Bit: WindowsExecutable.is32Bit(exe),
                                                           runtimesARM64Dir: arm64Dir)
                        let icon = (try? Data(contentsOf: exe, options: .mappedIfSafe))
                            .flatMap(PEIcon.icoData(fromExecutable:))
                        return try ARM64GameApp.prepare(runtimeRoot: dir, at: gameDir, name: name, id: id,
                                                        iconICO: icon, ownDXMT: ownDXMT)
                    }.value
                    cfg = backend.usingARM64Wine(name: bottleWine, binary: loader)
                    arm64Loader = ARM64GameApp.loader(in: gameDir)
                } catch {
                    setStatus(String(localized:
                        "Couldn't prepare \(game.name)'s ARM64 Wine: \((error as NSError).localizedDescription)"))
                    return nil
                }
            } else {
                cfg = backend.usingWine(name: bottleWine, binary: binary)
            }
        } else {
            cfg = backend
        }
        return ManualGameWine(config: cfg, bottleWine: bottleWine, isARM64: isARM64, arm64Loader: arm64Loader)
    }

    /// The game's bottle, ready for `gameWine`: the normal one booted, and the Wine's own copy made and provisioned.
    func prepareManualBottle(_ game: ManualGame, _ gameWine: ManualGameWine) async -> Bool {
        guard await ensureManualBottle(game.bottleID) else { return false }
        if let bottleWine = gameWine.bottleWine, let wine = gameWine.config.wineBinaryPath {
            guard await ensureManualBottleCopy(game, wine: bottleWine, binary: wine, fresh: gameWine.isARM64)
            else { return false }
        }
        return true
    }

    /// Launch a manual game in its OWN bottle under its resolved backend (Automatic / GPTK / DXMT; no Steam
    /// needed). Resolves the `graphics` choice with `BackendChooser` exactly like `play` does for Steam games
    /// (32-bit → DXMT, else GPTK), boots the bottle, then routes through `BottleResolver` so the game runs on
    /// the right runtime — GPTK in place, or DXMT's cloned+overlaid variant. The clone/overlay runs off-main.
    public func playManual(_ game: ManualGame) async {
        guard backend.isWineConfigured, !manualBusyIDs.contains(game.id) else { return }
        if launchBlockedByBottles() { return }
        manualBusyIDs.insert(game.id); defer { manualBusyIDs.remove(game.id) }
        guard let gameWine = await resolveManualWine(game) else { return }
        let cfg = gameWine.config, bottleWine = gameWine.bottleWine
        let isARM64 = gameWine.isARM64, arm64Loader = gameWine.arm64Loader
        // Read the exe's bitness off-main — a PE-header read on a possibly-slow/external volume must not block
        // the UI (mirrors `play`). Manual games carry no learned hint (that reactive machinery is Steam-only),
        // so Automatic here is the pure forward choice: 32-bit → DXMT, else GPTK.
        let is32 = await Task.detached { WindowsExecutable.is32Bit(game.executablePath) }.value
        // The ARM64 Wine brings both backends, 32-bit DXMT included (`lib/dxmt/i386-windows`).
        let dxmtConfigured = isARM64 || cfg.libDir(for: .dxmt) != nil
        let chosen = BackendChooser.choose(game.graphics, is32Bit: is32)
        if let refusal = Self.bitnessRefusal(
            name: game.name, choice: game.graphics, chosen: chosen,
            is32: is32, dxmtConfigured: dxmtConfigured, dxmtSupports32Bit: isARM64 || cfg.dxmtSupports32Bit) {
            setStatus(refusal)
            return
        }
        guard await prepareManualBottle(game, gameWine) else { return }
        // ARM64: the Wine picks the backend's modules itself; Silo resolves on the bare runtime (no overlay).
        var launchGame = game
        if isARM64 {
            launchGame.envFlags = launchGame.envFlags.withoutARM64UnsupportedFixes
            // God of War's depth fix on CrossOver's own D3DMetal/DXMT (`ARM64ProxyFixes`); the d3d12 proxies are
            // Steam games' only. Its log line goes to the status bar only when the fix couldn't be applied.
            if let bottleWine {
                let gameDir = ARM64GameApp.directory(
                    runtimesARM64Dir: paths.runtimesARM64Dir, runtime: bottleWine, gameID: game.id.uuidString)
                let lines = ARM64ProxyFixes.apply(original: game.envFlags, to: &launchGame.envFlags, graphics: chosen,
                                                  gameExe: game.executablePath, gameDirectory: gameDir,
                                                  spiderMan2FilesDir: paths.spiderMan2FixDir, d3d12Fixes: false)
                if let failure = lines.first(where: { $0.contains("not staged") }) {
                    setStatus(String(localized: "\(game.name) runs without its graphics fix (\(failure))."))
                }
            }
            launchGame.envFlags.extra["CX_GRAPHICS_BACKEND"] = BackendConfig.arm64GraphicsBackend(chosen)
            if let emulator = game.x86Emulator.cxValue { launchGame.envFlags.extra["CX_X86_EMULATOR"] = emulator }
            launchGame.envFlags.applyFEXx87(is32Bit: is32)
        }
        let context: LaunchContext
        do {
            context = try await Task.detached { [paths, isARM64] in
                try BottleResolver(paths: paths).manual(
                    game, backend: isARM64 ? .gptk : chosen, config: cfg, bottleWine: bottleWine)
            }.value
        } catch {
            setStatus(String(localized: "\(game.name): \(Self.resolveMessage(error))"))
            return
        }
        do {
            // The resolved runtime is the chosen backend's variant; feed it to the orchestrator as the launch wine.
            // No alt-loader host on ARM64: the host is an x86_64 program that loads the Intel ntdll, and an arm64
            // one would need Apple's cross-architecture entitlement, which an ad-hoc signed Silo can't carry. The
            // game's identity comes from its own copy of the signed `wine.app` instead (`ARM64GameApp`).
            try await orchestrator.launchManualGame(
                launchGame, backend: cfg, graphics: isARM64 ? chosen : context.graphics,
                wine: context.wineBinary, prefix: context.prefix, logURL: paths.manualLog(game.id),
                spawnExecutable: arm64Loader,
                fourKPages: isARM64 && game.x86Emulator.needs4KPages,
                altLoaderTarget: isARM64 ? nil : .init(gameName: game.name, gameID: game.id.uuidString,
                                                       hostAppsDir: paths.hostAppsDir,
                                                       playLink: .playManual(id: game.id)))
            // See the matching NOTE in play(above) — reverted for the same reason.
            do {
                let now = Date()
                _ = try await configStore.updateManualGame(id: game.id) { $0.lastPlayed = now }
                if let index = manualGames.firstIndex(where: { $0.id == game.id }) {
                    manualGames[index].lastPlayed = now
                }
                setStatus(String(localized: "Launched \(game.name)."))
            } catch {
                // The game IS running, but config.json is unwritable — say so (settings won't stick either).
                setStatus(String(localized: "Launched \(game.name) — play date not saved."))
            }
            // Watch the ACTUALLY-chosen backend engage; manual games never auto-learn (no reactive reroute) —
            // an Automatic manual game GPTK can't drive surfaces the honest "switch to DXMT" fallback message.
            watchGraphics(.manual(game.id), log: paths.manualLog(game.id),
                          name: game.name, backend: chosen, exe: game.executablePath)
            await awaitGameWindow(game.id.uuidString)
        } catch {
            setStatus(String(localized: "\(game.name): \(Self.resolveMessage(error))"))
        }
    }

    /// Human-readable, actionable text for the errors the launch/provision paths throw. (Steam-client
    /// startup failures don't reach here — `SteamClientSession.launchError` surfaces those.) Falls back
    /// to the system description for anything unmapped.
    static func resolveMessage(_ error: Error) -> String {
        switch error {
        case BottleResolver.ResolveError.backendNotConfigured(let graphics):
            "\(graphics.displayName) runtime isn't installed — set it up in Settings first."
        case BottleResolver.ResolveError.wineNotConfigured,
             LaunchOrchestrator.LaunchError.wineNotConfigured,
             WinePrefixProvisioner.ProvisionError.wineNotConfigured:
            "No Wine configured."
        case LaunchOrchestrator.LaunchError.executableNotFound(let url):
            "couldn't find the game's program in \(url.path) — choose the correct .exe in the game's settings."
        case LaunchOrchestrator.LaunchError.unsupported32BitOnGPTK:
            // Backstop: the UI refuses 32-bit-on-GPTK earlier with a richer, DXMT-steering message
            // (unsupported32BitMessage); this covers any launch path that reaches the orchestrator directly.
            "this is a 32-bit game — GPTK / D3DMetal is 64-bit-only. Use DXMT (Settings → DXMT)."
        case WinePrefixProvisioner.ProvisionError.winebootFailed:
            "couldn't initialize the game's Wine bottle — check your Wine setup in Settings."
        case RuntimeVariants.VariantError.cloneFailed:
            "couldn't prepare the DXMT runtime — you may be low on disk space."
        case GraphicsLinker.LinkError.sourceMissing:
            "the graphics runtime is incomplete — re-download it in Settings."
        default:
            (error as NSError).localizedDescription
        }
    }

    // MARK: - Desktop shortcuts

    /// Create a Desktop shortcut for a Steam game (default location: the Desktop). The shortcut is a small
    /// `.app` that opens a `silo://play/steam/<appID>` deep link — so clicking it plays the game through Silo
    /// with the co-resident Steam client and the game's Automatic/chosen backend, resolved fresh each time.
    /// Returns the bundle URL (for the caller to stamp an icon + reveal in Finder), or nil with the failure in
    /// the status bar.
    @discardableResult
    public func makeShortcut(for game: SteamApp, into directory: URL? = nil) async -> URL? {
        await writeShortcut(name: game.name, link: .playSteam(appID: game.appID), into: directory)
    }

    /// Create a Desktop shortcut for a manual (non-Steam) game — a `.app` opening `silo://play/manual/<id>`,
    /// which plays it through Silo under its chosen backend, in its own isolated bottle.
    @discardableResult
    public func makeShortcut(for game: ManualGame, into directory: URL? = nil) async -> URL? {
        await writeShortcut(name: game.name, link: .playManual(id: game.id), into: directory)
    }

    /// Shared writer: build the shortcut `.app` off the main actor (small FS I/O) and set a status. Creating a
    /// shortcut touches only the destination folder (never a bottle or Wine), so it's allowed anytime — even
    /// before setup; a click before setup just lands on onboarding, exactly as pressing Play would.
    /// The folder *Create Shortcut* writes into, per the user's preference.
    ///
    /// `~/Applications/Silo/` is created on demand — it doesn't exist on a fresh account, and macOS won't
    /// make it for us. If that fails we fall back to the Desktop rather than refusing: a shortcut somewhere
    /// is better than no shortcut.
    private func shortcutDestination() -> URL? {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        guard backend.shortcutsInApplications else { return desktop }
        guard let apps = FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask).first
        else { return desktop }
        let dir = apps.appendingPathComponent("Silo", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            return desktop
        }
    }

    private func writeShortcut(name: String, link: SiloDeepLink, into directory: URL?) async -> URL? {
        guard let dir = directory ?? shortcutDestination() else {
            setStatus("Couldn't find a folder to put the shortcut in."); return nil
        }
        do {
            let app = try await Task.detached { try GameShortcut(name: name, link: link).write(into: dir) }.value
            setStatus(String(localized: "Created a shortcut for \(name)."))
            return app
        } catch GameShortcut.ShortcutError.destinationOccupied(let filename) {
            // Something the user owns already has that name — never silently delete it.
            setStatus(String(localized: "Couldn't create the shortcut — “\(filename)” already exists there. Rename or remove it first."))
            return nil
        } catch {
            setStatus(String(localized: "Couldn't create the shortcut: \((error as NSError).localizedDescription)"))
            return nil
        }
    }

    /// Open `winecfg` for a manual game's OWN bottle (Windows version, libraries — isolated per game).
    public func openManualWinecfg(_ game: ManualGame) async {
        await openManualWineTool("winecfg", game: game)
    }

    /// Wine's game-controller panel for a manual game's own bottle. Reachable nowhere else: unlike the
    /// Steam bottle, a manual bottle has no Control Panel entry in Settings.
    public func openManualGameControllers(_ game: ManualGame) async {
        await openManualWineTool("control", arguments: ["joy.cpl"], game: game)
    }

    /// In the bottle the game runs in, with its Wine: its own Wine's copy of the bottle when it has one. On an ARM64
    /// Wine the tools are arm64 programs, so no x86 emulator choice applies. (The bottle is `bottleID`'s — a game
    /// sharing an installer's bottle used to open a bottle of its own id here.)
    private func openManualWineTool(_ tool: String, arguments: [String] = [], game: ManualGame) async {
        guard let gameWine = await resolveManualWine(game), await prepareManualBottle(game, gameWine) else { return }
        guard let ctx = try? BottleResolver(paths: paths).manualTool(
            game.bottleID, config: gameWine.config, bottleWine: gameWine.bottleWine) else {
            setStatus("No Wine configured."); return
        }
        await orchestrator.runWineTool(tool, arguments: arguments,
                                       prefix: ctx.prefix, wine: ctx.wineBinary)
    }

    /// Remove a manual game's bottle directory off the main actor (it can be large once a game is
    /// installed). Returns whether the bottle is gone — an already-absent dir counts as success (the Add
    /// sheet can cancel before its draft bottle ever provisioned).
    private func deleteBottle(_ id: UUID) async -> Bool {
        // The per-Wine copies go with it (`AppPaths.manualBottle(_:wine:)`).
        let urls = paths.manualBottleCopies(id)
        return await Task.detached(priority: .utility) {
            var allGone = true
            for url in urls {
                do { try FileManager.default.removeItem(at: url) } catch {
                    let nsError = error as NSError
                    if !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileNoSuchFileError) {
                        allGone = false
                    }
                }
            }
            return allGone
        }.value
    }

    /// Watch a launched game's log; surface an actionable status if its backend never engaged (the log shows
    /// wine's own wined3d driving d3d1x, which for the titles this happens to then fails to create a device).
    /// For an `.auto` Steam game under GPTK (`autoLearnAppID` set) Silo REROUTES: it persists `.dxmt` so the
    /// next launch uses it. Nothing happens until a failure fires, so the failure-only work (reading the exe's
    /// imports, a fresh config read) is deferred to `handleGraphicsFallback` rather than done on every launch.
    private func watchGraphics(_ id: GameID, log: URL, name: String, backend graphics: GraphicsBackend,
                               exe: URL?, autoLearnAppID: Int? = nil) {
        monitors[id]?.stop()   // supersede any prior launch's monitor for the same game
        let monitor = GraphicsFallbackMonitor()
        monitors[id] = monitor
        monitor.start(url: log, backend: graphics) { [weak self] in
            guard let self else { return }
            self.monitors[id] = nil          // fires at most once, then drops itself
            Task { @MainActor in
                await self.handleGraphicsFallback(name: name, backend: graphics, exe: exe, autoLearnAppID: autoLearnAppID)
            }
        }
    }

    /// React to a detected backend non-engagement. `dxmtMightHelp` — a PE import-table read — is computed
    /// HERE, only on the rare failure (never on a healthy launch). An `.auto` Steam GPTK game DXMT could help
    /// is rerouted (`learnDXMT`); everything else gets an honest message.
    private func handleGraphicsFallback(
        name: String, backend graphics: GraphicsBackend, exe: URL?, autoLearnAppID: Int?) async {
        let dxmtMightHelp = await Task.detached { exe.map { BackendChooser.dxmtMightHelp(exe: $0) } ?? true }.value
        if graphics == .gptk, dxmtMightHelp, let appID = autoLearnAppID, backend.libDir(for: .dxmt) != nil {
            await learnBackend(appID: appID, name: name, dxmtMightHelp: dxmtMightHelp)
        } else {
            setStatus(fallbackMessage(name: name, backend: graphics, dxmtMightHelp: dxmtMightHelp))
        }
    }

    /// Record a `.dxmt` LEARNED hint (not the user's `graphics`) for an `.auto` Steam game GPTK couldn't
    /// drive, so the next launch uses DXMT while `.auto` — and the settings UI — stay intact. The hint is
    /// stamped with the current GPTK runtime so a later GPTK upgrade re-probes GPTK. Re-reads current state
    /// first, so a backend the user pinned (or a DXMT uninstalled) since launch is never clobbered, and the
    /// "will use DXMT next time" line is shown only if the write actually stuck.
    private func learnBackend(appID: Int, name: String, dxmtMightHelp: Bool) async {
        guard await configStore.load().config(for: appID).graphics == .auto, backend.libDir(for: .dxmt) != nil
        else { setStatus(fallbackMessage(name: name, backend: .gptk, dxmtMightHelp: dxmtMightHelp)); return }
        let runtime = backend.gptkRuntimeName   // captured out of the @Sendable mutate closure
        do {
            _ = try await configStore.updateGame(appID: appID) {
                $0.learnedBackend = .dxmt
                $0.learnedUnderRuntime = runtime
            }
            setStatus(String(localized: "\(name): GPTK / D3DMetal couldn't run this game — Silo will use DXMT next launch."))
        } catch {   // persist failed — don't promise a switch that didn't stick
            setStatus(String(localized: "\(name): GPTK / D3DMetal couldn't run this game. Set its graphics to DXMT."))
        }
    }

    /// `graphicsFallbackMessage` with `dxmtAvailable` read live from the current config.
    private func fallbackMessage(name: String, backend graphics: GraphicsBackend, dxmtMightHelp: Bool) -> String {
        Self.graphicsFallbackMessage(
            name: name, backend: graphics, dxmtAvailable: backend.libDir(for: .dxmt) != nil, dxmtMightHelp: dxmtMightHelp)
    }

    /// The user-facing message when a backend didn't engage. Pure + table-testable. Never claims a working
    /// "fallback". Steers to DXMT (Steam and manual games both have a per-game Graphics setting) only when
    /// DXMT could actually translate this game (`dxmtMightHelp`) — a D3D12 or D3D9-only title, which DXMT
    /// can't run, gets no false steer.
    static func graphicsFallbackMessage(
        name: String, backend: GraphicsBackend, dxmtAvailable: Bool, dxmtMightHelp: Bool
    ) -> String {
        switch backend {
        case .gptk:
            guard dxmtMightHelp else {
                // DXMT can't help (D3D12 → GPTK is the only Metal path; D3D9-only → Wine's wined3d).
                return "\(name): GPTK / D3DMetal couldn't drive this game's graphics."
            }
            return "\(name): GPTK / D3DMetal couldn't drive this game's graphics. "
                + dxmtSteer(dxmtAvailable: dxmtAvailable)
        case .dxmt:
            return "\(name): DXMT couldn't drive this game's graphics. "
                + "Check the DXMT runtime in Settings → DXMT."
        }
    }

    /// The refusal message if the resolved backend can't run this executable's bitness — a 32-bit game pinned
    /// to GPTK (64-bit-only), or one routed to a DXMT build with no i386 modules — else nil. Pure, and shared
    /// by `play` and `playManual` so their guards (and the "needs the 32-bit DXMT build" text) can't drift.
    nonisolated static func bitnessRefusal(
        name: String, choice: GraphicsChoice, chosen: GraphicsBackend,
        is32: Bool, dxmtConfigured: Bool, dxmtSupports32Bit: Bool
    ) -> String? {
        // A 32-bit game under an EXPLICIT GPTK pin is a dead end (Apple ships no i386 D3DMetal); Automatic
        // routes 32-bit to DXMT, so this is only reachable when the user pinned GPTK. Steer to DXMT.
        if choice == .gptk, is32 {
            return unsupported32BitMessage(name: name, dxmtAvailable: dxmtConfigured)
        }
        // A 32-bit game routed to DXMT needs the runtime's i386 modules; a 64-bit-only build would launch to a
        // silent black screen. (An unconfigured DXMT is caught later by the resolver's "install DXMT" message.)
        if is32, chosen == .dxmt, dxmtConfigured, !dxmtSupports32Bit {
            return "\(name) needs the 32-bit DXMT build — update DXMT in Settings."
        }
        return nil
    }

    /// The message when a 32-bit (i386) game is refused under an explicit GPTK choice. GPTK / D3DMetal is
    /// 64-bit-only (Apple ships no 32-bit D3DMetal), so the game is steered to DXMT / Automatic. Pure.
    nonisolated static func unsupported32BitMessage(name: String, dxmtAvailable: Bool) -> String {
        "\(name) is a 32-bit game — GPTK / D3DMetal is 64-bit-only and can't run it. "
            + dxmtSteer(dxmtAvailable: dxmtAvailable)
    }

    /// The DXMT-steering suffix shared by the graphics-fallback and 32-bit-refusal messages, adapting to
    /// DXMT readiness. Both Steam and manual games expose a per-game Graphics setting.
    nonisolated private static func dxmtSteer(dxmtAvailable: Bool) -> String {
        dxmtAvailable
            ? "Switch this game's graphics to DXMT in its settings."
            : "Set up DXMT in Settings → DXMT first."
    }
}
