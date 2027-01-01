import Foundation

/// Silo's headless launch for a Windows game started from macOS Steam's Play button (`silo-launch` →
/// `Silo --steam-launch …`). Same choices as the library's Play (`GameLibraryViewModel.play`) — the game's
/// saved config, the graphics backend, the alt-loader host for the right Dock icon — but in the dedicated
/// `NativeSteamBottle`, through `NativeSteamBridge`, with no Windows Steam to bring up.
///
/// It stays alive until the game ends: Steam treats this process as the game, so "Running", the Stop button,
/// playtime and the Steam Cloud upload on exit all follow its lifetime.
public struct NativeSteamLauncher: Sendable {
    public let paths: AppPaths
    private let runner: ProcessRunning
    private let pollInterval: Duration

    /// Steam's environment for the game (its controller lists, `SDL_GAMECONTROLLER_IGNORE_DEVICES`).
    private let environment: [String: String]
    /// `silo-game-loader.dylib` of the running app (`GameAppLoader.injector`); nil keeps the alt-loader host.
    private let injectorURL: URL?
    /// `silo-overlay-fix.dylib` of the running app (`SteamOverlayFix`); nil leaves Steam's overlay as it is.
    private let overlayFix: URL?
    /// `silo-pipeline-cache.dylib` of the running app (`PipelineCache`); nil leaves Metal's own cache alone.
    private let pipelineCache: URL?
    /// Steam's `logs/content_log.txt`, where its Stop shows up (`SteamStopWatch`).
    private let steamContentLog: URL

    public init(paths: AppPaths = .standard(), runner: ProcessRunning = SystemProcessRunner(),
                pollInterval: Duration = .seconds(1),
                environment: [String: String] = ProcessInfo.processInfo.environment,
                injector: URL? = GameAppLoader.injector(),
                overlayFix: URL? = SteamOverlayFix.library(),
                pipelineCache: URL? = PipelineCache.library(),
                steamContentLog: URL = SteamStopWatch(appID: 0).log) {
        self.paths = paths
        self.runner = runner
        self.pollInterval = pollInterval
        self.environment = environment
        self.injectorURL = injector
        self.overlayFix = overlayFix
        self.pipelineCache = pipelineCache
        self.steamContentLog = steamContentLog
    }

    public enum Failure: Error, Equatable {
        case noManifest(URL)
        case executableNotFound
        case refused(String)
    }

