import Foundation
import Testing
import ImageIO
import CoreGraphics
@testable import SiloKit

/// A game's own copy of an ARM64 Wine's `wine.app` (`ARM64GameApp`).
@Suite("ARM64 game app")
struct ARM64GameAppTests {
    private let fm = FileManager.default

    /// An imported ARM64 runtime: the signed loader in wine.app (with a code-signature folder), ntdll beside it,
    /// lib/aarch64, share, and the two wineservers.
    private func runtime(_ tmp: TempDir) throws -> URL {
        try tmp.write("rt/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine", "SIGNED-LOADER")
        try tmp.write("rt/lib/wine/aarch64-unix/wine.app/Contents/_CodeSignature/CodeResources", "SEAL")
        try tmp.write("rt/lib/wine/aarch64-unix/ntdll.so", "NTDLL")
        try tmp.write("rt/lib/aarch64/libfreetype.6.dylib", "FT")
        try tmp.write("rt/share/wine/nls/l_intl.nls", "NLS")
        try tmp.write("rt/bin/wineserver-arm64", "SERVER")
        return tmp.url.appendingPathComponent("rt")
    }

    @Test("The copy runs the untouched loader from its own bundle, with the runtime linked around it")
    func layout() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let rt = try runtime(tmp)
        let dir = tmp.url.appendingPathComponent("games/rt/GAME")
        let loader = try ARM64GameApp.prepare(runtimeRoot: rt, at: dir, name: "Batman & Co", id: "GAME", iconICO: nil)

