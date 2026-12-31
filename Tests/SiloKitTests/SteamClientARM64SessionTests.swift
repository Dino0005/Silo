import Foundation
import Testing
@testable import SiloKit

/// Silo's side of Windows Steam on an ARM64 Wine: the session's ARM64 start and the Library's routing to it.
@MainActor
@Suite("Steam client on ARM64 — session + Library")
struct SteamClientARM64SessionTests {
    private let fm = FileManager.default

    private struct Fixture {
        let vm: GameLibraryViewModel
        let fake: FakeProcessRunner
        let paths: AppPaths
        let intel: SteamClientSession
    }

    private func make(_ tmp: TempDir, arm64Runtime: String? = "cx-27", emulator: X86Emulator? = nil) -> Fixture {
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let fake = FakeProcessRunner()
        let orchestrator = LaunchOrchestrator(runner: fake, linker: GraphicsLinker())
        let bottle = SteamBottle(runner: fake, session: FakeURLProtocol.makeSession(), paths: paths)
        var backend = BackendConfig(steamARM64Runtime: arm64Runtime, steamARM64Emulator: emulator)
        backend.wineBinaryPath = URL(fileURLWithPath: "/w/wine64")
        let session = SteamClientSession(bottle: bottle, orchestrator: orchestrator)
        session.updateWine(backend.wineBinaryPath)
        session.readinessTimeout = 0
        let mf = SteamClientSession(
            bottle: SteamBottle(runner: fake, paths: paths, kind: .mediaFoundation), orchestrator: orchestrator)
        mf.readinessTimeout = 0
        let vm = GameLibraryViewModel(
            bottle: bottle, discovery: DiscoveryEngine(), orchestrator: orchestrator,
            configStore: ConfigStore(paths: paths), paths: paths, backend: backend, session: session, mfSession: mf,
            provisioner: WinePrefixProvisioner(runner: fake))
        vm.makeARM64Session = { runtime, emulator in
            let arm = SteamClientSession(
                arm64: SteamClientARM64(runtime: runtime, emulator: emulator, paths: paths, runner: fake),
                bottle: SteamBottle(runner: fake, paths: paths, arm64Runtime: runtime),
                cloner: BottleCloner(runner: fake), orchestrator: orchestrator)
            arm.readinessTimeout = 0
            arm.updateWatchInterval = 0
            // Setup's warm-up collapsed, as in SteamBottleViewModelTests.
            arm.warmUpPollInterval = 0.001
            arm.warmUpTimeout = 0.005
            arm.warmUpMaxRelaunches = 0
            arm.warmUpBringUpTimeout = 0.005
            arm.warmUpCefSettleSeconds = 0.002
            arm.warmUpForceQuitSettle = 0
            return arm
        }
        return Fixture(vm: vm, fake: fake, paths: paths, intel: session)
    }

    /// An imported ARM64 runtime as `ARM64GameApp` expects it.
    private func installRuntime(_ tmp: TempDir, _ name: String = "cx-27") throws {
        let rt = "Silo/RuntimesARM64/\(name)"
        _ = try tmp.write("\(rt)/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine", "LOADER")
        _ = try tmp.write("\(rt)/lib/wine/aarch64-unix/ntdll.so", "NTDLL")
        _ = try tmp.write("\(rt)/lib/aarch64/libfreetype.6.dylib", "FT")
        _ = try tmp.write("\(rt)/share/wine/wine.inf", "INF")
        _ = try tmp.write("\(rt)/bin/wineserver-arm64", "SERVER")
    }

