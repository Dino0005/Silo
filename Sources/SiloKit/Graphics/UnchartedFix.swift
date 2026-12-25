import Foundation

/// UNCHARTED: Legacy of Thieves Collection crashed every time it was quit from its own menu: it releases some of its
/// D3D12 resources one time too many, and its cleanup loop then touches a texture that is already gone (measured
/// 2026-11-22 with Silo's d3d12-relog experiment: last Release from `u4.exe+0x18b25d5`, the crash 375 ms later in
/// the loop at `u4.exe+0x15fa756`; ~180 such extra Releases happen while playing too). D3DMetal's own reference
/// counting matches Windows (probed), so the extra Release is the game's.
///
/// The fix is Silo's own `d3d12.dll` proxy (`Proxy/uncharted-quit-fix`): it keeps each resource alive for two seconds
/// after the game's last Release and makes a Release in that window harmless. The launch adds `d3d12=n,b` and
/// `SILO_REAL_D3D12` for it (`LaunchOrchestrator.makePlan`), and the proxy reaches D3DMetal through the copy
/// `GraphicsLinker` keeps beside it in the runtime (`realModuleName`).
///
/// **Where it goes: the bottle's system32, not the game's folder** (since 2026-12-07; MacGameFix 2.0's "nothing in the
/// game's folder" idea), so a Steam file check or update never meets a file the game didn't ship. The game folder has no
/// `d3d12.dll`, so Wine's search finds the one in system32, and only a launch with `d3d12=n,b` loads it as native:
/// every other launch in the same bottle keeps Wine's builtin — GPTK games say `d3d12=b`, and with no override at all
/// (DXMT) Wine's default load order also takes the builtin first, since its d3d12 isn't marked prefer-native. The same
/// arrangement as the depth fix's d3d11 (`GraphicsLinker.syncDepthFixProxy`).
///
/// `sync` runs before every launch of the game (`LaunchOrchestrator.launchInBottle`): with the option on and GPTK it
/// puts the proxy in place (or refreshes it after a Silo update); off, or under DXMT, it takes it away and puts Wine's
/// own file back. A copy left in the game folder by an older Silo is removed first. It never touches a `d3d12.dll`
/// that isn't Silo's: a foreign one in system32 is kept aside and put back (`SiloD3D12Proxy`, the slot it shares with
/// Spider-Man 2's proxy); one in the game folder would win over system32, so the fix then reports it isn't applied. Verified on device 2026-11-22 (GPTK 4 beta 3, macOS Steam):
/// no crash at the menu quit.
public struct UnchartedFix: Sendable {
    public static let appID = 1_659_420
    /// The collection's executables: Uncharted 4 and The Lost Legacy, and the `-l` builds each hands over to on a
    /// Mac. All four live in the one game folder, and all four load the proxy from the bottle.
    static let executableNames: Set<String> = ["u4.exe", "u4-l.exe", "tll.exe", "tll-l.exe"]
    static let proxyName = "d3d12.dll"
    /// The name D3DMetal's `d3d12.dll` is also kept under in the runtime, for the proxy (it can't load a second
    /// module named `d3d12.dll`).
    public static let realModuleName = "d3dm_d3d12.dll"
    /// How Silo recognises its own proxy (`proxy.c`'s `silo_marker`). Keep in sync.
    static let marker = Data("Silo Uncharted fix d3d12 proxy".utf8)

    /// Silo's proxy, built by `Scripts/build-uncharted-fix.sh` into the resources.
    public static func bundledProxy() -> Data? {
        Bundle.module.url(forResource: "silo-uncharted-fix-d3d12", withExtension: "dll")
            .flatMap { try? Data(contentsOf: $0) }
    }

    private let proxy: Data?

    public init(proxy: Data? = UnchartedFix.bundledProxy()) {
        self.proxy = proxy
    }

    public enum Outcome: Sendable, Equatable {
        /// Not one of the collection's exes: nothing done.
        case notThisGame
        case installed
        case upToDate
        case removed
        case nothingToRemove
        /// Couldn't apply it; the game runs without the fix.
        case failed(String)

        /// Whether the proxy is in the bottle for this launch (the launch then loads it).
        public var isActive: Bool { self == .installed || self == .upToDate }

        /// One line for the launch log; nil when there's nothing worth saying.
        public var logLine: String? {
            switch self {
            case .notThisGame, .nothingToRemove: nil
            case .installed: "Uncharted fix: installed in the bottle (system32)"
            case .upToDate: "Uncharted fix: in place"
            case .removed: "Uncharted fix: removed, the bottle has Wine's own d3d12.dll"
            case .failed(let reason): "Uncharted fix: NOT applied (\(reason))"
            }
        }
    }

