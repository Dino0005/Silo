import Foundation
import Testing
@testable import SiloKit

/// A manual game's own Wine (`ManualGame.wineRuntimeName`): its config, its bottle copy, and where it runs.
@Suite("Per-game Wine")
struct PerGameWineTests {
    private func exe() -> URL { URL(fileURLWithPath: "/g/game.exe") }

    @Test("No Wine of its own, or the default by name, means the default Wine")
    func overrideOnlyWhenDifferent() {
        var game = ManualGame(name: "G", executablePath: exe())
        #expect(game.wineOverride(defaultWine: "wine-cx-26.3.0") == nil)
        game.wineRuntimeName = "wine-cx-26.3.0"
        #expect(game.wineOverride(defaultWine: "wine-cx-26.3.0") == nil)
        game.wineRuntimeName = "wine-crossover-27.0.0.41428"
        #expect(game.wineOverride(defaultWine: "wine-cx-26.3.0") == "wine-crossover-27.0.0.41428")
    }

    @Test("The choice survives a save, and an older config without it decodes to the default")
    func codable() throws {
        let game = ManualGame(name: "G", executablePath: exe(), wineRuntimeName: "wine-crossover-27.0.0.41428")
        let data = try JSONEncoder().encode(game)
        #expect(try JSONDecoder().decode(ManualGame.self, from: data).wineRuntimeName == "wine-crossover-27.0.0.41428")

        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "wineRuntimeName")
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(ManualGame.self, from: old).wineRuntimeName == nil)
    }

    @Test("Each Wine has its own bottle next to the normal one, and all of them belong to the game")
    func bottlePaths() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let id = UUID()
        #expect(paths.manualBottle(id, wine: nil) == paths.manualBottle(id))
        let copy = paths.manualBottle(id, wine: "wine-crossover-27.0.0.41428")
        #expect(copy.deletingLastPathComponent() == paths.manualBottlesDir)
        #expect(copy.lastPathComponent == "\(id.uuidString)@wine-crossover-27.0.0.41428")

        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.manualBottle(UUID()), withIntermediateDirectories: true)
        #expect(paths.manualBottleCopies(id) == [paths.manualBottle(id), copy])
    }

    @Test("A CrossOver Wine brings its own DXMT; a Wine without one keeps the default DXMT")
    func usingWine() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        var config = BackendConfig()
        config.wineBinaryPath = try tmp.write("default/bin/wine64", "#!/bin/sh")
        config.wineRuntimeName = "default"
        config.dxmtLibDirPath = try tmp.makeDir("dxmt/x86_64-windows")
        config.dxmtRuntimeName = "dxmt"
        config.gptkLibDirPath = try tmp.makeDir("gptk/lib/wine/x86_64-windows")

        let plain = try tmp.write("plain/bin/wine64", "#!/bin/sh")
        let p = config.usingWine(name: "plain", binary: plain)
        #expect(p.wineBinaryPath == plain && p.wineRuntimeName == "plain")
        #expect(p.dxmtLibDirPath == config.dxmtLibDirPath && p.dxmtRuntimeName == "dxmt")
        #expect(p.gptkLibDirPath == config.gptkLibDirPath)

        let cx = try tmp.write("cx/bin/wine64", "#!/bin/sh")
        try tmp.write("cx/lib/dxmt/x86_64-windows/winemetal.dll", "DXMT")
        let c = config.usingWine(name: "cx", binary: cx)
        #expect(c.dxmtLibDirPath?.standardizedFileURL.path
            == tmp.url.appendingPathComponent("cx/lib/dxmt/x86_64-windows").standardizedFileURL.path)
        #expect(c.dxmtRuntimeName == "cx")
        #expect(c.gptkLibDirPath == config.gptkLibDirPath)
    }

    @Test("An ARM64 Wine carries no graphics overlay: the Wine picks D3DMetal or DXMT itself")
    func usingARM64Wine() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        var config = BackendConfig()
        config.wineBinaryPath = try tmp.write("default/bin/wine64", "#!/bin/sh")
        config.dxmtLibDirPath = try tmp.makeDir("dxmt/x86_64-windows")
        config.gptkLibDirPath = try tmp.makeDir("gptk/lib/wine/x86_64-windows")
        let arm = try tmp.write("arm/bin/wine64", "arm64")
        let c = config.usingARM64Wine(name: "arm", binary: arm)
        #expect(c.wineBinaryPath == arm && c.wineRuntimeName == "arm")
        #expect(c.libDir(for: .gptk) == nil && c.libDir(for: .dxmt) == nil)
        #expect(BackendConfig.arm64GraphicsBackend(.gptk) == "d3dmetal")
        #expect(BackendConfig.arm64GraphicsBackend(.dxmt) == "dxmt")
    }

    @Test("The game resolves to its Wine's bottle copy on that Wine")
    func resolverUsesCopy() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        var config = BackendConfig()
        config.wineBinaryPath = try tmp.write("default/bin/wine64", "#!/bin/sh")
        config.wineRuntimeName = "default"
        let other = try tmp.write("other/bin/wine64", "#!/bin/sh")
        let game = ManualGame(name: "G", executablePath: exe(), wineRuntimeName: "other")
        let bottleWine = game.wineOverride(defaultWine: config.wineRuntimeName)

        let ctx = try BottleResolver(paths: paths).manual(
            game, backend: .gptk, config: config.usingWine(name: "other", binary: other), bottleWine: bottleWine)
        #expect(ctx.prefix == paths.manualBottle(game.bottleID, wine: "other"))
        #expect(ctx.wineBinary == other)
    }

    @Test("A bottle copy keeps the original's files and links, and never overwrites")
    func copier() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let source = try tmp.makeDir("ManualBottles/A")
        try tmp.write("ManualBottles/A/system.reg", "REG")
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: source.appendingPathComponent("dosdevices/z:").path, withDestinationPath: "/")
        let copy = tmp.url.appendingPathComponent("ManualBottles/A@other")

        try BottleCopier.clone(source, to: copy)
        #expect(try String(contentsOf: copy.appendingPathComponent("system.reg"), encoding: .utf8) == "REG")
        #expect(try FileManager.default.destinationOfSymbolicLink(
            atPath: copy.appendingPathComponent("dosdevices/z:").path) == "/")
        #expect(throws: BottleCopier.CopyError.destinationExists(copy)) { try BottleCopier.clone(source, to: copy) }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
        #expect(leftovers.sorted() == ["A", "A@other"])
    }
}
