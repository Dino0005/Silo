import Foundation
import Testing
@testable import SiloKit

/// The Forza Horizon 6 fix (`ForzaHorizon6Fix`): Highball's D3DMetal shim (via MetalHorizon X) as a d3d12.dll in the
/// bottle's system32, sharing the slot with Silo's other d3d12 proxies (`SiloD3D12Proxy`).
@Suite("Forza Horizon 6 fix")
struct ForzaHorizon6FixTests {
    let proxy = Data("MZ".utf8) + ForzaHorizon6Fix.marker + Data(" v1".utf8)

    /// A game folder with the exe, and a bottle whose system32 holds Wine's own d3d12.dll, as wineboot leaves it.
    private func setUp(_ tmp: TempDir, exe: String = "forzahorizon6.exe") throws -> (exe: URL, prefix: URL) {
        let game = try tmp.makeDir("game")
        let url = game.appendingPathComponent(exe)
        try Data("MZ game".utf8).write(to: url)
        let prefix = tmp.url.appendingPathComponent("bottle")
        let system32 = try tmp.makeDir("bottle/drive_c/windows/system32")
        try WinePlaceholderDLL.bytes.write(to: system32.appendingPathComponent("d3d12.dll"))
        return (url, prefix)
    }

    private func inBottle(_ prefix: URL) -> URL {
        prefix.appendingPathComponent("drive_c/windows/system32").appendingPathComponent(ForzaHorizon6Fix.proxyName)
    }