        #expect(loader == dir.appendingPathComponent("bin/wine64"))
        #expect(try String(contentsOf: loader, encoding: .utf8) == "SIGNED-LOADER")
        #expect(loader.resolvingSymlinksInPath().path.hasPrefix(dir.resolvingSymlinksInPath().path))
        #expect(WineRuntimeLayout(wineBinary: loader).root.standardizedFileURL.path == dir.standardizedFileURL.path)
        #expect(try String(contentsOf: dir.appendingPathComponent("bin/wineserver"), encoding: .utf8) == "SERVER")
        #expect(try String(contentsOf: dir.appendingPathComponent("share/wine/nls/l_intl.nls"), encoding: .utf8) == "NLS")
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("lib/aarch64/libfreetype.6.dylib").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("lib64/libfreetype.6.dylib").path))
        // lib/wine is a real copy, not a link: the loader must resolve inside the game's directory.
        #expect((try? fm.destinationOfSymbolicLink(atPath: dir.appendingPathComponent("lib/wine").path)) == nil)

        let contents = dir.appendingPathComponent(ARM64GameApp.bundlePath).appendingPathComponent("Contents")
        let parsed = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: contents.appendingPathComponent("Info.plist")), format: nil) as? [String: Any]
        #expect(parsed?["LSUIElement"] as? Bool == true)
        #expect(parsed?["CFBundleExecutable"] as? String == "wine")
        #expect(parsed?["CFBundleIdentifier"] as? String == GameHostBundle.gameAppIDPrefix + "GAME")
        // The bundle stays wine.app, so its unlocalized names say "wine" and the game's name is the localized one.
        #expect(parsed?["CFBundleName"] as? String == "wine")
        #expect(parsed?["CFBundleDisplayName"] as? String == "wine")
        #expect(parsed?["LSHasLocalizedDisplayName"] as? Bool == true)
        for language in ["Base", "en", "it"] {
            let strings = try PropertyListSerialization.propertyList(from: Data(contentsOf: contents
                .appendingPathComponent("Resources/\(language).lproj/InfoPlist.strings")), format: nil) as? [String: String]
            #expect(strings?["CFBundleDisplayName"] == "Batman & Co")
            #expect(strings?["CFBundleName"] == "Batman & Co")
        }
        #expect(!fm.fileExists(atPath: contents.appendingPathComponent("_CodeSignature").path))
        // The runtime itself is untouched.
        #expect(fm.fileExists(atPath: rt.appendingPathComponent(
            "lib/wine/aarch64-unix/wine.app/Contents/_CodeSignature/CodeResources").path))
        #expect(!fm.fileExists(atPath: rt.appendingPathComponent(
            "lib/wine/aarch64-unix/wine.app/Contents/Info.plist").path))
    }

    @Test("Prepared again it keeps the copy; a re-imported runtime gets a fresh one")
    func refresh() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let rt = try runtime(tmp)
        let dir = tmp.url.appendingPathComponent("games/rt/GAME")
        try ARM64GameApp.prepare(runtimeRoot: rt, at: dir, name: "G", id: "GAME", iconICO: nil)
        let marker = dir.appendingPathComponent("lib/wine/aarch64-unix/marker")
        try Data("x".utf8).write(to: marker)
        try ARM64GameApp.prepare(runtimeRoot: rt, at: dir, name: "G", id: "GAME", iconICO: nil)
        #expect(fm.fileExists(atPath: marker.path))

        let ntdll = rt.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 3600)], ofItemAtPath: ntdll.path)
        try ARM64GameApp.prepare(runtimeRoot: rt, at: dir, name: "G", id: "GAME", iconICO: nil)
        #expect(!fm.fileExists(atPath: marker.path))
    }

    @Test("With Silo's own DXMT, lib/dxmt takes our architectures and keeps the Wine's others; without, the link again")
    func ownDXMT() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let rt = try runtime(tmp)
        try tmp.write("rt/lib/dxmt/aarch64-windows/d3d11.dll", "CX-ARM")
        try tmp.write("rt/lib/dxmt/i386-windows/d3d11.dll", "CX-I386")
        let own = tmp.url.appendingPathComponent("own")
        for file in ARM64OwnDXMT.requiredFiles { try tmp.write("own/\(file)", "OURS") }
        let dir = tmp.url.appendingPathComponent("games/rt/GAME")

        try ARM64GameApp.prepare(runtimeRoot: rt, at: dir, name: "G", id: "GAME", iconICO: nil, ownDXMT: own)
        let dxmt = dir.appendingPathComponent("lib/dxmt")
        #expect((try? fm.destinationOfSymbolicLink(atPath: dxmt.path)) == nil)   // a real folder
        #expect(try String(contentsOf: dxmt.appendingPathComponent("aarch64-windows/d3d11.dll"), encoding: .utf8) == "OURS")
        #expect(try String(contentsOf: dxmt.appendingPathComponent("i386-windows/d3d11.dll"), encoding: .utf8) == "CX-I386")
        #expect(fm.fileExists(atPath: dxmt.appendingPathComponent("aarch64-unix/winemetal.so").path))

        try ARM64GameApp.prepare(runtimeRoot: rt, at: dir, name: "G", id: "GAME", iconICO: nil)   // option off
        #expect(try fm.destinationOfSymbolicLink(atPath: dxmt.path) == rt.appendingPathComponent("lib/dxmt").path)
    }

    @Test("Silo's own DXMT is the default once installed; choosing the Wine's turns it off")
    func ownDXMTChoice() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        var flags = EnvFlags()
        #expect(flags.arm64DXMT == .silo)
        #expect(ARM64OwnDXMT.forGame(flags, is32Bit: false, runtimesARM64Dir: tmp.url) == nil)   // no build yet
        #expect(!ARM64OwnDXMT.isInstalled(runtimesARM64Dir: tmp.url))
        for file in ARM64OwnDXMT.requiredFiles { try tmp.write(".dxmt/\(file)", "x") }
        #expect(ARM64OwnDXMT.isInstalled(runtimesARM64Dir: tmp.url))
        #expect(ARM64OwnDXMT.forGame(flags, is32Bit: false, runtimesARM64Dir: tmp.url)?.lastPathComponent == ".dxmt")
        // A 32-bit game keeps the Wine's DXMT until the build has its own i386 dlls.
        #expect(ARM64OwnDXMT.forGame(flags, is32Bit: true, runtimesARM64Dir: tmp.url) == nil)
        try tmp.write(".dxmt/i386-windows/winemetal.dll", "x")
        #expect(ARM64OwnDXMT.forGame(flags, is32Bit: true, runtimesARM64Dir: tmp.url)?.lastPathComponent == ".dxmt")
        flags.arm64DXMT = .wine
        #expect(ARM64OwnDXMT.forGame(flags, is32Bit: false, runtimesARM64Dir: tmp.url) == nil)
    }

    @Test("The ARM64 DXMT choice survives a round trip and defaults to Silo's in an older config")
    func arm64DXMTCoding() throws {
        var flags = EnvFlags()
        flags.arm64DXMT = .wine
        let back = try JSONDecoder().decode(EnvFlags.self, from: JSONEncoder().encode(flags))
        #expect(back.arm64DXMT == .wine)
        let old = try JSONDecoder().decode(EnvFlags.self, from: Data(#"{"extra":{}}"#.utf8))
        #expect(old.arm64DXMT == .silo)
        let unknown = try JSONDecoder().decode(EnvFlags.self, from: Data(#"{"arm64DXMT":"other"}"#.utf8))
        #expect(unknown.arm64DXMT == .silo)
    }

    @Test("A runtime without the ARM64 loader is refused")
    func noLoader() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let rt = try tmp.makeDir("empty")
        #expect(throws: CrossOverWineImporter.ImportError.noLoader) {
            try ARM64GameApp.prepare(runtimeRoot: rt, at: tmp.url.appendingPathComponent("g"), name: "G", id: "G",
                                     iconICO: nil)
        }
    }

    @Test("Game copies live where the ARM64 Wine list doesn't look")
    func hidden() {
        let dir = ARM64GameApp.directory(runtimesARM64Dir: URL(fileURLWithPath: "/R"), runtime: "wine-arm", gameID: "ID")
        #expect(dir.path == "/R/.games/wine-arm/ID")
    }

    @Test("The game is exec'd by the loader's real path inside its wine.app, not by the bin/wine64 link")
    func spawnsRealLoader() {
        let dir = URL(fileURLWithPath: "/R/.games/wine-arm/ID", isDirectory: true)
        let loader = ARM64GameApp.loader(in: dir)
        #expect(loader.path == "/R/.games/wine-arm/ID/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine")

        let plan = LaunchPlan(executable: dir.appendingPathComponent("bin/wine64"), arguments: ["C:\\g.exe"],
                              environment: ["CX_ROOT": dir.path], currentDirectory: dir,
                              logURL: URL(fileURLWithPath: "/tmp/g.log"))
        let spawned = plan.spawning(loader)
        #expect(spawned.executable == loader)
        #expect(spawned.arguments == plan.arguments)
        #expect(spawned.environment == plan.environment)
        #expect(spawned.currentDirectory == plan.currentDirectory)
        #expect(spawned.logURL == plan.logURL)
        #expect(plan.spawning(nil) == plan)
    }

    @Test("Wine finds our round-rect mask at CX_ROOT/../../Resources, so the Dock icon is rounded")
    func roundRectMask() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let rt = try runtime(tmp)
        let dir = tmp.url.appendingPathComponent("games/rt/GAME")
        try ARM64GameApp.prepare(runtimeRoot: rt, at: dir, name: "G", id: "GAME", iconICO: nil)

        let mask = tmp.url.appendingPathComponent("games/Resources/app-icon-roundrect-mask.png")
        #expect(ARM64GameApp.roundRectMaskURL(forRoot: dir).standardizedFileURL.path == mask.standardizedFileURL.path)
        let source = try #require(CGImageSourceCreateWithURL(mask as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 1024 && image.height == 1024)
        #expect(image.alphaInfo != .none)

        // An existing mask is left alone.
        try Data("MINE".utf8).write(to: mask)
        try ARM64GameApp.prepare(runtimeRoot: rt, at: dir, name: "G", id: "GAME", iconICO: nil)
        #expect(try String(contentsOf: mask, encoding: .utf8) == "MINE")
    }

    @Test("removeCopies deletes one game's copies under every runtime, keeps Resources and other games")
    func removeCopies() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let root = tmp.url.appendingPathComponent("R")
        _ = try tmp.write("R/.games/Resources/app-icon-roundrect-mask.png", "PNG")
        _ = try tmp.write("R/.games/wine-a/GAME/lib/wine/x", "A")
        _ = try tmp.write("R/.games/wine-b/GAME/lib/wine/x", "B")
        _ = try tmp.write("R/.games/wine-b/OTHER/lib/wine/x", "O")
        let removed = ARM64GameApp.removeCopies(gameID: "GAME", runtimesARM64Dir: root)
        #expect(removed == 2)
        let games = root.appendingPathComponent(".games")
        #expect(!fm.fileExists(atPath: games.appendingPathComponent("wine-a").path))   // emptied runtime goes too
        #expect(!fm.fileExists(atPath: games.appendingPathComponent("wine-b/GAME").path))
        #expect(fm.fileExists(atPath: games.appendingPathComponent("wine-b/OTHER").path))
        #expect(fm.fileExists(atPath: games.appendingPathComponent("Resources/app-icon-roundrect-mask.png").path))
        // Nothing to do, and never a path that could climb out.
        #expect(ARM64GameApp.removeCopies(gameID: "GAME", runtimesARM64Dir: root) == 0)
        #expect(ARM64GameApp.removeCopies(gameID: "..", runtimesARM64Dir: root) == 0)
        #expect(ARM64GameApp.removeCopies(gameID: "", runtimesARM64Dir: root) == 0)
        #expect(fm.fileExists(atPath: games.path))
    }
}
