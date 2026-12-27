import Foundation

/// A Windows game started by macOS Steam on an imported ARM64 Wine (CrossOver's preview) — experimental, chosen
/// per game by hand (`GameConfig.wineRuntimeName`).
///
/// That Wine carries none of Silo's patches, 0003 included, so `steamclient64.dll` can't be routed to lsteamclient
/// inside ntdll, and CodeWeavers' ntdll is never modified (user, 2026-12-21). Instead lsteamclient is staged as a
/// **builtin named `steamclient64`** too — Proton's old way, copying lsteamclient as `steamclient64.dll`. Wine loads
/// a builtin found on disk from its own module dirs, by name, and its unix half from the `.so` of the same name in
/// the unix dir (`ntdll/unix/loader.c`, `find_builtin_dll`): so both names go into the **game's own copy** of the
/// Wine's `lib/wine` (`ARM64GameApp`), never into the imported tree. The x86_64 DLL goes into **`aarch64-windows`**:
/// that ARM64 Wine looks for an x64 process's builtins there, next to its ARM64X modules — in `x86_64-windows` (the
/// tree's Intel half) it is never found, and loaded without its unix half (measured 2026-12-21: `steamclient_init`
/// then fails, and the stand-in client crashes).
///
/// With lsteamclient patch 0006 (`stageBridge` returns true) the game loads **Valve's** `steamclient64.dll` instead and
/// lsteamclient routes it from inside the game (`SILO_SC64_HOOK=1`) — what RE Requiem's DRM needs.
///
/// Windows half: Silo's x86_64 `lsteamclient.dll` (an emulated x86_64 game loads x86_64 modules). Unix half: an
/// arm64 `lsteamclient.so` built from the same sources (`unixBridge`, the Wine release's `steam-bridge-arm64.txz`).
///
/// A **32-bit** game loads `steamclient.dll`: the bridge's i386 `lsteamclient.dll` is staged as a builtin of that name
/// in the game's `lib/wine/i386-windows`, and its unix half is the same arm64 `.so`, staged as `steamclient.so` (a
/// 32-bit PE reaches the host's unix library through Wine's WoW64 thunks; the `.so` exports
/// `__wine_unix_call_wow64_funcs`). The stand-in `steam.exe` stays the x86_64 one, as on Intel.
///
/// The bottle is its own, booted by that Wine — an Intel prefix can't become an ARM64 one — one per ARM64 Wine.
public struct NativeSteamARM64: Sendable {
    public let paths: AppPaths
    /// The imported ARM64 Wine's folder name in `AppPaths.runtimesARM64Dir`.
    public let runtime: String

    public enum Failure: Error, Equatable {
        case unixBridgeMissing(URL)
    }

    /// `config`'s ARM64 Wine when it names one that is installed; nil = the game runs on the normal Wine.
    public init?(paths: AppPaths, config: GameConfig, fileManager: FileManager = .default) {
        guard let name = config.wineRuntimeName, !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
              fileManager.fileExists(atPath: paths.runtimesARM64Dir.appendingPathComponent(name).path)
        else { return nil }
        self.paths = paths
        self.runtime = name
    }