    @Test("On: the proxy goes into the bottle's system32, then is reported in place; off takes it out")
    func installAndRemove() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        let fix = ForzaHorizon6Fix(proxy: proxy)
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: true) == .installed)
        #expect(try Data(contentsOf: inBottle(prefix)) == proxy)
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: true) == .upToDate)
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: false) == .removed)
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: inBottle(prefix))))
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: false) == .nothingToRemove)
    }

    @Test("Only forzahorizon6.exe, in any case; other games are left alone")
    func whichGame() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        #expect(ForzaHorizon6Fix.isThisGame(tmp.url.appendingPathComponent("ForzaHorizon6.exe")))
        let (other, prefix) = try setUp(tmp, exe: "ForzaHorizon5.exe")
        #expect(ForzaHorizon6Fix(proxy: proxy).sync(gameExe: other, prefix: prefix, enabled: true) == .notThisGame)
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: inBottle(prefix))))
    }

    @Test("Another Silo proxy in the slot (Uncharted's) is replaced without a backup, and only ours is taken out")
    func sharedSlot() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        let uncharted = Data("MZ".utf8) + UnchartedFix.marker + Data(" v1".utf8)
        try uncharted.write(to: inBottle(prefix))
        let fix = ForzaHorizon6Fix(proxy: proxy)
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: true) == .installed)
        let backup = prefix.appendingPathComponent("drive_c/windows/system32/\(SiloD3D12Proxy.backupName)")
        #expect(!FileManager.default.fileExists(atPath: backup.path))
        // Uncharted's own "off" leaves Forza's proxy alone.
        #expect(try !SiloD3D12Proxy.remove(marker: UnchartedFix.marker, prefix: prefix))
        #expect(try Data(contentsOf: inBottle(prefix)) == proxy)
    }

    @Test("A foreign d3d12.dll in the game folder would win over system32: the fix reports it isn't applied")
    func foreignInFolder() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        try Data("MZ someone else's d3d12".utf8)
            .write(to: exe.deletingLastPathComponent().appendingPathComponent("d3d12.dll"))
        let on = ForzaHorizon6Fix(proxy: proxy).sync(gameExe: exe, prefix: prefix, enabled: true)
        #expect(!on.isActive)
        if case .failed = on {} else { Issue.record("expected .failed, got \(on)") }
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: inBottle(prefix))))
    }

    @Test("Without the proxy in Silo's resources it fails, and the bottle stays as it is")
    func missingProxy() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        #expect(!ForzaHorizon6Fix(proxy: nil).sync(gameExe: exe, prefix: prefix, enabled: true).isActive)
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: inBottle(prefix))))
    }

    @Test("The bundled proxy carries the marker Silo looks for, and counts as Silo's in the shared slot")
    func bundledProxy() throws {
        let data = try #require(ForzaHorizon6Fix.bundledProxy())
        #expect(data.range(of: ForzaHorizon6Fix.marker) != nil)
        #expect(SiloD3D12Proxy.isSilos(data))
    }

    @Test("On by default, also for a config written before the option existed; round-trips; the Steam page sets it")
    func flag() throws {
        #expect(EnvFlags().forzaHorizon6Fix)
        let legacy = try JSONDecoder().decode(EnvFlags.self, from: Data(#"{"metalHUD":true}"#.utf8))
        #expect(legacy.forzaHorizon6Fix)
        var off = EnvFlags()
        off.forzaHorizon6Fix = false
        #expect(try !JSONDecoder().decode(EnvFlags.self, from: JSONEncoder().encode(off)).forzaHorizon6Fix)
        #expect(off.environment(graphics: .gptk) == EnvFlags().environment(graphics: .gptk))

        var config = GameConfig(appID: ForzaHorizon6Fix.appID)
        #expect(SteamGameSettings.value(.forzaHorizon6Fix, of: config) == "1")
        #expect(SteamGameSettings.set(.forzaHorizon6Fix, to: "0", in: &config))
        #expect(!config.envFlags.forzaHorizon6Fix)
    }

    // MARK: - What a launch emits

    private func plan(active: Bool, graphics: GraphicsBackend) throws -> LaunchPlan {
        var b = BackendConfig()
        b.wineBinaryPath = URL(fileURLWithPath: "/w/bin/wine64")
        b.gptkLibDirPath = URL(fileURLWithPath: "/g/lib/wine/x86_64-windows")
        b.dxmtLibDirPath = URL(fileURLWithPath: "/d/x86_64-windows")
        return try LaunchOrchestrator.makePlan(
            config: GameConfig(appID: ForzaHorizon6Fix.appID), backend: b, graphics: graphics,
            gameExe: URL(fileURLWithPath: "/lib/game/forzahorizon6.exe"), prefix: URL(fileURLWithPath: "/p/2483190"),
            logURL: URL(fileURLWithPath: "/p/2483190.log"), forzaHorizon6Fix: active)
    }

    @Test("GPTK with the proxy in place: d3d12=n,b pointed at the renamed copy; otherwise nothing")
    func planEmits() throws {
        let on = try plan(active: true, graphics: .gptk).environment
        #expect(on["WINEDLLOVERRIDES"] == GraphicsBackend.gptk.dllOverrides + ";d3d12=n,b")
        #expect(on["SILO_REAL_D3D12"] == #"Z:\w\lib\wine\x86_64-windows\d3dm_d3d12.dll"#)
        let off = try plan(active: false, graphics: .gptk).environment
        #expect(off["WINEDLLOVERRIDES"] == GraphicsBackend.gptk.dllOverrides)
        #expect(off["SILO_REAL_D3D12"] == nil)
        let dxmt = try plan(active: true, graphics: .dxmt).environment
        #expect(dxmt["SILO_REAL_D3D12"] == nil)
    }

    @Test("The Rosetta pacer (Wine 0053) is asked for on both backends with the fix on; never for another game or with it off")
    func rosettaPacer() throws {
        for graphics in [GraphicsBackend.gptk, .dxmt] {
            let env = try plan(active: false, graphics: graphics).environment
            #expect(env["BW_PACER"] == "auto")
            #expect(env["BW_TRAP_BOOST"] == "1")
        }
        var b = BackendConfig()
        b.wineBinaryPath = URL(fileURLWithPath: "/w/bin/wine64")
        var off = GameConfig(appID: ForzaHorizon6Fix.appID)
        off.envFlags.forzaHorizon6Fix = false
        let offEnv = try LaunchOrchestrator.makePlan(
            config: off, backend: b, gameExe: URL(fileURLWithPath: "/lib/game/forzahorizon6.exe"),
            prefix: URL(fileURLWithPath: "/p"), logURL: URL(fileURLWithPath: "/p.log")).environment
        #expect(offEnv["BW_PACER"] == nil)
        let other = try LaunchOrchestrator.makePlan(
            config: GameConfig(appID: 1), backend: b, gameExe: URL(fileURLWithPath: "/lib/game/other.exe"),
            prefix: URL(fileURLWithPath: "/p"), logURL: URL(fileURLWithPath: "/p.log")).environment
        #expect(other["BW_PACER"] == nil && other["BW_TRAP_BOOST"] == nil)
        var mine = GameConfig(appID: ForzaHorizon6Fix.appID)
        mine.envFlags.extra["BW_PACER"] = "30"
        let user = try LaunchOrchestrator.makePlan(
            config: mine, backend: b, gameExe: URL(fileURLWithPath: "/lib/game/forzahorizon6.exe"),
            prefix: URL(fileURLWithPath: "/p"), logURL: URL(fileURLWithPath: "/p.log")).environment
        #expect(user["BW_PACER"] == "30")
    }

    @Test("WINENCPU=8 only under Rosetta on a Mac with more than 8 cores; the game's own value wins")
    func rosettaProcessorCount() throws {
        var b = BackendConfig()
        b.wineBinaryPath = URL(fileURLWithPath: "/w/bin/wine64")
        func env(_ host: HostCPU, _ config: GameConfig = GameConfig(appID: ForzaHorizon6Fix.appID),
                 exe: String = "forzahorizon6.exe") throws -> [String: String] {
            try LaunchOrchestrator.makePlan(
                config: config, backend: b, gameExe: URL(fileURLWithPath: "/lib/game/\(exe)"),
                prefix: URL(fileURLWithPath: "/p"), logURL: URL(fileURLWithPath: "/p.log"), host: host).environment
        }
        #expect(try env(HostCPU(rosetta: true, cores: 12))["WINENCPU"] == "8")
        #expect(try env(HostCPU(rosetta: true, cores: 8))["WINENCPU"] == nil)
        #expect(try env(HostCPU(rosetta: false, cores: 16))["WINENCPU"] == nil)
        #expect(HostCPU.forLaunch(arm64Wine: true).rosetta == false)
        #expect(try env(HostCPU(rosetta: true, cores: 12))["BW_PACER"] == "auto")
        #expect(try env(HostCPU(rosetta: true, cores: 12), GameConfig(appID: 1), exe: "other.exe")["WINENCPU"] == nil)
        var off = GameConfig(appID: ForzaHorizon6Fix.appID)
        off.envFlags.forzaHorizon6Fix = false
        #expect(try env(HostCPU(rosetta: true, cores: 12), off)["WINENCPU"] == nil)
        var mine = GameConfig(appID: ForzaHorizon6Fix.appID)
        mine.envFlags.extra["WINENCPU"] = "6"
        #expect(try env(HostCPU(rosetta: true, cores: 12), mine)["WINENCPU"] == "6")
    }
}