    static func isThisGame(_ gameExe: URL) -> Bool {
        executableNames.contains(gameExe.lastPathComponent.lowercased())
    }

    /// The game app's window owners for the collection: `owners` plus every exe of the collection in its folder.
    /// Steam starts `u4.exe`, which hands over to The Lost Legacy (`tll.exe`) when that was the last one played, and
    /// either to its `-l` build on a Mac; one not listed ran as a plain `wine` — no name or icon, and Steam kept the
    /// front (measured 2026-12-06). `owners` stay first: the icon comes from the first. Other games: `owners` as is.
    static func windowOwners(_ owners: [URL], installDir: URL, fileManager: FileManager = .default) -> [URL] {
        guard owners.contains(where: isThisGame) else { return owners }
        let listed = Set(owners.map { $0.lastPathComponent.lowercased() })
        return owners + executableNames.sorted().filter { !listed.contains($0) }
            .map { installDir.appendingPathComponent($0) }
            .filter { fileManager.fileExists(atPath: $0.path) }
    }

    static func isProxy(_ data: Data) -> Bool { data.range(of: marker) != nil }

    /// Bring the bottle (`prefix`'s system32) in line with `enabled`, after clearing an older Silo's copy out of the
    /// game folder. Never throws, and never touches a foreign `d3d12.dll`.
    public func sync(gameExe: URL, prefix: URL, enabled: Bool) -> Outcome {
        guard Self.isThisGame(gameExe) else { return .notThisGame }
        let fm = FileManager.default

        // The game folder: an older Silo put the proxy here. Gone either way; a foreign file would beat system32.
        let inFolder = gameExe.deletingLastPathComponent().appendingPathComponent(Self.proxyName)
        var movedOut = false
        if let data = fm.contents(atPath: inFolder.path) {
            guard Self.isProxy(data) else {
                return enabled ? .failed("the game folder has a \(Self.proxyName) that isn't Silo's") : .nothingToRemove
            }
            do { try fm.removeItem(at: inFolder) } catch {
                return .failed("couldn't take the old copy out of the game folder: \(error)")
            }
            movedOut = true
        }

        guard enabled else {
            do {
                let removed = try SiloD3D12Proxy.remove(marker: Self.marker, prefix: prefix)
                return removed || movedOut ? .removed : .nothingToRemove
            } catch {
                return .failed(String(describing: error))
            }
        }
        guard let proxy else { return .failed("proxy missing from Silo's resources") }
        do {
            let installed = try SiloD3D12Proxy.install(proxy, prefix: prefix)
            return installed || movedOut ? .installed : .upToDate
        } catch {
            return .failed(String(describing: error))
        }
    }
}

extension UnchartedFix {
    /// D3DMetal's d3d12 in an imported ARM64 Wine — CrossOver's own, which `CX_GRAPHICS_BACKEND=d3dmetal` loads for
    /// `d3d12` — relative to the runtime (or a game's copy of it, whose `lib/apple_gptk` links to the runtime's).
    static let arm64D3DMetalD3D12 = "lib/apple_gptk/wine/aarch64-windows/d3d12.dll"

    /// For a launch on an imported ARM64 Wine: D3DMetal's d3d12 copied into the game's copy of the Wine as
    /// `realModuleName`, beside the Wine's own Windows modules — the proxy loads it by full path (`SILO_REAL_D3D12`),
    /// and under its own name it would collide with the proxy, itself `d3d12.dll` (the Intel runtimes keep the same
    /// renamed copy, `GraphicsLinker`). Copied again only when it differs. - Returns: the copy.
    static func stageARM64RealModule(gameDirectory dir: URL, fileManager fm: FileManager = .default) throws -> URL {
        let source = dir.appendingPathComponent(arm64D3DMetalD3D12).resolvingSymlinksInPath()
        let target = dir.appendingPathComponent("lib/wine/aarch64-windows", isDirectory: true)
            .appendingPathComponent(realModuleName)
        try NativeSteamBottle.copyIfDifferent(source, to: target, fileManager: fm)
        return target
    }
}

extension EnvFlags {
    /// Appends `entry` to the game's own `WINEDLLOVERRIDES` (`extra`), which the launch places after the backend's set.
    mutating func appendDLLOverride(_ entry: String) {
        let existing = extra["WINEDLLOVERRIDES"] ?? ""
        extra["WINEDLLOVERRIDES"] = existing.isEmpty ? entry : existing + ";" + entry
    }
}