    public var runtimeRoot: URL { paths.runtimesARM64Dir.appendingPathComponent(runtime, isDirectory: true) }
    /// The game runs in this Wine's Media Foundation bottle (`mediaFoundationPrefix`): set by `prepareMediaFoundation`
    /// once that bottle is ready.
    public private(set) var mediaFoundation = false
    /// The bottle the game runs in: the normal one, or its Media Foundation twin.
    public var prefix: URL { mediaFoundation ? mediaFoundationPrefix : normalPrefix }
    /// The normal bottle: one per ARM64 Wine.
    public var normalPrefix: URL { paths.nativeSteamBottleARM64(runtime: runtime) }
    /// The Media Foundation bottle: one per ARM64 Wine, cloned from `normalPrefix`.
    public var mediaFoundationPrefix: URL { paths.nativeSteamBottleARM64MF(runtime: runtime) }
    /// For a game with native Media Foundation on: this Wine's MF bottle, made the first time — a clone of the normal
    /// bottle (booted already) with `MediaFoundationInstaller`'s recipe, which works unchanged on an ARM64 Wine (measured
    /// 2026-12-27: `regsvr32` re-runs itself as an x64 process for Microsoft's x64 modules, the H.264 decoder's
    /// `InputTypes` get written in both views) — or repaired when the Wine changed under it. On success `prefix` is
    /// that bottle. Not ready (no package imported, the normal bottle running so it can't be cloned, a step failed):
    /// the game starts in the normal bottle. Returns one line per thing done, for the game's log.
    public mutating func prepareMediaFoundation(wine: URL, runner: ProcessRunning,
                                                fileManager fm: FileManager = .default) async -> [String] {
        let target = mediaFoundationPrefix
        guard BottleCloner.isPrefix(target, fileManager: fm) else {
            guard let package = MediaFoundationImporter(paths: paths).installed() else {
                return ["Media Foundation: the package isn't imported, using the normal bottle"]
            }
            if WineServerProbe.isLive(prefix: normalPrefix, fileManager: fm) {
                return ["Media Foundation: the normal bottle is running, so it can't be cloned now: using it"]
            }
            do {
                try await BottleCloner(runner: runner).clone(from: normalPrefix, to: target)
                try await MediaFoundationInstaller(runner: runner)
                    .repair(package: package, inPrefix: target, wine: wine, runtimeName: runtime)
            } catch {
                try? fm.removeItem(at: target)
                return ["Media Foundation bottle could not be made (\(error)): using the normal bottle"]
            }
            mediaFoundation = MediaFoundationInstaller.isInstalled(inPrefix: target, fileManager: fm)
            return ["Media Foundation bottle made: \(target.path)"]
        }
        let check = await MediaFoundationInstaller.readyForLaunch(
            prefix: target, paths: paths, wine: wine, runtimeName: runtime, runner: runner)
        mediaFoundation = check.ready
        return check.notes + (check.ready ? [] : ["Media Foundation bottle not ready: using the normal bottle"])
    }

    /// The arm64 `lsteamclient.so`, until a Wine build ships it.
    public var unixBridge: URL {
        paths.runtimesARM64Dir.appendingPathComponent(".bridge/aarch64-unix/lsteamclient.so")
    }

    /// The game's own copy of the Wine (`ARM64GameApp`), kept apart from manual games' (their ids are UUIDs).
    public func gameDirectory(appID: Int) -> URL {
        ARM64GameApp.directory(runtimesARM64Dir: paths.runtimesARM64Dir, runtime: runtime, gameID: Self.gameID(appID))
    }

    public static func gameID(_ appID: Int) -> String { "steam-\(appID)" }

    /// A Windows-half bridge file (`steam.exe`, `x86_64-windows/lsteamclient.dll`) from `.bridge` when one is there —
    /// built by hand with lsteamclient patch 0006 until a Wine build ships it — else from the normal Wine's bridge.
    func bridgeFile(_ relative: String, source: NativeSteamBottle.BridgeSource,
                    fileManager fm: FileManager = .default) -> URL {
        let local = paths.runtimesARM64Dir.appendingPathComponent(".bridge/\(relative)")
        return fm.fileExists(atPath: local.path) ? local : source.url(for: relative)
    }

    /// lsteamclient patch 0006 is in this `lsteamclient.dll`: with `SILO_SC64_HOOK=1` it routes Valve's
    /// `steamclient64.dll` to itself once the game loads it (the stand-in `steam.exe` of the same build loads it
    /// into the game first).
    static func routesValveClient(_ dll: URL) -> Bool {
        guard let data = try? Data(contentsOf: dll, options: .mappedIfSafe) else { return false }
        return data.range(of: Data(hookVariable.utf8)) != nil
    }

    static let hookVariable = "SILO_SC64_HOOK"
    /// Valve's modules `steamclient64.dll` imports, beside it in the Windows client's folder.
    static let valveDependencies = ["tier0_s64.dll", "vstdlib_s64.dll"]

