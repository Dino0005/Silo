import CoreServices
import Foundation

/// Builds launch plans and runs the launch pipeline for a game in the Steam bottle.
///
/// `makePlan` is a **pure** function (exhaustively tested); `launchInBottle` is the thin async wrapper
/// that injects graphics libraries into the (already-provisioned) bottle prefix and spawns the game.
public struct LaunchOrchestrator: Sendable {
    private let runner: ProcessRunning
    private let linker: GraphicsLinker
    private let presenceInstaller: SteamPresenceInstaller
    /// The Windows Steam install in the bottle. `appcache/appinfo.vdf`, Steam's launch configuration, lives
    /// there — and ONLY there, not in a secondary library folder. Looked up first, before `app.libraryPath`.
    private let steamClientRoot: URL?
    /// Spider-Man 2's T-pose fix in the game's folder (`SpiderMan2Fix`), synced before each Steam launch.
    private let spiderMan2Fix: SpiderMan2Fix
    /// UNCHARTED's quit-crash fix in the bottle's system32 (`UnchartedFix`), synced before each Steam launch.
    private let unchartedFix: UnchartedFix
    /// Forza Horizon 6's D3DMetal shim in the bottle's system32 (`ForzaHorizon6Fix`), synced before each Steam launch.
    private let forzaHorizon6Fix: ForzaHorizon6Fix
    /// Where the game's DualSense options are written before each Steam launch (`DualSenseOptions`); nil writes none.
    private let dualSenseFolder: URL?

    public init(
        runner: ProcessRunning,
        linker: GraphicsLinker,
        presenceInstaller: SteamPresenceInstaller = SteamPresenceInstaller(),
        altLoader: AltLoaderSession? = nil,
        steamClientRoot: URL? = nil,
        spiderMan2Fix: SpiderMan2Fix? = nil,
        unchartedFix: UnchartedFix = UnchartedFix(),
        forzaHorizon6Fix: ForzaHorizon6Fix = ForzaHorizon6Fix(),
        dualSenseFolder: URL? = nil
    ) {
        self.runner = runner
        self.linker = linker
        self.presenceInstaller = presenceInstaller
        self.altLoader = altLoader ?? AltLoaderSession(runner: runner)
        self.steamClientRoot = steamClientRoot
        self.spiderMan2Fix = spiderMan2Fix ?? SpiderMan2Fix(paths: nil, runner: runner)
        self.unchartedFix = unchartedFix
        self.forzaHorizon6Fix = forzaHorizon6Fix
        self.dualSenseFolder = dualSenseFolder
    }

    /// Steam's own launch entry for `app`. The Steam install is asked first: with `app.libraryPath` alone, a
    /// game in a second library (`Y:\SteamLibrary`) never found `appinfo.vdf` and fell back to the biggest
    /// exe — `tll-l.exe` for UNCHARTED, whose only launch entry is `u4.exe` (measured 2026-10-31).
    /// Every Windows launch entry Steam lists for `app` (see `SteamAppInfo.windowsLaunches`).
    func steamLaunchEntries(for app: SteamApp) -> [SteamAppInfo.LaunchEntry] {
        for root in [steamClientRoot, app.libraryPath].compactMap({ $0 }) {
            let entries = SteamAppInfo.windowsLaunches(steamRoot: root, appID: app.appID)
            if !entries.isEmpty { return entries }
        }
        return []
    }

    func steamLaunchEntry(for app: SteamApp) -> SteamAppInfo.LaunchEntry? {
        for root in [steamClientRoot, app.libraryPath].compactMap({ $0 }) {
            if let entry = SteamAppInfo.windowsLaunch(steamRoot: root, appID: app.appID) { return entry }
        }
        return nil
    }

    /// Set up the per-launch hand-over so the game's window carries its own icon (`AltLoaderSession`).
    /// Built from the same runner: the launch path is where this belongs, because the view model has no
    /// `ProcessRunning` of its own.
    private let altLoader: AltLoaderSession

    public enum LaunchError: Error, Sendable, Equatable {
        case wineNotConfigured
        case executableNotFound(URL)
        /// A 32-bit (i386) game was launched under GPTK, which is 64-bit-only (Apple ships no 32-bit
        /// D3DMetal) — it could only fall back to wined3d and fail. The caller steers the user to DXMT.
        case unsupported32BitOnGPTK(URL)
    }

    /// GPTK / D3DMetal is 64-bit-only, so a 32-bit game under it can only fall back to wined3d and fail.
    /// Refuse it up front (the caller surfaces an honest "use DXMT" message) rather than launching into a
    /// guaranteed graphics-init failure. Fails **open**: only a CONFIRMED i386 PE is refused — an
    /// unreadable/unknown executable is allowed through. DXMT (32-bit-capable) is never refused here.
    private func check32BitSupported(_ exe: URL, graphics: GraphicsBackend) throws {
        if graphics == .gptk, WindowsExecutable.is32Bit(exe) {
            throw LaunchError.unsupported32BitOnGPTK(exe)
        }
    }

    // MARK: - Pure plan builder

    /// Fixed name for the per-game virtual desktop `explorer` creates (see `desktopGeometry` below) —
    /// distinct from Steam's own `Silo` desktop (`SteamBottle.launchSteam`) so the two never collide if a
    /// game and the Steam client were ever inspected side by side; explorer scopes desktops by name, not
    /// by caller, so reusing one name across sequential game launches is fine (Silo never runs two games
    /// at once in the same bottle).
    static let gameDesktopName = "SiloGame"

