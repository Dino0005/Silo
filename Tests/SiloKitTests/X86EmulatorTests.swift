import Foundation
import Testing
@testable import SiloKit

@Suite("x86 emulator (ARM64 Wine)")
struct X86EmulatorTests {
    @Test("FEX is the Wine's default; CrossArchitecture is selected by CX_X86_EMULATOR and needs 4 KB pages")
    func values() {
        #expect(X86Emulator.fex.cxValue == nil)
        #expect(!X86Emulator.fex.needs4KPages)
        #expect(X86Emulator.crossArch.cxValue == "crossarch")
        #expect(X86Emulator.crossArch.needs4KPages)
    }

    @Test("A manual game defaults to FEX; the choice round-trips; an unknown value falls back to FEX")
    func codable() throws {
        let exe = URL(fileURLWithPath: "/g/g.exe")
        #expect(ManualGame(name: "G", executablePath: exe).x86Emulator == .fex)

        let game = ManualGame(name: "G", executablePath: exe, x86Emulator: .crossArch)
        let data = try JSONEncoder().encode(game)
        #expect(try JSONDecoder().decode(ManualGame.self, from: data).x86Emulator == .crossArch)

        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["x86Emulator"] = "rosetta-3000"
        let unknown = try JSONSerialization.data(withJSONObject: json)
        #expect(try JSONDecoder().decode(ManualGame.self, from: unknown).x86Emulator == .fex)
        json["x86Emulator"] = nil
        let absent = try JSONSerialization.data(withJSONObject: json)
        #expect(try JSONDecoder().decode(ManualGame.self, from: absent).x86Emulator == .fex)
        // The default isn't written, so configs without the choice stay as they were.
        let plain = try JSONEncoder().encode(ManualGame(name: "G", executablePath: exe))
        #expect(!String(decoding: plain, as: UTF8.self).contains("x86Emulator"))
    }

    @Test("launchManualGame asks for 4 KB pages only when told to, and says so in the log")
    func fourKPagesLaunch() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let fake = FakeProcessRunner()
        let orchestrator = LaunchOrchestrator(runner: fake, linker: GraphicsLinker())
        var backend = BackendConfig()
        backend.wineBinaryPath = URL(fileURLWithPath: "/w/bin/wine64")
        let exe = try tmp.write("Games/G/g.exe", "MZ")
        let prefix = try tmp.makeDir("bottle")
        let game = ManualGame(name: "G", executablePath: exe)
        let log = tmp.url.appendingPathComponent("m.log")
        let loader = URL(fileURLWithPath: "/w/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine")

        try await orchestrator.launchManualGame(game, backend: backend, graphics: .dxmt, prefix: prefix, logURL: log)
        #expect(fake.fourKPagesSpawns == 0)

        try await orchestrator.launchManualGame(game, backend: backend, graphics: .dxmt, prefix: prefix, logURL: log,
                                                spawnExecutable: loader, fourKPages: true)
        #expect(fake.fourKPagesSpawns == 1)
        #expect(fake.invocations.last { $0.detached && $0.executable != LaunchOrchestrator.caffeinate }?.executable == loader)
        #expect(try String(contentsOf: log, encoding: .utf8).contains("pages: 4 KB"))
    }

    /// The system's own binaries are arm64e, which macOS won't start on 4 KB pages: the spawn fails with EBADMACHO (88)
    /// (measured 2026-12-20), while a plain spawn of the same binary never does — so the failure is the proof the
    /// attribute reached the kernel. (Wine's loader is plain arm64 and starts.)
    @Test("SystemProcessRunner's 4 KB spawn applies the attribute (arm64e /bin/sh is refused, a plain spawn isn't)")
    func realFourKSpawn() async throws {
        guard #available(macOS 26.0, *) else { return }
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let log = tmp.url.appendingPathComponent("4k.log")
        let sh = URL(fileURLWithPath: "/bin/sh")
        await #expect(throws: SystemProcessRunner.SpawnFailure(code: EBADMACHO)) {
            try await SystemProcessRunner().spawnDetached4KPages(
                executable: sh, arguments: ["-c", "true"], environment: [:], currentDirectory: tmp.url, logURL: log)
        }
        let pid = try await SystemProcessRunner().spawnDetached(
            executable: sh, arguments: ["-c", "true"], environment: [:], currentDirectory: tmp.url, logURL: log)
        #expect(pid > 0)
        var status: Int32 = 0
        waitpid(pid, &status, 0)
    }

    /// The 4 KB spawn is a bare posix_spawn: unreaped, its child would stay a zombie that `isRunning` still counts as
    /// alive, and a launcher waiting for the game would never return (measured 2026-12-21).
    @Test("A posix_spawn'd child is reaped, so isRunning sees it end")
    func spawnedChildReaped() async throws {
        var pid: pid_t = 0
        let args: [String] = ["/bin/sh", "-c", "true"]
        let argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        #expect(posix_spawn(&pid, "/bin/sh", nil, nil, argv, nil) == 0)
        SystemProcessRunner.reapWhenDone(pid)
        let runner = SystemProcessRunner()
        for _ in 0..<100 where runner.isRunning(pid: pid) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!runner.isRunning(pid: pid))
    }

    @Test("MetalFX on a DXMT the Wine brings itself (ARM64, no overlay) asks for the spatial upscale")
    func metalFXOnOwnDXMT() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let wine = URL(fileURLWithPath: "/w/bin/wine64")
        let arm64 = BackendConfig().usingARM64Wine(name: "wine-arm", binary: wine)
        var flags = EnvFlags(); flags.metalFX = true
        let exe = try tmp.write("G/g.exe", "MZ")
        func plan(_ flags: EnvFlags, _ graphics: GraphicsBackend) throws -> LaunchPlan {
            try LaunchOrchestrator.makePlan(
                config: GameConfig(appID: 0, envFlags: flags, presence: .none), backend: arm64, graphics: graphics,
                wine: wine, gameExe: exe, prefix: tmp.url, logURL: tmp.url.appendingPathComponent("l.log"),
                sharedBottle: false)
        }
        #expect(try plan(flags, .dxmt).environment["DXMT_METALFX_SPATIAL_SWAPCHAIN"] == "1")
        #expect(try plan(EnvFlags(), .dxmt).environment["DXMT_METALFX_SPATIAL_SWAPCHAIN"] == nil)
        // D3DMetal's own switch, as on Intel.
        let gptk = try plan(flags, .gptk).environment
        #expect(gptk["DXMT_METALFX_SPATIAL_SWAPCHAIN"] == nil)
        #expect(gptk["D3DM_ENABLE_METALFX"] == "1")
    }
}
