import Foundation

/// Forza Horizon 6 under D3DMetal: Highball's D3DMetal shim ("tsshim", Gauthier Piarrette, GPL-3.0), as MetalHorizon X
/// (alexandreunitypro/MetalHorizon-FH6-Mac-Launcher, GPL-3.0) ships it for the game — a `d3d12.dll` in front of
/// D3DMetal's that, after `D3D12CreateDevice`, patches the device, queue and command-list vtables
/// (`Proxy/fh6-fix`, measured by them on D3DMetal 4.0b2/b3):
/// - `CheckFeatureSupport(SHADER_MODEL)` with a model D3DMetal doesn't know returns `E_INVALIDARG`; the game took that
///   as "no usable shader model" and stopped with "graphics card not supported" (FH205/FH206). Asked again lower.
/// - `ResolveSubresource` from a multisampled depth texture hits a Metal assertion that froze character select: dropped.
/// - `D3D12_APPEND_ALIGNED_ELEMENT` input-layout offsets come out wrong (liveries, reflections, trees' wind): written out.
/// - Pixel shaders reading `SV_ShadingRate` get a pipeline Metal refuses (148 pipelines missing in one drive): read as 0.
/// - A blend description in a pipeline without render targets forced a failing dual-source compile: switched off there.
/// - Timestamp queries answered from the CPU clock — only when D3DMetal's own don't work (GPTK 4 beta 4's do, measured
///   2026-12-19; Silo's change to the shim, `SILO_TSSHIM_TIMESTAMPS`).
/// - Reserved BC textures of a single 4x4 block with more than one level come out wrong on Metal (black, glossy building
///   walls; highball-engine PR #35): made ordinary committed textures (Silo's `smallbc.c`, `SILO_TSSHIM_SMALL_BC`).
/// For crash hunting, `SILO_TSSHIM_EXCEPTIONS=1` makes the proxy write every exception the game meets (once per place)
/// to `C:\highball\logs\exceptions-<pid>.log` in the bottle (Silo's `excwatch.c`); off by default.
/// Each one has its own off-switch (`HB_TSSHIM_*`, through the game's extra environment); `HB_D3D12_TSSHIM=0` turns the
/// whole shim into a plain pass-through.
///
/// Same arrangement as `UnchartedFix`: the proxy goes in the bottle's system32 (the slot `SiloD3D12Proxy` shares
/// between Silo's d3d12 proxies), never in the game's folder; only this game's launch adds `d3d12=n,b` and
/// `SILO_REAL_D3D12` (`LaunchOrchestrator.makePlan`), so every other launch in the bottle keeps Wine's builtin.
/// `sync` runs before every launch of the game: on with GPTK it puts the proxy in place (or refreshes it after a Silo
/// update); off, or under DXMT, it takes it away.
public struct ForzaHorizon6Fix: Sendable {
    /// Forza Horizon 6 on Steam.
    public static let appID = 2_483_190
    static let executableNames: Set<String> = ["forzahorizon6.exe"]
    static let proxyName = "d3d12.dll"
    /// How Silo recognises its own proxy (`d3d12.c`'s `silo_marker`). Keep in sync.
    static let marker = Data("Silo Forza Horizon 6 fix d3d12 proxy".utf8)

    /// Wine patch 0053 (MetalHorizon's Blackwell Pacer + Trap Boost, in ntdll): a thread that keeps Rosetta's
    /// translator stops short (duty tuned from the stops it sees) and Rosetta's exception server raised. Both act
    /// only in `forzahorizon6.exe` under Rosetta. Set by `LaunchOrchestrator.makePlan` with the fix on.
    public static let rosettaEnvironment: [String: String] = ["BW_PACER": "auto", "BW_TRAP_BOOST": "1"]

    /// The processor count Wine reports to the game under Rosetta, on a Mac with more cores than this
    /// (`WINENCPU`, read by CrossOver's ntdll). MetalHorizon X and MacGameFix both pair it with the pacer for this
    /// game: fewer of the game's worker threads compete with the pacer for Rosetta's translator. Measured here
    /// 2027-01-01 (M3 Pro, 12 cores, auto pacer): the crash on loading that came after 2 and 7 min came after 31.
    static let rosettaProcessorCount = 8

    /// What `LaunchOrchestrator.makePlan` adds for this game with the fix on: the pacer's variables, plus
    /// `WINENCPU` only under Rosetta on a Mac with more cores than `rosettaProcessorCount` (never raising the count).
    public static func environment(host: HostCPU) -> [String: String] {
        var environment = rosettaEnvironment
        if host.rosetta, host.cores > rosettaProcessorCount {
            environment["WINENCPU"] = String(rosettaProcessorCount)
        }
        return environment
    }

    /// Silo's proxy, built by `Scripts/build-fh6-fix.sh` into the resources.
    public static func bundledProxy() -> Data? {
        Bundle.module.url(forResource: "silo-fh6-fix-d3d12", withExtension: "dll")
            .flatMap { try? Data(contentsOf: $0) }
    }

    private let proxy: Data?

    public init(proxy: Data? = ForzaHorizon6Fix.bundledProxy()) {
        self.proxy = proxy
    }

    public enum Outcome: Sendable, Equatable {
        /// Not the game's exe: nothing done.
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
            case .installed: "Forza Horizon 6 fix: installed in the bottle (system32)"
            case .upToDate: "Forza Horizon 6 fix: in place"
            case .removed: "Forza Horizon 6 fix: removed, the bottle has Wine's own d3d12.dll"
            case .failed(let reason): "Forza Horizon 6 fix: NOT applied (\(reason))"
            }
        }
    }

    static func isThisGame(_ gameExe: URL) -> Bool {
        executableNames.contains(gameExe.lastPathComponent.lowercased())
    }

    /// Bring the bottle (`prefix`'s system32) in line with `enabled`. Never throws, and never touches a foreign
    /// `d3d12.dll`; one in the game's folder would win over system32, so the fix then reports it isn't applied.
    public func sync(gameExe: URL, prefix: URL, enabled: Bool) -> Outcome {
        guard Self.isThisGame(gameExe) else { return .notThisGame }
        guard enabled else {
            do {
                return try SiloD3D12Proxy.remove(marker: Self.marker, prefix: prefix) ? .removed : .nothingToRemove
            } catch {
                return .failed(String(describing: error))
            }
        }
        let inFolder = gameExe.deletingLastPathComponent().appendingPathComponent(Self.proxyName)
        if FileManager.default.fileExists(atPath: inFolder.path) {
            return .failed("the game folder has its own \(Self.proxyName), which Wine would load instead")
        }
        guard let proxy else { return .failed("proxy missing from Silo's resources") }
        do {
            return try SiloD3D12Proxy.install(proxy, prefix: prefix) ? .installed : .upToDate
        } catch {
            return .failed(String(describing: error))
        }
    }
}
