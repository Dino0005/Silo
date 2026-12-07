import Foundation
import Testing
@testable import SiloKit

/// The Uncharted fix (`UnchartedFix`): Silo's d3d12.dll proxy for UNCHARTED: Legacy of Thieves Collection, in the
/// bottle's system32 (the game folder until 2026-12-07), which makes the game's extra resource Releases harmless (no
/// crash at the menu quit). Verified on device 2026-11-22.
@Suite("Uncharted fix")
struct UnchartedFixTests {
    let proxy = Data("MZ".utf8) + UnchartedFix.marker + Data(" v1".utf8)

    /// A game folder with the exe, and a bottle whose system32 holds Wine's own d3d12.dll, as wineboot leaves it.
    private func setUp(_ tmp: TempDir, exe: String = "u4.exe") throws -> (exe: URL, prefix: URL) {
        let game = try tmp.makeDir("game")
        let url = game.appendingPathComponent(exe)
        try Data("MZ game".utf8).write(to: url)
        let prefix = tmp.url.appendingPathComponent("bottle")
        let system32 = try tmp.makeDir("bottle/drive_c/windows/system32")
        try WinePlaceholderDLL.bytes.write(to: system32.appendingPathComponent("d3d12.dll"))
        return (url, prefix)
    }

    private func inBottle(_ prefix: URL) -> URL {
        prefix.appendingPathComponent("drive_c/windows/system32").appendingPathComponent(UnchartedFix.proxyName)
    }

    private func inFolder(_ exe: URL) -> URL {
        exe.deletingLastPathComponent().appendingPathComponent(UnchartedFix.proxyName)
    }

    // MARK: - Where the proxy goes