    /// Build the launch plan for ANY executable in the bottle (a Steam game's resolved exe or a manual
    /// game's `.exe`) — it's keyed off `gameExe` + `config`, not the app identity, so it serves both.
    /// - Parameter wine: the resolved launch binary — the per-backend variant runtime `BottleResolver`
    ///   hands back (the DXMT clone, or the base for GPTK). Defaults to `backend.wineBinaryPath` when a
    ///   caller has no variant to inject, so `backend` still gates the graphics overrides via `libDir(for:)`.
    /// - Parameter desktopGeometry: `"<width>x<height>"` in real screen pixels (see `ScreenGeometry`), or
    ///   nil to launch rootless. When set AND `graphics == .gptk`, the game runs inside an `explorer
    ///   /desktop=` virtual desktop sized to exactly that — see the inline comment in the function body,
    ///   just before `LaunchPlan` is built, for why.
    /// - Parameter dxmtDLSS: whether this game's DLSS can run on DXMT — the installed DXMT ships its NVIDIA
    ///   extensions AND the game ships DLSS (`Self.dxmtDLSS(backend:gameExe:)`). Decides what the game's
    ///   `metalFX` means under DXMT: DLSS on MetalFX's temporal scaler when true, MetalFX's spatial upscale of
    ///   the swapchain when false.
    /// - Parameter unchartedFix: whether `UnchartedFix.sync` put its proxy in the bottle's system32 for this launch
    ///   (`Outcome.isActive`). Under GPTK it adds `d3d12=n,b` and `SILO_REAL_D3D12`; nothing otherwise.
    /// - Parameter forzaHorizon6Fix: whether `ForzaHorizon6Fix.sync` put its proxy in the bottle's system32 for this
    ///   launch. Under GPTK the same `d3d12=n,b` + `SILO_REAL_D3D12`.
    /// - Parameter spiderMan2FixDir: Silo's folder for the Spider-Man 2 fix, when `SpiderMan2Fix.sync` put its proxy in
    ///   the bottle for this launch. Under GPTK: the same `d3d12=n,b` + `SILO_REAL_D3D12`, and `SILO_SM2_FIX_DIR`.
    /// - Parameter sharedBottle: `true` only for a game co-resident with the real Steam client in the
    ///   shared Steam bottle (`launchInBottle`) — the ONE case `Silo.enforceMsync` exists to protect
    ///   (splitting the wineserver there would silently break Steamworks IPC). Manual games each get their
    ///   OWN isolated prefix with no Steam client in it (`launchManualGame`, `runInstaller` on a manual
    ///   bottle) — there's no shared wineserver to protect, so `config.envFlags.syncMode` is honored as
    ///   the user picked it, instead of being silently overridden.
    public static func makePlan(
        config: GameConfig,
        backend: BackendConfig,
        graphics: GraphicsBackend = .gptk,
        wine: URL? = nil,
        gameExe: URL,
        workingDirectory: URL? = nil,
        prefix: URL,
        logURL: URL,
        sharedBottle: Bool = true,
        desktopGeometry: String? = nil,
        steamArguments: [String] = [],
        altLoaderSocket: URL? = nil,
        dxmtDLSS: Bool = false,
        steamBridge: NativeSteamBridge? = nil,
        unchartedFix: Bool = false,
        forzaHorizon6Fix: Bool = false,
        spiderMan2FixDir: URL? = nil,
        host: HostCPU = .current
    ) throws -> LaunchPlan {
        guard let wine = wine ?? backend.wineBinaryPath else {
            throw LaunchError.wineNotConfigured
        }

        var environment = config.envFlags.environment(graphics: graphics)
        // Layer the base wine env (WINEDEBUG, DYLD bundled deps) under the user's flags, then force the
        // shared Steam-bottle WINEPREFIX (so the game is co-resident with the Steam client), regardless of
        // any user override.
        for (key, value) in Silo.wineEnvironment(prefix: prefix, wine: wine) where environment[key] == nil {
            environment[key] = value
        }
        environment["WINEPREFIX"] = prefix.path
        if sharedBottle {
            // The game shares ONE wineserver with the co-resident Steam client (see `Silo.enforceMsync`).
            // This deliberately overrides whatever EnvFlags.syncMode (and any WINEMSYNC/WINEESYNC in
            // envFlags.extra) produced — an esync/none per-game override would split the wineserver and
            // silently break Steamworks IPC, the exact failure the shared bottle exists to avoid.
            Silo.enforceMsync(&environment)
        }
        // else: an isolated manual-game bottle has no co-resident Steam client and no wineserver to
        // protect, so config.envFlags.syncMode (already folded into `environment` above) is honored as
        // the Sync picker in Settings actually shows it — instead of being silently overridden like the
        // shared Steam bottle case above.

        // Forza Horizon 6 under Rosetta (Wine patch 0053, MetalHorizon's Blackwell Pacer + Trap Boost): its
        // protection keeps rewriting code, Rosetta's translation store fills and is emptied in one go — a hitch at
        // a regular beat of under 10 s. On either backend, with the game's fix on; a value in the game's own extra
        // environment wins. A Wine without the patch ignores both. Under Rosetta on a Mac with many cores the game
        // is also shown 8 processors (`WINENCPU`, `ForzaHorizon6Fix.environment(host:)`).
        if config.envFlags.forzaHorizon6Fix, ForzaHorizon6Fix.isThisGame(gameExe) {
            for (key, value) in ForzaHorizon6Fix.environment(host: host) where environment[key] == nil {
                environment[key] = value
            }
        }

        // The active backend's translated d3d modules are overlaid into the wine runtime's own lib/wine
        // tree (GraphicsLinker.overlayGPTK / overlayDXMT), so wine loads them directly — no WINEDLLPATH.
        // Force exactly that backend's module set to builtin (`GraphicsBackend.dllOverrides`) so the
        // overlaid versions beat the native wined3d copies the in-bottle Steam client's redist (Steamworks
        // Common Redistributables) drops into system32. Each backend's runtime carries only its own builtin
        // d3d set, so the override resolves deterministically to that one layer. GPTK additionally ships
        // D3DMetal.framework + libd3dshared in the runtime's lib/external, which dyld must find; DXMT's
        // winemetal.so links the system Metal.framework, so it needs no extra DYLD path. Gated on the
        // backend being configured — an unconfigured backend means the game falls back to wine's wined3d.
        if backend.libDir(for: graphics) != nil {
            if graphics.overlaysExternalFramework {
                let external = wine.wineRuntimeExternalDir
                environment["DYLD_FALLBACK_LIBRARY_PATH"] = "\(external.path):\(wine.siloDyldFallback)"
                environment["DYLD_FALLBACK_FRAMEWORK_PATH"] = external.path
            }
            // The backend's set first, then a hand-written `envFlags.extra` override (the only other source
            // of this variable): Wine keeps the LAST entry for a module (`add_load_order`: "replace existing
            // option"), so a user entry placed before the backend's could never take effect — contrary to
            // `extra`'s documented "overrides anything". First user: a per-game d3d11 proxy in front of
            // D3DMetal (`d3d11=n,b`), God of War, 2026-10-12.
            var overrides = graphics.dllOverrides
            // The depth fix (`EnvFlags.depthFix`), God of War only (`DepthFix`), on either backend: d3d11 becomes Silo's
            // proxy in system32 (native, placed by `linkGraphics`), which reaches the backend's own d3d11 through the
            // renamed copy beside it in the runtime — by full path, since a bottle booted by another runtime has no
            // system32 placeholder for that name. The proxy changes the depth test only for the stencil references
            // that need it (`Proxy/d3d11-depth-fix`), so on DXMT Silo's older patch 0003, which changes it for every
            // draw and makes grass solid, is switched off — and stays off with the fix off: DXMT's profile turns it
            // on for `GoW.exe` by itself.
            if DepthFix.applies(config.envFlags, gameExe: gameExe) {
                overrides = mergeOverride(overrides, "d3d11=n,b")
                environment["SILO_REAL_D3D11"] = dosPath(for: WineRuntimeLayout(wineBinary: wine)
                    .windowsModulesDir.appendingPathComponent(GraphicsLinker.depthFixRealModuleName))
            }
            // The Uncharted, Forza Horizon 6 and Spider-Man 2 fixes (`UnchartedFix`, `ForzaHorizon6Fix`, `SpiderMan2Fix`, already in the bottle's system32
            // when these are set): the game's d3d12 becomes Silo's proxy there, which reaches D3DMetal through the
            // renamed copy in the runtime. Spider-Man 2's also reads its shaders from Silo's folder.
            if let dir = spiderMan2FixDir, graphics == .gptk {
                environment["SILO_SM2_FIX_DIR"] = dosPath(for: dir)
            }
            if unchartedFix || forzaHorizon6Fix || spiderMan2FixDir != nil, graphics == .gptk {
                overrides = mergeOverride(overrides, "d3d12=n,b")
                environment["SILO_REAL_D3D12"] = dosPath(for: WineRuntimeLayout(wineBinary: wine)
                    .windowsModulesDir.appendingPathComponent(UnchartedFix.realModuleName))
            }
            // MetalFX under DXMT. A game that ships DLSS, with a DXMT that ships its NVIDIA extensions: the
            // game's DLSS on DXMT's own `nvapi64`/`nvngx` (→ MetalFX's temporal scaler), as `D3DM_ENABLE_METALFX`
            // does for D3DMetal — `DXMT_ENABLE_NVEXT` makes DXMT's dxgi report an NVIDIA adapter and register the
            // NGX keys, without which DXMT's nvngx refuses to load. Measured on God of War (2026-10-21): DLSS
            // offered and working, no fake device id or name needed. Any other game: MetalFX's spatial upscale of
            // the swapchain, the option's meaning on DXMT before — the adapter stays Apple's.
            if graphics == .dxmt, config.envFlags.metalFX {
                if dxmtDLSS {
                    overrides = mergeOverride(overrides, "nvapi64,nvngx=b")
                    environment["DXMT_ENABLE_NVEXT"] = "1"
                } else {
                    environment["DXMT_METALFX_SPATIAL_SWAPCHAIN"] = "1"
                }
            }
            environment["WINEDLLOVERRIDES"] = mergeOverride(overrides, config.envFlags.extra["WINEDLLOVERRIDES"])
        } else if graphics == .dxmt, config.envFlags.metalFX {
            // DXMT that the Wine brings itself (an imported ARM64 Wine, `BackendConfig.usingARM64Wine`: no overlay,
            // so the block above is skipped). Its DXMT reads the same switch — CrossOver Preview 27's has it — and
            // MetalFX's spatial upscale of the swapchain is the option's meaning there. Without this the option did
            // nothing on ARM64 (measured 2026-12-20, Batman: no MetalFX in the HUD). A game that ships DLSS gets it on
            // that DXMT's own `nvapi64`/`nvngx`, as on Intel (God of War, 2026-12-25: no DLSS offered without it).
            if dxmtDLSS {
                environment["WINEDLLOVERRIDES"] = mergeOverride("nvapi64,nvngx=b", environment["WINEDLLOVERRIDES"])
                environment["DXMT_ENABLE_NVEXT"] = "1"
            } else {
                environment["DXMT_METALFX_SPATIAL_SWAPCHAIN"] = "1"
            }
        }

        // God of War on DXMT, on every Wine: DXMT builds up to dxmt-v0.81-cx26.3.0 carry Silo's old patch 0003, whose
        // profile runs every read-only EQUAL depth test as GREATER_EQUAL for `GoW.exe` and draws leaves and grass as
        // solid cards. The depth fix's proxy replaced it (only the stencil references that need it), so it is switched
        // off here, with the fix on or off. This used to sit in the overlay block above, which an ARM64 Wine skips: its
        // own DXMT kept 0003 on (leaves as cards on ARM64, 2027-01-02). 0003 is gone from the DXMT series now; the key
        // stays for the DXMT already installed, and a DXMT without the option ignores it.
        if graphics == .dxmt, DepthFix.isGodOfWar(gameExe) {
            environment["DXMT_CONFIG"] = [environment["DXMT_CONFIG"], "d3d11.depthEqualAsGreaterEqual=False"]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ";")
        }

