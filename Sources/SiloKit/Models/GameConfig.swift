import Foundation

/// Per-game launch settings for a Steam title, persisted in `config.json`, keyed by its Steam `appID`.
public struct GameConfig: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { appID }
    public let appID: Int
    public var envFlags: EnvFlags
    public var presence: SteamPresenceStrategy
    /// Which graphics backend this game runs under — `.auto` (Silo picks per launch) by default.
    public var graphics: GraphicsChoice
    /// A backend Silo LEARNED after Automatic's first pick failed to engage (a reactive GPTK→DXMT reroute).
    /// Kept DISTINCT from `graphics` so the user's `.auto` intent survives — the settings sheet still shows
    /// "Automatic," and `BackendChooser` consults this only for a 64-bit Automatic launch. `nil` = never
    /// learned. Cleared when the user changes `graphics`, or ignored when learned under a different GPTK
    /// runtime (a GPTK upgrade re-probes GPTK — see `learnedUnderRuntime`).
    public var learnedBackend: GraphicsBackend?
    /// The GPTK runtime name (`BackendConfig.gptkRuntimeName`) the hint above was learned under, so a GPTK
    /// upgrade invalidates a stale downgrade and re-tries GPTK. `nil` = learned without version info.
    public var learnedUnderRuntime: String?
    /// Game executable relative to the install dir (e.g. `bin/game.exe`). `nil` = auto-detect.
    public var executableRelativePath: String?
    /// Extra arguments appended after the game executable.
    public var customArgs: [String]
    /// Save directories kept SHARED with the Media Foundation bottle, so a game played on both sides keeps
    /// one set of saves instead of two. Empty = nothing shared (the default, and every game until the
    /// folder picker populates it). See `SharedSaveLinker`.
    public var sharedSaveFolders: [SharedSaveFolder]
    public var lastPlayed: Date?
    /// Whether the game's executable was 32-bit when it was last launched (Silo's Play or Steam for macOS); nil =
    /// not known yet. Only for Steam's Compatibility page, which can't read the exe itself and offers 32-bit-only
    /// options (`NoExecFromExe`) from this; Silo's own settings sheet reads the exe.
    public var executableIs32Bit: Bool?
    /// An imported ARM64 Wine (`AppPaths.runtimesARM64Dir`) this game runs on when macOS Steam starts it
    /// (`NativeSteamARM64`); nil = the normal Wine. Experimental: set by hand in config.json, no UI yet.
    /// An Intel Wine name here is ignored — a Steam game shares the default Intel Wine's bottle.
    public var wineRuntimeName: String?
    /// The x86 emulator on that ARM64 Wine; nil = FEX (the Wine's default).
    public var x86Emulator: X86Emulator?

    public init(
        appID: Int,
        envFlags: EnvFlags = EnvFlags(),
        presence: SteamPresenceStrategy = .steamAppIDFile,
        graphics: GraphicsChoice = .auto,
        learnedBackend: GraphicsBackend? = nil,
        learnedUnderRuntime: String? = nil,
        executableRelativePath: String? = nil,
        customArgs: [String] = [],
        sharedSaveFolders: [SharedSaveFolder] = [],
        lastPlayed: Date? = nil,
        executableIs32Bit: Bool? = nil,
        wineRuntimeName: String? = nil,
        x86Emulator: X86Emulator? = nil
    ) {
        self.appID = appID
        self.envFlags = envFlags
        self.presence = presence
        self.graphics = graphics
        self.learnedBackend = learnedBackend
        self.learnedUnderRuntime = learnedUnderRuntime
        self.executableRelativePath = executableRelativePath
        self.customArgs = customArgs
        self.sharedSaveFolders = sharedSaveFolders
        self.lastPlayed = lastPlayed
        self.executableIs32Bit = executableIs32Bit
        self.wineRuntimeName = wineRuntimeName
        self.x86Emulator = x86Emulator
    }

    private enum CodingKeys: String, CodingKey {
        case appID, envFlags, presence, graphics, learnedBackend, learnedUnderRuntime
        case executableRelativePath, customArgs, sharedSaveFolders, lastPlayed, executableIs32Bit
        case wineRuntimeName, x86Emulator
    }

    /// Tolerant decode: every field defaults if absent (the legacy dual-bottle `backend` key is simply
    /// ignored). This future-proofs against new fields, matching `AppState`'s rationale — an old `config.json`
    /// never fails to decode and drop the whole games array.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appID = try c.decode(Int.self, forKey: .appID)
        envFlags = try c.decodeIfPresent(EnvFlags.self, forKey: .envFlags) ?? EnvFlags()
        presence = try c.decodeIfPresent(SteamPresenceStrategy.self, forKey: .presence) ?? .steamAppIDFile
        // Decoded as RAW STRINGS, not as the enums. A strict decode of an unknown case THROWS, and that
        // throw propagates all the way out of `AppState` — `ConfigStore.load()` then falls back to the .bak
        // (which holds the same value), fails again, and returns a FRESH AppState: every runtime path, every
        // per-game setting and every manual game silently gone, with the next save overwriting the file.
        // That makes any future backend a one-way door — and this fork is already exposed, since a config
        // touched by upstream Silo can carry a `dxvk` value this build has never heard of.
        // `ManualGame.graphics` already took this precaution; these did not. (From upstream bacb7a1.)
        graphics = (try c.decodeIfPresent(String.self, forKey: .graphics))
            .flatMap(GraphicsChoice.init(rawValue:)) ?? .auto
        learnedBackend = (try c.decodeIfPresent(String.self, forKey: .learnedBackend))
            .flatMap(GraphicsBackend.init(rawValue:))
        learnedUnderRuntime = try c.decodeIfPresent(String.self, forKey: .learnedUnderRuntime)
        executableRelativePath = try c.decodeIfPresent(String.self, forKey: .executableRelativePath)
        customArgs = try c.decodeIfPresent([String].self, forKey: .customArgs) ?? []
        // Lossy: a folder whose `root` this build doesn't recognise is DROPPED rather than throwing, for
        // the same reason `graphics` decodes from a raw string — one unknown value must never take the
        // whole config down with it.
        sharedSaveFolders = (try c.decodeIfPresent(
            [FailableCodable<SharedSaveFolder>].self, forKey: .sharedSaveFolders))?
            .compactMap(\.value) ?? []
        lastPlayed = try c.decodeIfPresent(Date.self, forKey: .lastPlayed)
        executableIs32Bit = try c.decodeIfPresent(Bool.self, forKey: .executableIs32Bit)
        wineRuntimeName = try c.decodeIfPresent(String.self, forKey: .wineRuntimeName)
        // A raw string, like `graphics`: an unknown emulator falls back to the default instead of throwing.
        x86Emulator = (try c.decodeIfPresent(String.self, forKey: .x86Emulator)).flatMap(X86Emulator.init)
    }

    /// Decodes an element, or swallows the failure and yields nil — so ONE bad entry in an array doesn't
    /// throw the whole `GameConfig` away. See `sharedSaveFolders`.
    struct FailableCodable<Wrapped: Codable & Sendable>: Codable, Sendable {
        let value: Wrapped?
        init(from decoder: any Decoder) throws {
            value = try? Wrapped(from: decoder)
        }
        func encode(to encoder: any Encoder) throws { try value?.encode(to: encoder) }
    }

    /// Single-field, space-separated view of `customArgs` for a Steam-style "launch options" editor.
    /// Splits on any whitespace and drops empties (quoting is not supported in v1).
    public var launchOptionsString: String {
        get { customArgs.joined(separator: " ") }
        set { customArgs = newValue.split(whereSeparator: \.isWhitespace).map(String.init) }
    }
}
