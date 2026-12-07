import Foundation
import Testing
@testable import SiloKit

/// The Spider-Man 2 fix (`SpiderMan2Fix`): Silo's d3d12.dll proxy for macprotips' T-pose fix, in the bottle's system32,
/// with its shaders in Silo's own folder — nothing in the game's folder (an `amd_ags_x64.dll` carrier there until
/// 2026-12-07). Verified on device 2026-11-22 (M3 Pro, GPTK, Metal 3), as the carrier.
@Suite("Spider-Man 2 fix")
struct SpiderMan2FixTests {
    /// Counts shader builds; an actor so the `@Sendable` builder closure can bump it.
    actor Builds {
        var count = 0
        func bump() { count += 1 }
    }

    /// A minimal PE: "MZ", e_lfanew = 0x80, "PE\0\0", TimeDateStamp, SizeOfImage.
    static func pe(stamp: UInt32, image: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 0x200)
        bytes[0] = 0x4d; bytes[1] = 0x5a
        func put(_ value: UInt32, at offset: Int) {
            for i in 0..<4 { bytes[offset + i] = UInt8((value >> (8 * UInt32(i))) & 0xff) }
        }
        put(0x80, at: 0x3c)
        put(0x0000_4550, at: 0x80)
        put(stamp, at: 0x80 + 8)
        put(image, at: 0x80 + 24 + 56)
        return Data(bytes)
    }

    let original = Data("MZ the game's own AGS".utf8)
    let proxy = Data("MZ".utf8) + SpiderMan2Fix.marker + Data(" v1".utf8)
    let legacyCarrier = Data("MZ".utf8) + SpiderMan2Fix.legacyCarrierMarker + Data(" v1".utf8)

    /// A game folder (the exe and the game's own DLL), a bottle as wineboot leaves it, and Silo's folder for the fix.
    struct Layout {
        let exe: URL
        let game: URL
        let prefix: URL
        let files: URL
        var slot: URL { prefix.appendingPathComponent("drive_c/windows/system32/d3d12.dll") }
    }

    private func layout(_ tmp: TempDir, stamp: UInt32 = 0x6a79_a155) throws -> Layout {
        let game = try tmp.makeDir("game")
        let exe = game.appendingPathComponent(SpiderMan2Fix.executableName)
        try Self.pe(stamp: stamp, image: 0x0d06_9000).write(to: exe)
        try original.write(to: game.appendingPathComponent(SpiderMan2Fix.agsName))
        let system32 = try tmp.makeDir("bottle/drive_c/windows/system32")
        try WinePlaceholderDLL.bytes.write(to: system32.appendingPathComponent("d3d12.dll"))
        return Layout(exe: exe, game: game, prefix: tmp.url.appendingPathComponent("bottle"),
                      files: tmp.url.appendingPathComponent("Silo/Fixes/SpiderMan2"))
    }

    private func fix(_ builds: Builds, _ l: Layout, fail: Bool = false) -> SpiderMan2Fix {
        SpiderMan2Fix(proxy: proxy, filesDir: l.files) { _ in
            await builds.bump()
            if fail { throw ShaderBuilder.Failure.shaderNotFound("CS_ModelSkinning") }
            var files: [String: Data] = [:]
            for shader in SpiderMan2Fix.shaders { files[shader.fileName] = Data("DXBC".utf8) }
            return files
        }
    }

    private func read(_ dir: URL, _ name: String) -> Data? {
        try? Data(contentsOf: dir.appendingPathComponent(name))
    }

    /// Silo's files in a folder: settings, log, shaders, the renamed AGS.
    private func siloFiles(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("silo-sm2-") || $0 == SpiderMan2Fix.realAGSName }
    }

    /// The game folder exactly as shipped: the exe and the game's own DLL.
    private func asShipped(_ l: Layout) -> Bool {
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: l.game.path)) ?? [])
        return names == [SpiderMan2Fix.executableName, SpiderMan2Fix.agsName] && read(l.game, SpiderMan2Fix.agsName) == original
    }

    // MARK: - Pure pieces

    @Test("the game build is the PE timestamp and SizeOfImage, as the proxy reads them")
    func gameBuild() {
        #expect(SpiderMan2Fix.gameBuild(peHeader: Self.pe(stamp: 0x6a79_a155, image: 0x0d06_9000)) == "6a79a155-0d069000")
        #expect(SpiderMan2Fix.gameBuild(peHeader: Data("not a PE".utf8)) == nil)
        #expect(SpiderMan2Fix.gameBuild(peHeader: Data("MZ".utf8) + Data(count: 0x40)) == nil)
    }

    @Test("the settings file names the build, the four shaders and the fog barrier, and reads back")
    func settings() {
        let text = SpiderMan2Fix.settings(build: "6a79a155-0d069000")
        #expect(SpiderMan2Fix.settingsBuild(text) == "6a79a155-0d069000")
        #expect(text.contains("shaders = 3d50acdb571dce22 14902794dd7134e4 9538ca33c087a84c 125a4957ab64d24d"))
        #expect(text.contains("fog_barrier = 1"))
        #expect(SpiderMan2Fix.shaders[0].fileName == "silo-sm2-pool-3d50acdb571dce22.dxil")
    }

    @Test("the bundled proxy is in the resources and carries its marker")
    func bundledProxy() throws {
        let data = try #require(SpiderMan2Fix.bundledProxy())
        #expect(SpiderMan2Fix.isProxy(data))
        #expect(SiloD3D12Proxy.isSilos(data))
        #expect(data.prefix(2) == Data("MZ".utf8))
    }

    @Test("a shader container is found in the exe by its hash")
    func findsContainer() {
        // DXBC header: magic, 16-byte digest, version 1.0, total size (32), part count.
        var container = Data("DXBC".utf8) + Data(count: 16)
        container += Data([1, 0, 0, 0, 32, 0, 0, 0, 0, 0, 0, 0])
        let exe = Data(repeating: 0x90, count: 100) + container + Data(repeating: 0xcc, count: 50)
        let hash = ShaderBuilder.hash(container)
        #expect(ShaderBuilder.container(hash, in: exe) == container)
        #expect(ShaderBuilder.container(hash &+ 1, in: exe) == nil)
    }

    @Test("the shader tools come from this repo's dxc-<commit> release")
    func toolsRelease() throws {
        let tmp = try TempDir()
        let tools = DXCTools(paths: AppPaths(supportDir: tmp.url), runner: FakeProcessRunner(),
                             repo: "Dino0005/Silo", commit: "6e0fab36dc9ac8c423e1b08fed3aeb0e739d9e54")
        #expect(tools.tag == "dxc-6e0fab36")
        #expect(tools.downloadURL.absoluteString
                == "https://github.com/Dino0005/Silo/releases/download/dxc-6e0fab36/dxc.tar.xz")
        #expect(tools.isInstalled == false)
    }

    // MARK: - The flag

    @Test("spiderMan2Fix defaults to on, also for a config saved before it existed, and round-trips off")
    func flagCodable() throws {
        #expect(EnvFlags().spiderMan2Fix == true)
        let legacy = try JSONDecoder().decode(EnvFlags.self, from: Data(#"{"metalHUD":true}"#.utf8))
        #expect(legacy.spiderMan2Fix == true)
        let off = try JSONDecoder().decode(EnvFlags.self, from: JSONEncoder().encode(EnvFlags(spiderMan2Fix: false)))
        #expect(off.spiderMan2Fix == false)
    }

    @Test("Steam's Compatibility page carries the switch, for Spider-Man 2 only")
    func steamPage() {
        var config = GameConfig(appID: SpiderMan2Fix.appID)
        #expect(SteamGameSettings.value(.spiderMan2Fix, of: config) == "1")
        #expect(SteamGameSettings.set(.spiderMan2Fix, to: "0", in: &config))
        #expect(config.envFlags.spiderMan2Fix == false)
        #expect(SteamCompatibilityPage.template.contains("appid === \(SpiderMan2Fix.appID)"))
    }

    // MARK: - Where things go

    @Test("another game's exe is left alone")
    func notThisGame() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let l = try layout(tmp)
        let builds = Builds()
        let outcome = await fix(builds, l).sync(gameExe: l.game.appendingPathComponent("TEKKEN 8.exe"), prefix: l.prefix,
                                                enabled: true)
        #expect(outcome == .notThisGame)
        #expect(await builds.count == 0)
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: l.slot)))
    }

    @Test("install: shaders + settings in Silo's folder, the proxy in system32, the game folder untouched; then up to date")
    func install() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let l = try layout(tmp)
        let builds = Builds()
        let outcome = await fix(builds, l).sync(gameExe: l.exe, prefix: l.prefix, enabled: true)
        #expect(outcome == .installed && outcome.isActive)
        #expect(try Data(contentsOf: l.slot) == proxy)
        for shader in SpiderMan2Fix.shaders { #expect(read(l.files, shader.fileName) != nil) }
        let settings = try #require(read(l.files, SpiderMan2Fix.settingsName))
        #expect(SpiderMan2Fix.settingsBuild(String(decoding: settings, as: UTF8.self)) == "6a79a155-0d069000")
        #expect(asShipped(l))

        #expect(await fix(builds, l).sync(gameExe: l.exe, prefix: l.prefix, enabled: true) == .upToDate)
        #expect(await builds.count == 1)   // nothing rebuilt
    }

    @Test("a game update rebuilds the shaders")
    func afterUpdate() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let l = try layout(tmp)
        let builds = Builds()
        _ = await fix(builds, l).sync(gameExe: l.exe, prefix: l.prefix, enabled: true)
        try Self.pe(stamp: 0x6b00_0000, image: 0x0d06_9000).write(to: l.exe)
        #expect(await fix(builds, l).sync(gameExe: l.exe, prefix: l.prefix, enabled: true) == .installed)
        #expect(await builds.count == 2)
        let settings = try #require(read(l.files, SpiderMan2Fix.settingsName))
        #expect(SpiderMan2Fix.settingsBuild(String(decoding: settings, as: UTF8.self)) == "6b000000-0d069000")
    }

    @Test("off: the proxy goes (Wine's file back) and Silo's files go; then nothing to remove")
    func remove() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let l = try layout(tmp)
        let builds = Builds()
        _ = await fix(builds, l).sync(gameExe: l.exe, prefix: l.prefix, enabled: true)
        try Data("log".utf8).write(to: l.files.appendingPathComponent(SpiderMan2Fix.logName))

        #expect(await fix(builds, l).sync(gameExe: l.exe, prefix: l.prefix, enabled: false) == .removed)
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: l.slot)))
        #expect(siloFiles(l.files).isEmpty)
        #expect(asShipped(l))
        #expect(await fix(builds, l).sync(gameExe: l.exe, prefix: l.prefix, enabled: false) == .nothingToRemove)
    }

    @Test("an older Silo's carrier in the game folder: the game's own DLL goes back, Silo's files leave the folder")
    func migratesTheGameFolder() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let l = try layout(tmp)
        try original.write(to: l.game.appendingPathComponent(SpiderMan2Fix.realAGSName))
        try legacyCarrier.write(to: l.game.appendingPathComponent(SpiderMan2Fix.agsName))
        try Data("old".utf8).write(to: l.game.appendingPathComponent(SpiderMan2Fix.settingsName))
        try Data("DXBC".utf8).write(to: l.game.appendingPathComponent(SpiderMan2Fix.shaders[0].fileName))

        #expect(await fix(Builds(), l).sync(gameExe: l.exe, prefix: l.prefix, enabled: true) == .installed)
        #expect(asShipped(l))
        #expect(try Data(contentsOf: l.slot) == proxy)
    }

    @Test("off, with Steam's restored DLL in front of an older carrier's stale copy: the copy goes, Steam's file stays")
    func migratesAfterSteamRestore() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let l = try layout(tmp)
        try Data("MZ stale".utf8).write(to: l.game.appendingPathComponent(SpiderMan2Fix.realAGSName))
        #expect(await fix(Builds(), l).sync(gameExe: l.exe, prefix: l.prefix, enabled: false) == .removed)
        #expect(asShipped(l))
    }

    @Test("an older carrier with the game's own DLL gone: nothing is installed, the fix says why")
    func legacyWithoutOriginal() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let l = try layout(tmp)
        try legacyCarrier.write(to: l.game.appendingPathComponent(SpiderMan2Fix.agsName))
        let outcome = await fix(Builds(), l).sync(gameExe: l.exe, prefix: l.prefix, enabled: true)
        #expect(outcome == .failed("the game's \(SpiderMan2Fix.agsName) is missing: verify the game's files in Steam"))
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: l.slot)))
    }

    @Test("a failed shader build: no proxy, no files, the game folder as shipped")
    func buildFails() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let l = try layout(tmp)
        let outcome = await fix(Builds(), l, fail: true).sync(gameExe: l.exe, prefix: l.prefix, enabled: true)
        guard case .failed(let reason) = outcome else {
            Issue.record("expected .failed, got \(outcome)")
            return
        }
        #expect(reason.contains("isn't supported yet"))
        #expect(WinePlaceholderDLL.isPlaceholder(try Data(contentsOf: l.slot)))
        #expect(siloFiles(l.files).isEmpty)
        #expect(asShipped(l))
    }

    @Test("one system32 slot for both fixes: Spider-Man 2's replaces UNCHARTED's, and turning it off leaves UNCHARTED's")
    func sharedSlot() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let l = try layout(tmp)
        let uncharted = Data("MZ".utf8) + UnchartedFix.marker + Data(" v1".utf8)
        try uncharted.write(to: l.slot)
        #expect(await fix(Builds(), l).sync(gameExe: l.exe, prefix: l.prefix, enabled: true) == .installed)
        #expect(try Data(contentsOf: l.slot) == proxy)
        #expect(!FileManager.default.fileExists(
            atPath: l.slot.deletingLastPathComponent().appendingPathComponent(SiloD3D12Proxy.backupName).path))

        try uncharted.write(to: l.slot)
        _ = await fix(Builds(), l).sync(gameExe: l.exe, prefix: l.prefix, enabled: false)
        #expect(try Data(contentsOf: l.slot) == uncharted)
    }

    // MARK: - What a launch emits

    private func plan(_ dir: URL?, graphics: GraphicsBackend) throws -> LaunchPlan {
        var b = BackendConfig()
        b.wineBinaryPath = URL(fileURLWithPath: "/w/bin/wine64")
        b.gptkLibDirPath = URL(fileURLWithPath: "/g/lib/wine/x86_64-windows")
        b.dxmtLibDirPath = URL(fileURLWithPath: "/d/x86_64-windows")
        return try LaunchOrchestrator.makePlan(
            config: GameConfig(appID: SpiderMan2Fix.appID), backend: b, graphics: graphics,
            gameExe: URL(fileURLWithPath: "/lib/game/Spider-Man2.exe"), prefix: URL(fileURLWithPath: "/p/2651280"),
            logURL: URL(fileURLWithPath: "/p/2651280.log"), spiderMan2FixDir: dir)
    }

    @Test("GPTK with the proxy in place: d3d12=n,b, D3DMetal's renamed copy and Silo's folder for the shaders")
    func planActive() throws {
        let env = try plan(URL(fileURLWithPath: "/S/Fixes/SpiderMan2"), graphics: .gptk).environment
        #expect(env["WINEDLLOVERRIDES"] == GraphicsBackend.gptk.dllOverrides + ";d3d12=n,b")
        #expect(env["SILO_REAL_D3D12"] == #"Z:\w\lib\wine\x86_64-windows\d3dm_d3d12.dll"#)
        #expect(env["SILO_SM2_FIX_DIR"] == #"Z:\S\Fixes\SpiderMan2"#)
    }

    @Test("Not in place, or under DXMT: the launch is exactly as without the fix")
    func planInactive() throws {
        let off = try plan(nil, graphics: .gptk).environment
        #expect(off["WINEDLLOVERRIDES"] == GraphicsBackend.gptk.dllOverrides)
        #expect(off["SILO_REAL_D3D12"] == nil && off["SILO_SM2_FIX_DIR"] == nil)
        let dxmt = try plan(URL(fileURLWithPath: "/S/Fixes/SpiderMan2"), graphics: .dxmt).environment
        #expect(dxmt["SILO_SM2_FIX_DIR"] == nil && dxmt["SILO_REAL_D3D12"] == nil)
    }
}
