import Foundation
import Testing
@testable import SiloKit

@Suite("NativeSteamARM64 Media Foundation")
struct NativeSteamARM64MediaFoundationTests {
    static let runtime = "wine-crossover-arm64-27.0.0.1"

    func setUp(_ tmp: TempDir, package: Bool = true, normalBottle: Bool = true) throws -> (AppPaths, NativeSteamARM64) {
        let paths = AppPaths(supportDir: tmp.url)
        try tmp.makeDir("RuntimesARM64/\(Self.runtime)/lib/wine")
        if package {
            for dir in ["system32", "syswow64"] {
                for dll in MediaFoundationPackage.dllNames {
                    try tmp.write("Runtimes/media-foundation/\(dir)/\(dll).dll", "PE")
                }
            }
            try tmp.write("Runtimes/media-foundation/mf.reg", "REGEDIT4")
            try tmp.write("Runtimes/media-foundation/wmf.reg", "REGEDIT4")
        }
        if normalBottle { try tmp.makeDir("SteamNativeARM64/\(Self.runtime)/drive_c/windows/system32") }
        let arm64 = try #require(NativeSteamARM64(paths: paths,
                                                  config: GameConfig(appID: 1, wineRuntimeName: Self.runtime)))
        return (paths, arm64)
    }

    /// The clone is faked: `/bin/cp` never runs under FakeProcessRunner, so the destination is made here.
    func fakeClone(_ runner: FakeProcessRunner, to prefix: URL) {
        runner.onRun = { inv in
            guard inv.executable.path == "/bin/cp" else { return }
            for dir in ["system32", "syswow64"] {
                try? FileManager.default.createDirectory(
                    at: prefix.appendingPathComponent("drive_c/windows/\(dir)"), withIntermediateDirectories: true)
            }
        }
    }

    @Test("The normal bottle by default; the MF twin is its own folder per ARM64 Wine")
    func paths() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (paths, arm64) = try setUp(tmp)
        #expect(arm64.prefix == arm64.normalPrefix)
        #expect(arm64.normalPrefix.path == paths.bottlesRoot.appendingPathComponent("SteamNativeARM64/\(Self.runtime)").path)
        #expect(arm64.mediaFoundationPrefix.path
                == paths.bottlesRoot.appendingPathComponent("SteamNativeARM64MF/\(Self.runtime)").path)
    }

    @Test("First MF launch: the normal bottle is cloned and gets the recipe, stamped with the ARM64 Wine")
    func makesTheBottle() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        var (_, arm64) = try setUp(tmp)
        let runner = FakeProcessRunner()
        fakeClone(runner, to: arm64.mediaFoundationPrefix)
        let wine = tmp.url.appendingPathComponent("bin/wine64")
        let notes = await arm64.prepareMediaFoundation(wine: wine, runner: runner)
        #expect(notes == ["Media Foundation bottle made: \(arm64.mediaFoundationPrefix.path)"])
        #expect(arm64.mediaFoundation)
        #expect(arm64.prefix == arm64.mediaFoundationPrefix)
        let cp = try #require(runner.invocations.first)
        #expect(cp.arguments == ["-Rc", arm64.normalPrefix.path, arm64.mediaFoundationPrefix.path])
        // The recipe ran in the clone: its COM modules registered, the marker names the ARM64 Wine.
        #expect(runner.invocations.contains { $0.arguments == ["regsvr32", "/s", "msmpeg2vdec.dll"] })
        #expect(MediaFoundationInstaller.builtRuntimeName(inPrefix: arm64.mediaFoundationPrefix) == Self.runtime)
        #expect(FileManager.default.fileExists(
            atPath: arm64.mediaFoundationPrefix.appendingPathComponent("drive_c/windows/system32/mfplat.dll").path))
    }

    @Test("A built MF bottle is used as it is: nothing runs")
    func reusesTheBottle() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        var (_, arm64) = try setUp(tmp)
        try FileManager.default.createDirectory(at: arm64.mediaFoundationPrefix.appendingPathComponent("drive_c"),
                                                withIntermediateDirectories: true)
        try Data(Self.runtime.utf8).write(to: MediaFoundationInstaller.marker(inPrefix: arm64.mediaFoundationPrefix))
        let runner = FakeProcessRunner()
        let notes = await arm64.prepareMediaFoundation(wine: tmp.url.appendingPathComponent("bin/wine64"), runner: runner)
        #expect(notes.isEmpty)
        #expect(arm64.prefix == arm64.mediaFoundationPrefix)
        #expect(runner.invocations.isEmpty)
    }

    @Test("No package imported: the normal bottle, and no clone")
    func noPackage() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        var (_, arm64) = try setUp(tmp, package: false)
        let runner = FakeProcessRunner()
        let notes = await arm64.prepareMediaFoundation(wine: tmp.url.appendingPathComponent("bin/wine64"), runner: runner)
        #expect(notes == ["Media Foundation: the package isn't imported, using the normal bottle"])
        #expect(arm64.prefix == arm64.normalPrefix)
        #expect(runner.invocations.isEmpty)
    }

    @Test("A failed step leaves no half-made bottle behind and starts the game in the normal one")
    func failedStep() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        var (_, arm64) = try setUp(tmp)
        let runner = FakeProcessRunner()
        fakeClone(runner, to: arm64.mediaFoundationPrefix)
        runner.queueResult(ProcessResult(exitCode: 0))   // cp
        runner.queueResult(ProcessResult(exitCode: 1))   // the overrides' regedit
        let notes = await arm64.prepareMediaFoundation(wine: tmp.url.appendingPathComponent("bin/wine64"), runner: runner)
        #expect(notes.count == 1 && notes[0].hasPrefix("Media Foundation bottle could not be made"))
        #expect(arm64.prefix == arm64.normalPrefix)
        #expect(!FileManager.default.fileExists(atPath: arm64.mediaFoundationPrefix.path))
    }

    @MainActor
    @Test("Removing the ARM64 Wine takes its MF bottle too")
    func removedWithTheWine() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (paths, arm64) = try setUp(tmp)
        try FileManager.default.createDirectory(at: arm64.mediaFoundationPrefix, withIntermediateDirectories: true)
        let bottles = RuntimeManager.bottles(ofWine: Self.runtime, paths: paths)
        #expect(bottles.map(\.path).contains(arm64.mediaFoundationPrefix.path))
        #expect(RuntimeViewModel.describe(bottle: arm64.mediaFoundationPrefix, gameName: nil)
                == String(localized: "The games started from Steam for macOS, with Media Foundation"))
    }

    @Test("The game's shared save folders in the ARM64 MF bottle point at SteamBottle's; its own copy goes to the backup")
    func sharedSaves() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (paths, arm64) = try setUp(tmp)
        try tmp.write("SteamBottle/drive_c/users/crossover/AppData/Local/SoulcaliburVI/Saved/GAME.sav", "mine")
        // CrossOver 27's ARM64 bottles have a `Default` profile, which sorts first: never the user.
        try tmp.makeDir("SteamNativeARM64MF/\(Self.runtime)/drive_c/users/Default/AppData/Local")
        try tmp.write("SteamNativeARM64MF/\(Self.runtime)/drive_c/users/crossover/AppData/Local/SoulcaliburVI/Saved/Game.ini",
                      "first run")
        let folder = SharedSaveFolder(root: .appDataLocal, name: "SoulcaliburVI")
        let backups = tmp.url.appendingPathComponent("backups")
        let lines = NativeSteamLauncher.linkSharedSaves([folder], mfPrefix: arm64.mediaFoundationPrefix,
                                                        canonicalPrefix: paths.steamBottle, backupDir: backups)
        #expect(lines.count == 1 && lines[0].contains("own saves moved to"))
        let link = arm64.mediaFoundationPrefix.appendingPathComponent("drive_c/users/crossover/AppData/Local/SoulcaliburVI")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
                == paths.steamBottle.appendingPathComponent("drive_c/users/crossover/AppData/Local/SoulcaliburVI").path)
        #expect(try String(contentsOf: link.appendingPathComponent("Saved/GAME.sav"), encoding: .utf8) == "mine")
        let aside = backups.appendingPathComponent(
            "\(Self.runtime)/AppData/Local/SoulcaliburVI/Saved/Game.ini")
        #expect(try String(contentsOf: aside, encoding: .utf8) == "first run")
        // Already linked: nothing to say next time.
        #expect(NativeSteamLauncher.linkSharedSaves([folder], mfPrefix: arm64.mediaFoundationPrefix,
                                                    canonicalPrefix: paths.steamBottle, backupDir: backups).isEmpty)
    }
}
