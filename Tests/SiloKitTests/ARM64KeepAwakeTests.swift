import Foundation
import Testing
@testable import SiloKit

/// An ARM64 game starts from its copy of `wine.app`, not from the host that keeps an Intel game's display awake, so
/// the orchestrator starts `caffeinate` bound to the spawned loader itself (`LaunchOrchestrator.keepDisplayAwake`).
@Suite("ARM64 launches keep the display awake")
struct ARM64KeepAwakeTests {
    private func setUp(_ tmp: TempDir) throws -> (FakeProcessRunner, LaunchOrchestrator, BackendConfig, ManualGame, URL, URL) {
        let fake = FakeProcessRunner()
        let orchestrator = LaunchOrchestrator(runner: fake, linker: GraphicsLinker())
        var backend = BackendConfig()
        backend.wineBinaryPath = URL(fileURLWithPath: "/w/bin/wine64")
        let exe = try tmp.write("Games/G/g.exe", "MZ")
        let prefix = try tmp.makeDir("bottle")
        return (fake, orchestrator, backend, ManualGame(name: "G", executablePath: exe), prefix,
                tmp.url.appendingPathComponent("m.log"))
    }

    @Test("An ARM64 manual game: caffeinate -d -i -w <the loader's pid>, after the loader, noted in the log")
    func arm64ManualGame() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (fake, orchestrator, backend, game, prefix, log) = try setUp(tmp)
        let loader = URL(fileURLWithPath: "/w/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine")
        fake.spawnPID = 777
        let pid = try await orchestrator.launchManualGame(game, backend: backend, graphics: .gptk, prefix: prefix,
                                                          logURL: log, spawnExecutable: loader, fourKPages: true)
        #expect(pid == 777)
        let detached = fake.invocations.filter(\.detached)
        #expect(detached.map(\.executable).suffix(2) == [loader, LaunchOrchestrator.caffeinate])
        #expect(detached.last?.arguments == ["-d", "-i", "-w", "777"])
        #expect(try String(contentsOf: log, encoding: .utf8).contains(LaunchOrchestrator.keepAwakeNote))
    }

    /// Measured 2026-12-30 on Batman: Arkham Knight in an ARM64 bottle: exclusive full screen, no Mission Control —
    /// the bottle had no `EmulateModeset`, which only the host's registry import used to set.
    @Test("An ARM64 manual game gets display-mode emulation in its bottle before it starts")
    func arm64ManualGameEmulatesModes() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (fake, orchestrator, backend, game, prefix, log) = try setUp(tmp)
        try tmp.makeDir("bottle/drive_c")
        let loader = URL(fileURLWithPath: "/w/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine")
        try await orchestrator.launchManualGame(game, backend: backend, graphics: .dxmt, prefix: prefix,
                                                logURL: log, spawnExecutable: loader)
        let calls = fake.invocations
        let regedit = try #require(calls.firstIndex { $0.arguments == ["regedit", "/S", #"C:\silo-modeset.reg"#] })
        let gameSpawn = try #require(calls.firstIndex { $0.detached && $0.executable == loader })
        #expect(regedit < gameSpawn)
        #expect(try String(contentsOf: log, encoding: .utf8).contains("display modes: emulated (set now)"))
    }

    @Test("Already set in the bottle: no Wine process is started for it")
    func arm64ModesetAlreadySet() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (fake, orchestrator, backend, game, prefix, log) = try setUp(tmp)
        try tmp.write("bottle/user.reg", "[Software\\\\Wine\\\\X11 Driver] 1\n\"EmulateModeset\"=\"y\"\n")
        let loader = URL(fileURLWithPath: "/w/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine")
        try await orchestrator.launchManualGame(game, backend: backend, graphics: .dxmt, prefix: prefix,
                                                logURL: log, spawnExecutable: loader)
        #expect(!fake.invocations.contains { $0.arguments.first == "regedit" && $0.arguments.last == #"C:\silo-modeset.reg"# })
        #expect(try String(contentsOf: log, encoding: .utf8).contains("display modes: emulated (already set)"))
    }

    @Test("An Intel launch leaves it to the host: no caffeinate from Silo")
    func intelLaunchHasNone() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (fake, orchestrator, backend, game, prefix, log) = try setUp(tmp)
        try await orchestrator.launchManualGame(game, backend: backend, graphics: .gptk, prefix: prefix, logURL: log)
        #expect(!fake.invocations.contains { $0.executable == LaunchOrchestrator.caffeinate })
        #expect(!fake.invocations.contains { $0.arguments.last == #"C:\silo-modeset.reg"# })   // the host's job
        #expect(try !String(contentsOf: log, encoding: .utf8).contains(LaunchOrchestrator.keepAwakeNote))
    }

    @Test("The host's exact flags")
    func arguments() {
        #expect(LaunchOrchestrator.keepAwakeArguments(pid: 42) == ["-d", "-i", "-w", "42"])
    }
}