    /// Launches and waits. Returns the process exit status Steam sees (0 once the game has run).
    public func run(_ request: NativeSteamLaunchRequest, log: (String) -> Void = { _ in }) async throws -> Int32 {
        let state = await ConfigStore(paths: paths).load()
        let backend = state.backend
        var config = state.config(for: request.appID)
        // With Steam Input on for the DualSense, Steam's pad is the game's: "DualSense as an XInput controller" (and
        // with it Silo's lsteamclient reporting the pad to Steam Input) is for a pad Wine reads, so it stays off.
        if config.envFlags.dualSenseAsXInput, SteamInputControllers.steamInputHoldsDualSense(self.environment) {
            config.envFlags.dualSenseAsXInput = false
            // TEKKEN 8 still drops Steam's PlayStation prompts on the overlay's callbacks: those stay hidden.
            config.envFlags.extra[EnvFlags.steamQuietOverlayKey] = "1"
            log("dualsense: Steam Input has the pad, so it is not offered as an XInput controller; overlay callbacks hidden")
        }
        let app = try Self.steamApp(for: request)

        // Steam Input's virtual pad always reaches the game as an Xbox 360 pad: Steam's description of it is dropped.
        // Wine inherits this process's environment, so it is removed from that too, not only from the bridge's copy.
        let environment = NativeSteamBridge.withoutVirtualGamepadInfo(self.environment)
        for key in [NativeSteamBridge.virtualGamepadInfoKey] + NativeSteamBridge.protonOnlyKeys { unsetenv(key) }
        log("steam input virtual pad: Xbox")

        // Steam's overlay + virtual-gamepad libraries, as Steam hands them to a macOS game — given to every Wine
        // command of this launch (`SteamLibrariesRunner`), not only the game's own.
        var overlay = NativeSteamBridge.overlayLibraries(
            fromSteam: environment["STEAM_DYLD_INSERT_LIBRARIES"],
            clientInstallPath: NativeSteamBridge.defaultClientInstallPath())
        overlay = SteamOverlayFix.adding(overlayFix, to: overlay)
        log("steam libraries: " + (overlay.isEmpty ? "none" : overlay.map(\.lastPathComponent).joined(separator: ", ")))
        let steamClientRoot = NativeSteamBridge.defaultClientInstallPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        guard let exe = request.executable.flatMap({ FileManager.default.fileExists(atPath: $0.path) ? $0 : nil })
            ?? LaunchOrchestrator(runner: self.runner, linker: GraphicsLinker(), steamClientRoot: steamClientRoot)
                .resolvedExecutable(app: app, config: config) else {
            throw Failure.executableNotFound
        }

        // An imported ARM64 Wine chosen for this game (experimental): its own bottle and bridge.
        if let arm64 = NativeSteamARM64(paths: paths, config: config) {
            return try await runARM64(arm64, app: app, exe: exe, config: config, backend: backend,
                                      environment: environment, steamClientRoot: steamClientRoot, log: log)
        }

        // The backend exactly as Play picks it (`GameLibraryViewModel.play`).
        let is32 = WindowsExecutable.is32Bit(exe)
        var learned = config.learnedUnderRuntime == backend.gptkRuntimeName ? config.learnedBackend : nil
        if let hint = learned, backend.libDir(for: hint) == nil { learned = nil }
        let chosen = BackendChooser.choose(config.graphics, is32Bit: is32, learned: learned)
        if let refusal = GameLibraryViewModel.bitnessRefusal(
            name: app.name, choice: config.graphics, chosen: chosen, is32: is32,
            dxmtConfigured: backend.libDir(for: .dxmt) != nil, dxmtSupports32Bit: backend.dxmtSupports32Bit) {
            throw Failure.refused(refusal)
        }

        let context = try BottleResolver(paths: paths).steam(backend: chosen, config: backend)

        // The game's identity: Wine's loader inside the game's own .app (`GameAppLoader`), so every process of the
        // game — a relaunch included — carries its name and icon. Without the injected library (a `swift run`
        // build) or if staging fails, the alt-loader host does it as before.
        let target = AltLoaderSession.Target(gameName: app.name, gameID: String(app.appID),
                                             hostAppsDir: paths.hostAppsDir, playLink: .playSteam(appID: app.appID))
        var gameApp: [String: String]?
        if let injector = injectorURL {
            gameApp = await LaunchOrchestrator(runner: self.runner, linker: GraphicsLinker(), steamClientRoot: steamClientRoot)
                .prepareGameApp(name: app.name, id: String(app.appID), gameAppsDir: paths.gameAppsDir,
                                gameExe: exe, app: app, wine: context.wineBinary)
            if gameApp != nil { overlay.insert(injector, at: 0) }
        }
        // A shortcut Steam made for this game (often just now, at install): the game's icon, and "Steam (Silo)" first.
        let home = FileManager.default.homeDirectoryForCurrentUser
        for line in SteamShortcuts.fix(home: home, gameAppsDir: paths.gameAppsDir,
                                       steamLauncher: home.appendingPathComponent("Applications/\(SteamLauncherApp.fileName)"),
                                       games: [app.appID]) {
            log(line)
        }
        log(gameApp.map { "game app: \($0[GameAppLoader.loaderEnvKey] ?? "") for \($0[GameAppLoader.executablesEnvKey] ?? "")" }
            ?? "game app: none, the alt-loader host carries the icon")
        // Silo's pipeline cache (`PipelineCache`): idle in every process but the one D3DMetal renders in.
        var extraEnvironment = gameApp ?? [:]
        if PipelineCache.applies(config.envFlags, graphics: chosen), let cache = pipelineCache {
            overlay.append(cache)
            extraEnvironment.merge(PipelineCache.environment(appID: app.appID)) { _, cache in cache }
            log("pipeline cache: on, \(PipelineCache.folder(forID: String(app.appID)).path)")
            // Archives kept for an earlier macOS build are never read again: gone at the first launch after an update.
            for name in PipelineCache.removeOtherBuilds(forID: String(app.appID)) {
                log("pipeline cache: removed \(name) (another macOS build)")
            }
        }
        let runner: ProcessRunning = overlay.isEmpty ? self.runner
            : SteamLibrariesRunner(base: self.runner, libraries: overlay.map(\.path).joined(separator: ":"),
                                   extraEnvironment: extraEnvironment)
        // The fix's shader tools are arm64 macOS programs: they get the plain runner, without Steam's libraries.
        let orchestrator = LaunchOrchestrator(runner: runner, linker: GraphicsLinker(), steamClientRoot: steamClientRoot,
                                              spiderMan2Fix: SpiderMan2Fix(paths: paths, runner: self.runner),
                                              dualSenseFolder: DualSenseOptions.folder(supportDir: paths.supportDir))
        // Native Media Foundation as in the library's Play: the MF bottle repaired first if Wine changed under it (its
        // clone once it exists, else the classic MF bottle it is cloned from).
        var mediaFoundation = false
        if config.envFlags.mediaFoundationNative {
            let check = await MediaFoundationInstaller.readyForLaunch(
                prefix: Self.mediaFoundationPrefix(paths: paths), paths: paths, wine: context.wineBinary,
                runtimeName: backend.wineRuntimeName, runner: self.runner)
            check.notes.forEach(log)
            mediaFoundation = check.ready
            if !mediaFoundation { log("Media Foundation bottle missing or not repairable: using the normal bottle") }
        }
        let bottle = NativeSteamBottle(paths: paths, runner: runner, mediaFoundation: mediaFoundation)
        log("bottle \(bottle.prefix.path), backend \(chosen), wine \(context.wineBinary.path)")
        let source = bottle.bridgeSource(wine: context.wineBinary)
        log("bridge from \(source)")
        try await bottle.ensureBottle(source: source)
        if case .devFolder = source { try bottle.stageRuntime(wine: context.wineBinary) }

        linkCloudSaves(app: app, prefix: bottle.prefix, environment: environment, log: log)

        // Steam Input's pads stay Steam's: hidden from Wine's hidraw path unless the game reads them directly.
        if let line = await SteamInputControllers.apply(
            environment: environment, flags: config.envFlags, prefix: bottle.prefix, wine: context.wineBinary,
            runner: runner) {
            log(line)
        }

        // Display-mode changes emulated (`ModesetEmulation`): the host sets it in its own registry import, but a game
        // started through its own app (`gameApp`) has no host, so Mission Control and Cmd-Tab would stop working when
        // it switches resolution in full screen.
        if gameApp != nil {
            log(await ModesetEmulation.ensure(prefix: bottle.prefix, wine: context.wineBinary,
                                              syncMode: config.envFlags.syncMode, runner: runner))
        }

        // What Windows Steam would do on first launch and macOS Steam never does: the game's install script.
        for outcome in await SteamInstallScriptRunner(runner: runner).run(
            appID: app.appID, installDir: app.installURL, prefix: bottle.prefix, wine: context.wineBinary,
            syncMode: config.envFlags.syncMode) {
            switch outcome {
            case .ran(let step, let code): log("install script \"\(step)\": exit \(code)")
            case .skipped: break
            }
        }

        let pid = try await orchestrator.launchInBottle(
            app: app, config: config, backend: backend, graphics: chosen,
            wine: context.wineBinary, prefix: bottle.prefix,
            logURL: paths.log(forAppID: app.appID), gameExe: exe,
            altLoaderTarget: gameApp == nil ? target : nil,
            steamBridge: NativeSteamBridge(
                clientInstallPath: NativeSteamBridge.defaultClientInstallPath(),
                nativeVCRuntime: NativeSteamBridge.nativeVCRuntime(
                    inSystem32: bottle.prefix.appendingPathComponent("drive_c/windows/system32")),
                overlayLibraries: overlay, steamEnvironment: environment),
            // The game's own Sync setting (the helpers above ran under the same one, so they share its wineserver).
            sharedBottle: false)
        log("started \(app.name) (pid \(pid))")
        _ = try? await ConfigStore(paths: paths).updateGame(appID: app.appID) {
            $0.lastPlayed = Date()
            $0.executableIs32Bit = is32
        }

        return await waitForGame(pid: pid, app: app, wine: context.wineBinary, prefix: bottle.prefix, log: log)
    }

