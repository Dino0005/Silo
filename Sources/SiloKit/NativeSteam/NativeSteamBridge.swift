import Foundation

/// How a Windows game reaches **macOS** Steam instead of a Windows Steam client in its bottle.
///
/// The game is started by a stand-in `steam.exe` (Valve's Proton "steam helper", BSD) at the path Windows
/// games expect the client at: it fills the registry keys Steamworks looks up, then creates the game. When the
/// game loads `steamclient64.dll`, Silo's Wine patch 0003 (`SILO_LSTEAMCLIENT=1`) redirects its exports to
/// `lsteamclient`, which forwards Steamworks calls to the `steamclient.dylib` of the running macOS client.
/// Measured working with TEKKEN 8 on 2026-10-28 (offline) and 2026-11-03 (online).
public struct NativeSteamBridge: Sendable, Equatable {
    /// Where the stand-in client sits inside the bottle (and where games look for Steam).
    public static let shimWindowsPath = #"C:\Program Files (x86)\Steam\steam.exe"#
    /// The DLL routing the bridge needs: Valve's client DLLs native (they are only trampolines after patch
    /// 0003), `lsteamclient` builtin from the runtime.
    public static let dllOverrides = "steamclient=n;steamclient64=n;lsteamclient=b"
    /// The routing on an imported ARM64 Wine (`NativeSteamARM64`), which has no patch 0003: `steamclient64.dll` — and
    /// for a 32-bit game `steamclient.dll` — IS lsteamclient there, staged as a builtin under that name, so it is
    /// loaded builtin. (A 64-bit game never loads `steamclient.dll`; a 32-bit one starts only once it is staged.)
    public static let builtinSteamclientOverrides = "steamclient=b;steamclient64=b;lsteamclient=b"

    /// macOS Steam's binaries folder, whose `steamclient.dylib` lsteamclient loads. Steam sets
    /// `STEAM_COMPAT_CLIENT_INSTALL_PATH` only for compatibility tools, NOT for the "macOS build" Silo's games
    /// pose as, so Silo always provides it (missing, lsteamclient asserts at `steamclient_main.c:382`).
    public var clientInstallPath: URL
    /// Microsoft's VC++ runtime DLLs in the bottle's `system32` (`nativeVCRuntime(inSystem32:)`), loaded
    /// native-first for a game started this way.
    ///
    /// **Why (measured 2026-11-10 on FATAL FURY):** its Unreal bootstrap, once its Steam check passes through the
    /// bridge, reads the VERSION resource of `msvcp140_2.dll` & co. — and Wine's default builtin-first order
    /// hands it the builtin's resources, so it asks for "Microsoft Visual C++ 2015-2022 Redistributable (x64)"
    /// and never starts the game. With `n,b` it reads Microsoft's files and starts the Shipping exe. This is
    /// NotProton 1.1.9's rule (CLAUDE.md, Phase 2). The classic mode is left as it is (no such prompt there).
    public var nativeVCRuntime: [String]

    /// Steam's libraries for the game process — `steamloader.dylib` (Steam Input's virtual gamepad, among others)
    /// and `gameoverlayrenderer.dylib` (Shift+Tab) — from Steam's `STEAM_DYLD_INSERT_LIBRARIES` (measured
    /// 2026-11-11: Steam passes both to the "macOS build" Silo's games pose as). They are loaded into every Wine
    /// process of the launch — `winedevice.exe` reads the controllers, not the game — and into the game's
    /// alt-loader host, the way NotProton exports them (`compat_run.sh`).
    public var overlayLibraries: [URL]
    /// Steam's own variables for the game (`Steam*` — `SteamOverlayGameId`, `Steam3Master`, `SteamGameId`… — and
    /// `SDL_*`), handed to the alt-loader host at exec: the host is started by LaunchServices, not by Steam, so it
    /// would otherwise lack them, and the overlay reads them as soon as it loads (measured 2026-11-11: loaded into
    /// TLOU's host without them, Shift+Tab did nothing).
    public var steamEnvironment: [String: String]
    /// `steamclient64` is lsteamclient staged as a builtin (`builtinSteamclientOverrides`), not Valve's DLL.
    public var steamclientIsBuiltin: Bool

    public init(clientInstallPath: URL, nativeVCRuntime: [String] = [], overlayLibraries: [URL] = [],
                steamEnvironment: [String: String] = [:], steamclientIsBuiltin: Bool = false) {
        self.clientInstallPath = clientInstallPath
        self.steamclientIsBuiltin = steamclientIsBuiltin
        self.nativeVCRuntime = nativeVCRuntime
        self.overlayLibraries = overlayLibraries
        self.steamEnvironment = steamEnvironment.filter {
            $0.key.hasPrefix("Steam") || $0.key.hasPrefix("SDL_")
        }
    }

    /// Steam's description of the virtual pads it made for the game. With it, SDL presents Steam's virtual pad as the
    /// physical one (a DualSense, 054c/0ce6 version 0); without it the pad is an Xbox 360 one (045e/028e). Always
    /// dropped (`withoutVirtualGamepadInfo`, by `NativeSteamLauncher` before Wine inherits the environment): the
    /// DualSense presentation gave no input in every game tried — SOULCALIBUR VI (2026-11-12), FATAL FURY (2026-11-13),
    /// TEKKEN 8 (2026-11-14). The Xbox pad is what NotProton's games saw too; games that want PlayStation glyphs get the
    /// controller type from Steam Input itself (TEKKEN 8: `GetInputTypeForHandle`, then XInput for the buttons).
    public static let virtualGamepadInfoKey = "SteamVirtualGamepadInfo"