        // The hand-over socket for the alt-loader host (`AltLoaderSession`): Wine's `send_to_cx_loader`
        // reads this and gives the new process to whoever is listening, instead of forking it. That is
        // what makes the window-owning process our own bundled host, so Mission Control and Stage
        // Manager show the game's icon. Unset — the host isn't installed, or SILO_DISABLE_ALTLOADER=1 —
        // and Wine launches exactly as before.
        if let altLoaderSocket {
            environment["CX_ALT_LOADER_SOCKET"] = altLoaderSocket.path
            // The hand-over does NOT carry a working directory: `send_to_cx_loader` sends `cwd_len = 0`
            // even when the creating process passes one (measured with `start /d` — the field stays
            // empty). The host is started by LaunchServices, so it inherits `/`, and Wine derives the
            // game's Windows cwd from the process's unix cwd — leaving a game that looks for its data
            // beside its exe in `Z:\`. So Silo tells the host where to stand, and the host `chdir`s
            // there before `__wine_main` (`Scripts/altloader-host/host.c`).
            environment["SILO_HOST_CWD"] = (workingDirectory ?? gameExe.deletingLastPathComponent()).path
        }

        // Steam's own launch options first, then the user's — anything they typed by hand WINS and Steam's
        // copy of it is dropped (see `mergeArguments`), so a hand-added switch extends the game's required
        // arguments instead of duplicating them.
        let gameArguments = Self.mergeArguments(steam: steamArguments, user: config.customArgs)
        var arguments = Self.invocation(for: gameExe, viaStart: altLoaderSocket != nil) + gameArguments
        // A game started by macOS Steam (`NativeSteamBridge`): the stand-in client creates it — which is also
        // a real process creation, so the alt-loader hand-over needs no `start` — and the bridge's routing is
        // added after the backend's and the user's overrides (its three modules must resolve that way).
        // Only the bridge may ask the runner to inject (`NativeSteamBridge.overlayEnvKey`) — never `EnvFlags.extra`.
        environment[NativeSteamBridge.overlayEnvKey] = nil
        if let steamBridge {
            arguments = steamBridge.arguments(gameExe: gameExe, gameArguments: gameArguments)
            for (key, value) in steamBridge.environment { environment[key] = value }
            environment["WINEDLLOVERRIDES"] = mergeOverride(environment["WINEDLLOVERRIDES"], steamBridge.dllRouting)
        }
        // winemac.drv only ever honors a ChangeDisplaySettings/fullscreen request against what IT considers
        // the PRIMARY adapter (see dlls/winemac.drv/display.c — a deliberate upstream Wine limitation, not
        // a Silo bug: it rejects (fakes success on) any other adapter, "Changing non-primary adapter
        // settings is currently unsupported"). GPTK registers a second, fake NVIDIA/DLSS adapter alongside
        // the real GPU for its MetalFX bridge (`GraphicsLinker`'s nvngx rename); when THAT one ends up
        // marked primary instead of the real GPU, a rootless game's fullscreen request silently fails and
        // it's left windowed-but-undersized (menu bar/Dock visible around it — confirmed on-device against
        // Tekken 8, matching CrossOver.app side by side). Running the game inside an `explorer /desktop=`
        // virtual desktop sized to the real screen sidesteps the whole failure mode: Wine resizes its OWN
        // window, never touching a real macOS display or its primary/non-primary distinction — exactly
        // CrossOver's own long-documented fix ("Emulate a virtual desktop") for this class of bug. DXMT
        // hasn't shown the same failure on-device, so this is GPTK-only until evidence says otherwise.
        if graphics == .gptk, let desktopGeometry, !desktopGeometry.isEmpty {
            arguments = ["explorer", "/desktop=\(Self.gameDesktopName),\(desktopGeometry)"] + arguments
        }