    /// The bridge, staged: lsteamclient under both names into the game's `lib/wine`, and into the bottle's Steam
    /// folder the stand-in `steam.exe`, lsteamclient and Valve's `steamclient64.dll` (`registry` points at it). Every launch: a new
    /// copy of the Wine (`ARM64GameApp.prepare` re-clones `lib/wine` when the Wine changes) starts without them.
    ///
    /// Returns true when the game is to load **Valve's** `steamclient64.dll` (`steamclient64=n`, `SILO_SC64_HOOK=1`):
    /// lsteamclient has patch 0006 and Valve's client and its two dependencies are staged. RE Requiem's DRM wants
    /// Valve's module in memory, not lsteamclient under its name (measured 2026-12-22: with the builtin, "Application
    /// load error 3:0000065432" on FEX and CrossArchitecture alike, with Valve's signed file on disk; the Intel Wine,
    /// where patch 0003 loads Valve's module and routes it, starts the game). False: the builtin of that name.
    /// A 32-bit game (`is32Bit`) also gets the i386 lsteamclient as the builtin `steamclient` and Valve's 32-bit
    /// `steamclient.dll` on disk (or lsteamclient's when there is none); it always runs on the builtin, never on
    /// Valve's module (patch 0006 routes `steamclient64` only), so the result is false.
    @discardableResult
    public func stageBridge(source: NativeSteamBottle.BridgeSource, gameDirectory: URL, is32Bit: Bool = false,
                            fileManager fm: FileManager = .default) throws -> Bool {
        let required = ["steam.exe", "x86_64-windows/lsteamclient.dll"] + (is32Bit ? [Self.i386Module] : [])
        let missing = required
            .filter { !fm.fileExists(atPath: bridgeFile($0, source: source, fileManager: fm).path) }
        guard missing.isEmpty else { throw NativeSteamBottle.Failure.bridgeMissing(missing) }
        guard fm.fileExists(atPath: unixBridge.path) else { throw Failure.unixBridgeMissing(unixBridge) }
        let dll = bridgeFile("x86_64-windows/lsteamclient.dll", source: source, fileManager: fm)
        let wine = gameDirectory.appendingPathComponent("lib/wine", isDirectory: true)
        for name in Self.moduleNames {
            try NativeSteamBottle.copyIfDifferent(
                dll, to: wine.appendingPathComponent("aarch64-windows/\(name).dll"), fileManager: fm)
            try NativeSteamBottle.copyIfDifferent(
                unixBridge, to: wine.appendingPathComponent("aarch64-unix/\(name).so"), fileManager: fm)
        }
        let steam = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        try NativeSteamBottle.copyIfDifferent(bridgeFile("steam.exe", source: source, fileManager: fm),
                                              to: steam.appendingPathComponent("steam.exe"), fileManager: fm)
        try NativeSteamBottle.copyIfDifferent(dll, to: steam.appendingPathComponent("lsteamclient.dll"), fileManager: fm)
        // On disk, games find Valve's own signed `steamclient64.dll` (from the classic bottle's Windows Steam): Steam's
        // DRM checks that file's Authenticode signature before loading it (measured 2026-12-21: RE Requiem with an
        // unsigned copy → "Application load error 3:0000065432"). Loaded with `steamclient64=b`, Wine maps the
        // builtin of that name staged above instead of it, so lsteamclient is what runs; with `steamclient64=n`
        // (patch 0006) Valve's module itself is loaded, and routed.
        let valve = Self.valveClient(in: paths, fileManager: fm)
        try NativeSteamBottle.copyIfDifferent(valve ?? dll, to: steam.appendingPathComponent("steamclient64.dll"),
                                              fileManager: fm)
        if is32Bit {
            let dll32 = bridgeFile(Self.i386Module, source: source, fileManager: fm)
            for name in ["lsteamclient", "steamclient"] {
                try NativeSteamBottle.copyIfDifferent(
                    dll32, to: wine.appendingPathComponent("i386-windows/\(name).dll"), fileManager: fm)
            }
            try NativeSteamBottle.copyIfDifferent(
                unixBridge, to: wine.appendingPathComponent("aarch64-unix/steamclient.so"), fileManager: fm)
            let valve32 = Self.valveClient(in: paths, named: "steamclient.dll", fileManager: fm)
            try NativeSteamBottle.copyIfDifferent(valve32 ?? dll32, to: steam.appendingPathComponent("steamclient.dll"),
                                                  fileManager: fm)
            return false
        }
        guard let valve, Self.routesValveClient(dll) else { return false }
        let folder = valve.deletingLastPathComponent()
        let dependencies = Self.valveDependencies.map { folder.appendingPathComponent($0) }
        guard dependencies.allSatisfy({ fm.fileExists(atPath: $0.path) }) else { return false }
        for file in dependencies {
            try NativeSteamBottle.copyIfDifferent(file, to: steam.appendingPathComponent(file.lastPathComponent),
                                                  fileManager: fm)
        }
        return true
    }

    /// The bridge's 32-bit lsteamclient, relative to `.bridge` (or the normal Wine's `lib/wine`).
    static let i386Module = "i386-windows/lsteamclient.dll"