    /// `run` on an imported ARM64 Wine (`NativeSteamARM64`, experimental): the game in its own copy of the Wine's
    /// `wine.app` (its name and icon, as for a manual game on that Wine), in the Wine's own bottle, with lsteamclient
    /// staged as a builtin `steamclient64` (and `steamclient` for a 32-bit game, which always runs on FEX).
    /// Native Media Foundation runs in this Wine's MF bottle (`NativeSteamARM64.prepareMediaFoundation`).
    /// Not yet here: Steam's overlay and Steam Input libraries (an ARM64 loader can't take `DYLD_INSERT_LIBRARIES`),
    /// Silo's pipeline cache.
    private func runARM64(_ arm64In: NativeSteamARM64, app: SteamApp, exe: URL, config: GameConfig,
                          backend: BackendConfig, environment: [String: String], steamClientRoot: URL,
                          log: (String) -> Void) async throws -> Int32 {
        var arm64 = arm64In
        let is32 = WindowsExecutable.is32Bit(exe)
        // The learned DXMT hint was learned on the Intel Wine: Automatic here is the pure forward choice.
        let chosen = BackendChooser.choose(config.graphics, is32Bit: is32)
        if let refusal = GameLibraryViewModel.bitnessRefusal(
            name: app.name, choice: config.graphics, chosen: chosen,
            is32: is32, dxmtConfigured: true, dxmtSupports32Bit: true) {
            throw Failure.refused(refusal)
        }
        // CrossArchitecture translates x86_64 only: a 32-bit game always runs on FEX (as from Windows Steam on ARM64).
        let emulator = is32 ? .fex : config.x86Emulator ?? .fex

        // The game's own copy of the Wine, named after the game (`ARM64GameApp`); its id is the Steam app id, the
        // identity Steam's Stop looks for (`SteamStopWatch.gameApps`).
        try CrossOverWineImporter.adaptARM64Layout(arm64.runtimeRoot)
        let gameDir = arm64.gameDirectory(appID: app.appID)
        let icon = (try? Data(contentsOf: exe, options: .mappedIfSafe)).flatMap(PEIcon.icoData(fromExecutable:))
        let ownDXMT = ARM64OwnDXMT.forGame(config.envFlags, is32Bit: is32, runtimesARM64Dir: paths.runtimesARM64Dir)
        let wine = try ARM64GameApp.prepare(runtimeRoot: arm64.runtimeRoot, at: gameDir, name: app.name,
                                            id: String(app.appID), iconICO: icon, ownDXMT: ownDXMT)
        if let ownDXMT { log("DXMT: Silo's own build for arm64 (\(ownDXMT.path))") }
        let cfg = backend.usingARM64Wine(name: arm64.runtime, binary: wine)

        // The bottle, booted by this Wine the first time (and its Media Foundation twin, cloned from it, for a game with
        // native MF on), and the bridge: the Windows half and the stand-in client from the normal Wine (or the
        // development folder), the arm64 unix half from `unixBridge`.
        try await WinePrefixProvisioner(runner: runner).provision(prefix: arm64.normalPrefix, wine: wine)
        if config.envFlags.mediaFoundationNative {
            for line in await arm64.prepareMediaFoundation(wine: wine, runner: runner) { log(line) }
        }
        // The game's shared save folders, as in the Intel MF bottles: linked to the classic SteamBottle's before the
        // game can write anything (without them SoulCalibur VI started as on a first run, 2026-12-27).
        if arm64.mediaFoundation {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let backups = paths.supportDir.appendingPathComponent("Backups/shared-saves/\(app.appID)/\(stamp)",
                                                                  isDirectory: true)
            for line in Self.linkSharedSaves(config.sharedSaveFolders, mfPrefix: arm64.prefix,
                                             canonicalPrefix: paths.steamBottle, backupDir: backups) {
                log("saves: \(line)")
            }
        }
        log("ARM64 Wine \(arm64.runtime), bottle \(arm64.prefix.path), backend \(chosen), emulator \(emulator.displayName)")
        let source = NativeSteamBottle(paths: paths, runner: runner).bridgeSource(wine: backend.wineBinaryPath)
        log("bridge from \(source) + \(arm64.unixBridge.path)")
        let routesValveClient = try arm64.stageBridge(source: source, gameDirectory: gameDir, is32Bit: is32)
        log(is32 ? "steamclient: lsteamclient (i386) as a builtin"
                 : routesValveClient ? "steamclient64: Valve's, routed to lsteamclient (patch 0006)"
                                     : "steamclient64: lsteamclient as a builtin")
        log(await arm64.ensureRegistry(wine: wine, runner: runner))

        linkCloudSaves(app: app, prefix: arm64.prefix, environment: environment, log: log)
        if let line = await SteamInputControllers.apply(
            environment: environment, flags: config.envFlags, prefix: arm64.prefix, wine: wine, runner: runner) {
            log(line)
        }
        for outcome in await SteamInstallScriptRunner(runner: runner).run(
            appID: app.appID, installDir: app.installURL, prefix: arm64.prefix, wine: wine,
            syncMode: config.envFlags.syncMode) {
            if case .ran(let step, let code) = outcome { log("install script \"\(step)\": exit \(code)") }
        }

        // The Wine picks the backend's modules itself (as for a manual game on it).
        var launchConfig = config
        launchConfig.envFlags = launchConfig.envFlags.withoutARM64UnsupportedFixes
        // The game's graphics proxies on CrossOver's own D3DMetal/DXMT (`ARM64ProxyFixes`): each goes into this
        // bottle's system32 as on Intel (`LaunchOrchestrator` syncs it) and reaches the backend through its renamed
        // copy in the game's copy of the Wine.
        let spiderMan2Fix = SpiderMan2Fix(paths: paths, runner: self.runner)
        for line in ARM64ProxyFixes.apply(original: config.envFlags, to: &launchConfig.envFlags, graphics: chosen,
                                          gameExe: exe, gameDirectory: gameDir,
                                          spiderMan2FilesDir: spiderMan2Fix.filesDirectory) {
            log(line)
        }
        launchConfig.envFlags.extra["CX_GRAPHICS_BACKEND"] = BackendConfig.arm64GraphicsBackend(chosen)
        if let value = emulator.cxValue { launchConfig.envFlags.extra["CX_X86_EMULATOR"] = value }
        if routesValveClient { launchConfig.envFlags.extra[NativeSteamARM64.hookVariable] = "1" }
        if launchConfig.envFlags.applyFEXx87(is32Bit: is32) { log("FEX: x87 in 64-bit doubles (32-bit game)") }
        let orchestrator = LaunchOrchestrator(runner: runner, linker: GraphicsLinker(), steamClientRoot: steamClientRoot,
                                              spiderMan2Fix: spiderMan2Fix,
                                              dualSenseFolder: DualSenseOptions.folder(supportDir: paths.supportDir))
        let pid = try await orchestrator.launchInBottle(
            app: app, config: launchConfig, backend: cfg, graphics: chosen, wine: wine, prefix: arm64.prefix,
            logURL: paths.log(forAppID: app.appID), gameExe: exe, altLoaderTarget: nil,
            steamBridge: NativeSteamBridge(
                clientInstallPath: NativeSteamBridge.defaultClientInstallPath(),
                nativeVCRuntime: NativeSteamBridge.nativeVCRuntime(
                    inSystem32: arm64.prefix.appendingPathComponent("drive_c/windows/system32")),
                steamEnvironment: environment, steamclientIsBuiltin: !routesValveClient),
            sharedBottle: false,
            spawnExecutable: ARM64GameApp.loader(in: gameDir), fourKPages: emulator.needs4KPages)
        log("started \(app.name) (pid \(pid)) on ARM64")
        _ = try? await ConfigStore(paths: paths).updateGame(appID: app.appID) {
            $0.lastPlayed = Date()
            $0.executableIs32Bit = is32
        }
        return await waitForGame(pid: pid, app: app, wine: wine, prefix: arm64.prefix, log: log)
    }