        return LaunchPlan(
            executable: wine,
            arguments: arguments,
            environment: environment,
            // A game may resolve its data relative to a "start in" dir that isn't the exe's own folder
            // (e.g. an installer shortcut's WORKING_DIR). Honor it when set; otherwise default to the exe dir.
            currentDirectory: workingDirectory ?? gameExe.deletingLastPathComponent(),
            logURL: logURL
        )
    }

    /// The wine argument vector that runs `target`. Wine can exec a PE image (`.exe`) directly, but a
    /// Windows Installer package (`.msi`) is data, not a PE — it must be handed to the bottle's builtin
    /// `msiexec /i`. Everything else runs directly. (Steam/manual game targets are always `.exe`; only the
    /// "run installer" path feeds an `.msi` here.)
    ///
    /// - Parameter viaStart: route the game through the bottle's builtin `start`, which is required for
    ///   the alt-loader hand-over and pointless without it.
    ///
    ///   **Why (measured on device 2026-09-24, and this is the whole reason the first wired run failed
    ///   with everything else correct):** `wine64 <exe>` runs the game **in the launcher's own process** —
    ///   the loader `execve`s itself, so `spawn_process` is never called, and `send_to_cx_loader` (its only
    ///   call site) never runs. The socket, the whitelist key and `CX_ALT_LOADER_SOCKET` were all in place
    ///   and Wine simply never connected. `start /unix <exe>` makes the game a genuinely **created**
    ///   process, and the same run then handed over on the first try. `start.exe` itself is never adopted:
    ///   the whitelist names the game's exe (`AltLoaderWhitelist`).
    ///
    ///   `/wait` keeps the launcher alive for the game's lifetime, as it is today without `start` — so the
    ///   log fds Silo hands the launcher stay open, and the process tree keeps the shape the rest of the
    ///   app was measured against.
    static func invocation(for target: URL, viaStart: Bool = false) -> [String] {
        guard target.pathExtension.lowercased() == "msi" else {
            return viaStart ? ["start", "/wait", "/unix", target.path] : [target.path]
        }
        return ["msiexec", "/i", dosPath(for: target)]
    }

    /// Map a unix path to its `Z:` DOS equivalent (wine's default unix-root drive), e.g.
    /// `/a/b c.msi` → `Z:\a\b c.msi`. `msiexec` needs a DOS path; the child gets the argv element verbatim
    /// (no shell), so spaces need no quoting.
    static func dosPath(for url: URL) -> String {
        "Z:" + url.path.replacingOccurrences(of: "/", with: "\\")
    }

    /// Whether the installed DXMT was built with its NVIDIA extensions (`nvapi64` + `nvngx`, DLSS → MetalFX),
    /// read from its module dir.
    /// With no DXMT overlay, `wine`'s own DXMT is read instead — an imported ARM64 Wine's (`lib/dxmt/aarch64-windows`,
    /// CrossOver's, which reads `DXMT_ENABLE_NVEXT` too).
    static func dxmtShipsNVIDIAExtensions(_ backend: BackendConfig, wine: URL? = nil) -> Bool {
        let lib = backend.libDir(for: .dxmt) ?? wine.map {
            WineRuntimeLayout(wineBinary: $0).root.appendingPathComponent(arm64DXMTModulesDir, isDirectory: true)
        }
        guard let lib else { return false }
        return FileManager.default.fileExists(atPath: lib.appendingPathComponent("nvngx.dll").path)
    }

    static let arm64DXMTModulesDir = "lib/dxmt/aarch64-windows"

    /// `makePlan`'s `dxmtDLSS`: the installed DXMT can serve DLSS and the game ships it (`DLSSDetector`).
    static func dxmtDLSS(backend: BackendConfig, wine: URL? = nil, gameExe: URL) -> Bool {
        dxmtShipsNVIDIAExtensions(backend, wine: wine) && DLSSDetector.gameShipsDLSS(exe: gameExe)
    }

    // MARK: - Full pipeline

    /// Launch a game **co-resident in a shared prefix** (the Steam bottle) under GPTK, where a running
    /// Steam client serves Steamworks. Links graphics into the shared prefix, writes `steam_appid.txt`,
    /// and spawns with `WINEPREFIX` forced to `prefix`. The prefix must already be provisioned (by
    /// `SteamBottle`). Returns the child PID.
    /// - Parameter desktopGeometry: forwarded to `makePlan` — see its doc comment. Nil (the default) keeps
    ///   the prior rootless behavior; callers pass `ScreenGeometry.nativeResolution()` to get the fix.
    /// - Parameter sharedBottle: forwarded to `makePlan`. False for Steam for macOS's bottle, where no Windows Steam
    ///   client runs: only Silo's stand-in, started with the game under the same environment, so the game's Sync
    ///   setting is honored there.
    @discardableResult
    public func launchInBottle(
        app: SteamApp, config: GameConfig, backend: BackendConfig,
        graphics: GraphicsBackend, wine: URL? = nil, prefix: URL, logURL: URL,
        gameExe: URL? = nil, desktopGeometry: String? = nil,
        altLoaderSocket: URL? = nil, altLoaderTarget: AltLoaderSession.Target? = nil,
        steamBridge: NativeSteamBridge? = nil, sharedBottle: Bool = true,
        spawnExecutable: URL? = nil, fourKPages: Bool = false
    ) async throws -> Int32 {
        guard let launchWine = wine ?? backend.wineBinaryPath else { throw LaunchError.wineNotConfigured }
        // The game's default for "DEP from the game's executable" resolved here, so the plan and the host both get it.
        var config = config
        config.envFlags = NoExecFromExe.resolved(config.envFlags, steamAppID: app.appID)
        // Reuse the exe the caller already resolved (the VM resolves it once to pick the backend), else
        // resolve it here — avoids a second full install-dir walk AND guarantees the launched binary is the
        // one the backend decision was made against.
        let gameExe = try gameExe ?? resolveExecutable(app: app, config: config)
        try check32BitSupported(gameExe, graphics: graphics)
        try linkGraphics(backendConfig: backend, graphics: graphics, wine: launchWine, prefix: prefix,
                         depthFix: DepthFix.applies(config.envFlags, gameExe: gameExe),
                         realD3D11Staged: config.envFlags.extra[ARM64ProxyFixes.Module.d3d11.environmentKey] != nil)
        try presenceInstaller.apply(strategy: config.presence, appID: app.appID, gameExe: gameExe)
        // A D3DMetal bug only (the fix rides on D3D12): under DXMT the folder goes back to the game's own files.
        let fix = await spiderMan2Fix.sync(gameExe: gameExe, prefix: prefix,
                                           enabled: config.envFlags.spiderMan2Fix && graphics == .gptk)
        // Also D3DMetal only: the proxy stands in for D3DMetal's d3d12, which a DXMT launch doesn't load.
        let uncharted = unchartedFix.sync(gameExe: gameExe, prefix: prefix,
                                          enabled: config.envFlags.unchartedFix && graphics == .gptk)
        let forza = forzaHorizon6Fix.sync(gameExe: gameExe, prefix: prefix,
                                          enabled: config.envFlags.forzaHorizon6Fix && graphics == .gptk)
        // The game's DualSense options for Silo's Wine, read by its winebus/winecoreaudio when the game starts.
        let dualSense = dualSenseFolder.map { DualSenseOptions.write(config.envFlags, appID: app.appID, folder: $0) }
        var socket = altLoaderSocket
        var hostNote: String?
        if socket == nil {
            (socket, hostNote) = await prepareAltLoader(
                target: altLoaderTarget, gameExe: gameExe, prefix: prefix, wine: launchWine,
                hostEnvironment: Self.hostEnvironment(for: config.envFlags)
                    .merging(steamBridge?.hostEnvironment ?? [:]) { $1 },
                launcherChildren: GameLauncherExe.windowOwners(
                    forLauncher: gameExe, installDir: app.installURL,
                    launchExecutables: steamLaunchEntries(for: app).map(\.executable)))
        }
        // An ARM64 game never passes through the host, whose registry import is what turns display-mode
        // emulation on (`ModesetEmulation`) — so it is ensured here, or exclusive full screen captures the displays.
        let modeset: String? = spawnExecutable == nil ? nil : await ModesetEmulation.ensure(
            prefix: prefix, wine: launchWine, syncMode: sharedBottle ? .msync : config.envFlags.syncMode, runner: runner)
        let plan = try Self.makePlan(
            config: config, backend: backend, graphics: graphics, wine: launchWine,
            gameExe: gameExe, prefix: prefix, logURL: logURL, sharedBottle: sharedBottle,
            desktopGeometry: desktopGeometry,
            steamArguments: steamLaunchEntry(for: app)?.arguments ?? [],
            altLoaderSocket: socket,
            dxmtDLSS: graphics == .dxmt && config.envFlags.metalFX && Self.dxmtDLSS(backend: backend, wine: launchWine, gameExe: gameExe),
            steamBridge: steamBridge, unchartedFix: uncharted.isActive, forzaHorizon6Fix: forza.isActive,
            spiderMan2FixDir: fix.isActive ? spiderMan2Fix.filesDirectory : nil,
            host: .forLaunch(arm64Wine: spawnExecutable != nil))
            .spawning(spawnExecutable)   // an ARM64 Wine: the game's copy of `wine.app` (`ARM64GameApp`)
        let pagesNote: String? = fourKPages ? "pages: 4 KB (CrossArchitecture)" : nil
        return try await spawn(plan, notes: [hostNote, fix.logLine, uncharted.logLine, forza.logLine, dualSense,
                                             pagesNote, modeset].compactMap { $0 },
                               fourKPages: fourKPages, keepAwake: spawnExecutable != nil)
    }

    /// Prepare the alt-loader hand-over for `target`, returning the socket to publish — or `nil`, which
    /// means "launch exactly as before".
    ///
    /// **The whitelist key is deliberately NOT removed after the spawn.** `spawnDetached` returns as soon
    /// as the launcher process exists, while Wine reads the key later, when it creates the Windows
    /// process — deleting it here would race the hand-over away. Instead every launch rewrites the key for
    /// its own exe, so a leftover naming the previous game is harmless (that exe simply isn't adopted).
    /// `AltLoaderSession.cleanup` stays available for a deliberate teardown.
    /// What the game's host process must have from its own start, not later from the socket: Rosetta reads
    /// `ROSETTA_ADVERTISE_AVX` at exec (see `AltLoaderSession.prepare`); lsteamclient's unix half reads
    /// `EnvFlags.steamInputDualSenseKey` from that process's own environment, and ntdll's Rosetta CPU fixes
    /// `EnvFlags.rosettaCPUFixesKey` when the process starts. `EnvFlags.noExecFromExeOnlyKey` is read by the PE ntdll
    /// from the Windows environment, so the plan's alone would do; it is here too so the host and the plan can't differ.
    static func hostEnvironment(for flags: EnvFlags) -> [String: String] {
        var env: [String: String] = [:]
        if flags.advertiseAVX { env["ROSETTA_ADVERTISE_AVX"] = "1" }
        if flags.dualSenseAsXInput { env[EnvFlags.steamInputDualSenseKey] = "1" }
        if !flags.rosettaCPUFixes { env[EnvFlags.rosettaCPUFixesKey] = "0" }
        if flags.noExecFromExeOnly == true { env[EnvFlags.noExecFromExeOnlyKey] = "1" }
        return env
    }

    private func prepareAltLoader(
        target: AltLoaderSession.Target?, gameExe: URL, prefix: URL, wine: URL, syncMode: SyncMode = .msync,
        hostEnvironment: [String: String] = [:], serverEnvironment: [String: String] = [:],
        launcherChildren: [URL] = []
    ) async -> (socket: URL?, note: String?) {
        guard let target else { return (nil, nil) }
        // The process that will own the window. For an Unreal launcher that is NOT the exe being launched
        // but the Shipping executable it starts — see `UnrealLauncher`; for another publisher's launcher, the
        // game's other Steam launch exes (`GameLauncherExe`). The launch itself is unchanged: the launcher
        // still runs (it is what Steam expects); only the hand-over and the icon move.
        let owners = UnrealLauncher.shippingExecutable(forLauncher: gameExe).map { [$0] }
            ?? (launcherChildren.isEmpty ? [gameExe] : launcherChildren)
        let windowOwner = owners[0]
        let icon = (try? Data(contentsOf: windowOwner, options: .mappedIfSafe))
            .flatMap(PEIcon.icoData(fromExecutable:))
        let attempt = {
            await altLoader.prepareGame(
                gameName: target.gameName, gameID: target.gameID, gameExe: windowOwner, iconICO: icon,
                playLink: target.playLink, prefix: prefix, wine: wine, hostAppsDir: target.hostAppsDir,
                syncMode: syncMode, hostEnvironment: hostEnvironment, serverEnvironment: serverEnvironment,
                alsoWhitelisted: Array(owners.dropFirst()))
        }
        return await Self.hostOutcome(first: attempt(), retry: attempt)
    }

    /// One retry, then the old launch path — and a log line either way when the first attempt failed.
    ///
    /// **Why the retry (measured 2026-11-30):** the first launch of Batman after a Wine reinstall went without a
    /// host while Wine was updating the bottle to the new runtime, and the game then sat window-less with no
    /// output; the next launch, same everything, came up normally. Another attempt costs seconds; a hung launch
    /// costs a force-quit. A failure that would repeat (`Failure.isRetryable`) is not retried.
    static func hostOutcome(
        first: Result<URL, AltLoaderSession.Failure>,
        retry: () async -> Result<URL, AltLoaderSession.Failure>
    ) async -> (socket: URL?, note: String?) {
        guard case .failure(let failure) = first else { return (try? first.get(), nil) }
        guard failure.isRetryable else {
            return (nil, failure == .disabled ? nil : "host: not started — \(failure.logText); launched without it")
        }
        switch await retry() {
        case .success(let socket):
            return (socket, "host: first attempt failed — \(failure.logText); the retry started it")
        case .failure(let second):
            return (nil, "host: not started — \(failure.logText), then on the retry \(second.logText); launched without it")
        }
    }

    /// The game's identity for a launch from macOS Steam (`GameAppLoader`): a game app in `gameAppsDir` — the game's
    /// name and icon, Wine's loader staged inside as its declared executable. Returns the environment the injected
    /// library needs, or nil when anything is missing (the launch then falls back to the alt-loader host).
    ///
    /// Its own bundle, not the host's: macOS takes a process's identity from a bundle only when the process is the
    /// bundle's declared executable, and the host bundle must keep declaring the alt-loader host. It declares the games
    /// category like the host: that is what turns on Game Mode (user, 2026-11-12: games must have it).
    public func prepareGameApp(name: String, id: String, gameAppsDir: URL, gameExe: URL, app: SteamApp, wine: URL,
                               fileManager: FileManager = .default) async -> [String: String]? {
        // The same window owners the host would adopt; all of them run from the bundle.
        let children = GameLauncherExe.windowOwners(
            forLauncher: gameExe, installDir: app.installURL,
            launchExecutables: steamLaunchEntries(for: app).map(\.executable))
        let owners = UnchartedFix.windowOwners(
            UnrealLauncher.shippingExecutable(forLauncher: gameExe).map { [$0] } ?? (children.isEmpty ? [gameExe] : children),
            installDir: app.installURL, fileManager: fileManager)
        let icon = (try? Data(contentsOf: owners[0], options: .mappedIfSafe)).flatMap(PEIcon.icoData(fromExecutable:))
        // Started by the Games app (no game): hand it to Steam (Silo) — see `GameAppLoader.gamesHandoffEnvironment`.
        let steamLauncher = fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent(SteamLauncherApp.fileName, isDirectory: true)
        let handoff = GameAppLoader.injector(fileManager: fileManager).map {
            GameAppLoader.gamesHandoffEnvironment(appID: app.appID, injector: $0, steamLauncher: steamLauncher)
        } ?? [:]
        let bundle = GameHostBundle(name: name, id: id, executable: GameAppLoader.loaderName,
                                    idPrefix: GameHostBundle.gameAppIDPrefix, launchEnvironment: handoff)
        let unixDir = WineRuntimeLayout(wineBinary: wine).unixModulesDir
        let identifier = GameHostBundle.gameAppIDPrefix + GameHostBundle.bundleSafe(id)
        guard let macOS = try? bundle.write(into: gameAppsDir, iconICO: icon, fileManager: fileManager),
              let staged = try? GameAppLoader.stage(unixDir: unixDir, in: macOS, identifier: identifier, name: name,
                                                    fileManager: fileManager)
        else { return nil }
        if let unsigned = staged.unsigned {
            // The rewritten plist invalidated the copy's signature; ad-hoc, like the runtime's own loader.
            let signed = try? await runner.run(executable: URL(fileURLWithPath: "/usr/bin/codesign"),
                                               arguments: ["--force", "--sign", "-", unsigned.path],
                                               environment: [:], currentDirectory: nil)
            guard signed?.succeeded == true,
                  (try? GameAppLoader.install(staged, unixDir: unixDir, identifier: identifier, name: name,
                                              fileManager: fileManager)) != nil
            else { try? fileManager.removeItem(at: unsigned); return nil }
        }
        await signGameAppBundle(macOS.deletingLastPathComponent().deletingLastPathComponent())
        let loader = staged.loader
        return [GameAppLoader.loaderEnvKey: loader.path,
                GameAppLoader.executablesEnvKey: GameAppLoader.executablesValue(owners)]
    }

    /// Signs the game app as a whole when its signature no longer matches (its `Info.plist` changed, or the loader was
    /// rebuilt), then registers it again: LaunchServices refuses a bundle whose plist doesn't match (measured
    /// 2026-11-18: error -54 once the plist carried `LSEnvironment`) and keeps reading the old plist until told. The
    /// loader's own signature only needs to hold for Silo's launches; this one is for the Games app's.
    private func signGameAppBundle(_ app: URL) async {
        let codesign = URL(fileURLWithPath: "/usr/bin/codesign")
        let valid = try? await runner.run(executable: codesign, arguments: ["--verify", app.path],
                                          environment: [:], currentDirectory: nil)
        guard valid?.succeeded != true else { return }
        _ = try? await runner.run(executable: codesign, arguments: ["--force", "--sign", "-", app.path],
                                  environment: [:], currentDirectory: nil)
        LSRegisterURL(app as CFURL, true)
    }

    /// Prepare the Steam client's hand-over for `bottle` (see `AltLoaderSession.prepareSteamClient`),
    /// returning the socket to pass to `SteamBottle.launchSteam` — or `nil`, which launches Steam exactly
    /// as before. The window is cosmetic; nothing here can stop Steam from starting.
    /// `activate: false` keeps Steam's window from coming to the front (Steam started for a game).
    public func prepareSteamClientHost(bottle: SteamBottle, wine: URL, activate: Bool = true) async -> URL? {
        let icon = (try? Data(contentsOf: bottle.steamExecutable, options: .mappedIfSafe))
            .flatMap(PEIcon.icoData(fromExecutable:))
        return await altLoader.prepareSteamClient(
            clientID: bottle.steamHostID, webHelperName: bottle.webHelperHostExeName(wine: wine),
            steamIconICO: icon, activate: activate, prefix: bottle.prefix, wine: wine,
            hostAppsDir: bottle.hostAppsDir)
    }

    // MARK: - Manual (non-Steam) games

    /// Launch a user-added non-Steam game in the bottle prefix under GPTK. No Steam presence (these don't
    /// use Steamworks) and no Steam client requirement — just wine + the absolute `.exe` path. Returns PID.
    /// - Parameter desktopGeometry: forwarded to `makePlan` — see its doc comment. Nil (the default) keeps
    ///   the prior rootless behavior; callers pass `ScreenGeometry.nativeResolution()` to get the fix.
    @discardableResult
    public func launchManualGame(
        _ manualGame: ManualGame, backend: BackendConfig,
        graphics: GraphicsBackend, wine: URL? = nil, prefix: URL, logURL: URL, desktopGeometry: String? = nil,
        altLoaderSocket: URL? = nil,
        spawnExecutable: URL? = nil,
        fourKPages: Bool = false,
        altLoaderTarget: AltLoaderSession.Target? = nil
    ) async throws -> Int32 {
        guard let launchWine = wine ?? backend.wineBinaryPath else { throw LaunchError.wineNotConfigured }
        // The game's Steam app id, when set, names its DualSense settings (`DualSenseOptions`) for the bottle's
        // Wine: `winebus.sys` reads it from the environment of the services the first import below starts.
        var game = manualGame
        game.envFlags = NoExecFromExe.resolved(game.envFlags, steamAppID: game.steamAppID)
        let padEnvironment = game.steamAppID.map { [DualSenseOptions.gameIDKey: String($0)] } ?? [:]
        for (key, value) in padEnvironment { game.envFlags.extra[key] = value }
        let dualSense = game.steamAppID.flatMap { id in
            dualSenseFolder.map { DualSenseOptions.write(game.envFlags, appID: id, folder: $0) }
        }
        guard FileManager.default.fileExists(atPath: game.executablePath.path) else {
            throw LaunchError.executableNotFound(game.executablePath)
        }
        try check32BitSupported(game.executablePath, graphics: graphics)
        try linkGraphics(backendConfig: backend, graphics: graphics, wine: launchWine, prefix: prefix,
                         depthFix: DepthFix.applies(game.envFlags, gameExe: game.executablePath),
                         realD3D11Staged: game.envFlags.extra[ARM64ProxyFixes.Module.d3d11.environmentKey] != nil)
        // "Disable hidraw" in the game's own bottle — before the alt loader's import, and waited out, so the game's
        // wineserver reads it when winebus starts.
        let controllers = await SteamInputControllers.apply(
            environment: [:], flags: game.envFlags, prefix: prefix, wine: launchWine, runner: runner,
            hideSteamInputPads: false)
        var socket = altLoaderSocket
        var hostNote: String?
        if socket == nil {
            // The game's own sync mode: its isolated bottle honors it (`makePlan`, `sharedBottle: false`),
            // and the host's registry import runs just before it on the same wineserver.
            (socket, hostNote) = await prepareAltLoader(
                target: altLoaderTarget, gameExe: game.executablePath, prefix: prefix, wine: launchWine,
                syncMode: game.envFlags.syncMode, hostEnvironment: Self.hostEnvironment(for: game.envFlags),
                serverEnvironment: padEnvironment)
        }
        // As in `launchInBottle`: no host on ARM64, so display-mode emulation is ensured here.
        let modeset: String? = spawnExecutable == nil ? nil : await ModesetEmulation.ensure(
            prefix: prefix, wine: launchWine, syncMode: game.envFlags.syncMode, runner: runner)
        let plan = try Self.makePlan(
            config: game.gameConfig, backend: backend, graphics: graphics, wine: launchWine,
            gameExe: game.executablePath, workingDirectory: game.workingDirectory, prefix: prefix, logURL: logURL,
            sharedBottle: false, desktopGeometry: desktopGeometry, altLoaderSocket: socket,
            dxmtDLSS: graphics == .dxmt && game.envFlags.metalFX
                && Self.dxmtDLSS(backend: backend, wine: launchWine, gameExe: game.executablePath),
            host: .forLaunch(arm64Wine: spawnExecutable != nil))
            .spawning(spawnExecutable)
        let pagesNote: String? = fourKPages ? "pages: 4 KB (CrossArchitecture)" : nil
        return try await spawn(plan, notes: [hostNote, controllers, dualSense, pagesNote, modeset].compactMap { $0 },
                               fourKPages: fourKPages, keepAwake: spawnExecutable != nil)
    }

    /// Run an installer (`.exe` or `.msi`) in the bottle prefix and **WAIT for it to finish**. Unlike a game
    /// launch (detached — Silo never owns a game's lifecycle), an installer is transient setup, like the
    /// license-bearing component installers: it runs blocking, so this returns when the user closes its
    /// window. That exit is the deterministic "install finished" signal the caller uses to scan for the
    /// shortcuts it wrote — no polling, no focus heuristics. Installs into the bottle's `drive_c`.
    @discardableResult
    public func runInstaller(
        exe: URL, backend: BackendConfig, graphics: GraphicsBackend = .gptk, prefix: URL, logURL: URL,
        sharedBottle: Bool = false
    ) async throws -> ProcessResult {
        guard let wine = backend.wineBinaryPath else { throw LaunchError.wineNotConfigured }
        guard FileManager.default.fileExists(atPath: exe.path) else {
            throw LaunchError.executableNotFound(exe)
        }
        try linkGraphics(backendConfig: backend, graphics: graphics, wine: wine, prefix: prefix)
        let plan = try Self.makePlan(
            config: GameConfig(appID: 0, presence: .none), backend: backend, graphics: graphics,
            wine: wine, gameExe: exe, prefix: prefix, logURL: logURL, sharedBottle: sharedBottle)
        writeLogHeader(for: plan)
        let result = try await runner.run(
            executable: plan.executable, arguments: plan.arguments,
            environment: plan.environment, currentDirectory: plan.currentDirectory)
        // Best-effort: append the installer's output under the header (the log viewer shows manual logs).
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: result.standardOutput)
            try? handle.write(contentsOf: result.standardError)
        }
        return result
    }

    private func spawn(_ plan: LaunchPlan, notes: [String] = [], fourKPages: Bool = false,
                       keepAwake: Bool = false) async throws -> Int32 {
        writeLogHeader(for: plan, notes: notes + (keepAwake ? [Self.keepAwakeNote] : []))
        let pid: Int32
        if fourKPages {
            pid = try await runner.spawnDetached4KPages(
                executable: plan.executable, arguments: plan.arguments,
                environment: plan.environment, currentDirectory: plan.currentDirectory, logURL: plan.logURL)
        } else {
            pid = try await runner.spawnDetached(
                executable: plan.executable, arguments: plan.arguments,
                environment: plan.environment, currentDirectory: plan.currentDirectory, logURL: plan.logURL)
        }
        if keepAwake { await keepDisplayAwake(whileRunning: pid, logURL: plan.logURL) }
        return pid
    }

    /// The display stays awake while an ARM64 game runs. Playing only with a controller, macOS sees no user activity
    /// and starts the screen saver or sleeps the display mid-session. An Intel game gets this from its host
    /// (`Scripts/altloader-host/host.c`, `keep_display_awake`), but an ARM64 game starts from its copy of `wine.app`
    /// (`ARM64GameApp`) and never passes through the host — so Silo starts the same `caffeinate` here, bound to the
    /// spawned loader, which becomes the game's process. `-w` makes it exit with the game by itself: no lifecycle
    /// tracking, and it keeps working with Silo closed. Best-effort: a failure never fails the launch.
    private func keepDisplayAwake(whileRunning pid: Int32, logURL: URL) async {
        guard pid > 0 else { return }
        _ = try? await runner.spawnDetached(
            executable: Self.caffeinate, arguments: Self.keepAwakeArguments(pid: pid),
            environment: [:], currentDirectory: nil, logURL: logURL)
    }

    static let caffeinate = URL(fileURLWithPath: "/usr/bin/caffeinate")
    static let keepAwakeNote = "display: kept awake while the game runs (caffeinate)"
    /// `-d` the display, `-i` idle sleep, `-w` until that process exits — the host's exact flags.
    static func keepAwakeArguments(pid: Int32) -> [String] { ["-d", "-i", "-w", String(pid)] }

    /// Truncate the log and write the resolved launch context at the top (a fresh log per launch); the
    /// child's stdout/stderr then appends after it (`spawnDetached` seeks to end). Best-effort — a failed
    /// header write never blocks the launch.
    private func writeLogHeader(for plan: LaunchPlan, notes: [String] = []) {
        try? FileManager.default.createDirectory(
            at: plan.logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        LogRotation.rotate(plan.logURL)   // keep the previous launches — see `LogRotation`
        try? Data(plan.logHeader(at: Date(), notes: notes).utf8).write(to: plan.logURL)
    }

    /// Whether a launched process is still alive (best-effort). Used only by the first-run Steam WARM-UP,
    /// which owns its transient client PID locally to drive the download/relaunch loop; Silo does NOT track
    /// user-launched games or the running Steam client this way (it launches them detached and lets them
    /// outlive the app — see `WineServerProbe` for PID-free bottle liveness).
    public func isRunning(pid: Int32) -> Bool { runner.isRunning(pid: pid) }

    /// SIGTERM a process (best-effort) — used only by the warm-up to shut its transient download client down
    /// so setup can wrap the steamwebhelper. Not a user-facing "stop": Silo doesn't stop running games.
    public func terminate(pid: Int32) { runner.terminate(pid: pid) }

    /// The absolute path of the executable a Steam game would launch (from `config.executableRelativePath`
    /// or an auto-scan of its install dir), or nil if it can't be resolved. Used by `BackendChooser` to pick
    /// the Automatic backend from the game binary. Does a directory walk when auto-detecting — call off-main.
    public func resolvedExecutable(app: SteamApp, config: GameConfig) -> URL? {
        try? resolveExecutable(app: app, config: config)
    }

    /// Run a built-in wine tool (e.g. `winecfg`) against `prefix` with the resolved `wine`, detached. The
    /// caller resolves `{prefix, wine}` through `BottleResolver` (never hard-codes them). Msync env so the
    /// tool shares the bottle's wineserver instead of forking a second one on the same prefix.
    /// - Parameter arguments: extra words after the tool, e.g. `["joy.cpl"]` to have `control` open the
    ///   game-controller panel directly instead of the Control Panel's icon grid.
    public func runWineTool(_ tool: String, arguments: [String] = [], prefix: URL, wine: URL) async {
        _ = try? await runner.spawnDetached(
            executable: wine, arguments: [tool] + arguments,
            environment: Silo.msyncWineEnvironment(prefix: prefix, wine: wine), currentDirectory: nil,
            logURL: prefix.appendingPathComponent("winetool.log"))
    }

    // MARK: - Helpers

    /// Combine Steam's launch options with the user's own, without duplicating a switch the user already
    /// set by hand.
    ///
    /// **Why not a plain concatenation.** Before Silo read `appinfo.vdf`, the only way to pass a game its
    /// required arguments was to type them into the game's settings — so existing configs already contain
    /// them. Appending Steam's copy would produce `-game dab -windowed -game dab`, and a game that takes the
    /// LAST occurrence would quietly load something else. A switch present in `user` therefore suppresses
    /// Steam's copy of it, along with the values that follow. Tokens starting with `-` or `+` count as
    /// switches, which is how both game arguments and Steam's own options are written.
    /// (From upstream 1343c13.)
    static func mergeArguments(steam: [String], user: [String]) -> [String] {
        guard !user.isEmpty else { return steam }
        func isSwitch(_ token: String) -> Bool { token.hasPrefix("-") || token.hasPrefix("+") }
        let userSwitches = Set(user.filter(isSwitch))
        var out: [String] = []
        var dropping = false
        for token in steam {
            if isSwitch(token) { dropping = userSwitches.contains(token) }
            if !dropping { out.append(token) }
        }
        return out + user
    }

    private func resolveExecutable(app: SteamApp, config: GameConfig) throws -> URL {
        let installURL = app.installURL
        if let relative = config.executableRelativePath {
            // A user-entered relative exe must stay inside the install dir — reject a path that climbs out.
            guard !relative.split(separator: "/").contains("..") else {
                throw LaunchError.executableNotFound(installURL)
            }
            // The pinned path must still EXIST. A game update that renames or moves its exe (routine for UE
            // and Unity titles) otherwise left us spawning `wine <gone.exe>`: the process starts, writes an
            // error into the log, exits — and the user is told "Launched <game>." `launchManualGame` already
            // checks; this path didn't. (From upstream bacb7a1.)
            let pinned = installURL.appendingPathComponent(relative)
            guard FileManager.default.fileExists(atPath: pinned.path) else {
                throw LaunchError.executableNotFound(pinned)
            }
            return pinned
        }
        // Steam knows exactly which binary it would run — use that before guessing. The heuristic picks the
        // BIGGEST exe in the tree, which for Source titles is a model viewer buried in bin/ rather than the
        // 250 KB launcher at the root.
        if let entry = steamLaunchEntry(for: app) {
            let exe = installURL.appendingPathComponent(entry.executable)
            if FileManager.default.fileExists(atPath: exe.path) { return exe }
        }
        if let found = ExecutableResolver.firstExecutable(in: installURL) { return found }
        throw LaunchError.executableNotFound(installURL)
    }

    /// Wire up the selected backend's graphics translation before launch: overlay D3DMetal (GPTK) or DXMT
    /// into the wine RUNTIME (idempotent, shared by every co-resident game in that backend's bottle). For
    /// DXMT it ALSO seeds `winemetal.dll` into the game `prefix` (see `installDXMTPrefixLoaders` — wine can't
    /// load the winemetal builtin otherwise). Skipped when that backend is unconfigured — the game then falls
    /// back to wine's own wined3d.
    ///
    /// The depth fix's bottle side happens here too: Silo's d3d11 proxy goes into the prefix's system32 for a
    /// GPTK launch with the option on, and comes back out for any other launch (`syncDepthFixProxy`).
    private func linkGraphics(
        backendConfig: BackendConfig, graphics: GraphicsBackend, wine: URL, prefix: URL, depthFix: Bool = false,
        realD3D11Staged: Bool = false
    ) throws {
        guard let libDir = backendConfig.libDir(for: graphics) else {
            // No overlay: an unconfigured backend, or an imported ARM64 Wine. The proxy goes in only when the launch
            // was told where the backend's own d3d11 is (`ARM64ProxyFixes`); otherwise it comes back out.
            try linker.syncDepthFixProxy(prefix: prefix, enabled: depthFix && realD3D11Staged,
                                         proxy: GraphicsLinker.bundledDepthFixProxy)
            return
        }
        switch graphics {
        case .gptk:
            try linker.overlayGPTK(wineBinary: wine, gptkLibDir: libDir)
            try linker.installGPTKPrefixLoaders(prefix: prefix, gptkLibDir: libDir)
        case .dxmt:
            try linker.overlayDXMT(wineBinary: wine, dxmtLibDir: libDir)
            try linker.installDXMTPrefixLoaders(prefix: prefix, dxmtLibDir: libDir)
        }
        try linker.syncDepthFixProxy(prefix: prefix, enabled: depthFix,
                                     proxy: GraphicsLinker.bundledDepthFixProxy)
    }

    private static func mergeOverride(_ existing: String?, _ addition: String?) -> String {
        guard let existing, !existing.isEmpty else { return addition ?? "" }
        guard let addition, !addition.isEmpty else { return existing }
        return existing + ";" + addition
    }
}
