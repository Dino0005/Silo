import Foundation

/// Global runtime configuration: where the wine/GPTK binaries live and the signed-in Steam account.
public struct BackendConfig: Codable, Sendable, Hashable {
    /// Primary wine binary used to launch games (GPTK build).
    public var wineBinaryPath: URL?
    /// Name of the default Wine install (managed in the Wine settings tab).
    public var wineRuntimeName: String?
    /// Directory containing GPTK / D3DMetal libraries, overlaid into the wine runtime's `lib/wine` tree
    /// by `GraphicsLinker.overlayGPTK`.
    public var gptkLibDirPath: URL?
    /// Name of the default GPTK install (managed in the GPTK settings tab).
    public var gptkRuntimeName: String?
    /// Directory containing DXMT's PE modules (`d3d11`/`dxgi`/`d3d10core`/`winemetal`), overlaid into the
    /// wine runtime's `lib/wine` tree by `GraphicsLinker.overlayDXMT`. The DXMT counterpart of `gptkLibDirPath`.
    public var dxmtLibDirPath: URL?
    /// Name of the default DXMT install (managed in the Runtimes settings).
    public var dxmtRuntimeName: String?
    /// macOS Retina/HiDPI mode ("High Resolution Mode") for the shared Steam bottle. Mirrors what Silo last
    /// wrote to the prefix; off is Wine's default. Drives a coupled PAIR of registry keys —
    /// `HKCU\Software\Wine\Mac Driver\RetinaMode` (crisp native rendering) plus its DPI companion
    /// `HKCU\Control Panel\Desktop\LogPixels` (192 so the UI isn't tiny) — see `WineTools.setRetinaMode`.
    public var retinaMode: Bool
    /// Where *Create Shortcut* writes: `~/Applications/Silo/` when true, the Desktop when false.
    ///
    /// In `~/Applications` macOS files a shortcut as a game and lists it alongside native ones, which is
    /// why the option exists. The Desktop stays the default — that's where they landed until now, and
    /// moving them under an existing user would be unwelcome.
    public var shortcutsInApplications: Bool
    /// The imported ARM64 Wine (`AppPaths.runtimesARM64Dir`) the Windows Steam client runs on, in its own bottle
    /// (`AppPaths.steamBottleARM64(runtime:)`); nil = the Intel Wine and `SteamBottle`, as before.
    public var steamARM64Runtime: String?
    /// The x86 emulator for that client; nil = FEX, the ARM64 Wine's default.
    public var steamARM64Emulator: X86Emulator?

    public init(
        wineBinaryPath: URL? = nil,
        wineRuntimeName: String? = nil,
        gptkLibDirPath: URL? = nil,
        gptkRuntimeName: String? = nil,
        dxmtLibDirPath: URL? = nil,
        dxmtRuntimeName: String? = nil,
        retinaMode: Bool = false,
        shortcutsInApplications: Bool = false,
        steamARM64Runtime: String? = nil,
        steamARM64Emulator: X86Emulator? = nil
    ) {
        self.wineBinaryPath = wineBinaryPath
        self.wineRuntimeName = wineRuntimeName
        self.gptkLibDirPath = gptkLibDirPath
        self.gptkRuntimeName = gptkRuntimeName
        self.dxmtLibDirPath = dxmtLibDirPath
        self.dxmtRuntimeName = dxmtRuntimeName
        self.retinaMode = retinaMode
        self.shortcutsInApplications = shortcutsInApplications
        self.steamARM64Runtime = steamARM64Runtime
        self.steamARM64Emulator = steamARM64Emulator
    }

    private enum CodingKeys: String, CodingKey {
        case wineBinaryPath, wineRuntimeName, gptkLibDirPath, gptkRuntimeName
        case dxmtLibDirPath, dxmtRuntimeName, retinaMode, shortcutsInApplications
        case steamARM64Runtime, steamARM64Emulator
    }

