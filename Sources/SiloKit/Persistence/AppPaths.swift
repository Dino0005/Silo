import Foundation

/// Canonical filesystem locations. App state (config, logs, runtimes) lives under
/// `~/Library/Application Support/Silo`; the **bottles** (Steam + manual) live under `bottlesRoot`, which
/// defaults to `supportDir` but can be relocated to another disk / external drive.
public struct AppPaths: Sendable, Hashable {
    public let supportDir: URL
    /// The folder that holds the bottle prefixes (`SteamBottle` + `ManualBottles`). Defaults to
    /// `supportDir`; the user can move it elsewhere (persisted via `BottlesLocation`, read at startup so
    /// every derived path points at the right place from the first frame).
    public let bottlesRoot: URL

    public init(supportDir: URL, bottlesRoot: URL? = nil) {
        self.supportDir = supportDir
        self.bottlesRoot = bottlesRoot ?? supportDir
    }

    /// The standard location under the user's Application Support directory, honouring a persisted
    /// bottles-location override.
    public static func standard(fileManager: FileManager = .default) -> AppPaths {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Silo", isDirectory: true)
        return AppPaths(supportDir: base, bottlesRoot: BottlesLocation.read(supportDir: base))
    }

    public var runtimesDir: URL { supportDir.appendingPathComponent("Runtimes", isDirectory: true) }
    /// ARM64 Wine imported from CrossOver's preview: outside `runtimesDir` on purpose, so the Wine list never
    /// offers one as a game's runtime — Silo's launch path is x86_64 throughout. For trying it by hand.
    public var runtimesARM64Dir: URL { supportDir.appendingPathComponent("RuntimesARM64", isDirectory: true) }
    /// The single imported Media Foundation package (see `MediaFoundationImporter`). Unversioned, unlike
    /// the Wine/GPTK/DXMT runtimes alongside it — there's only ever one set of MF DLLs to hold.
    public var mediaFoundationDir: URL {
        runtimesDir.appendingPathComponent("media-foundation", isDirectory: true)
    }
    /// A copy of Silo's depth-fix proxy at a fixed place, refreshed at every startup
    /// (`GraphicsLinker.stageDepthFixProxy`), for tools outside Silo that run Silo's Wine — NotProton's
    /// "Depth fix" checkbox reads `d3d11.dll` from here, as it reads `media-foundation`. Silo's own
    /// launches use the proxy in its resources.
    public var depthFixDir: URL { runtimesDir.appendingPathComponent("depth-fix", isDirectory: true) }
    /// Spider-Man 2 fix's shaders, settings and log (`SpiderMan2Fix`): rebuilt from the user's own game, kept here
    /// rather than in the game's folder. Disposable: deleting it costs one rebuild at the next launch.
    public var spiderMan2FixDir: URL { supportDir.appendingPathComponent("Fixes/SpiderMan2", isDirectory: true) }
    public var logsDir: URL { supportDir.appendingPathComponent("Logs", isDirectory: true) }
    public var configFile: URL { supportDir.appendingPathComponent("config.json") }
    /// Scratch dir for downloaded app-update archives (the inline updater stages the `.zip` here).
    public var updatesDir: URL { supportDir.appendingPathComponent("Updates", isDirectory: true) }
    /// Cover images chosen for manual games. The picked file is COPIED here rather than referenced in
    /// place, so a cover taken off an external drive keeps working once that drive is unplugged.
    public var coversDir: URL { supportDir.appendingPathComponent("Covers", isDirectory: true) }
    /// Steam tile artwork, cached per app ID. Distinct from `coversDir`: that holds what the user chose,
    /// this is disposable — deleting it costs one re-download.
    public var artworkDir: URL { supportDir.appendingPathComponent("Artwork", isDirectory: true) }
    /// Temp dir for a setup run's artifact downloads (`SetupDownloads`) — under `supportDir` so downloads can
    /// start the moment "Set up" is pressed, BEFORE the bottle prefix / its `drive_c` exists. NOT a cache: it's
    /// wiped at the start of every run and removed when setup finishes, so a stale installer is never reused.
    public var setupDownloadsTmp: URL { supportDir.appendingPathComponent("SetupDownloads", isDirectory: true) }
    /// Per-game host `.app` bundles (`GameHostBundle`). Each is an icon + identity carrier, NOT something
    /// the user launches: its `SiloGameHost` adopts the game's Wine process over the alt-loader socket, so
    /// the window-owning process runs from inside a real bundle and macOS 27 can draw a proper icon in
    /// Mission Control / Stage Manager. Under `supportDir`, never the bottles drive — it must stay reachable when that is unplugged.
    /// Disposable: deleting it costs one re-create at next launch.
    public var hostAppsDir: URL { supportDir.appendingPathComponent("HostApps", isDirectory: true) }
    /// Game apps for launches from macOS Steam (`GameAppLoader`): Wine's loader inside each, as the declared executable.
    public var gameAppsDir: URL { supportDir.appendingPathComponent("GameApps", isDirectory: true) }