    @Test("On: the proxy goes into the bottle's system32, never the game folder, then is reported in place")
    func install() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        let fix = UnchartedFix(proxy: proxy)
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: true) == .installed)
        #expect(try Data(contentsOf: inBottle(prefix)) == proxy)
        #expect(!FileManager.default.fileExists(atPath: inFolder(exe).path))
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: true) == .upToDate)
        #expect(UnchartedFix.Outcome.installed.isActive && UnchartedFix.Outcome.upToDate.isActive)
    }

    @Test("An older Silo's copy in the game folder is taken out, on or off")
    func movedOutOfTheGameFolder() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        try proxy.write(to: inFolder(exe))
        #expect(UnchartedFix(proxy: proxy).sync(gameExe: exe, prefix: prefix, enabled: true) == .installed)
        #expect(!FileManager.default.fileExists(atPath: inFolder(exe).path))
        #expect(try Data(contentsOf: inBottle(prefix)) == proxy)

        let tmp2 = try TempDir(); defer { tmp2.cleanup() }
        let (exe2, prefix2) = try setUp(tmp2)
        try proxy.write(to: inFolder(exe2))
        #expect(UnchartedFix(proxy: proxy).sync(gameExe: exe2, prefix: prefix2, enabled: false) == .removed)
        #expect(!FileManager.default.fileExists(atPath: inFolder(exe2).path))
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: inBottle(prefix2))))
    }

    @Test("Every exe of the collection counts, in any case; other games are left alone")
    func whichGame() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        for name in ["u4.exe", "U4-L.EXE", "tll.exe", "tll-l.exe"] {
            #expect(UnchartedFix.isThisGame(tmp.url.appendingPathComponent(name)), "\(name)")
        }
        let (other, prefix) = try setUp(tmp, exe: "GoW.exe")
        #expect(UnchartedFix(proxy: proxy).sync(gameExe: other, prefix: prefix, enabled: true) == .notThisGame)
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: inBottle(prefix))))
    }

    @Test("The game app also owns The Lost Legacy and the -l builds that are on disk; u4.exe stays first")
    func windowOwners() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (u4, _) = try setUp(tmp)
        let dir = u4.deletingLastPathComponent()
        for name in ["tll.exe", "u4-l.exe"] { try Data("MZ".utf8).write(to: dir.appendingPathComponent(name)) }
        let owners = UnchartedFix.windowOwners([u4], installDir: dir)
        #expect(owners.map(\.lastPathComponent) == ["u4.exe", "tll.exe", "u4-l.exe"])
        let gow = dir.appendingPathComponent("GoW.exe")
        #expect(UnchartedFix.windowOwners([gow], installDir: dir) == [gow])
    }

    @Test("A newer proxy from a Silo update replaces the old one")
    func refresh() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        _ = UnchartedFix(proxy: proxy).sync(gameExe: exe, prefix: prefix, enabled: true)
        let newer = Data("MZ".utf8) + UnchartedFix.marker + Data(" v2".utf8)
        #expect(UnchartedFix(proxy: newer).sync(gameExe: exe, prefix: prefix, enabled: true) == .installed)
        #expect(try Data(contentsOf: inBottle(prefix)) == newer)
    }

    @Test("Off: the proxy goes and Wine's own file comes back; nothing to do when it isn't there")
    func remove() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        let fix = UnchartedFix(proxy: proxy)
        _ = fix.sync(gameExe: exe, prefix: prefix, enabled: true)
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: false) == .removed)
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: inBottle(prefix))))
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: false) == .nothingToRemove)
        #expect(!UnchartedFix.Outcome.removed.isActive)
    }

    @Test("A foreign d3d12.dll in system32 is kept aside while the proxy is there, and put back")
    func foreignInBottle() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        let foreign = Data("MZ someone else's d3d12".utf8)
        try foreign.write(to: inBottle(prefix))
        let fix = UnchartedFix(proxy: proxy)
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: true) == .installed)
        #expect(try Data(contentsOf: inBottle(prefix)) == proxy)
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: false) == .removed)
        #expect(try Data(contentsOf: inBottle(prefix)) == foreign)
    }

    @Test("A foreign d3d12.dll in the game folder would win over system32: never touched, and the fix reports it")
    func foreignInFolder() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        let foreign = Data("MZ someone else's d3d12".utf8)
        try foreign.write(to: inFolder(exe))
        let fix = UnchartedFix(proxy: proxy)
        let on = fix.sync(gameExe: exe, prefix: prefix, enabled: true)
        #expect(!on.isActive)
        if case .failed = on {} else { Issue.record("expected .failed, got \(on)") }
        #expect(fix.sync(gameExe: exe, prefix: prefix, enabled: false) == .nothingToRemove)
        #expect(try Data(contentsOf: inFolder(exe)) == foreign)
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: inBottle(prefix))))
    }

    @Test("Without the proxy in Silo's resources it fails, and the bottle stays as it is")
    func missingProxy() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (exe, prefix) = try setUp(tmp)
        let outcome = UnchartedFix(proxy: nil).sync(gameExe: exe, prefix: prefix, enabled: true)
        #expect(!outcome.isActive)
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: inBottle(prefix))))
    }

    @Test("The bundled proxy carries the marker Silo looks for")
    func bundledProxy() throws {
        let data = try #require(UnchartedFix.bundledProxy())
        #expect(UnchartedFix.isProxy(data))
    }

    // MARK: - The setting

    @Test("On by default, also for a config written before the option existed; round-trips")
    func flag() throws {
        #expect(EnvFlags().unchartedFix)
        let legacy = try JSONDecoder().decode(EnvFlags.self, from: Data(#"{"metalHUD":true}"#.utf8))
        #expect(legacy.unchartedFix)
        var off = EnvFlags()
        off.unchartedFix = false
        let back = try JSONDecoder().decode(EnvFlags.self, from: JSONEncoder().encode(off))
        #expect(!back.unchartedFix)
        // It emits nothing itself — makePlan applies it, only when the proxy is in place.
        #expect(off.environment(graphics: .gptk) == EnvFlags().environment(graphics: .gptk))
    }

    @Test("Steam's Compatibility page reads and sets it like the other switches")
    func steamPage() {
        var config = GameConfig(appID: UnchartedFix.appID)
        #expect(SteamGameSettings.value(.unchartedFix, of: config) == "1")
        #expect(SteamGameSettings.set(.unchartedFix, to: "0", in: &config))
        #expect(!config.envFlags.unchartedFix)
        #expect(!SteamGameSettings.set(.unchartedFix, to: "maybe", in: &config))
    }

    // MARK: - The renamed copy in the runtime

    @Test("The runtime keeps d3dm_d3d12.dll identical to D3DMetal's d3d12.dll, beside d3dm_d3d11.dll")
    func realModuleCopy() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let winDir = try tmp.makeDir("wine/lib/wine/x86_64-windows")
        try Data("MZ d3d12 v1".utf8).write(to: winDir.appendingPathComponent("d3d12.dll"))
        try GraphicsLinker().syncDepthFixRealModule(in: winDir)
        let copy = winDir.appendingPathComponent(UnchartedFix.realModuleName)
        #expect(try Data(contentsOf: copy) == Data("MZ d3d12 v1".utf8))
        try Data("MZ d3d12 v2".utf8).write(to: winDir.appendingPathComponent("d3d12.dll"))
        try GraphicsLinker().syncDepthFixRealModule(in: winDir)
        #expect(try Data(contentsOf: copy) == Data("MZ d3d12 v2".utf8))
        // No d3d11.dll there: its copy isn't invented.
        #expect(!FileManager.default.fileExists(
            atPath: winDir.appendingPathComponent(GraphicsLinker.depthFixRealModuleName).path))
    }

    // MARK: - What a launch emits

    private func backend() -> BackendConfig {
        var b = BackendConfig()
        b.wineBinaryPath = URL(fileURLWithPath: "/w/bin/wine64")
        b.gptkLibDirPath = URL(fileURLWithPath: "/g/lib/wine/x86_64-windows")
        b.dxmtLibDirPath = URL(fileURLWithPath: "/d/x86_64-windows")
        return b
    }

    private func plan(active: Bool, graphics: GraphicsBackend, extra: [String: String] = [:],
                      depthFix: Bool = false) throws -> LaunchPlan {
        var cfg = GameConfig(appID: UnchartedFix.appID)
        cfg.envFlags.extra = extra
        cfg.envFlags.depthFix = depthFix
        return try LaunchOrchestrator.makePlan(
            config: cfg, backend: backend(), graphics: graphics,
            gameExe: URL(fileURLWithPath: "/lib/game/u4.exe"), prefix: URL(fileURLWithPath: "/p/1659420"),
            logURL: URL(fileURLWithPath: "/p/1659420.log"), unchartedFix: active)
    }

    @Test("GPTK with the proxy in place: d3d12=n,b after the backend's set, pointed at the renamed copy")
    func planActive() throws {
        let env = try plan(active: true, graphics: .gptk).environment
        #expect(env["WINEDLLOVERRIDES"] == GraphicsBackend.gptk.dllOverrides + ";d3d12=n,b")
        #expect(env["SILO_REAL_D3D12"] == #"Z:\w\lib\wine\x86_64-windows\d3dm_d3d12.dll"#)
    }

    @Test("A hand-written extra override still comes last; the depth fix (God of War's) stays out even if on")
    func planWithOthers() throws {
        let env = try plan(active: true, graphics: .gptk, extra: ["WINEDLLOVERRIDES": "foo=d"], depthFix: true)
            .environment
        #expect(env["WINEDLLOVERRIDES"] == GraphicsBackend.gptk.dllOverrides + ";d3d12=n,b;foo=d")
        #expect(env["SILO_REAL_D3D11"] == nil)
    }

    @Test("Not in place, or under DXMT: the launch is exactly as without the fix")
    func planInactive() throws {
        let gptk = try plan(active: false, graphics: .gptk).environment
        #expect(gptk["WINEDLLOVERRIDES"] == GraphicsBackend.gptk.dllOverrides)
        #expect(gptk["SILO_REAL_D3D12"] == nil)
        let dxmt = try plan(active: true, graphics: .dxmt).environment
        #expect(dxmt["SILO_REAL_D3D12"] == nil)
        #expect(!(dxmt["WINEDLLOVERRIDES"] ?? "").contains("d3d12=n,b"))
    }
}
