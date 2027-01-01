import AppKit
import Foundation

/// Composition root: constructs every service + the long-lived view models, and wires them together.
@MainActor
@Observable
public final class AppEnvironment {
    public let paths: AppPaths
    let configStore: ConfigStore
    let runner: ProcessRunning
    let linker: GraphicsLinker
    let orchestrator: LaunchOrchestrator
    let discovery: DiscoveryEngine
    let runtimeManager: RuntimeManager
    /// Runs Wine maintenance tools + registry tweaks (Retina) against the shared Steam bottle.
    let wineTools: WineTools

    public let gameLibrary: GameLibraryViewModel
    public let backendSettings: BackendSettingsViewModel
    public let runtime: RuntimeViewModel
    /// The DXMT settings tab / onboarding step — the SAME install flow as `runtime`, parameterized for
    /// DXMT (its own releases, its own default persisted to `BackendConfig.dxmtLibDirPath`).
    public let dxmtRuntime: RuntimeViewModel
    public let gptkManager: GPTKManagerViewModel
    /// The Media Foundation settings tab — imports the MF package and builds the MF bottle from it.
    public let mediaFoundation: MediaFoundationViewModel
    /// The Media Foundation bottle's Steam client. Held so backend changes reach it too — it launches
    /// Steam with the same wine as the normal one.
    let mfClientSession: SteamClientSession
    /// The Steam bottle's settings VM (setup / launch), shared by the Library + the settings pane.
    public let steamBottleVM: SteamBottleViewModel
    /// The owner of the Steam bottle's live client (shared by the Library + the settings pane).
    public let steamClientSession: SteamClientSession
    public let steamStore = SteamStoreClient()

    private let updater: Updater
    /// The inline self-update flow (check / download / relaunch) — Settings → General → Updates.
    public let updates: UpdateCoordinator
    /// The bottles-location move flow (Settings → General → Bottles).
    public let bottles: BottlesRelocationCoordinator
    public private(set) var didBootstrap = false

    // MARK: Rosetta (the Wine Silo runs is x86_64 — nothing launches without it)

    /// The startup check found no Rosetta. Drives the install prompt in the library and onboarding.
    public private(set) var rosettaMissing = false
    public private(set) var rosettaInstalling = false
    /// `softwareupdate`'s own words when an install failed, for the prompt to show.
    public private(set) var rosettaMessage: String?

    /// Install Rosetta without sending the user to Terminal (`RosettaCheck.install`). A zero exit counts as
    /// installed even if the daemon isn't up yet: `softwareupdate` is the authority on its own install, and
    /// a check that disagreed would keep the prompt coming back for nothing.
    public func installRosetta() async {
        guard !rosettaInstalling else { return }
        rosettaInstalling = true
        defer { rosettaInstalling = false }
        do {
            try await RosettaCheck.install(runner: runner)
            rosettaMissing = false
            rosettaMessage = nil
        } catch {
            rosettaMessage = error.localizedDescription
        }
    }
    private var isBootstrapping = false

    // MARK: Steam (Silo)'s privacy grant (Steam inherits it; without it Steam Input has no virtual pad)

    /// "Steam (Silo)" lacks its grant: drives the guide window in the library. macOS 27.3 no longer prompts for it
    /// nor lists the app, so Silo's own window is the only guide the user gets.
    public var steamLauncherNeedsAccess = false
    /// The guide sent the user to System Settings and is waiting for the grant.
    public private(set) var steamLauncherAccessWaiting = false

    /// Asks "Steam (Silo)" whether it has its grant and shows the guide when it hasn't (nothing when Steam for macOS
    /// is off or the launcher gave no answer).
    public func checkSteamLauncherAccess() async {
        if await NativeSteamSetup(paths: paths, runner: runner).launcherHasAccess() == false {
            steamLauncherNeedsAccess = true
        }
    }

    /// The guide's button: System Settings at the grant's list (where "+" offers "Steam (Silo)" under Recently
    /// Requested, since the check that opened the guide asked for the grant), then a check every few seconds, for as long as the
    /// guide is open (macOS's own sheets can take the user minutes), that closes it once macOS counts the app as allowed.
    public func openSteamLauncherAccessSettings() {
        let setup = NativeSteamSetup(paths: paths, runner: runner)
        NSWorkspace.shared.open(SteamLauncherApp.privacySettingsURL)
        guard !steamLauncherAccessWaiting else { return }
        steamLauncherAccessWaiting = true
        Task {
            defer { steamLauncherAccessWaiting = false }
            while steamLauncherNeedsAccess {                     // until allowed, or closed with "Later"
                try? await Task.sleep(for: .seconds(3))
                guard steamLauncherNeedsAccess else { return }
                if await setup.launcherHasAccess() == true {
                    steamLauncherNeedsAccess = false
                    gameLibrary.setStatus(String(localized: "“Steam (Silo)” is allowed: Steam Input works with your controller."))
                    return
                }
            }
        }
    }
    /// A deep link (from a Desktop shortcut) that arrived before the app finished bootstrapping — the library
    /// isn't loaded yet, so we hold it and route it the moment `bootstrap()` completes. At most one is kept
    /// (the newest click wins); a link that arrives once bootstrapped routes immediately, never queued.
    private var pendingDeepLink: SiloDeepLink?
    /// Re-entrancy guard for the guided setup chain (the onboarding "Set up" button) — a double-tap in the
    /// sub-millisecond window before the runtime/bottle busy flags flip would otherwise start two chains.
    private var isRunningFullSetup = false

