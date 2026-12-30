import Foundation
import Testing
@testable import SiloKit

/// Stopping what runs in the bottles — the menu command, and the "close everything" branch of the quit
/// prompt. Both land on the same call.
@Suite("Stop bottle processes")
struct StopBottleProcessesTests {

    /// A wine runtime just complete enough for `WineRuntimeLayout` to find `bin/wineserver` beside it.
    private static func makeWine(_ tmp: TempDir) throws -> URL {
        try tmp.makeDir("wine/lib/wine/x86_64-windows")
        try tmp.write("wine/bin/wineserver", "#!/bin/sh")
        return try tmp.write("wine/bin/wine64", "#!/bin/sh")
    }

    @Test("a live bottle is asked to shut down with wineserver -k, and its prefix is the one named")
    func stopsLiveBottleWithWineserver() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url)
        let fake = FakeProcessRunner()
        let env = await AppEnvironment(paths: paths, runner: fake)
        let wine = try Self.makeWine(tmp)
        await MainActor.run { env.backendSettings.config.wineBinaryPath = wine }

        try FileManager.default.createDirectory(at: paths.steamBottle, withIntermediateDirectories: true)
        let held = try holdWineServerLock(for: paths.steamBottle)
        defer { held.release() }

        let stopped = await env.stopBottleProcesses()
        #expect(stopped == 1)
        let call = try #require(fake.invocations.first)
        #expect(call.executable.lastPathComponent == "wineserver")
        #expect(call.arguments == ["-k"])
        // Named by prefix: -k acts on the session WINEPREFIX points at, so the wrong value stops the
        // wrong bottle.
        #expect(call.environment["WINEPREFIX"] == paths.steamBottle.path)
    }

    @Test("a quiet bottle is left alone — asking it to die would start a server just to stop it")
    func skipsQuietBottles() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url)
        let fake = FakeProcessRunner()
        let env = await AppEnvironment(paths: paths, runner: fake)
        let wine = try Self.makeWine(tmp)
        await MainActor.run { env.backendSettings.config.wineBinaryPath = wine }
        try FileManager.default.createDirectory(at: paths.steamBottle, withIntermediateDirectories: true)

        let stopped = await env.stopBottleProcesses()
        #expect(stopped == 0)
        #expect(fake.invocations.isEmpty)
    }

    @Test("with no wine configured there is nothing to ask, and nothing is run")
    func noWineIsANoOp() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let fake = FakeProcessRunner()
        let env = await AppEnvironment(paths: AppPaths(supportDir: tmp.url), runner: fake)
        #expect(await env.stopBottleProcesses() == 0)
        #expect(fake.invocations.isEmpty)
    }

    @Test("an ARM64 game bottle is stopped with its own Wine's wineserver-arm64, not the default Wine's")
    func arm64BottleUsesItsOwnWineserver() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url)
        let fake = FakeProcessRunner()
        let env = await AppEnvironment(paths: paths, runner: fake)
        let wine = try Self.makeWine(tmp)
        await MainActor.run { env.backendSettings.config.wineBinaryPath = wine }
        let runtime = "wine-crossover-arm64-27.0.0.41531"
        let arm64Server = try tmp.write("RuntimesARM64/\(runtime)/bin/wineserver-arm64", "#!/bin/sh")

        let bottle = paths.manualBottlesDir.appendingPathComponent("GAME@\(runtime)", isDirectory: true)
        try FileManager.default.createDirectory(at: bottle, withIntermediateDirectories: true)
        let held = try holdWineServerLock(for: bottle)
        defer { held.release() }

        #expect(await env.stopBottleProcesses() == 1)
        let call = try #require(fake.invocations.first)
        #expect(call.executable.path == arm64Server.path)
        #expect(call.arguments == ["-k"])
        // The bottle listing comes back under /private/var (the temp dir's real path).
        let named = try #require(call.environment["WINEPREFIX"])
        #expect(URL(fileURLWithPath: named).resolvingSymlinksInPath() == bottle.resolvingSymlinksInPath())
    }

    @Test("which wineserver speaks to which bottle")
    func wineserverPerPrefix() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url)
        let fallback = URL(fileURLWithPath: "/default/bin/wineserver")
        let arm = "wine-crossover-arm64-27.0.0.41531"
        let armServer = try tmp.write("RuntimesARM64/\(arm)/bin/wineserver-arm64", "#!/bin/sh")
        let intelServer = try tmp.write("Runtimes/wine-crossover-26.3/bin/wineserver", "#!/bin/sh")
        func server(_ prefix: URL) -> String? {
            AppEnvironment.wineserver(forPrefix: prefix, paths: paths, fallback: fallback)?.path
        }
        #expect(server(paths.steamBottle) == fallback.path)
        #expect(server(paths.manualBottlesDir.appendingPathComponent("G")) == fallback.path)
        #expect(server(paths.manualBottlesDir.appendingPathComponent("G@\(arm)")) == armServer.path)
        #expect(server(paths.manualBottlesDir.appendingPathComponent("G@wine-crossover-26.3")) == intelServer.path)
        #expect(server(paths.steamBottleARM64(runtime: arm)) == armServer.path)
        #expect(server(paths.nativeSteamBottleARM64MF(runtime: arm)) == armServer.path)
        // A Wine since removed: the default one, as before.
        #expect(server(paths.manualBottlesDir.appendingPathComponent("G@gone")) == fallback.path)
        #expect(AppEnvironment.wineserver(forPrefix: paths.steamBottle, paths: paths, fallback: nil) == nil)
    }
}