    /// The game's shared save folders in an ARM64 MF bottle, linked to `canonicalPrefix`'s by the rule of macOS Steam's
    /// bottles (`SharedSaveLinker.linkToCanonical`): the canonical saves win, a copy the bottle made of its own is moved
    /// into `backupDir` (never deleted), and becomes the canonical one when that side has none. One line per change.
    static func linkSharedSaves(_ folders: [SharedSaveFolder], mfPrefix: URL, canonicalPrefix: URL,
                                backupDir: URL) -> [String] {
        SharedSaveLinker().linkToCanonical(folders, bottle: mfPrefix, canonical: canonicalPrefix, backupDir: backupDir)
    }

    /// Steam Cloud: this game's save folders (named by its Steam Cloud rules) are the classic SteamBottle's — backed
    /// up once before the first such launch, and a copy `prefix` held on its own is kept in the backup.
    private func linkCloudSaves(app: SteamApp, prefix: URL, environment: [String: String], log: (String) -> Void) {
        let macSteam = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam")
        let folders = SteamCloudSaves.folders(savefiles: (try? AppInfoStore(steamRoot: macSteam).app(UInt32(app.appID)))??
            .info.map("ufs")?.map("savefiles"))
        // Steam resolves the cloud roots of a compat-tool launch in the game's compatdata: linked to the classic bottle
        // (the guard does it after each Steam session; this covers a game installed meanwhile).
        if let compatData = environment["STEAM_COMPAT_DATA_PATH"], !compatData.isEmpty,
           let canonicalUser = SharedSaveLinker().windowsUserDir(inPrefix: paths.steamBottle) {
            let data = URL(fileURLWithPath: compatData, isDirectory: true)
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            for line in SteamCloudSaves.prepareCompatUser(
                compatData: data, canonicalUser: canonicalUser,
                backupDir: data.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("silo-backups/compatdata-\(app.appID)-\(stamp)")) {
                log("saves: \(line)")
            }
        }
        if !folders.isEmpty {
            let backups = paths.supportDir.appendingPathComponent("Backups/steam-cloud/\(app.appID)", isDirectory: true)
            let linker = SharedSaveLinker()
            if linker.backUpOnce(folders, canonical: paths.steamBottle,
                                 backupDir: backups.appendingPathComponent("before-first-cloud-launch")) {
                log("saves: SteamBottle's \(folders.map { $0.name }.joined(separator: ", ")) backed up before the first cloud launch")
            }
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            for line in linker.linkToCanonical(folders, bottle: prefix, canonical: paths.steamBottle,
                                               backupDir: backups.appendingPathComponent(stamp)) {
                log("saves: \(line)")
            }
        }
    }