    // MARK: - Bottles location

    /// Bottles live somewhere other than the default (Application Support).
    public var bottlesRelocated: Bool {
        bottlesRoot.standardizedFileURL != supportDir.standardizedFileURL
    }

    /// Whether the configured bottles root is currently usable — its volume is mounted. (A custom root on
    /// an external drive becomes unreachable when the drive is ejected.) The root itself need not exist yet
    /// (a fresh custom location), only its parent.
    public var bottlesRootReachable: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: bottlesRoot.path)
            || fm.fileExists(atPath: bottlesRoot.deletingLastPathComponent().path)
    }

    /// The bottle directory names that relocate together (everything under `bottlesRoot`): the single shared
    /// Steam bottle plus the manual-games parent.
    public static let bottleDirNames = ["SteamBottle", "ManualBottles"]

    // MARK: - Steam bottle (one shared prefix hosting the Steam client + its games)

    /// The shared Wine prefix — the Steam client + its games co-resident under GPTK/D3DMetal. Historically
    /// named `SteamBottle`.
    public var steamBottle: URL { bottlesRoot.appendingPathComponent("SteamBottle", isDirectory: true) }
    /// The Media Foundation twin of `steamBottle` — a clone with the real Windows MF DLLs installed.
    ///
    /// A whole second bottle rather than a switch inside one, because the two configurations can't
    /// coexist: the native MF stack that lets some titles play their video stops others from starting
    /// (measured on-device). Cloned copy-on-write, so it costs little disk, and both bottles point at the
    /// same Steam library — games stay installed once, and the library still shows one entry each.
    public var steamBottleMF: URL {
        bottlesRoot.appendingPathComponent("SteamBottleMF", isDirectory: true)
    }

    /// The bottle for Windows games started by **macOS** Steam (`NativeSteamBottle`): a clone of `steamBottle`
    /// whose Windows Steam client is replaced by the bridge's stand-in `steam.exe`. Separate so the classic
    /// mode (Windows Steam in `steamBottle`) keeps working unchanged.
    /// TODO(native-steam): not yet in `bottleDirNames` — a bottles move leaves it behind.
    public var nativeSteamBottle: URL {
        bottlesRoot.appendingPathComponent("SteamNative", isDirectory: true)
    }
    /// The Media Foundation counterpart for macOS Steam: a clone of `steamBottleMF` with the same bridge, for games
    /// with native Media Foundation on (FATAL FURY's videos). TODO(native-steam): not in `bottleDirNames` either.
    public var nativeSteamBottleMF: URL {
        bottlesRoot.appendingPathComponent("SteamNativeMF", isDirectory: true)
    }
    /// The bridge files staged into that bottle and its runtime (stand-in `steam.exe`, `lsteamclient`).
    public var nativeSteamBridgeDir: URL {
        runtimesDir.appendingPathComponent("native-steam-bridge", isDirectory: true)
    }

    /// Which of the two Steam bottles a path refers to. They're identical in layout — the MF one is a
    /// clone — so everything below is the same shape with a different root, and a separate log so two
    /// clients can never overwrite each other's output.
    public enum SteamBottleKind: String, Sendable, CaseIterable {
        case standard
        case mediaFoundation
    }

    /// The prefix for either bottle. Named distinctly from the `steamBottle` property it returns, so
    /// there's no chance of a call resolving to the wrong one.
    public func steamBottleRoot(_ kind: SteamBottleKind = .standard) -> URL {
        kind == .standard ? steamBottle : steamBottleMF
    }

    /// The Windows Steam install inside the bottle (`drive_c/Program Files (x86)/Steam`).
    public func steamBottleClientDir(_ kind: SteamBottleKind = .standard) -> URL {
        steamBottleRoot(kind)
            .appendingPathComponent("drive_c", isDirectory: true)
            .appendingPathComponent("Program Files (x86)", isDirectory: true)
            .appendingPathComponent("Steam", isDirectory: true)
    }

    /// Steam for macOS's data folder, `~/Library/Application Support/Steam` (beside Silo's own support folder).
    public var macSteamDir: URL {
        supportDir.deletingLastPathComponent().appendingPathComponent("Steam", isDirectory: true)
    }

    /// Every Steam client whose `appcache/librarycache` may hold a game's artwork: the bottles' Windows Steam, then
    /// Steam for macOS. Newer apps' logos exist only under hashed CDN paths, so a game installed from Steam for macOS
    /// has its logo only in that client's cache (Forza Horizon 6, 2026-12-19).
    public var artworkClientDirs: [URL] {
        SteamBottleKind.allCases.map { steamBottleClientDir($0) } + [macSteamDir]
    }

    /// `steam.exe` inside the bottle.
    public func steamBottleExe(_ kind: SteamBottleKind = .standard) -> URL {
        steamBottleClientDir(kind).appendingPathComponent("steam.exe")
    }

    /// The directory holding Steam's CEF binaries inside the bottle. The leaf name varies by Steam version
    /// (currently `cef.win7x64`), so callers that need the exact `steamwebhelper.exe` glob this dir's
    /// children rather than assume the leaf — see `SteamBottle.webHelpers()`.
    public func steamBottleCEFDir(_ kind: SteamBottleKind = .standard) -> URL {
        steamBottleClientDir(kind).appendingPathComponent("bin/cef")
    }

    /// The bottle's client log. Distinct per bottle: one file for two clients would interleave their
    /// output and make either one unreadable.
    public func steamBottleLog(_ kind: SteamBottleKind = .standard) -> URL {
        logsDir.appendingPathComponent(
            kind == .standard ? "steam-bottle.log" : "steam-bottle-mf.log")
    }

    /// The Windows Steam client's bottle on an imported ARM64 Wine (`SteamBottle(arm64Runtime:)`): one per runtime,
    /// cloned from `steamBottle` when that exists. A bottle of its own so the Intel one is never touched and going
    /// back is always possible (user, 2026-12-23); on the same volume as `steamBottle`, so the clone is copy-on-write.
    public func steamBottleARM64(runtime: String) -> URL {
        bottlesRoot.appendingPathComponent("SteamBottleARM64", isDirectory: true)
            .appendingPathComponent(runtime, isDirectory: true)
    }

    /// The bottle of the games macOS Steam starts on an imported ARM64 Wine (`NativeSteamARM64`): one per runtime,
    /// booted by that Wine (an Intel prefix can't become an ARM64 one).
    public func nativeSteamBottleARM64(runtime: String) -> URL {
        bottlesRoot.appendingPathComponent("SteamNativeARM64", isDirectory: true)
            .appendingPathComponent(runtime, isDirectory: true)
    }

    /// Its Media Foundation twin: a clone of `nativeSteamBottleARM64(runtime:)` with the recipe applied, for the
    /// games with native Media Foundation on — made at the first such launch. Separate for the reason `steamBottleMF`
    /// is: Microsoft's MF stack is bottle-wide, and games that play their videos on Wine's own stop working under it.
    public func nativeSteamBottleARM64MF(runtime: String) -> URL {
        bottlesRoot.appendingPathComponent("SteamNativeARM64MF", isDirectory: true)
            .appendingPathComponent(runtime, isDirectory: true)
    }

    /// The ARM64 Steam bottle's client log (one: only one ARM64 runtime's client runs at a time).
    public var steamBottleARM64Log: URL { logsDir.appendingPathComponent("steam-bottle-arm64.log") }

    // Unchanged spellings for the standard bottle, so existing call sites keep working.
    public var steamBottleClientDir: URL { steamBottleClientDir(.standard) }
    public var steamBottleExe: URL { steamBottleExe(.standard) }
    public var steamBottleCEFDir: URL { steamBottleCEFDir(.standard) }
    public var steamBottleLog: URL { steamBottleLog(.standard) }

    /// Parent of the per-game isolated bottles used by manual (non-Steam) games.
    public var manualBottlesDir: URL { bottlesRoot.appendingPathComponent("ManualBottles", isDirectory: true) }

    /// A manual game's own isolated Wine prefix (its private registry + `drive_c`), keyed by its id.
    public func manualBottle(_ id: UUID) -> URL {
        manualBottlesDir.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// The bottle a manual game uses under `wine` — its normal bottle for nil (the default Wine), else its
    /// own copy for that Wine (`<id>@<wine>`, a sibling, so every enumeration of `manualBottlesDir` — liveness,
    /// stop-all — covers it too). See `ManualGame.wineRuntimeName`.
    public func manualBottle(_ id: UUID, wine: String?) -> URL {
        guard let wine else { return manualBottle(id) }
        return manualBottlesDir.appendingPathComponent("\(id.uuidString)@\(wine)", isDirectory: true)
    }

    /// Every bottle that belongs to `id`: its normal one plus its per-Wine copies (whether or not they exist).
    public func manualBottleCopies(_ id: UUID, fileManager: FileManager = .default) -> [URL] {
        let prefix = "\(id.uuidString)@"
        let copies = ((try? fileManager.contentsOfDirectory(atPath: manualBottlesDir.path)) ?? [])
            .filter { $0.hasPrefix(prefix) }
            .sorted()
            .map { manualBottlesDir.appendingPathComponent($0, isDirectory: true) }
        return [manualBottle(id)] + copies
    }

    /// Per-game launch log file (`<appID>.log`).
    public func log(forAppID appID: Int) -> URL {
        logsDir.appendingPathComponent("\(appID).log")
    }

    /// Launch log for a manual (non-Steam) game, keyed by its stable id.
    public func manualLog(_ id: UUID) -> URL {
        logsDir.appendingPathComponent("manual-\(id.uuidString).log")
    }
}