    /// What Steam adds for a tool it takes for Proton (its id contains "proton", needed for Steam Cloud — see
    /// `SiloCompatTool.name`): the Proton marker and the virtual-pad description under its Proton name. Both are meant
    /// for Proton's own Wine; dropped like `virtualGamepadInfoKey`, so games see exactly the environment they had under
    /// the plain "silo" id (verified on TEKKEN 8, SOULCALIBUR VI, FATAL FURY). Not a glyph fix: UNCHARTED's Xbox glyphs
    /// on 2026-11-15 were its own "Controller icon: Any" setting (Steam reported PS5 throughout).
    public static let protonOnlyKeys = ["STEAM_COMPAT_PROTON", "SteamVirtualGamepadInfo_Proton"]

    /// Pure: `environment` without Steam's virtual-pad description (either name) and the Proton marker, so SDL presents
    /// Steam's virtual pad as Xbox and the game isn't told it runs under Proton.
    public static func withoutVirtualGamepadInfo(_ environment: [String: String]) -> [String: String] {
        environment.filter { $0.key != virtualGamepadInfoKey && !protonOnlyKeys.contains($0.key) }
    }

    /// The environment key that carries `overlayLibraries` to `SystemProcessRunner`, which turns it into
    /// `DYLD_INSERT_LIBRARIES` — the only way that variable reaches a Wine child.
    public static let overlayEnvKey = "SILO_DYLD_INSERT_LIBRARIES"

    /// The entries of Steam's `STEAM_DYLD_INSERT_LIBRARIES` that are `.dylib` files inside Steam's program
    /// folder and exist — nothing else is ever injected.
    public static func overlayLibraries(fromSteam value: String?, clientInstallPath: URL,
                                        fileManager: FileManager = .default) -> [URL] {
        let folder = clientInstallPath.standardizedFileURL.path.hasSuffix("/")
            ? clientInstallPath.standardizedFileURL.path : clientInstallPath.standardizedFileURL.path + "/"
        return (value ?? "").split(separator: ":").compactMap { entry in
            let url = URL(fileURLWithPath: String(entry)).standardizedFileURL
            guard url.path.hasPrefix(folder), !url.path.dropFirst(folder.count).contains("/"),
                  url.pathExtension == "dylib", fileManager.fileExists(atPath: url.path) else { return nil }
            return url
        }
    }

    /// What the game's alt-loader host needs at exec (`open --env`): the same libraries, and Steam's variables
    /// for them.
    public var hostEnvironment: [String: String] {
        guard !overlayLibraries.isEmpty else { return [:] }
        var env = steamEnvironment
        env["DYLD_INSERT_LIBRARIES"] = overlayLibraries.map(\.path).joined(separator: ":")
        return env
    }

    /// `dllOverrides` plus `<vc dlls>=n,b` for `nativeVCRuntime`.
    public var dllRouting: String {
        let base = steamclientIsBuiltin ? Self.builtinSteamclientOverrides : Self.dllOverrides
        return nativeVCRuntime.isEmpty ? base : base + ";" + nativeVCRuntime.joined(separator: ",") + "=n,b"
    }

    /// The VC++ runtime modules (`msvcp140*`, `vcruntime140*`, `concrt140*`) in `system32` that are real files,
    /// not Wine builtins or placeholders — by module name, sorted.
    public static func nativeVCRuntime(inSystem32 dir: URL, fileManager: FileManager = .default) -> [String] {
        let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { name in
            let lower = name.lowercased()
            guard lower.hasSuffix(".dll"),
                  ["msvcp140", "vcruntime140", "concrt140"].contains(where: { lower.hasPrefix($0) }) else { return false }
            guard let handle = try? FileHandle(forReadingFrom: dir.appendingPathComponent(name)) else { return false }
            defer { try? handle.close() }
            return !isWineModule((try? handle.read(upToCount: 96)) ?? Data())
        }
        .map { String($0.dropLast(4)).lowercased() }
        .sorted()
    }

    /// Wine marks its builtin and placeholder PE files right after the DOS header (offset 64).
    static func isWineModule(_ head: Data) -> Bool {
        guard head.count >= 64 + 16 else { return false }
        let text = String(decoding: head[head.startIndex + 64 ..< head.startIndex + min(head.count, 96)], as: UTF8.self)
        return text.hasPrefix("Wine builtin DLL") || text.hasPrefix("Wine placeholder DLL")
    }

    /// `~/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS`.
    public static func defaultClientInstallPath(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS",
                                    isDirectory: true)
    }

    /// The variables the bridge needs on top of a normal launch.
    public var environment: [String: String] {
        var env = ["SILO_LSTEAMCLIENT": "1", "STEAM_COMPAT_CLIENT_INSTALL_PATH": clientInstallPath.path]
        if !overlayLibraries.isEmpty { env[Self.overlayEnvKey] = overlayLibraries.map(\.path).joined(separator: ":") }
        return env
    }

    /// The wine arguments: the stand-in client, then the game (as a unix path, which it accepts) and its args.
    public func arguments(gameExe: URL, gameArguments: [String]) -> [String] {
        [Self.shimWindowsPath, gameExe.path] + gameArguments
    }
}