    /// Waits for the game to end, ending it when Steam's Stop asks. Returns the exit status Steam sees.
    private func waitForGame(pid: Int32, app: SteamApp, wine: URL, prefix: URL, log: (String) -> Void) async -> Int32 {
        // The wine launcher lives as long as the stand-in client, which waits for the game. Meanwhile the guard
        // keeps away from Steam's UI.
        let playing = NativeSteamPlaying(paths: paths)
        playing.begin(appID: app.appID, prefix: prefix)
        defer { playing.end(appID: app.appID) }
        // Steam's Stop reaches no process of ours: Silo watches Steam's log for it (`SteamStopWatch`) and ends the game —
        // a quit request first, then SIGTERM and Wine's own shutdown of the bottle if it is still there 10 s later. The
        // shutdown ends every process of the bottle, so it is skipped while another game Silo started may be running
        // there: TEKKEN 8 and Batman AO open together in SteamNative both closed on Batman's Stop (2026-12-31).
        var stopWatch = SteamStopWatch(log: steamContentLog, appID: app.appID)
        let clock = ContinuousClock()
        var stopAsked: ContinuousClock.Instant?
        var forced = false
        while runner.isRunning(pid: pid) {
            if stopAsked == nil, stopWatch.stopRequested() {
                let apps = await MainActor.run { SteamStopWatch.askToQuit(appID: app.appID) }
                log("Steam asked to stop the game: quit request to \(apps) app(s)")
                stopAsked = clock.now
            } else if let asked = stopAsked, !forced, clock.now - asked > .seconds(10) {
                forced = true
                let killed = await MainActor.run { SteamStopWatch.terminate(appID: app.appID) }
                let others = playing.playingAppIDs(inPrefix: prefix).filter { $0 != app.appID }
                if others.isEmpty {
                    let server = WineRuntimeLayout(wineBinary: wine).wineserver
                    _ = try? await self.runner.run(executable: server, arguments: ["-k"],
                                                   environment: ["WINEPREFIX": prefix.path], currentDirectory: nil)
                    log("the game ignored the quit request: SIGTERM to \(killed) app(s), wineserver -k")
                } else {
                    log("the game ignored the quit request: SIGTERM to \(killed) app(s); the bottle is NOT shut down, "
                        + "app(s) \(others.map(String.init).joined(separator: ", ")) may be running in it too — "
                        + "close the game from its menu or with Force Quit")
                }
            }
            try? await Task.sleep(for: pollInterval)
        }
        log("\(app.name) ended")
        return 0
    }