    /// Valve's `steamclient64.dll` (or `name`) from the classic Steam bottle's Windows client; nil when it isn't there.
    static func valveClient(in paths: AppPaths, named name: String = "steamclient64.dll",
                            fileManager fm: FileManager = .default) -> URL? {
        let url = paths.steamBottle.appendingPathComponent("drive_c/Program Files (x86)/Steam/\(name)")
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // A real Valve module, not a Wine one (a bottle whose client was already replaced).
        let head = (try? handle.read(upToCount: 96)) ?? Data()
        return head.starts(with: [0x4D, 0x5A]) && !NativeSteamBridge.isWineModule(head) ? url : nil
    }

    /// lsteamclient's own name (the stand-in `steam.exe` loads it) and the one games load it by.
    static let moduleNames = ["lsteamclient", "steamclient64"]

    /// What a Windows Steam install leaves in the registry and a game's `steam_api64` reads — the classic bottle
    /// has it from the real client, a fresh bottle doesn't — plus emulated display modes (no alt-loader host on
    /// ARM64 sets them; see `ModesetEmulation`).
    static let registry: String = {
        let steam = #"C:\\Program Files (x86)\\Steam"#
        let winedbg = "winedbg --auto %ld %ld"   // Wine's own default
        return [
            "REGEDIT4", "",
            #"[HKEY_CURRENT_USER\Software\Valve\Steam]"#,
            #""SteamExe"="\#(steam)\\steam.exe""#,
            #""SteamPath"="\#(steam)""#, "",
            #"[HKEY_CURRENT_USER\Software\Valve\Steam\ActiveProcess]"#,
            #""SteamClientDll"="\#(steam)\\steamclient.dll""#,
            #""SteamClientDll64"="\#(steam)\\steamclient64.dll""#,
            #""SteamPath"="\#(steam)""#,
            #""Universe"="Public""#, "",
            #"[HKEY_LOCAL_MACHINE\Software\Valve\Steam]"#,
            #""InstallPath"="\#(steam)""#, "",
            #"[HKEY_LOCAL_MACHINE\Software\Wow6432Node\Valve\Steam]"#,
            #""InstallPath"="\#(steam)""#, "",
            // winedbg stays (its report goes into the game log when the game itself crashes), without its dialog:
            // a helper that dies on purpose (Spider-Man's crash reporter, `crs-video`, without
            // Windows.Graphics.Capture) put the dialog on screen under CrossArchitecture, whose translator delivers
            // __fastfail as an ordinary exception (Wine's own x86_64 path and FEX end the process silently). Its
            // report still shows briefly in the helper's console window, then closes — accepted (user, 2026-12-21).
            // AeDebug is written back to Wine's default: registry v3 had pointed it at no debugger at all.
            #"[HKEY_CURRENT_USER\Software\Wine\WineDbg]"#,
            #""ShowCrashDialog"=dword:00000000"#, "",
            #"[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion\AeDebug]"#,
            #""Debugger"="\#(winedbg)""#,
            #""Auto"="1""#, "",
            #"[HKEY_LOCAL_MACHINE\Software\Wow6432Node\Microsoft\Windows NT\CurrentVersion\AeDebug]"#,
            #""Debugger"="\#(winedbg)""#,
            #""Auto"="1""#,
        ].joined(separator: "\r\n") + "\r\n" + ModesetEmulation.regLines
    }()

    /// Bumped when `registry` changes, so an existing bottle gets the new one.
    static let registryVersion = 4
    var registryMarker: URL {
        prefix.appendingPathComponent(".silo-installed/steam-registry-v\(Self.registryVersion)")
    }

    /// Imports `registry` once per version. Returns a line for the launch log.
    public func ensureRegistry(wine: URL, runner: ProcessRunning, fileManager fm: FileManager = .default) async -> String {
        if fm.fileExists(atPath: registryMarker.path) { return "steam registry: already set" }
        let name = "silo-steam-arm64.reg"
        let file = prefix.appendingPathComponent("drive_c/\(name)")
        guard (try? Self.registry.write(to: file, atomically: true, encoding: .utf8)) != nil else {
            return "steam registry: could not write the registry file"
        }
        defer { try? fm.removeItem(at: file) }
        let result = try? await runner.run(
            executable: wine, arguments: ["regedit", "/S", "C:\\\(name)"],
            environment: Silo.msyncWineEnvironment(prefix: prefix, wine: wine), currentDirectory: prefix)
        guard result?.succeeded == true else { return "steam registry: import failed" }
        try? fm.createDirectory(at: registryMarker.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: registryMarker.path, contents: Data())
        return "steam registry: set now"
    }
}