    public init(
        paths: AppPaths = .standard(),
        runner: ProcessRunning = SystemProcessRunner(),
        updater: Updater? = nil,
        runtimeSession: URLSession = .shared
    ) {
        self.paths = paths
        self.runner = runner
        self.wineTools = WineTools(runner: runner)
        let updater = updater ?? Updater(runner: runner)
        self.updater = updater
        self.updates = UpdateCoordinator(updater: updater, updatesDir: paths.updatesDir)
        self.bottles = BottlesRelocationCoordinator(paths: paths, updater: updater)

        let configStore = ConfigStore(paths: paths)
        let linker = GraphicsLinker()
        let discovery = DiscoveryEngine()
        let orchestrator = LaunchOrchestrator(runner: runner, linker: linker,
                                              steamClientRoot: paths.steamBottleClientDir,
                                              dualSenseFolder: DualSenseOptions.folder(supportDir: paths.supportDir))
        let runtimeManager = RuntimeManager(paths: paths, runner: runner, session: runtimeSession)

        self.configStore = configStore
        self.linker = linker
        self.discovery = discovery
        self.orchestrator = orchestrator
        self.runtimeManager = runtimeManager

        let initialBackend = BackendConfig()
        self.backendSettings = BackendSettingsViewModel(
            config: initialBackend, configStore: configStore)
        self.runtime = RuntimeViewModel(manager: runtimeManager, repo: Silo.wineRepo)
        let backendSettings = self.backendSettings
        self.dxmtRuntime = RuntimeViewModel(
            kind: .dxmt(manager: runtimeManager,
                        wineRuntimeName: { backendSettings.config.wineRuntimeName }),
            manager: runtimeManager, repo: Silo.wineRepo)
        self.gptkManager = GPTKManagerViewModel(importer: GPTKImporter(runner: runner, paths: paths))
        // Reads the wine binary lazily off `backendSettings`: it's chosen (and can change) in another
        // tab, and the recipe only needs it at the moment it runs.
        self.mediaFoundation = MediaFoundationViewModel(
            importer: MediaFoundationImporter(paths: paths),
            cloner: BottleCloner(runner: runner),
            installer: MediaFoundationInstaller(runner: runner),
            paths: paths,
            configStore: configStore,
            wineBinary: { backendSettings.config.wineBinaryPath },
            wineRuntimeName: { backendSettings.config.wineRuntimeName })

        // The single Steam bottle + its live client session + settings VM. The client runs on the base wine
        // (CEF needs no d3d; a co-resident game picks the variant runtime — shared wineserver).
        let steamBottle = SteamBottle(runner: runner, paths: paths)
        // Never two Steams at once: while macOS Steam runs, neither session starts the Windows client.
        let steamClientSession = SteamClientSession(bottle: steamBottle, orchestrator: orchestrator,
                                                    macSteamRunning: { MacSteamProcess.isRunning() })
        // The Media Foundation bottle's own client. A second session rather than a switchable one: each
        // owns its bottle's client for the app's lifetime, and a game's flag picks which it launches
        // against. Steamworks IPC is prefix-scoped, so the game and its client must share a prefix.
        let mfClientSession = SteamClientSession(
            bottle: SteamBottle(runner: runner, paths: paths, kind: .mediaFoundation),
            orchestrator: orchestrator, macSteamRunning: { MacSteamProcess.isRunning() })
        let steamBottleVM = SteamBottleViewModel(
            bottle: steamBottle, session: steamClientSession)
        self.steamClientSession = steamClientSession
        self.mfClientSession = mfClientSession
        self.steamBottleVM = steamBottleVM

        let gameLibrary = GameLibraryViewModel(
            bottle: steamBottle, discovery: discovery, orchestrator: orchestrator,
            configStore: configStore, paths: paths, backend: initialBackend,
            session: steamClientSession,
            mfSession: mfClientSession,
            provisioner: WinePrefixProvisioner(runner: runner))
        self.gameLibrary = gameLibrary
        // "Launching…" lasts until the game's window is on screen.
        gameLibrary.windowWatcher = GameWindowWatcher()
        // Windows Steam on an imported ARM64 Wine (Settings → Steam), in its own bottle per runtime.
        gameLibrary.makeARM64Session = { runtime, emulator in
            SteamClientSession(
                arm64: SteamClientARM64(runtime: runtime, emulator: emulator, paths: paths, runner: runner),
                bottle: SteamBottle(runner: runner, paths: paths, arm64Runtime: runtime),
                cloner: BottleCloner(runner: runner), orchestrator: orchestrator,
                macSteamRunning: { MacSteamProcess.isRunning() })
        }
        // Settings → Steam bottle → Launch follows the same choice as the Library's Open Steam.
        steamBottleVM.arm64Session = { [weak gameLibrary] in gameLibrary?.arm64Session }
        steamBottleVM.arm64Chosen = { [weak gameLibrary] in gameLibrary?.steamARM64Chosen == true }
        // "Use Steam for macOS in Silo": read at each click, and only while Steam for macOS itself is on.
        let macSteamSetup = NativeSteamSetup(paths: paths)
        gameLibrary.macSteamRoute = {
            guard UserDefaults.standard.bool(forKey: MacSteamHandoff.optionKey), macSteamSetup.isEnabled else { return nil }
            return MacSteamHandoff(launcherApp: macSteamSetup.launcherAppURL)
        }

        backendSettings.onChange = { [weak self] in self?.applyBackend($0) }
        gptkManager.onDefaultChanged = { [weak self] install in
            Task { await self?.backendSettings.applyDefaultGPTK(install) }
        }
        runtime.onDefaultChanged = { [weak self] install in
            Task {
                await self?.backendSettings.applyDefaultWine(install)
                self?.warmGStreamer()   // a newly installed Wine has no GStreamer registry yet
            }
        }
        // The DXMT default persists to a different config field (the DXMT lib dir); an unusable install
        // (no module dir) is ignored so the config never adopts a broken runtime.
        dxmtRuntime.onDefaultChanged = { [weak self] install in
            guard let lib = install.artifact else { return }
            Task {
                await self?.backendSettings.applyDXMTLibDir(lib, name: install.name)
                self?.warmGStreamer()   // the DXMT clone, and so its registry, can be made now
            }
        }
        // Removing the CURRENT default runtime clears its persisted config path, so the readiness gates
        // (all `!= nil` checks) don't stick true against a deleted runtime — every launch would otherwise
        // fail with a dangling path, and onboarding would keep showing the step "Done".
        runtime.onDefaultRemoved = { [weak self] in Task { await self?.backendSettings.clearWineDefault() } }
        // An ARM64 Wine still set for a game or the Windows Steam client can't be removed (their launch would fail).
        runtime.manualGameName = { [weak self] id in self?.gameLibrary.manualGames.first { $0.id == id }?.name }
        runtime.arm64Users = { [weak self] name in
            guard let self else { return [] }
            let state = await self.configStore.load()
            let steamNames = Dictionary(self.gameLibrary.games.map { ($0.appID, $0.name) },
                                        uniquingKeysWith: { first, _ in first })
            return ARM64RuntimeUsage.users(of: name, in: state, steamNames: steamNames)
        }
        gptkManager.onDefaultRemoved = { [weak self] in Task { await self?.backendSettings.clearGPTKDefault() } }
        dxmtRuntime.onDefaultRemoved = { [weak self] in Task { await self?.backendSettings.clearDXMTDefault() } }
        // A fresh Steam install must flip the library's cached `steamReady` gate (it drives onboarding);
        // load() re-probes the cache off-main. Without this, onboarding would stall until a relaunch.
        steamBottleVM.onSteamInstalled = { [weak self] in Task { await self?.gameLibrary.load() } }
        // Relocation must refuse while anything runs in a bottle (see `anythingRunning`). Both gates probe
        // the wineserver socket at the decision point (a button press — not a hot path), so an orphan left by
        // a prior run's hard crash still blocks a move/update over its live prefix.
        bottles.isBlocked = { [weak self] in self?.blockedForBottleWork() ?? true }
        // A self-update relaunches Silo (tearing everything down), so refuse it while a game/client is live.
        updates.isBlocked = { [weak self] in self?.blockedForBottleWork() ?? true }
        // Refuse launches while bottles are being moved (the prefixes are being copied off-volume + deleted).
        gameLibrary.isRelocating = { [weak self] in self?.bottles.busy ?? false }
        // …and while a self-update is downloading/installing (it relaunches Silo via exit(0), which would
        // otherwise orphan a game started in that window).
        gameLibrary.isUpdating = { [weak self] in self?.updates.isInstalling ?? false }
    }