    /// Whether `SteamNativeMF` can serve a game: the classic MF bottle (its source) is built and current — or, once
    /// cloned, the clone itself is (a clone of a stale bottle carries the stale marker too).
    static func mediaFoundationReady(paths: AppPaths, currentRuntime: String?,
                                     fileManager: FileManager = .default) -> Bool {
        let prefix = mediaFoundationPrefix(paths: paths, fileManager: fileManager)
        return MediaFoundationInstaller.isInstalled(inPrefix: prefix, fileManager: fileManager)
            && !MediaFoundationInstaller.isStale(inPrefix: prefix, currentRuntime: currentRuntime,
                                                 fileManager: fileManager)
    }

    /// The MF bottle a game from Steam for macOS uses: `SteamNativeMF` once cloned, else the classic MF bottle it comes from.
    static func mediaFoundationPrefix(paths: AppPaths, fileManager: FileManager = .default) -> URL {
        BottleCloner.isPrefix(paths.nativeSteamBottleMF, fileManager: fileManager) ? paths.nativeSteamBottleMF : paths.steamBottleMF
    }

    /// The game as Silo models it, from the `appmanifest` in the library the install dir belongs to.
    static func steamApp(for request: NativeSteamLaunchRequest) throws -> SteamApp {
        let steamapps = request.installDir.deletingLastPathComponent().deletingLastPathComponent()
        let manifest = steamapps.appendingPathComponent("appmanifest_\(request.appID).acf")
        guard let text = try? String(contentsOf: manifest, encoding: .utf8) else { throw Failure.noManifest(manifest) }
        return try AppManifestDecoder().decode(text: text, libraryPath: steamapps.deletingLastPathComponent())
    }
}
