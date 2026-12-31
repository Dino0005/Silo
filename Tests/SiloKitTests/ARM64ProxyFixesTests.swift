import Foundation
import Testing
@testable import SiloKit

@Suite("Graphics proxies on an ARM64 Wine")
struct ARM64ProxyFixesTests {
    /// A runtime with D3DMetal's and DXMT's modules, and a game copy linking to them as `ARM64GameApp` does.
    private func makeGame(in tmp: TempDir) throws -> (game: URL, runtime: URL) {
        let fm = FileManager.default
        let runtime = tmp.url.appendingPathComponent("runtime")
        for (relative, body) in [("lib/apple_gptk/wine/aarch64-windows/d3d12.dll", "D3DM-12"),
                                 ("lib/apple_gptk/wine/aarch64-windows/d3d11.dll", "D3DM-11"),
                                 ("lib/dxmt/aarch64-windows/d3d11.dll", "DXMT-11")] {
            let url = runtime.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(body.utf8).write(to: url)
        }
        let game = tmp.url.appendingPathComponent("game")
        try fm.createDirectory(at: game.appendingPathComponent("lib/wine/aarch64-windows"), withIntermediateDirectories: true)
        for dir in ["lib/apple_gptk", "lib/dxmt"] {
            try fm.createSymbolicLink(at: game.appendingPathComponent(dir),
                                      withDestinationURL: runtime.appendingPathComponent(dir))
        }
        return (game, runtime)
    }

    @Test("The backend's module is copied, through the copy's link, beside the Wine's modules under the renamed name")
    func stagesTheRealModule() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let fm = FileManager.default
        let (game, runtime) = try makeGame(in: tmp)

        let staged = try ARM64ProxyFixes.stage(.d3d12, graphics: .gptk, gameDirectory: game)
        #expect(staged.path.hasSuffix("lib/wine/aarch64-windows/d3dm_d3d12.dll"))
        #expect(fm.contents(atPath: staged.path) == Data("D3DM-12".utf8))
        #expect((try? fm.destinationOfSymbolicLink(atPath: staged.path)) == nil)   // a file, not a link

        try Data("D3DM-12b".utf8).write(to: runtime.appendingPathComponent("lib/apple_gptk/wine/aarch64-windows/d3d12.dll"))
        _ = try ARM64ProxyFixes.stage(.d3d12, graphics: .gptk, gameDirectory: game)   // a new runtime: copied again
        #expect(fm.contents(atPath: staged.path) == Data("D3DM-12b".utf8))

        let dxmt = try ARM64ProxyFixes.stage(.d3d11, graphics: .dxmt, gameDirectory: game)
        #expect(dxmt.lastPathComponent == "d3dm_d3d11.dll")
        #expect(fm.contents(atPath: dxmt.path) == Data("DXMT-11".utf8))
        #expect(throws: ARM64ProxyFixes.Failure.noModule(.d3d12, .dxmt)) {
            try ARM64ProxyFixes.stage(.d3d12, graphics: .dxmt, gameDirectory: game)
        }
    }

    @Test("Each game's fix is turned back on with its override and the path to the real module")
    func appliesPerGame() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (game, _) = try makeGame(in: tmp)
        var original = EnvFlags()
        original.unchartedFix = true; original.forzaHorizon6Fix = true
        original.spiderMan2Fix = true; original.depthFix = true
        let sm2Dir = tmp.url.appendingPathComponent("sm2")

        func launch(_ exe: String, _ graphics: GraphicsBackend) -> EnvFlags {
            var flags = original.withoutARM64UnsupportedFixes
            _ = ARM64ProxyFixes.apply(original: original, to: &flags, graphics: graphics,
                                      gameExe: URL(fileURLWithPath: "/g/\(exe)"), gameDirectory: game,
                                      spiderMan2FilesDir: sm2Dir)
            return flags
        }

        let u4 = launch("u4.exe", .gptk)
        #expect(u4.unchartedFix && !u4.forzaHorizon6Fix && !u4.spiderMan2Fix && !u4.depthFix)
        #expect(u4.extra["WINEDLLOVERRIDES"] == "d3d12=n,b")
        #expect(u4.extra["SILO_REAL_D3D12"]?.hasSuffix(#"\lib\wine\aarch64-windows\d3dm_d3d12.dll"#) == true)
        #expect(u4.extra["SILO_SM2_FIX_DIR"] == nil)

        let sm2 = launch(SpiderMan2Fix.executableName, .gptk)
        #expect(sm2.spiderMan2Fix && !sm2.unchartedFix)
        #expect(sm2.extra["SILO_SM2_FIX_DIR"] != nil)

        let gow = launch("GoW.exe", .dxmt)
        #expect(gow.depthFix && !gow.unchartedFix)
        #expect(gow.extra["WINEDLLOVERRIDES"] == "d3d11=n,b")
        #expect(gow.extra["SILO_REAL_D3D11"]?.hasSuffix(#"\d3dm_d3d11.dll"#) == true)
        #expect(gow.extra["SILO_REAL_D3D12"] == nil)

        let u4OnDXMT = launch("u4.exe", .dxmt)   // the d3d12 proxies are D3DMetal-only
        #expect(!u4OnDXMT.unchartedFix && u4OnDXMT.extra.isEmpty)

        let other = launch("game.exe", .gptk)
        #expect(other == original.withoutARM64UnsupportedFixes)
    }

    @Test("A manual game gets the depth fix only: its launch has no sync for the d3d12 proxies")
    func manualGameDepthOnly() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (game, _) = try makeGame(in: tmp)
        var original = EnvFlags(); original.unchartedFix = true; original.depthFix = true
        for exe in ["u4.exe", "GoW.exe"] {
            var flags = original.withoutARM64UnsupportedFixes
            _ = ARM64ProxyFixes.apply(original: original, to: &flags, graphics: .gptk,
                                      gameExe: URL(fileURLWithPath: "/g/\(exe)"), gameDirectory: game,
                                      spiderMan2FilesDir: tmp.url, d3d12Fixes: false)
            #expect(!flags.unchartedFix && flags.extra["SILO_REAL_D3D12"] == nil)
            #expect(flags.depthFix == (exe == "GoW.exe"))
        }
    }

    @Test("A fix whose module is missing stays off")
    func missingModuleStaysOff() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let game = tmp.url.appendingPathComponent("game")   // no backend modules at all
        var original = EnvFlags(); original.unchartedFix = true
        var flags = original.withoutARM64UnsupportedFixes
        let log = ARM64ProxyFixes.apply(original: original, to: &flags, graphics: .gptk,
                                        gameExe: URL(fileURLWithPath: "/g/u4.exe"), gameDirectory: game,
                                        spiderMan2FilesDir: tmp.url)
        #expect(!flags.unchartedFix && flags.extra.isEmpty)
        #expect(log.first?.contains("not staged") == true)
    }

    @Test("appendDLLOverride goes after the game's own entries")
    func appendsOverride() {
        var flags = EnvFlags()
        flags.appendDLLOverride("d3d12=n,b")
        #expect(flags.extra["WINEDLLOVERRIDES"] == "d3d12=n,b")
        flags.extra["WINEDLLOVERRIDES"] = "foo=d"
        flags.appendDLLOverride("d3d12=n,b")
        #expect(flags.extra["WINEDLLOVERRIDES"] == "foo=d;d3d12=n,b")
    }
}