    /// Fan out a backend-config change to the view models that depend on it.
    private func applyBackend(_ config: BackendConfig) {
        gameLibrary.updateBackend(config)
        // The Steam client runs on the base wine (CEF; a co-resident game picks the variant runtime).
        // updateWine on the bottle VM also updates its session's wine.
        steamBottleVM.updateWine(config.wineBinaryPath)
        // The MF bottle's client needs it too — without a wine binary its launchSteam throws straight
        // away, which surfaces as "needs Steam, which couldn't start".
        mfClientSession.updateWine(config.wineBinaryPath)
    }

    /// Load persisted config and populate the UI. Idempotent.
    /// Every bottle Silo knows about: the shared Steam one, its Media Foundation twin, and each manual
    /// game's.
    ///
    /// The MF bottle belongs here as much as the others — a game running in it is running in a bottle, and
    /// leaving it out meant neither the menu command nor the quit prompt could see it.
    nonisolated func allBottlePrefixes() -> [URL] {
        let manual = (try? FileManager.default.contentsOfDirectory(
            at: paths.manualBottlesDir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        // The bottles of each imported ARM64 Wine: its Windows Steam, and the macOS-Steam games' pair.
        let arm64 = RuntimeManager.installedARM64Wine(in: paths.runtimesARM64Dir).flatMap {
            [paths.steamBottleARM64(runtime: $0), paths.nativeSteamBottleARM64(runtime: $0),
             paths.nativeSteamBottleARM64MF(runtime: $0)]
        }
        return [paths.steamBottle, paths.steamBottleMF] + manual + arm64
    }

    /// The `wineserver` that can talk to `prefix`'s running server: the one of the Wine that booted it.
    ///
    /// A wineserver only speaks its own build's protocol, so asking an ARM64 bottle's server to stop with the
    /// default (Intel) Wine's fails — measured 2026-12-30: God of War hung in an ARM64 bottle and *Stop All
    /// Bottle Processes* left it running. A manual game's bottle is `<game>@<runtime>` when it has its own Wine
    /// (`ManualBottleNaming`); the ARM64 Steam bottles sit in a folder named after theirs. Anything else, or a
    /// runtime no longer installed, gets `fallback` (nil when no default Wine is set).
    nonisolated static func wineserver(forPrefix prefix: URL, paths: AppPaths, fallback: URL?,
                                       fileManager fm: FileManager = .default) -> URL? {
        let name = prefix.lastPathComponent
        let arm64Parents: Set<String> = ["SteamBottleARM64", "SteamNativeARM64", "SteamNativeARM64MF"]
        let runtime: String? = arm64Parents.contains(prefix.deletingLastPathComponent().lastPathComponent)
            ? name : name.range(of: "@").map { String(name[$0.upperBound...]) }
        guard let runtime, !runtime.isEmpty, !runtime.contains("/") else { return fallback }
        let candidates = [
            paths.runtimesARM64Dir.appendingPathComponent(runtime).appendingPathComponent("bin/wineserver-arm64"),
            paths.runtimesDir.appendingPathComponent(runtime).appendingPathComponent("bin/wineserver"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) } ?? fallback
    }

    /// Whether anything is running in any bottle — the question the quit prompt turns on.
    public nonisolated func anythingRunningInBottles() -> Bool {
        WineServerProbe.isAnyBottleLive(paths: paths)
    }

    /// Stop everything running in Silo's bottles, and report how many were stopped.
    ///
    /// `wineserver -k` rather than killing processes: it's Wine's own mechanism, so the session ends the
    /// way it would on a normal shutdown instead of being cut off mid-write.
    ///
    /// It does NOT clear /tmp, though — measured: after stopping Steam from the menu the `server-*`
    /// directory was still there, and went only on the next launch, swept by `WineServerProbe`. The two
    /// halves complement each other: `-k` stops what's running, the startup sweep removes what it leaves.
    ///
    /// Only bottles that read as live are touched: asking a stopped prefix to die would start a wineserver
    /// just to tell it to quit.
    ///
    /// Each bottle is asked through its own Wine's wineserver (`wineserver(forPrefix:)`). A process still attached
    /// to the bottle a moment after `-k` is killed: a game hung in its graphics stack can outlive its server
    /// (measured 2026-12-30, God of War in an ARM64 bottle survived `-k` until SIGKILL), and the user chose this
    /// command because something wouldn't close.
    ///
    /// **A bottle whose wineserver is already gone is not "quiet" if processes are still attached to it.** Measured
    /// 2026-12-30: with its wineserver killed, a bottle's `services.exe`, `winedevice.exe`, `explorer.exe`… stay
    /// alive for hours, still holding the server directory's `tmpmap-*` files — `-k` can't reach them (there is no
    /// server to ask), and the bottle read as stopped. Left there they share the bottle with the next launch's
    /// processes (in that case on older Wine files: God of War hung before its first frame). So every bottle whose
    /// server directory is still on disk is checked, and what is attached to it is killed.
    @discardableResult
    public func stopBottleProcesses() async -> Int {
        let fallback = backendSettings.config.wineBinaryPath.map { WineRuntimeLayout(wineBinary: $0).wineserver }
        let leftovers = LaunchLeftovers(runner: runner)
        let prefixes = allBottlePrefixes()
        var stopped = 0
        var asked = Set<String>()
        for prefix in prefixes where WineServerProbe.isLive(prefix: prefix) {
            guard let server = Self.wineserver(forPrefix: prefix, paths: paths, fallback: fallback) else { continue }
            let result = try? await runner.run(
                executable: server, arguments: ["-k"],
                environment: ["WINEPREFIX": prefix.path], currentDirectory: nil)
            if result != nil { stopped += 1 }
            asked.insert(prefix.path)
        }
        if !asked.isEmpty { try? await Task.sleep(for: .seconds(2)) }
        for prefix in prefixes where WineServerProbe.serverDirectory(for: prefix) != nil {
            let attached = await leftovers.attachedPIDs(prefix: prefix)
            guard !attached.isEmpty else { continue }
            if !asked.contains(prefix.path) { stopped += 1 }   // orphans of a server already gone
            await leftovers.forceKill(attached)
        }
        return stopped
    }

    // MARK: - Leftovers of past launches

    /// How many processes of *finished* launches a bottle still has alive — the thing that keeps a game's
    /// Dock tile up after the game is gone (see `LaunchLeftovers`, and STATUS for the measurements).
    /// Zero until something asks: this is a pull, refreshed when Silo becomes active again, which is
    /// exactly when the user comes back *from* a game and the answer has changed.
    public private(set) var launchLeftoverCount = 0

    /// Only bottles with **no game running** contribute. A bottle where someone is playing has leftovers
    /// too (the desktop owner), but offering to clear them there would put a running game one click away
    /// from being killed — so those don't count and aren't acted on.
    /// Whether any bottle still has a game running — what the post-exit watch waits out when a launcher's host
    /// ended but the game it started is still playing.
    nonisolated static func aGameIsRunning(in censuses: [LaunchLeftovers.Census]) -> Bool {
        censuses.contains { !$0.games.isEmpty }
    }

    nonisolated static func leftoverCount(from censuses: [LaunchLeftovers.Census]) -> Int {
        censuses.filter(\.isOnlyLeftovers).reduce(0) { $0 + $1.leftovers.count }
    }

    /// Ask every bottle what it still has alive. Best-effort and silent: a probe that can't answer leaves
    /// the count at zero, which offers nothing.
    public func refreshLaunchLeftovers() async {
        launchLeftoverCount = Self.leftoverCount(from: await censusAllBottles())
    }

    /// Keep `launchLeftoverCount` current when a game ends — the moment its leftovers appear.
    ///
    /// **Why this exists (measured 2026-09-25):** refreshing only when Silo becomes active missed the
    /// common case. The user checks Silo while the game runs (count correctly 0, a game is playing), then
    /// quits the game from inside it — Silo never becomes active again, the count stays 0, and the menu
    /// entry never appears although the leftover holding the Dock tile is right there. The census itself
    /// was verified correct against a real bottle; the question was simply never asked at the right time.
    ///
    /// So: when one of OUR host apps terminates (`GameHostBundle.bundleIDPrefix`), ask again — twice,
    /// because leftovers come and go on different clocks (a crash handler leaves in ~2 s, Wine's desktop
    /// owner stays) — and **close what is found**. This is a deliberate, user-requested exception to
    /// Phase 4's "Silo never follows a game": it acts only after a game has ENDED, only on processes that
    /// are not a game, not Steam and not Wine's plumbing, and tracks no pid. The menu entry remains as the
    /// manual fallback.
    public func watchGameExitsForLeftovers() async {
        // Coming back to Silo is the other moment the answer can have changed. Hooked to the APP becoming
        // active, not to SwiftUI's `scenePhase`: measured 2026-09-25, switching to another app and back
        // does not move a macOS window scene off `.active` (the window stays on screen), so a
        // `scenePhase` hook fired only once, at launch — a leftover born later never showed up.
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                await self?.refreshLaunchLeftovers()
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        for await note in center.notifications(named: NSWorkspace.didTerminateApplicationNotification) {
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let bundleID = app?.bundleIdentifier,
                  bundleID.hasPrefix(GameHostBundle.bundleIDPrefix) else { continue }
            Task { [weak self] in
                for delay in [Duration.seconds(3), .seconds(10)] {
                    try? await Task.sleep(for: delay)
                    await self?.refreshLaunchLeftovers()
                    // Close them automatically (user's decision, 2026-09-25: "non voglio fare ogni volta
                    // la chiusura dal menu"). Safe for the same reasons the menu entry is: the count is
                    // non-zero only for a bottle with NO game running, and Steam's tree and Wine's plumbing
                    // are never in it. Two passes, because a launcher (Tekken's) exits a moment after the
                    // game and counts as a game while it lives.
                    if (self?.launchLeftoverCount ?? 0) > 0 {
                        await self?.closeLaunchLeftovers()
                    }
                    // A non-Steam game's tile can also be held by Apple XPC services left in its host's
                    // coalition (measured on God of War, 2026-10-12). Only for non-Steam hosts (user's
                    // decision, same day); see `HostSystemServices` for what exactly may be stopped.
                    if self?.isManualGameHost(bundleID) == true, let runner = self?.runner {
                        await HostSystemServices(runner: runner).stopLeftoverServices(ofHost: bundleID)
                    }
                }
                // A launcher that handed off to the real game (UNCHARTED's `u4.exe` → `u4-l.exe`, measured
                // 2026-10-31) ends its host while the game plays on, so both passes above found a game and
                // rightly closed nothing. When that game quits no host terminates, and the bottle's desktop
                // owner kept the game's Dock tile up. So while a game is still running, keep looking — every
                // 15 s, bounded — and close the leftovers once it is gone.
                var waited = Duration.zero
                while AppEnvironment.aGameIsRunning(in: await self?.censusAllBottles() ?? []),
                      waited < .seconds(6 * 3600) {
                    try? await Task.sleep(for: .seconds(15))
                    waited += .seconds(15)
                }
                if waited > .zero {
                    await self?.refreshLaunchLeftovers()
                    if (self?.launchLeftoverCount ?? 0) > 0 { await self?.closeLaunchLeftovers() }
                }
            }
        }
    }

    /// Whether `bundleID` is the host of one of the library's non-Steam games (their hosts are keyed on the
    /// game's UUID; Steam games' on the app id, the client's on `steam-client`).
    func isManualGameHost(_ bundleID: String) -> Bool {
        gameLibrary.manualGames.contains {
            GameHostBundle.bundleIdentifier(forID: $0.id.uuidString) == bundleID
        }
    }

    /// Close the leftovers, leaving Steam, the bottle's plumbing and any running game untouched. Returns
    /// how many were stopped. Re-censuses first: the state may have changed since the menu was drawn.
    @discardableResult
    public func closeLaunchLeftovers() async -> Int {
        let leftovers = LaunchLeftovers(runner: runner)
        var stopped = 0
        for census in await censusAllBottles() where census.isOnlyLeftovers {
            stopped += await leftovers.stop(census.leftovers)
        }
        await refreshLaunchLeftovers()
        return stopped
    }

    private func censusAllBottles() async -> [LaunchLeftovers.Census] {
        let leftovers = LaunchLeftovers(runner: runner)
        let executables = knownGameExecutables()
        var censuses: [LaunchLeftovers.Census] = []
        for prefix in allBottlePrefixes() {
            censuses.append(await leftovers.census(prefix: prefix, gameExecutables: executables))
        }
        return censuses
    }

    /// Where the library's games live on disk, so a process running one is read as a game and never as a
    /// leftover. An adopted game is recognised by the host binary regardless (`LaunchLeftovers.classify`);
    /// this covers the un-adopted case — no host installed, or `SILO_DISABLE_ALTLOADER=1`.
    private func knownGameExecutables() -> [String] {
        gameLibrary.manualGames.map(\.executablePath.path)
            + gameLibrary.games.flatMap {
                [
                    $0.libraryPath
                        .appendingPathComponent("steamapps/common", isDirectory: true)
                        .appendingPathComponent($0.installDir, isDirectory: true).path,
                    // A process Wine started itself (a launcher's hand-off) shows its Windows path.
                    LaunchLeftovers.windowsMarker(forSteamInstallDir: $0.installDir),
                ]
            }
    }

    /// GStreamer's plugin registry for the default Wine and its DXMT clone, built in the background when missing
    /// (`GStreamerWarmup`), so no game's first video waits for it. In macOS Steam's bottle, where the games that play
    /// videos through Wine run, or the Steam bottle when that one isn't there.
    /// When DXMT is set up, its clone of the default Wine is made here first, so its registry is ready before the
    /// first DXMT game instead of after the next Silo start.
    func warmGStreamer() {
        guard let wine = backendSettings.config.wineBinaryPath else { return }
        let dxmtLibDir = backendSettings.config.libDir(for: .dxmt)
        let prefixes = [paths.nativeSteamBottle, paths.steamBottle]
        let warmup = GStreamerWarmup(runner: runner)
        Task.detached(priority: .utility) {
            guard let prefix = prefixes.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return }
            await warmup.warmAll(baseWine: wine, prefix: prefix, dxmtLibDir: dxmtLibDir)
        }
    }

    public func bootstrap() async {
        mediaFoundation.refresh()   // so the MF tab shows its real state before it's first opened
        guard !didBootstrap, !isBootstrapping else { return }
        isBootstrapping = true
        // Before anything can launch: drop the `server-*` directories no wineserver is holding. They
        // outlive a crash or a force-quit and nothing else ever removes them. Off the main actor — it's
        // filesystem work — and best-effort, so a failure here never delays startup.
        let ourBottles = allBottlePrefixes()   // computed here: the sweep only touches these
        // A dead server's directory that processes still hold is kept: it is the only thing that ties those orphans
        // to their bottle, so *Stop All Bottle Processes* can still find them (`stopBottleProcesses`).
        let leftovers = LaunchLeftovers(runner: runner)
        Task.detached {
            var held = Set<String>()
            for prefix in ourBottles where !WineServerProbe.isLive(prefix: prefix) {
                guard WineServerProbe.serverDirectory(for: prefix) != nil,
                      !(await leftovers.attachedPIDs(prefix: prefix)).isEmpty,
                      let name = WineServerProbe.serverDirName(for: prefix) else { continue }
                held.insert(name)
            }
            WineServerProbe.sweepLeftovers(prefixes: ourBottles, sparing: held)
        }
        // The games' compiled shaders left under an earlier Silo's identifiers, carried over to ours (APFS clones).
        Task.detached(priority: .utility) { LegacyIdentifiers.migrateMetalCaches() }
        // The depth-fix proxy at its fixed place, for NotProton running Silo's Wine (`AppPaths.depthFixDir`).
        // Every startup, so a Silo update that rebuilds the proxy reaches it. Best-effort: Silo's own
        // launches don't use this copy.
        let depthFixDir = paths.depthFixDir
        Task.detached {
            try? GraphicsLinker().stageDepthFixProxy(
                into: depthFixDir, proxy: GraphicsLinker.bundledDepthFixProxy)
        }
        // Said at startup, not at the first Play: without translation nothing can launch, and the failure
        // surfaces as an error about Steam that names a CPU type and helps nobody.
        // The library/onboarding then asks to install it (`installRosetta`).
        rosettaMissing = await !RosettaCheck.isAvailable(runner: runner)
        let state = await configStore.load()
        backendSettings.config = state.backend
        applyBackend(state.backend)
        gptkManager.defaultName = state.backend.gptkRuntimeName
        gptkManager.refresh()
        runtime.defaultName = state.backend.wineRuntimeName
        await runtime.refresh()
        Task { [runtime] in await runtime.updateARM64Bridge() }   // background: a network check, nothing waits on it
        dxmtRuntime.defaultName = state.backend.dxmtRuntimeName
        await dxmtRuntime.refresh()
        warmGStreamer()
        // Populate the bottle VM's cached installed-flag (settings buttons gate on it).
        await steamBottleVM.refreshInstalled()
        // Library = games installed in the Steam bottle.
        await gameLibrary.load()
        // Silo moved or replaced (e.g. a new version dragged into Applications): Steam for macOS still runs the old
        // copy's path — repoint it at this app, and say so; a rewritten "Steam (Silo)" needs its privacy grant again
        // (it is rewritten also when only its launcher changed, Silo not moved — so that message doesn't say "moved").
        // An earlier Silo's guard, under upstream's label: gone, so the repoint below installs it under ours.
        await LegacyIdentifiers.retireGuard(home: FileManager.default.homeDirectoryForCurrentUser, runner: runner)
        if let done = try? await NativeSteamSetup(paths: paths).repointIfMoved(), !done.isEmpty {
            // A rewritten "Steam (Silo)" lost its grant: the check below brings up the guide.
            if !NativeSteamSetup.launcherRewritten(done) {
                gameLibrary.setStatus(String(localized: "Silo was moved: Steam for macOS now uses this copy."))
            }
        }
        // The guard's LaunchAgent is this app's but launchd doesn't run it (a failed restart after an update): up again.
        // Once now and once a minute later: after an update Silo opens at once, while the old guard notices the new
        // binary only after `NativeSteamGuard.shouldRestartForUpdate`'s 15 s settle, and its restart can fail then.
        Task { [paths] in
            await NativeSteamSetup(paths: paths).restartGuardIfDown()
            try? await Task.sleep(for: .seconds(60))
            await NativeSteamSetup(paths: paths).restartGuardIfDown()
        }
        // Steam (Silo) without its grant (rewritten just now, or never allowed): guide the user. In the background —
        // the answer takes up to ~5 s when the grant is missing.
        Task { await checkSteamLauncherAccess() }
        await updates.checkForUpdate()   // best-effort; nil updateCheck on offline
        // Say so in the library rather than only in Settings, which nobody opens by chance. The line
        // clears itself after a few seconds like every other status; the dot on the Settings button is
        // what remains.
        if let check = updates.updateCheck, check.isNewer {
            gameLibrary.setStatus(String(
                format: String(localized: "Version %@ is available — see Settings to update."),
                check.latestVersion))
        }
        // …and open the new version's notes, so what changed (a Wine or DXMT reinstall, say) is read before
        // updating. Each launch while the update waits; closing it leaves the badge.
        updates.offerLaunchNotes()
        didBootstrap = true
        isBootstrapping = false
        // A shortcut may have cold-launched the app: route the link now that the library is loaded. Read +
        // clear synchronously (no await between the flip above and here) so a link arriving in this instant
        // routes itself via `handleDeepLink` instead of being double-processed.
        if let link = pendingDeepLink { pendingDeepLink = nil; await route(link) }
    }

    // MARK: - Deep links (Desktop game shortcuts)

    /// Handle an incoming `silo://play/…` deep link (from `SiloApp.onOpenURL`). If the app is still
    /// bootstrapping the library isn't loaded yet, so the link is held and routed when `bootstrap()` finishes;
    /// otherwise it routes immediately.
    public func handleDeepLink(_ link: SiloDeepLink) async {
        guard didBootstrap else { pendingDeepLink = link; return }
        await route(link)
    }

    /// Look the game up in the loaded library and play it via the SAME path the Play button uses — so the
    /// backend (Automatic/learned-DXMT), prefix, and Steam-client requirement are all resolved fresh. A single
    /// `load()` retry covers a game installed/added since the last scan; a still-missing target is ignored
    /// (uninstalled/removed) rather than surfaced from a background-launched shortcut.
    private func route(_ link: SiloDeepLink) async {
        switch link {
        case .playSteam(let appID):
            if gameLibrary.games.first(where: { $0.appID == appID }) == nil { await gameLibrary.load() }
            guard let game = gameLibrary.games.first(where: { $0.appID == appID }) else { return }
            await gameLibrary.play(game)
        case .playManual(let id):
            if gameLibrary.manualGames.first(where: { $0.id == id }) == nil { await gameLibrary.load() }
            guard let game = gameLibrary.manualGames.first(where: { $0.id == id }) else { return }
            await gameLibrary.playManual(game)
        }
    }

    /// Reload the bottle's game library (e.g. on app re-activation).
    public func refreshLibraryIfReady() async {
        // Reload on every re-activation once bootstrapped — NOT gated on the last-known `steamReady`, which
        // would block the very reload that would notice a bottle deleted (or restored) out-of-band. `load()`
        // re-probes readiness off-main, so the cache re-syncs both directions.
        guard didBootstrap else { return }
        await gameLibrary.load()
    }

    // MARK: - Bottles location

    /// "Is anything running in a bottle right now" — a launch in flight, a bottle mid-setup, or ANY bottle
    /// with a live `wineserver` (a running game/Steam, detected PID-free by `WineServerProbe`, even one
    /// orphaned by a prior crash). Relocation/update refuse then (moving a prefix out from under its live
    /// server corrupts it). It reads a `stat` per bottle — cheap enough for the Move/Update button's disabled
    /// state, though it won't reactively re-render when a server appears/disappears; the action gate
    /// (`blockedForBottleWork`) re-checks at the moment the user acts, so correctness never depends on the
    /// body being current.
    public var anythingRunning: Bool {
        gameLibrary.launchInFlight
            || steamBottleVM.busy
            || WineServerProbe.isAnyBottleLive(paths: paths)
    }

    /// The relocation/update gate — evaluated at the moment the user acts (a button press, never a hot path).
    /// Refuse while: anything runs in a bottle now (incl. an in-flight launch, a bottle mid-setup, or a live
    /// wineserver — even a crash orphan); or the OTHER relaunching operation is already in flight (a move and
    /// a self-update must not overlap — both end in a relaunch/exit).
    func blockedForBottleWork() -> Bool {
        anythingRunning || bottles.busy || updates.isInstalling
    }

    // MARK: - Setup readiness (drives the Library onboarding)

    public var wineReady: Bool { backendSettings.config.wineBinaryPath != nil }
    public var gptkReady: Bool { backendSettings.config.gptkLibDirPath != nil }
    /// The Steam bottle has a warmed client — drives the library's onboarding-vs-content gate.
    public var steamReady: Bool { gameLibrary.steamReady }
    public var setupComplete: Bool { wineReady && gptkReady && steamReady }

    /// The bottles live on a relocated drive that isn't currently mounted — a distinct "reconnect the drive"
    /// state, NOT first-run onboarding (the app would otherwise fall back to onboarding when it finds no
    /// bottle on the missing volume). Cheap: a couple of stats, fast even when the volume is absent.
    public var bottlesDisconnected: Bool { paths.bottlesRelocated && !paths.bottlesRootReachable }

    // MARK: - DXMT (graphics backend for manual games)

    /// The DXMT runtime (its module dir) is configured — enables the DXMT graphics backend for manual
    /// (non-Steam) games.
    public var dxmtReady: Bool { backendSettings.config.dxmtLibDirPath != nil }

    // MARK: - Guided setup (the onboarding "Set up" chain)

    /// True while any part of the guided setup is running (a Wine/DXMT runtime download, or the Steam-bottle
    /// setUp) — drives the onboarding "Set up" step's spinner.
    public var setupBusy: Bool {
        runtime.isInstalling || dxmtRuntime.isInstalling || steamBottleVM.busy
    }

    /// The full ordered onboarding setup, chained from a single "Set up" click: download the latest Wine
    /// runtime (if missing) → download the latest DXMT runtime (if missing) → set up the Steam bottle
    /// (download Steam → create the bottle → install the game-dependency component set, user-guided where a
    /// license is shown → warm up the client). GPTK is imported separately (its own onboarding step).
    /// Whether onboarding should ASK before downloading a Wine: nothing configured, nothing on disk, and a
    /// CrossOver installed whose Wine is the better of the two (GStreamer, `lib64/apple_gptk`).
    public var crossOverWineOffer: CrossOverWineImporter.Found? {
        guard !wineReady, runtime.installed.isEmpty else { return nil }
        return runtime.crossOverWine
    }

    /// Import CrossOver's Wine, then run the usual setup — which adopts what was just imported.
    ///
    /// STOPS if the import fails, rather than falling back to the download: someone who chose CrossOver's
    /// Wine would otherwise end up silently running a different one, and the reason (a changed CrossOver
    /// layout, a failed copy) is exactly what the status message is there to explain.
    public func importCrossOverWineThenSetUp() async {
        guard await runtime.importFromCrossOver() else { return }
        // DXMT too, when this CrossOver bundles one: step 2's adoption then finds BOTH already installed
        // and downloads neither. Best-effort — DXMT is optional (most games use GPTK), so a CrossOver
        // without it, or a failed extraction, must not stop a setup whose Wine is already in place.
        await dxmtRuntime.importFromCrossOver()
        await runFullSetup()
    }

    public func runFullSetup() async {
        guard !isRunningFullSetup else { return }
        isRunningFullSetup = true
        defer { isRunningFullSetup = false }

        // 0. Rosetta — every Wine spawn below needs it. A failed install stops here with its reason on screen
        //    rather than letting the Wine download succeed and the first spawn fail with a CPU-type error.
        if rosettaMissing {
            await installRosetta()
            guard !rosettaMissing else { return }
        }

        // 1. Wine — then apply the freshly-installed runtime to the backend config HERE, awaited, so the
        //    bottle VM has its wine binary before setUp. `installLatest` also adopts it via `onDefaultChanged`
        //    (a fire-and-forget Task), but we can't await that; applying it directly is deterministic (no poll)
        //    and idempotent with the Task. If the download failed, `wineReady` stays false — bail so the real
        //    error (`runtime.statusMessage`) surfaces instead of setUp masking it with "Set up Wine first."
        if !wineReady {
            // ADOPT before downloading. The gate above reads the CONFIG, not the disk, so on a fresh install
            // (empty config.json) a runtime already sitting in Runtimes/ — e.g. one placed there by
            // install-local-crossover-wine.sh before onboarding — was ignored and a second Wine downloaded
            // on top of it, leaving the config pointed at the wrong one and the Steam bottle built under it.
            // `refresh()` first: a runtime installed by an external script after launch isn't in the
            // in-memory list yet. The order is `installedWines()`' own — newest tag first, the same order the
            // Runtimes list shows — so this picks what the user sees at the top rather than a rule invented
            // here. With several installed and none configured the pick may not be the intended one; it stays
            // changeable in Settings, and is still better than downloading yet another.
            await runtime.refresh()
            if let existing = runtime.installed.first(where: { $0.isUsable }) {
                await backendSettings.applyDefaultWine(existing)
            }
        }
        if !wineReady {
            await runtime.installLatest()
            if let wine = runtime.installed.first(where: { $0.name == runtime.defaultName }) {
                await backendSettings.applyDefaultWine(wine)
            }
            guard wineReady else { return }
        }
        // 2. DXMT runtime (best-effort — readies the future auto-backend; not a prerequisite for the bottle).
        //    Matched to the configured wine, so it must run AFTER the wine default is applied (step 1).
        if !dxmtReady {
            // Same adoption rule as step 1 — an already-extracted DXMT (the CrossOver import script drops one
            // next to the wine it came from) is used instead of fetching another.
            await dxmtRuntime.refresh()
            if let existing = dxmtRuntime.installed.first(where: { $0.isUsable }),
               let lib = existing.artifact {
                await backendSettings.applyDXMTLibDir(lib, name: existing.name)
            }
        }
        if !dxmtReady {
            await dxmtRuntime.installLatest()
            // Apply the freshly-installed default HERE, awaited — `onDefaultChanged` is a fire-and-forget
            // Task, so without this `dxmtReady` can still read false right after setup returns and the
            // onboarding hint claims DXMT isn't installed on a run that just installed it (the same reason
            // step 1 applies the wine default explicitly).
            if let lib = dxmtRuntime.installed.first(where: { $0.name == dxmtRuntime.defaultName })?.artifact {
                await backendSettings.applyDXMTLibDir(lib, name: dxmtRuntime.defaultName)
            }
        }
        // 3. The Steam bottle: download → create → components → user-guided Steam → warm-up + wrap.
        await steamBottleVM.setUp()
    }

    // MARK: - Steam-bottle Wine tools (Settings → General)

    /// Last result of a bottle-tool action (Retina toggle / winecfg / regedit), shown in Settings.
    public private(set) var bottleToolsMessage: String?
    public private(set) var bottleToolsBusy = false

    /// The wine binary games launch with (nil until Wine is configured).
    public var wineBinary: URL? { backendSettings.config.wineBinaryPath }

    /// Toggle macOS Retina/HiDPI ("High Resolution Mode") for the Steam bottle: persist the preference, then
    /// write the coupled `RetinaMode` + `LogPixels` (DPI companion) registry keys into the bottle's prefix.
    /// Takes effect on the next game launch.
    public func setSteamBottleRetina(_ on: Bool) async {
        guard let ctx = try? BottleResolver(paths: paths).steamTool(config: backendSettings.config) else {
            bottleToolsMessage = "Set up Wine first."; return
        }
        guard !bottleToolsBusy else { return }
        bottleToolsBusy = true; defer { bottleToolsBusy = false }
        backendSettings.config.retinaMode = on
        await backendSettings.save()
        // Retina is a prefix-wide registry pair — it needs a BOOTED prefix (`system.reg` present), NOT the
        // fully-downloaded Steam client. Gate on that so a booted-but-not-yet-warmed bottle still applies it,
        // and only claim it took effect when the write actually ran (the old `steamInstalled` gate silently
        // skipped the write yet still reported success).
        let booted = FileManager.default.fileExists(
            atPath: ctx.prefix.appendingPathComponent("system.reg").path)
        guard booted else {
            bottleToolsMessage = "Set up the Steam bottle first."
            return
        }
        do {
            try await wineTools.setRetinaMode(on, prefix: ctx.prefix, wine: ctx.wineBinary)
            bottleToolsMessage = "Retina mode \(on ? "on" : "off") — applies on next launch."
        } catch {
            bottleToolsMessage = "Couldn't update Retina mode: \((error as NSError).localizedDescription)"
        }
    }

    /// Open a Wine maintenance tool (winecfg / regedit / control) on the Steam bottle so the user can fix
    /// the prefix by hand. Routes through the shared `runWineTool` (single tool-launch path). The tool's own
    /// window IS the feedback — it deliberately posts NO status (the UI's status line lives in a different,
    /// Retina-preferences section, where an "Opened winecfg" toast just reads as misplaced).
    public func openWineTool(
        _ tool: String, arguments: [String] = [], mediaFoundation: Bool = false
    ) async {
        // With an ARM64 Wine chosen for Windows Steam, Settings → Steam acts on that client's bottle — Repair too.
        if !mediaFoundation, let arm64 = await steamBottleVM.arm64ToolTarget() {
            await orchestrator.runWineTool(tool, arguments: arguments, prefix: arm64.prefix, wine: arm64.wine)
            return
        }
        guard let ctx = try? BottleResolver(paths: paths)
            .steamTool(config: backendSettings.config, mediaFoundation: mediaFoundation) else { return }
        await orchestrator.runWineTool(tool, arguments: arguments,
                                       prefix: ctx.prefix, wine: ctx.wineBinary)
    }

    /// Build a per-game settings view model with the game's persisted config, keyed by appID.
    public func makeGameSettings(appID: Int) async -> GameSettingsViewModel {
        let state = await configStore.load()
        return GameSettingsViewModel(config: state.config(for: appID), configStore: configStore,
                                     gptkRuntimeName: state.backend.gptkRuntimeName)
    }

    /// A game's launch log (`<appID>.log`).
    public nonisolated func logURL(forAppID appID: Int) -> URL {
        paths.log(forAppID: appID)
    }
}