    /// Tolerant decode (mirrors `AppState`): every field defaults if absent, so adding one never makes an
    /// old `config.json` undecodable — which would otherwise discard the whole document on load.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        wineBinaryPath = try c.decodeIfPresent(URL.self, forKey: .wineBinaryPath)
        wineRuntimeName = try c.decodeIfPresent(String.self, forKey: .wineRuntimeName)
        gptkLibDirPath = try c.decodeIfPresent(URL.self, forKey: .gptkLibDirPath)
        gptkRuntimeName = try c.decodeIfPresent(String.self, forKey: .gptkRuntimeName)
        dxmtLibDirPath = try c.decodeIfPresent(URL.self, forKey: .dxmtLibDirPath)
        dxmtRuntimeName = try c.decodeIfPresent(String.self, forKey: .dxmtRuntimeName)
        retinaMode = try c.decodeIfPresent(Bool.self, forKey: .retinaMode) ?? false
        // Absent in anything written before this option existed — default, don't fail the whole document.
        shortcutsInApplications =
            try c.decodeIfPresent(Bool.self, forKey: .shortcutsInApplications) ?? false
        steamARM64Runtime = try c.decodeIfPresent(String.self, forKey: .steamARM64Runtime)
        // An emulator this version doesn't know (a later one's) falls back to the default rather than failing.
        steamARM64Emulator = (try? c.decodeIfPresent(X86Emulator.self, forKey: .steamARM64Emulator)) ?? nil
    }

    /// This config with the game's own Wine (`ManualGame.wineRuntimeName`) in place of the default one.
    ///
    /// A CrossOver Wine carries the DXMT built for it (`lib/dxmt`); when present that one is used rather
    /// than the default DXMT, whose `winemetal.so` is paired with the default Wine. GPTK stays the configured
    /// one: D3DMetal is overlaid into whichever runtime launches, as for the default Wine.
    public func usingWine(name: String, binary: URL) -> BackendConfig {
        var config = self
        config.wineBinaryPath = binary
        config.wineRuntimeName = name
        let ownDXMT = WineRuntimeLayout(wineBinary: binary).root
            .appendingPathComponent("lib/dxmt/x86_64-windows", isDirectory: true)
        if FileManager.default.fileExists(atPath: ownDXMT.appendingPathComponent("winemetal.dll").path) {
            config.dxmtLibDirPath = ownDXMT
            config.dxmtRuntimeName = name
        }
        return config
    }

    /// This config with an imported ARM64 Wine (`AppPaths.runtimesARM64Dir`) as the game's Wine.
    ///
    /// No graphics overlay: Silo's GPTK and DXMT are x86_64 builds, and the ARM64 Wine carries its own
    /// arm64 D3DMetal (`lib/apple_gptk`) and DXMT (`lib/dxmt`), which it picks itself from
    /// `CX_GRAPHICS_BACKEND` (`arm64GraphicsBackend`, set by `playManual`). With no lib dir set, the launch adds
    /// no graphics overrides and copies nothing into the runtime.
    public func usingARM64Wine(name: String, binary: URL) -> BackendConfig {
        var config = self
        config.wineBinaryPath = binary
        config.wineRuntimeName = name
        config.gptkLibDirPath = nil
        config.gptkRuntimeName = nil
        config.dxmtLibDirPath = nil
        config.dxmtRuntimeName = nil
        return config
    }

    /// The value CrossOver's ARM64 Wine reads to choose its graphics backend (`cxcompatdb`'s
    /// `set_graphics_backend`, which also sets D3DMetal's `libd3dshared` path itself).
    public static func arm64GraphicsBackend(_ backend: GraphicsBackend) -> String {
        switch backend {
        case .gptk: "d3dmetal"
        case .dxmt: "dxmt"
        }
    }

    /// Whether games can be launched (a wine binary is set).
    public var isWineConfigured: Bool { wineBinaryPath != nil }

    /// The lib dir overlaid for a given backend — the single place that maps a `GraphicsBackend` to its
    /// configured runtime modules, so `makePlan` and the linker never hard-code one backend's path.
    public func libDir(for backend: GraphicsBackend) -> URL? {
        switch backend {
        case .gptk: gptkLibDirPath
        case .dxmt: dxmtLibDirPath
        }
    }

    /// Whether the installed DXMT runtime ships 32-bit (i386) modules — a 32-bit game can ONLY run on DXMT if
    /// so (GPTK is 64-bit-only). `dxmtLibDirPath` points at the `x86_64-windows` tree, so this checks its
    /// `i386-windows` sibling for `winemetal.dll` (the load-bearing DXMT builtin). False when DXMT is unset.
    public var dxmtSupports32Bit: Bool {
        guard let lib = dxmtLibDirPath else { return false }
        let i386 = lib.deletingLastPathComponent()
            .appendingPathComponent("i386-windows/winemetal.dll")
        return FileManager.default.fileExists(atPath: i386.path)
    }
}
