import Foundation

/// The Windows Steam client on an imported ARM64 Wine, in a bottle of its own (`AppPaths.steamBottleARM64(runtime:)`)
/// — so a Mac that only runs ARM64 Wines keeps Silo's onboarding, and Valve's `steamclient64.dll` for ARM64 games.
///
/// Measured 2026-12-23 on CrossOver Preview 27.0.0.41428 (a clone of the Intel `SteamBottle`, FEX and
/// CrossArchitecture alike): login, library and the 32-bit Steam Client Service work once `prepareBottle` has done
/// two things the Intel bottle never needed —
/// 1. **Wine's prefix update runs to its end before Steam starts**, with Mono/Gecko off. Started under Steam, the
///    update was still waiting on Wine's Mono prompt when the client came up: `xtajit64.dll` wasn't in the bottle yet,
///    so Wine's device services (`nsiproxy` among them) failed, Steam saw no network adapters and stopped with
///    "unexpected transport error 0x3008".
/// 2. **`HKLM\Software\Microsoft\Wow64\x86` names `xtajit.dll`**, the ARM64 Wine's 32-bit x86 emulator. The Intel
///    Wine wrote `wow64cpu.dll` there when it created the bottle and the update doesn't change it: every 32-bit
///    program (the Steam Client Service, msiexec) then died at once with a stack overflow, with either emulator.
///
/// The client runs from a copy of the Wine's `wine.app` named "Steam" (`ARM64GameApp`): Silo's alt-loader host is an
/// x86_64 program and can't serve an ARM64 Wine. That runtime ships no steamwebhelper wrapper, so
/// `SteamBottle.installWebHelperWrapper` puts Steam's own webhelper back, which paints there (measured).
public struct SteamClientARM64: Sendable {
    public let runtime: String
    public let emulator: X86Emulator
    private let paths: AppPaths
    private let runner: ProcessRunning
    private var fileManager: FileManager { .default }

    public init(runtime: String, emulator: X86Emulator = .fex, paths: AppPaths, runner: ProcessRunning) {
        self.runtime = runtime
        self.emulator = emulator
        self.paths = paths
        self.runner = runner
    }

    public enum Failure: Error, Sendable, Equatable {
        /// No ARM64 bottle yet and no Intel one to clone it from (a fresh setup on the ARM64 Wine isn't built yet).
        case noBottleToClone
        /// The Intel bottle's wineserver is up: cloning a live bottle could copy a half-written registry.
        case intelBottleRunning
        case stepFailed(step: String, status: Int32)
    }

    /// The imported runtime (`<RuntimesARM64>/<runtime>`).
    public var runtimeRoot: URL { paths.runtimesARM64Dir.appendingPathComponent(runtime, isDirectory: true) }
    /// The client's bottle.
    public var prefix: URL { paths.steamBottleARM64(runtime: runtime) }
    /// The Wine copy the client runs from (`ARM64GameApp`), beside the games' copies of this runtime.
    public var appDirectory: URL {
        ARM64GameApp.directory(runtimesARM64Dir: paths.runtimesARM64Dir, runtime: runtime, gameID: Self.appID)
    }
    /// The copy's `bin/wine64` — what Wine tools run (and `prepareWine` returns).
    public var wine: URL { appDirectory.appendingPathComponent("bin/wine64") }
    /// What the client is exec'd by: the loader in the copy, by its real path (that is what carries the identity).
    public var loader: URL { ARM64GameApp.loader(in: appDirectory) }

    /// The copy's id — never a Steam app id or a manual game's UUID, so no game's copy can take its place.
    static let appID = "steam-client"
    /// The value an ARM64 Wine's bottle needs under `Wow64\x86`.
    static let x86Emulator = "xtajit.dll"
    static let wow64X86Key = #"HKLM\Software\Microsoft\Wow64\x86"#

    /// The "Steam" copy of the runtime's `wine.app` (icon from the bottle's `steam.exe` when there); returns its
    /// `bin/wine64`, what Wine tools and `WineRuntimeLayout` work from.
    public func prepareWine(steamExe: URL) throws -> URL {
        try CrossOverWineImporter.adaptARM64Layout(runtimeRoot)
        let icon = (try? Data(contentsOf: steamExe, options: .mappedIfSafe)).flatMap(PEIcon.icoData(fromExecutable:))
        return try ARM64GameApp.prepare(runtimeRoot: runtimeRoot, at: appDirectory, name: "Steam", id: Self.appID,
                                        iconICO: icon)
    }

    /// The bottle, cloned from the Intel `SteamBottle` the first time (login, settings and the client come along; the
    /// Intel bottle is only read). - Returns: true when it was cloned now.
    @discardableResult
    public func ensureBottle(cloner: BottleCloner) async throws -> Bool {
        if BottleCloner.isPrefix(prefix, fileManager: fileManager) { return false }
        let intel = paths.steamBottle
        guard BottleCloner.isPrefix(intel, fileManager: fileManager) else { throw Failure.noBottleToClone }
        guard !WineServerProbe.isLive(prefix: intel) else { throw Failure.intelBottleRunning }
        try await cloner.clone(from: intel, to: prefix)
        return true
    }

