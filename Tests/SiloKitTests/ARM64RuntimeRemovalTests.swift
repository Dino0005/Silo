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
}
