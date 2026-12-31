import Foundation
import Testing
@testable import SiloKit

@Suite("Removing an imported ARM64 Wine")
struct ARM64RuntimeRemovalTests {
    private let arm64 = "wine-crossover-arm64-27.0.0.41428"
    private let other = "wine-crossover-arm64-27.0.0.41531"

    @Test("Lists the Windows Steam client, Steam games and manual games set to the Wine, and nothing else")
    func usersOfTheWine() {
        var backend = BackendConfig()
        backend.steamARM64Runtime = arm64
        let state = AppState(
            backend: backend,
            games: [GameConfig(appID: 2, wineRuntimeName: arm64),
                    GameConfig(appID: 1, wineRuntimeName: arm64),
                    GameConfig(appID: 3, wineRuntimeName: other),
                    GameConfig(appID: 4)],
            manualGames: [ManualGame(name: "Batman", executablePath: URL(fileURLWithPath: "/g/b.exe"),
                                     wineRuntimeName: arm64),
                          ManualGame(name: "Other", executablePath: URL(fileURLWithPath: "/g/o.exe"),
                                     wineRuntimeName: other)])
        let users = ARM64RuntimeUsage.users(of: arm64, in: state, steamNames: [1: "RE9"])
        #expect(users == [String(localized: "Steam (Windows)"), "App 2", "RE9", "Batman"])
        #expect(ARM64RuntimeUsage.users(of: "wine-crossover-arm64-0", in: state, steamNames: [:]).isEmpty)
    }

    @Test("removeARM64 deletes the Wine and its per-game copies, keeps the others and the shared Resources")
    func removesWineAndCopies() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        try tmp.write("Silo/RuntimesARM64/\(arm64)/bin/wine", "x")
        try tmp.write("Silo/RuntimesARM64/\(other)/bin/wine", "x")
        try tmp.write("Silo/RuntimesARM64/.games/\(arm64)/steam-1/lib/wine", "x")
        try tmp.write("Silo/RuntimesARM64/.games/\(other)/steam-1/lib/wine", "x")
        try tmp.write("Silo/RuntimesARM64/.games/Resources/mask.png", "x")
        try tmp.write("Silo/RuntimesARM64/.bridge/lsteamclient.dll", "x")
        let manager = RuntimeManager(paths: AppPaths(supportDir: tmp.url.appendingPathComponent("Silo")),
                                     runner: FakeProcessRunner())
        try await manager.removeARM64(name: arm64)

        let dir = tmp.url.appendingPathComponent("Silo/RuntimesARM64")
        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent(arm64).path))
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent(".games/\(arm64)").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent(other).path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent(".games/\(other)/steam-1").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent(".games/Resources/mask.png").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent(".bridge/lsteamclient.dll").path))
        #expect(await manager.installedARM64Wine() == [other])
        // Removing it again (already gone) doesn't throw.
        try await manager.removeARM64(name: arm64)
    }

    @Test("removeARM64 refuses a name that would escape the ARM64 Wine folder")
    func refusesUnsafeName() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        try tmp.write("Silo/keep.txt", "x")
        let manager = RuntimeManager(paths: AppPaths(supportDir: tmp.url.appendingPathComponent("Silo")),
                                     runner: FakeProcessRunner())
        for name in ["..", "../keep.txt", "", "."] {
            await #expect(throws: (any Error).self) { try await manager.removeARM64(name: name) }
        }
        #expect(FileManager.default.fileExists(atPath: tmp.url.appendingPathComponent("Silo/keep.txt").path))
    }

    @Test("Removing a Wine deletes the bottles made only for it, and keeps the shared ones and other Wines'")
    func removesItsBottles() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let id = UUID()
        try tmp.write("Silo/RuntimesARM64/\(arm64)/bin/wine", "x")
        try tmp.write("Silo/SteamBottleARM64/\(arm64)/system.reg", "x")
        try tmp.write("Silo/SteamBottleARM64/\(other)/system.reg", "x")
        try tmp.write("Silo/SteamNativeARM64/\(arm64)/system.reg", "x")
        try tmp.write("Silo/ManualBottles/\(id.uuidString)/system.reg", "x")
        try tmp.write("Silo/ManualBottles/\(id.uuidString)@\(arm64)/system.reg", "x")
        try tmp.write("Silo/ManualBottles/\(id.uuidString)@\(other)/system.reg", "x")
        try tmp.write("Silo/ManualBottles/\(id.uuidString)@wine-crossover-27.0.0.41428/system.reg", "x")
        try tmp.write("Silo/SteamBottle/system.reg", "x")
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let manager = RuntimeManager(paths: paths, runner: FakeProcessRunner())

        let owned = await manager.bottlesOwned(byWine: arm64).map(\.lastPathComponent)
        #expect(owned == [arm64, arm64, "\(id.uuidString)@\(arm64)"])   // Windows Steam, Steam for macOS, the manual copy

        try await manager.removeARM64(name: arm64)
        let fm = FileManager.default
        let root = tmp.url.appendingPathComponent("Silo")
        for gone in ["SteamBottleARM64/\(arm64)", "SteamNativeARM64/\(arm64)", "ManualBottles/\(id.uuidString)@\(arm64)"] {
            #expect(!fm.fileExists(atPath: root.appendingPathComponent(gone).path))
        }
        for kept in ["SteamBottleARM64/\(other)", "ManualBottles/\(id.uuidString)", "ManualBottles/\(id.uuidString)@\(other)",
                     "ManualBottles/\(id.uuidString)@wine-crossover-27.0.0.41428", "SteamBottle"] {
            #expect(fm.fileExists(atPath: root.appendingPathComponent(kept).path))
        }

        // An Intel Wine takes its manual copies along too.
        try tmp.write("Silo/Runtimes/wine-crossover-27.0.0.41428/bin/wine64", "x")
        try await manager.remove(name: "wine-crossover-27.0.0.41428")
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("ManualBottles/\(id.uuidString)@wine-crossover-27.0.0.41428").path))
        #expect(fm.fileExists(atPath: root.appendingPathComponent("ManualBottles/\(id.uuidString)").path))
    }

    @MainActor
    @Test("The removal question names each bottle: Windows Steam, Steam for macOS's games, a manual game by name")
    func describesTheBottles() {
        let id = UUID()
        let names: @MainActor (UUID) -> String? = { $0 == id ? "Batman" : nil }
        let root = URL(fileURLWithPath: "/s")
        #expect(RuntimeViewModel.describe(bottle: root.appendingPathComponent("SteamBottleARM64/\(arm64)"), gameName: names)
                == String(localized: "Windows Steam, with its sign-in"))
        #expect(RuntimeViewModel.describe(bottle: root.appendingPathComponent("SteamNativeARM64/\(arm64)"), gameName: names)
                == String(localized: "The games started from Steam for macOS"))
        #expect(RuntimeViewModel.describe(bottle: root.appendingPathComponent("ManualBottles/\(id.uuidString)@\(arm64)"),
                                          gameName: names).hasPrefix("Batman"))
        #expect(RuntimeViewModel.describe(bottle: root.appendingPathComponent("ManualBottles/\(UUID().uuidString)@\(arm64)"),
                                          gameName: names) == String(localized: "A manual game's copy for this Wine"))
    }
}