    /// Before every start of the client: the Wine's pending prefix update, then the `Wow64\x86` key — each only when
    /// needed, so a prepared bottle costs two file reads. Returns what was done, for the bottle's log.
    public func prepareBottle(wine: URL) async throws -> [String] {
        var done: [String] = []
        var env = Silo.msyncWineEnvironment(prefix: prefix, wine: wine)
        env["WINEDLLOVERRIDES"] = Silo.winePrefixInitOverrides
        if MediaFoundationInstaller.wineWillUpdate(prefix: prefix, runtimeRoot: WineRuntimeLayout(wineBinary: wine).root,
                                                   fileManager: fileManager) {
            let result = try await runner.run(executable: wine, arguments: ["wineboot", "-u"],
                                              environment: env, currentDirectory: prefix)
            guard result.succeeded else { throw Failure.stepFailed(step: "wineboot -u", status: result.exitCode) }
            done.append("prefix updated for \(runtime)")
        }
        let systemReg = (try? String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)) ?? ""
        if Self.wow64X86Emulator(systemReg: systemReg)?.lowercased() != Self.x86Emulator {
            let result = try await runner.run(
                executable: wine, arguments: ["reg", "add", Self.wow64X86Key, "/ve", "/d", Self.x86Emulator, "/f"],
                environment: env, currentDirectory: prefix)
            guard result.succeeded else { throw Failure.stepFailed(step: "reg add Wow64\\x86", status: result.exitCode) }
            done.append("Wow64\\x86 = \(Self.x86Emulator)")
        }
        if !done.isEmpty {
            // Stop the bottle, then wait for it to be down: Wine writes system.reg as its wineserver exits, so Steam
            // starts on a bottle whose update and key are on disk, and the check above reads them next time.
            // Stopped, not just waited for: a starting bottle runs its Run entries, and Steam's own one
            // (`steam.exe -silent`) came up during the update and kept the bottle alive — measured 2026-12-23, `-w`
            // alone never returned, and the user saw Steam's sale popup with no Steam window.
            let server = WineRuntimeLayout(wineBinary: wine).wineserver
            let serverEnv = Silo.msyncWineEnvironment(prefix: prefix, wine: wine)
            for argument in ["-k", "-w"] {
                _ = try? await runner.run(executable: server, arguments: [argument], environment: serverEnv,
                                          currentDirectory: prefix)
            }
        }
        return done
    }

    // MARK: - Games started with this client

    /// The copy of the Wine a Steam game started with this client runs from (`ARM64GameApp`, named after the game).
    /// Not the `steam-<appID>` copy a launch from Steam for macOS uses: that one carries lsteamclient staged as a
    /// builtin `steamclient64` (`NativeSteamARM64.stageBridge`), and here the game has to load Valve's client.
    public func gameDirectory(appID: Int) -> URL {
        ARM64GameApp.directory(runtimesARM64Dir: paths.runtimesARM64Dir, runtime: runtime, gameID: Self.gameID(appID))
    }

    static func gameID(_ appID: Int) -> String { "winsteam-\(appID)" }

    /// What a game started with this client adds to its launch: the Wine's graphics backend (`CX_GRAPHICS_BACKEND`,
    /// the Wine picks its own modules) and the x86 emulator — the game's own when its settings chose one (RE9 needs
    /// CrossArchitecture: on FEX it died at start, "nested exception on signal stack", 2026-12-24), else the
    /// client's. A 32-bit game always runs on FEX, whatever the
    /// choice — CrossArchitecture translates x86_64 only (measured 2026-12-23: the client's 32-bit Steam Client
    /// Service loads `libwow64fex.so` under CrossArchitecture too) — so it needs no 4 KB pages.
    static func gameLaunch(graphics: GraphicsBackend, gameEmulator: X86Emulator?, clientEmulator: X86Emulator,
                           is32Bit: Bool) -> (environment: [String: String], fourKPages: Bool, emulator: X86Emulator) {
        let emulator = is32Bit ? X86Emulator.fex : gameEmulator ?? clientEmulator
        var environment = ["CX_GRAPHICS_BACKEND": BackendConfig.arm64GraphicsBackend(graphics)]
        if let value = emulator.cxValue { environment["CX_X86_EMULATOR"] = value }
        return (environment, emulator.needs4KPages, emulator)
    }

    /// How `SteamBottle.launchSteam` starts the client from the "Steam" copy.
    public var launch: SteamBottle.ARM64Launch { SteamBottle.ARM64Launch(loader: loader, emulator: emulator) }

    /// Pure: the default value of `[Software\\Microsoft\\Wow64\\x86]` in a `system.reg` text; nil without the key.
    static func wow64X86Emulator(systemReg text: String) -> String? {
        let header = #"[Software\\Microsoft\\Wow64\\x86]"#.lowercased()
        var inKey = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("[") {
                if inKey { return nil }
                inKey = line.lowercased().hasPrefix(header)
                continue
            }
            guard inKey, line.hasPrefix("@=\"") else { continue }
            return String(line.dropFirst(3).prefix { $0 != "\"" })
        }
        return nil
    }
}