    @Test("No ARM64 client unless one is chosen AND installed; the same choice keeps the same session")
    func sessionFollowsTheChoice() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        #expect(make(tmp, arm64Runtime: nil).vm.arm64Session == nil)
        let f = make(tmp)
        #expect(f.vm.arm64Session == nil)   // chosen, not installed
        try installRuntime(tmp)
        let first = try #require(f.vm.arm64Session)
        #expect(f.vm.arm64Session === first)
        #expect(first.arm64?.emulator == .fex)
        var crossArch = BackendConfig(steamARM64Runtime: "cx-27", steamARM64Emulator: .crossArch)
        crossArch.wineBinaryPath = URL(fileURLWithPath: "/w/wine64")
        f.vm.updateBackend(crossArch)
        let second = try #require(f.vm.arm64Session)
        #expect(second !== first)
        #expect(second.arm64?.emulator == .crossArch)
    }

    @Test("Open Steam on ARM64 without an Intel bottle asks for the Steam setup and starts nothing")
    func needsTheIntelBottle() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        try installRuntime(tmp)
        let f = make(tmp)
        await f.vm.openSteam()
        #expect(f.vm.statusMessage?.contains(SteamClientSession.message(for: .noBottleToClone)) == true)
        #expect(f.fake.invocations.allSatisfy { !$0.detached })
    }

    @Test("Open Steam on ARM64: clone the Intel bottle, prepare it, start Steam from the 'Steam' copy")
    func opensOnARM64() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        try installRuntime(tmp)
        let f = make(tmp, emulator: .crossArch)
        try fm.createDirectory(at: f.paths.steamBottle.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        let arm = try #require(f.vm.arm64Session?.arm64)

        await f.vm.openSteam()

        let calls = f.fake.invocations
        #expect(calls.first?.arguments == ["-Rc", f.paths.steamBottle.path, arm.prefix.path])
        #expect(calls.contains { $0.arguments.starts(with: ["reg", "add"]) && $0.arguments.contains("xtajit.dll") })
        let spawn = try #require(calls.last)
        #expect(spawn.detached)
        #expect(spawn.executable == arm.loader)
        #expect(spawn.environment["WINEPREFIX"] == arm.prefix.path)
        #expect(f.fake.fourKPagesSpawns == 1)
        // The copy carries the client's name.
        #expect(fm.fileExists(atPath: arm.loader.path))
        // The Intel client was never started.
        #expect(!calls.contains { $0.detached && $0.executable.path == "/w/wine64" })
    }

    @Test("Settings → Steam bottle → Launch follows the ARM64 choice too")
    func settingsLaunchFollowsTheChoice() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        try installRuntime(tmp)
        let f = make(tmp)
        try fm.createDirectory(at: f.paths.steamBottle.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        let settings = SteamBottleViewModel(bottle: SteamBottle(runner: f.fake, paths: f.paths), session: f.intel)
        let vm = f.vm
        settings.arm64Session = { vm.arm64Session }
        let arm = try #require(vm.arm64Session?.arm64)

        await settings.launchSteam()

        let spawn = try #require(f.fake.invocations.last)
        #expect(spawn.detached)
        #expect(spawn.executable == arm.loader)
        #expect(!f.fake.invocations.contains { $0.detached && $0.executable.path == "/w/wine64" })
    }

    /// Settings → Steam's bottle controls wired to the Library's ARM64 choice, as AppEnvironment does.
    private func settings(_ f: Fixture) -> SteamBottleViewModel {
        let settings = SteamBottleViewModel(bottle: SteamBottle(runner: f.fake, paths: f.paths), session: f.intel)
        let vm = f.vm
        settings.arm64Session = { vm.arm64Session }
        settings.arm64Chosen = { vm.steamARM64Chosen }
        return settings
    }

    @Test("Set up on ARM64 without an Intel bottle: a new bottle on the ARM64 Wine, the xtajit key before any installer")
    func setUpFromScratch() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        try installRuntime(tmp)
        let f = make(tmp)
        let settings = settings(f)
        let arm = try #require(f.vm.arm64Session?.arm64)
        #expect(settings.canSetUp)   // no Intel Wine needed
        FakeURLProtocol.stub(Silo.steamInstallerURL.absoluteString, data: Data("installer".utf8))
        f.paths.createComponentMarkers(in: arm.prefix)
        let paths = f.paths
        f.fake.onRun = { inv in
            if inv.arguments.first?.hasSuffix("SteamSetup.exe") == true { paths.createWarmedSteamClient(in: arm.prefix) }
        }

        await settings.setUp()

        let calls = f.fake.invocations
        #expect(!calls.contains { $0.arguments.first == "-Rc" })   // nothing to clone
        let boot = try #require(calls.firstIndex { $0.arguments == ["wineboot", "--init"] })
        #expect(calls[boot].executable == arm.wine)
        #expect(calls[boot].environment["WINEPREFIX"] == arm.prefix.path)
        let key = try #require(calls.firstIndex { $0.arguments.starts(with: ["reg", "add"]) && $0.arguments.contains("xtajit.dll") })
        let steam = try #require(calls.firstIndex { $0.arguments.first?.hasSuffix("SteamSetup.exe") == true })
        #expect(boot < key && key < steam)
        #expect(calls[steam].executable == arm.wine)
        #expect(settings.status.contains("Steam is ready"))
        #expect(settings.steamInstalled)
        #expect(!fm.fileExists(atPath: f.paths.steamBottle.path))   // the Intel bottle was never made
        #expect(!calls.contains { $0.executable.path == "/w/wine64" })
    }

    @Test("Set up on ARM64 with an Intel bottle clones it first, then finishes what's missing")
    func setUpClonesTheIntelBottle() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        try installRuntime(tmp)
        let f = make(tmp)
        try fm.createDirectory(at: f.paths.steamBottle.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        let settings = settings(f)
        let arm = try #require(f.vm.arm64Session?.arm64)
        FakeURLProtocol.stub(Silo.steamInstallerURL.absoluteString, data: Data("installer".utf8))

        await settings.setUp()

        #expect(f.fake.invocations.first?.arguments == ["-Rc", f.paths.steamBottle.path, arm.prefix.path])
    }

    @Test("The ARM64 bottle's warmed-client check reads its own client, not the Intel bottle's")
    func warmedClientIsPerBottle() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let bottle = SteamBottle(runner: FakeProcessRunner(), paths: paths, arm64Runtime: "cx-27")
        paths.createWarmedSteamClient()
        #expect(!bottle.isClientFullyDownloaded)
        paths.createWarmedSteamClient(in: bottle.prefix)
        #expect(bottle.isClientFullyDownloaded)
    }

    @Test("Setup's warm-up on ARM64 starts Steam from the loader, under the client's emulator")
    func warmUpLaunchOnARM64() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let fake = FakeProcessRunner()
        let bottle = SteamBottle(runner: fake, paths: paths, arm64Runtime: "cx-27")
        let loader = URL(fileURLWithPath: "/rt/Steam.app/Contents/MacOS/wine")

        try await bottle.launchForUpdate(wine: URL(fileURLWithPath: "/rt/bin/wine64"),
                                         arm64: .init(loader: loader, emulator: .crossArch))

        let spawn = try #require(fake.invocations.last)
        #expect(spawn.executable == loader)
        #expect(spawn.arguments.first == bottle.steamExecutable.path)
        #expect(spawn.environment["CX_X86_EMULATOR"] == "crossarch")
        #expect(fake.fourKPagesSpawns == 1)
    }

    @Test("Onboarding counts the chosen ARM64 Wine's Steam as ready, without an Intel bottle")
    func onboardingSeesTheARM64Client() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let f = make(tmp)
        await f.vm.refreshSteamInstalled()
        #expect(!f.vm.steamInstalled)
        f.paths.createWarmedSteamClient(in: f.paths.steamBottleARM64(runtime: "cx-27"))
        await f.vm.refreshSteamInstalled()
        #expect(f.vm.steamInstalled)
        // Another runtime's bottle doesn't count.
        let other = make(tmp, arm64Runtime: "cx-other")
        await other.vm.refreshSteamInstalled()
        #expect(!other.vm.steamInstalled)
    }

    @Test("Setup's warm-up on ARM64 stops the hung bootstrapper after each update and starts Steam again, until steam.exe is 64-bit")
    func warmUpRestartsAfterEachUpdate() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        try installRuntime(tmp)
        let f = make(tmp)
        let session = try #require(f.vm.arm64Session)
        let arm = try #require(session.arm64)
        session.warmUpTimeout = 5
        let bottle = session.bottle
        let paths = f.paths
        let client = SteamBottle.arm64ClientDir(paths: paths, runtime: "cx-27")
        try fm.createDirectory(at: client, withIntermediateDirectories: true)
        try PEFixture.header(machine: 0x014c).write(to: bottle.steamExecutable)   // the 32-bit bootstrapper
        let starts = LockedBox(0)
        f.fake.onRun = { inv in
            guard inv.detached else { return }
            starts.set(starts.value + 1)
            // Each start updates and commits: the win32 client first, then the win64 one with a 64-bit steam.exe.
            paths.createWarmedSteamClient(in: paths.steamBottleARM64(runtime: "cx-27"))
            if starts.value == 1 { try? PEFixture.header(machine: 0x014c).write(to: bottle.steamExecutable) }
            else { try? PEFixture.header(machine: 0x8664).write(to: bottle.steamExecutable) }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let line = "[\(formatter.string(from: Date().addingTimeInterval(10)))] Committing NTFS transaction\n"
            try? FileManager.default.createDirectory(at: bottle.bootstrapLog.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? line.write(to: bottle.bootstrapLog, atomically: true, encoding: .utf8)
        }
        await session.warmUpUpdate { _ in }

        #expect(starts.value == 2)
        let stops = f.fake.invocations.filter { $0.arguments == ["-k"] }
        #expect(stops.count == 2)
        #expect(stops.allSatisfy { $0.environment["WINEPREFIX"] == arm.prefix.path })
    }

    @Test("Show in Finder selects the bottle, else the nearest folder of it that exists")
    func finderTarget() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let root = tmp.url.appendingPathComponent("Silo/SteamBottleARM64")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(SteamBottleViewModel.finderTarget(for: root.appendingPathComponent("cx-27")).path == root.path)
        try fm.createDirectory(at: root.appendingPathComponent("cx-27"), withIntermediateDirectories: true)
        #expect(SteamBottleViewModel.finderTarget(for: root.appendingPathComponent("cx-27")).lastPathComponent == "cx-27")
    }

    @Test("Repair opens its Wine tools in the ARM64 client's bottle, with the client's copy of the Wine")
    func repairToolsFollowTheChoice() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let f = make(tmp, arm64Runtime: nil)
        #expect(await settings(f).arm64ToolTarget() == nil)   // the Intel bottle: AppEnvironment resolves it
        try installRuntime(tmp)
        let g = make(tmp)
        let settings = settings(g)
        let arm = try #require(g.vm.arm64Session?.arm64)
        let target = try #require(await settings.arm64ToolTarget())
        #expect(target.prefix == arm.prefix)
        #expect(target.wine == arm.wine)
        #expect(fm.fileExists(atPath: arm.loader.path))   // the copy was made
        // Enabled without an Intel Wine once the ARM64 client is set up.
        #expect(!settings.canOpenWineTools)
        g.paths.createWarmedSteamClient(in: arm.prefix)
        await settings.refreshInstalled()
        #expect(settings.canOpenWineTools)
    }
}
