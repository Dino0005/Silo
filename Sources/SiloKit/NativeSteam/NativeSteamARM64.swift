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
/// Windows half: Silo's x86_64 `lsteamclient.dll` (an emulated x86_64 game loads x86_64 modules). Unix half: an
/// arm64 `lsteamclient.so` built from the same sources (`unixBridge`; by hand for now, CI later).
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
    /// The bottle: one per ARM64 Wine.
    public var prefix: URL {
        paths.bottlesRoot.appendingPathComponent("SteamNativeARM64", isDirectory: true)
            .appendingPathComponent(runtime, isDirectory: true)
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

    /// The bridge, staged: lsteamclient under both names into the game's `lib/wine`, and into the bottle's Steam
    /// folder the stand-in `steam.exe`, lsteamclient and Valve's `steamclient64.dll` (`registry` points at it). Every launch: a new
    /// copy of the Wine (`ARM64GameApp.prepare` re-clones `lib/wine` when the Wine changes) starts without them.
    public func stageBridge(source: NativeSteamBottle.BridgeSource, gameDirectory: URL,
                            fileManager fm: FileManager = .default) throws {
        let missing = NativeSteamBottle.missingBridgeFiles(in: source, fileManager: fm)
            .filter { $0 == "steam.exe" || $0 == "x86_64-windows/lsteamclient.dll" }
        guard missing.isEmpty else { throw NativeSteamBottle.Failure.bridgeMissing(missing) }
        guard fm.fileExists(atPath: unixBridge.path) else { throw Failure.unixBridgeMissing(unixBridge) }
        let dll = source.url(for: "x86_64-windows/lsteamclient.dll")
        let wine = gameDirectory.appendingPathComponent("lib/wine", isDirectory: true)
        for name in Self.moduleNames {
            try NativeSteamBottle.copyIfDifferent(
                dll, to: wine.appendingPathComponent("aarch64-windows/\(name).dll"), fileManager: fm)
            try NativeSteamBottle.copyIfDifferent(
                unixBridge, to: wine.appendingPathComponent("aarch64-unix/\(name).so"), fileManager: fm)
        }
        let steam = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        try NativeSteamBottle.copyIfDifferent(source.url(for: "steam.exe"),
                                              to: steam.appendingPathComponent("steam.exe"), fileManager: fm)
        try NativeSteamBottle.copyIfDifferent(dll, to: steam.appendingPathComponent("lsteamclient.dll"), fileManager: fm)
        // On disk, games find Valve's own signed `steamclient64.dll` (from the classic bottle's Windows Steam): Steam's
        // DRM checks that file's Authenticode signature before loading it (measured 2026-12-21: RE Requiem with an
        // unsigned copy → "Application load error 3:0000065432"). Loaded with `steamclient64=b`, Wine maps the
        // builtin of that name staged above instead of it, so lsteamclient is what runs.
        let valve = Self.valveClient(in: paths, fileManager: fm)
        try NativeSteamBottle.copyIfDifferent(valve ?? dll, to: steam.appendingPathComponent("steamclient64.dll"),
                                              fileManager: fm)
    }

    /// Valve's `steamclient64.dll` from the classic Steam bottle's Windows client; nil when it isn't there.
    static func valveClient(in paths: AppPaths, fileManager fm: FileManager = .default) -> URL? {
        let url = paths.steamBottle.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamclient64.dll")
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
