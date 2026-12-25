import Foundation
import Testing
@testable import SiloKit

@Suite("UNCHARTED fix on an ARM64 Wine")
struct UnchartedFixARM64Tests {
    @Test("D3DMetal's d3d12 is copied, through the copy's link, beside the Wine's modules under the renamed name")
    func stagesTheRealModule() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let fm = FileManager.default
        let runtime = tmp.url.appendingPathComponent("runtime")
        let real = runtime.appendingPathComponent(UnchartedFix.arm64D3DMetalD3D12)
        try fm.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("D3DMETAL-1".utf8).write(to: real)
        let game = tmp.url.appendingPathComponent("game")
        try fm.createDirectory(at: game.appendingPathComponent("lib/wine/aarch64-windows"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: game.appendingPathComponent("lib/apple_gptk"),
                                  withDestinationURL: runtime.appendingPathComponent("lib/apple_gptk"))

        let staged = try UnchartedFix.stageARM64RealModule(gameDirectory: game)
        #expect(staged.path.hasSuffix("lib/wine/aarch64-windows/d3dm_d3d12.dll"))
        #expect(fm.contents(atPath: staged.path) == Data("D3DMETAL-1".utf8))
        #expect((try? fm.destinationOfSymbolicLink(atPath: staged.path)) == nil)   // a file, not a link

        try Data("D3DMETAL-2".utf8).write(to: real)   // a new runtime: copied again
        _ = try UnchartedFix.stageARM64RealModule(gameDirectory: game)
        #expect(fm.contents(atPath: staged.path) == Data("D3DMETAL-2".utf8))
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
