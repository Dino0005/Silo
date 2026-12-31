import Foundation

/// A non-Steam game the user added by hand: an absolute path to a Windows `.exe` on disk, launched in its
/// OWN isolated Wine bottle (`ManualBottles/<id>`). Unlike `SteamApp` — which is *discovered* from the
/// bottle's `appmanifest_*.acf` — a `ManualGame` is user-authored and persisted in `config.json`.
public struct ManualGame: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    /// The bottle this game runs in (`ManualBottles/<bottleID>`). Defaults to `id`, so a portable-`.exe`
    /// game — and every pre-existing config — owns its bottle 1:1. When several games come from ONE
    /// installer, they carry the SAME `bottleID` so they share that install's prefix: N Start-Menu shortcuts
    /// become N library entries in one bottle, not N re-installs. Bottle deletion is therefore ref-counted.
    public var bottleID: UUID
    public var name: String
    /// Absolute host path to the game executable — typically inside the bottle's `drive_c` after running
    /// the game's installer, or a portable `.exe` anywhere readable. Wine launches host paths directly.
    public var executablePath: URL
    /// The "start in" directory the target expects, when it differs from the exe's own folder (e.g. an
    /// installer shortcut whose target resolves data relative to a parent dir). `nil` → default to the exe's
    /// folder. Sourced from a shortcut's `WORKING_DIR` at add time.
    public var workingDirectory: URL?
    /// Per-game performance + environment tuning (same knobs as a Steam game). Defaults are the
    /// Apple-Silicon GPTK baseline.
    public var envFlags: EnvFlags
    /// The graphics-backend **choice** for this game — `.auto` (Silo picks per launch via `BackendChooser`:
    /// 32-bit → DXMT, else GPTK), or an explicit `.gptk` / `.dxmt` pin — exactly like a Steam game's
    /// `GameConfig.graphics`. Manual games each get their own isolated bottle, so the resolved backend just
    /// overlays that bottle's runtime. Defaults to `.auto`.
    public var graphics: GraphicsChoice
    /// The installed Wine runtime (its Runtimes-dir name) this game launches with, or nil for Silo's default
    /// Wine (Settings → Wine). A Wine other than the default runs the game in its OWN copy of the bottle
    /// (`AppPaths.manualBottle(_:wine:)`): opening a prefix with a newer Wine upgrades it, so the default
    /// Wine's bottle is never touched by another one, and switching back finds it as it was.
    public var wineRuntimeName: String?
    /// The x86 emulator when `wineRuntimeName` is an imported ARM64 Wine (ignored otherwise). FEX by default.
    public var x86Emulator: X86Emulator
    /// Extra arguments appended after the executable.
    public var customArgs: [String]
    /// The Steam app whose store page describes this game, when the user has pointed Silo at one.
    ///
    /// A non-Steam copy (GOG, a standalone installer) usually has a Steam listing all the same, and that
    /// listing is the only place Silo can get a description, developer, genres and release date from. nil
    /// means no card: clicking the tile opens the settings, the way it always has.
    ///
    /// Entered by hand rather than searched by name: a text search returns near-identical candidates —
    /// "God of War" also matches its sequel, Batman Arkham Knight has several editions — and picking one
    /// on the user's behalf eventually shows them the wrong game with no way to tell why.
    public var steamAppID: Int?
    /// File NAME of this game's cover inside `AppPaths.coversDir` — never a path. Steam games get artwork
    /// from Steam; a manual game shows its `.exe` icon unless one is chosen here. Storing the name means
    /// the cover survives the support directory being moved, exactly as `SharedSaveFolder` stores a root
    /// plus a name rather than an absolute path. nil = no cover, fall back to the icon.
    public var coverArtFileName: String?
    public var lastPlayed: Date?

    public init(
        id: UUID = UUID(),
        bottleID: UUID? = nil,
        name: String,
        executablePath: URL,
        workingDirectory: URL? = nil,
        envFlags: EnvFlags = EnvFlags(),
        graphics: GraphicsChoice = .auto,
        wineRuntimeName: String? = nil,
        x86Emulator: X86Emulator = .fex,
        customArgs: [String] = [],
        steamAppID: Int? = nil,
        coverArtFileName: String? = nil,
        lastPlayed: Date? = nil
    ) {
        self.id = id
        self.bottleID = bottleID ?? id
        self.name = name
        self.executablePath = executablePath
        self.workingDirectory = workingDirectory
        self.envFlags = envFlags
        self.graphics = graphics
        self.wineRuntimeName = wineRuntimeName
        self.x86Emulator = x86Emulator
        self.customArgs = customArgs
        self.steamAppID = steamAppID
        self.coverArtFileName = coverArtFileName
        self.lastPlayed = lastPlayed
    }

    /// Single-field, space-separated view of `customArgs` for a Steam-style launch-options editor
    /// (splits on whitespace, drops empties; quoting unsupported, matching `GameConfig`).
    public var launchOptionsString: String {
        get { customArgs.joined(separator: " ") }
        set { customArgs = newValue.split(whereSeparator: \.isWhitespace).map(String.init) }
    }

    /// The `GameConfig` used to launch this manual game: appID 0 (not a Steam title), no Steam presence,
    /// and the game's own env flags + args. The single place a `ManualGame` maps to a launch config
    /// (consumed by `LaunchOrchestrator.launchManualGame`).
    public var gameConfig: GameConfig {
        GameConfig(appID: 0, envFlags: envFlags, presence: .none, customArgs: customArgs)
    }

    /// The game's own Wine when it differs from the default (`defaultWine`, `BackendConfig.wineRuntimeName`);
    /// nil means it runs on the default, in its normal bottle. Choosing the default by name counts as the default.
    public func wineOverride(defaultWine: String?) -> String? {
        guard let wineRuntimeName, wineRuntimeName != defaultWine else { return nil }
        return wineRuntimeName
    }

    // MARK: - Codable (tolerant: migrates the pre-Automatic `backend` field; never throws on a missing one)

    private enum CodingKeys: String, CodingKey {
        // `backend` is read-only legacy — decoded for migration, never encoded (new configs write `graphics`).
        case id, bottleID, name, executablePath, workingDirectory, envFlags, graphics, backend, wineRuntimeName,
             x86Emulator, customArgs,
             steamAppID, coverArtFileName, lastPlayed
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        // A config predating shared bottles has no `bottleID` → the game owns its own bottle (bottleID == id).
        bottleID = try c.decodeIfPresent(UUID.self, forKey: .bottleID) ?? id
        name = try c.decode(String.self, forKey: .name)
        executablePath = try c.decode(URL.self, forKey: .executablePath)
        workingDirectory = try c.decodeIfPresent(URL.self, forKey: .workingDirectory)
        envFlags = try c.decodeIfPresent(EnvFlags.self, forKey: .envFlags) ?? EnvFlags()
        // `graphics` (a GraphicsChoice, incl. Automatic) supersedes the pre-Automatic `backend` (a concrete
        // GraphicsBackend). Decode both as raw strings so an unknown/newer value (e.g. a config written by a
        // future Silo) degrades to Automatic rather than THROWING — a throw here drops the ENTIRE config
        // document on load (backend + every game config), not just this game (see AppState's tolerant decode).
        // Migrate an old explicit backend to the matching explicit choice; neither key (a very old config) →
        // Automatic.
        if let raw = try c.decodeIfPresent(String.self, forKey: .graphics) {
            graphics = GraphicsChoice(rawValue: raw) ?? .auto
        } else if let legacy = try c.decodeIfPresent(String.self, forKey: .backend) {
            graphics = legacy == GraphicsBackend.dxmt.rawValue ? .dxmt : .gptk
        } else {
            graphics = .auto
        }
        wineRuntimeName = try c.decodeIfPresent(String.self, forKey: .wineRuntimeName)
        // A raw string, so an unknown value (a newer Silo's) falls back to FEX instead of failing the document.
        x86Emulator = (try c.decodeIfPresent(String.self, forKey: .x86Emulator)).flatMap(X86Emulator.init) ?? .fex
        customArgs = try c.decodeIfPresent([String].self, forKey: .customArgs) ?? []
        steamAppID = try c.decodeIfPresent(Int.self, forKey: .steamAppID)
        coverArtFileName = try c.decodeIfPresent(String.self, forKey: .coverArtFileName)
        lastPlayed = try c.decodeIfPresent(Date.self, forKey: .lastPlayed)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(bottleID, forKey: .bottleID)
        try c.encode(name, forKey: .name)
        try c.encode(executablePath, forKey: .executablePath)
        try c.encodeIfPresent(workingDirectory, forKey: .workingDirectory)
        try c.encode(envFlags, forKey: .envFlags)
        try c.encode(graphics, forKey: .graphics)
        try c.encodeIfPresent(wineRuntimeName, forKey: .wineRuntimeName)
        if x86Emulator != .fex { try c.encode(x86Emulator, forKey: .x86Emulator) }
        try c.encode(customArgs, forKey: .customArgs)
        try c.encodeIfPresent(steamAppID, forKey: .steamAppID)
        try c.encodeIfPresent(coverArtFileName, forKey: .coverArtFileName)
        try c.encodeIfPresent(lastPlayed, forKey: .lastPlayed)
    }
}
