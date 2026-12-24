import Foundation
import Testing
@testable import SiloKit

/// The Windows Steam client's own bottle on an ARM64 Wine (`SteamClientARM64`) and the step-1 plumbing it rests on.
@Suite("Steam client on ARM64")
struct SteamClientARM64Tests {
    private let fm = FileManager.default

    private func client(_ tmp: TempDir, _ runner: FakeProcessRunner, emulator: X86Emulator = .fex)
        -> (SteamClientARM64, AppPaths) {
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        return (SteamClientARM64(runtime: "cx-27", emulator: emulator, paths: paths, runner: runner), paths)
    }

    /// A runtime whose wine.inf has a known mtime, and the bin/wine64 Wine tools are run from.
    private func wine(_ tmp: TempDir, infDate: Date) throws -> URL {
        let inf = try tmp.write("rt/share/wine/wine.inf", "INF")
        try fm.setAttributes([.modificationDate: infDate], ofItemAtPath: inf.path)
        return try tmp.write("rt/bin/wine64", "LOADER")
    }

    private func systemReg(emulator: String?) -> String {
        var text = "WINE REGISTRY Version 2\n\n[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion] 1700000000\n@=\"x\"\n\n"
        if let emulator { text += "[Software\\\\Microsoft\\\\Wow64\\\\x86] 1700000000\n#time=1\n@=\"\(emulator)\"\n\n" }
        return text + "[Software\\\\Wine] 1700000000\n@=\"y\"\n"
    }

    @Test("Paths: its own bottle per runtime, beside the Intel one, and a 'steam-client' Wine copy")
    func paths() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (client, paths) = client(tmp, FakeProcessRunner())
        #expect(client.prefix.path == paths.bottlesRoot.appendingPathComponent("SteamBottleARM64/cx-27").path)
        #expect(client.prefix != paths.steamBottle)
        #expect(client.runtimeRoot.path == paths.runtimesARM64Dir.appendingPathComponent("cx-27").path)
        #expect(client.appDirectory == ARM64GameApp.directory(runtimesARM64Dir: paths.runtimesARM64Dir,
                                                              runtime: "cx-27", gameID: "steam-client"))
        #expect(client.loader == ARM64GameApp.loader(in: client.appDirectory))
    }

    @Test("SteamBottle on an ARM64 runtime works in that bottle, with its own log; the Intel one is unchanged")
    func steamBottlePaths() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let fake = FakeProcessRunner()
        let intel = SteamBottle(runner: fake, paths: paths)
        let arm = SteamBottle(runner: fake, paths: paths, arm64Runtime: "cx-27")
        #expect(intel.prefix == paths.steamBottle)
        #expect(intel.steamExecutable == paths.steamBottleExe)
        #expect(arm.prefix == paths.steamBottleARM64(runtime: "cx-27"))
        #expect(arm.steamExecutable == paths.steamBottleARM64(runtime: "cx-27")
            .appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe"))
        #expect(paths.steamBottleARM64Log != paths.steamBottleLog(.standard))
    }

    @Test("BackendConfig keeps the ARM64 Steam choice and decodes old or bad values tolerantly")
    func backendConfig() throws {
        let original = BackendConfig(steamARM64Runtime: "cx-27", steamARM64Emulator: .crossArch)
        let decoded = try JSONDecoder().decode(BackendConfig.self, from: JSONEncoder().encode(original))
        #expect(decoded.steamARM64Runtime == "cx-27")
        #expect(decoded.steamARM64Emulator == .crossArch)
        let old = try JSONDecoder().decode(BackendConfig.self, from: Data("{}".utf8))
        #expect(old.steamARM64Runtime == nil && old.steamARM64Emulator == nil)
        let bad = try JSONDecoder().decode(BackendConfig.self,
                                           from: Data(#"{"steamARM64Runtime":"x","steamARM64Emulator":"rosetta"}"#.utf8))
        #expect(bad.steamARM64Runtime == "x" && bad.steamARM64Emulator == nil)
    }

    @Test("Wow64\\x86 is read from system.reg text")
    func wow64Parse() {
        #expect(SteamClientARM64.wow64X86Emulator(systemReg: systemReg(emulator: "wow64cpu.dll")) == "wow64cpu.dll")
        #expect(SteamClientARM64.wow64X86Emulator(systemReg: systemReg(emulator: "xtajit.dll")) == "xtajit.dll")
        #expect(SteamClientARM64.wow64X86Emulator(systemReg: systemReg(emulator: nil)) == nil)
        #expect(SteamClientARM64.wow64X86Emulator(systemReg: "") == nil)
        // A subkey of x86 is not the key itself.
        let sub = "[Software\\\\Microsoft\\\\Wow64\\\\x86\\\\Other] 1\n@=\"nope.dll\"\n"
        #expect(SteamClientARM64.wow64X86Emulator(systemReg: sub) == nil)
    }

    @Test("A bottle made by the Intel Wine gets the update (Mono/Gecko off), the xtajit key, then the bottle stopped")
    func prepareIntelMadeBottle() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let fake = FakeProcessRunner()
        let (client, _) = client(tmp, fake)
        let wine = try wine(tmp, infDate: Date(timeIntervalSince1970: 1_800_000_000))
        try fm.createDirectory(at: client.prefix.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try "1700000000\n".write(to: client.prefix.appendingPathComponent(".update-timestamp"), atomically: true, encoding: .utf8)
        try systemReg(emulator: "wow64cpu.dll").write(to: client.prefix.appendingPathComponent("system.reg"),
                                                      atomically: true, encoding: .utf8)

        let done = try await client.prepareBottle(wine: wine)

        #expect(done.count == 2)
        let calls = fake.invocations
        #expect(calls.map(\.arguments) == [
            ["wineboot", "-u"],
            ["reg", "add", #"HKLM\Software\Microsoft\Wow64\x86"#, "/ve", "/d", "xtajit.dll", "/f"],
            ["-k"],
            ["-w"],
        ])
        #expect(calls[0].executable == wine)
        #expect(calls[0].environment["WINEDLLOVERRIDES"] == Silo.winePrefixInitOverrides)
        #expect(calls[0].environment["WINEPREFIX"] == client.prefix.path)
        #expect(calls[2].executable == WineRuntimeLayout(wineBinary: wine).wineserver)
        #expect(calls[3].executable == WineRuntimeLayout(wineBinary: wine).wineserver)
    }

    @Test("A prepared bottle costs no Wine call")
    func preparedBottleIsSkipped() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let fake = FakeProcessRunner()
        let (client, _) = client(tmp, fake)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let wine = try wine(tmp, infDate: date)
        try fm.createDirectory(at: client.prefix.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try "1800000000\n".write(to: client.prefix.appendingPathComponent(".update-timestamp"), atomically: true, encoding: .utf8)
        try systemReg(emulator: "XtaJit.dll").write(to: client.prefix.appendingPathComponent("system.reg"),
                                                    atomically: true, encoding: .utf8)

        #expect(try await client.prepareBottle(wine: wine).isEmpty)
        #expect(fake.invocations.isEmpty)
    }

    @Test("A failed update stops before Steam, with the step named")
    func failedUpdate() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let fake = FakeProcessRunner()
        fake.queueResult(ProcessResult(exitCode: 3))
        let (client, _) = client(tmp, fake)
        let wine = try wine(tmp, infDate: Date(timeIntervalSince1970: 1_800_000_000))
        try fm.createDirectory(at: client.prefix, withIntermediateDirectories: true)
        try "1700000000\n".write(to: client.prefix.appendingPathComponent(".update-timestamp"), atomically: true, encoding: .utf8)

        await #expect(throws: SteamClientARM64.Failure.stepFailed(step: "wineboot -u", status: 3)) {
            try await client.prepareBottle(wine: wine)
        }
        #expect(fake.invocations.count == 1)
    }

    @Test("The bottle is cloned from the Intel one once, and never without it")
    func ensureBottle() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let fake = FakeProcessRunner()
        let (client, paths) = client(tmp, fake)
        let cloner = BottleCloner(runner: fake)

        await #expect(throws: SteamClientARM64.Failure.noBottleToClone) { try await client.ensureBottle(cloner: cloner) }
        #expect(fake.invocations.isEmpty)

        try fm.createDirectory(at: paths.steamBottle.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        #expect(try await client.ensureBottle(cloner: cloner))
        let copy = try #require(fake.invocations.first)
        #expect(copy.executable.path == "/bin/cp")
        #expect(copy.arguments == ["-Rc", paths.steamBottle.path, client.prefix.path])

        // Once the ARM64 bottle exists it is used as it is.
        try fm.createDirectory(at: client.prefix.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        #expect(try await client.ensureBottle(cloner: cloner) == false)
        #expect(fake.invocations.count == 1)
    }

    @Test("Steam starts from the 'Steam' copy's loader; CrossArchitecture by name and on 4 KB pages")
    func launch() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let wine = tmp.url.appendingPathComponent("copy/bin/wine64")
        for emulator in X86Emulator.allCases {
            let fake = FakeProcessRunner()
            let client = SteamClientARM64(runtime: "cx-27", emulator: emulator, paths: paths, runner: fake)
            let bottle = SteamBottle(runner: fake, paths: paths, arm64Runtime: "cx-27")
            _ = try await bottle.launchSteam(wine: wine, arm64: client.launch)
            let spawn = try #require(fake.lastInvocation)
            #expect(spawn.executable == client.loader)
            #expect(spawn.arguments.first == bottle.steamExecutable.path)   // rootless: no `explorer /desktop=`
            #expect(!spawn.arguments.contains("explorer"))
            #expect(spawn.environment["WINEPREFIX"] == client.prefix.path)
            #expect(spawn.environment["CX_X86_EMULATOR"] == emulator.cxValue)
            #expect(spawn.environment["WINEDLLOVERRIDES"] == Silo.winePrefixInitOverrides)
            #expect(spawn.environment["CX_ALT_LOADER_SOCKET"] == nil)
            #expect(spawn.logURL == paths.steamBottleARM64Log)
            #expect(fake.fourKPagesSpawns == (emulator == .crossArch ? 1 : 0))
        }
    }

    @Test("The Intel client still starts as before")
    func intelLaunchUnchanged() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let fake = FakeProcessRunner()
        let wine = tmp.url.appendingPathComponent("rt/bin/wine64")
        _ = try await SteamBottle(runner: fake, paths: paths).launchSteam(wine: wine)
        let spawn = try #require(fake.lastInvocation)
        #expect(spawn.executable == wine)
        #expect(Array(spawn.arguments.prefix(2)) == ["explorer", "/desktop=Silo,\(SteamBottle.desktopGeometry)"])
        #expect(spawn.environment["CX_X86_EMULATOR"] == nil)
        #expect(spawn.environment["WINEDLLOVERRIDES"] == nil)
        #expect(fake.fourKPagesSpawns == 0)
    }

    @Test("A game started with this client: its own Wine copy, apart from the Steam-for-macOS one")
    func gameCopy() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (client, paths) = client(tmp, FakeProcessRunner())
        let dir = client.gameDirectory(appID: 3764200)
        #expect(dir.path.hasPrefix(paths.runtimesARM64Dir.appendingPathComponent(".games/cx-27").path))
        #expect(dir.lastPathComponent == "winsteam-3764200")
        #expect(dir.lastPathComponent != NativeSteamARM64.gameID(3764200))
        #expect(dir != client.appDirectory)
    }

    @Test("A game's launch: the Wine's backend; the game's emulator, else the client's; a 32-bit game always on FEX")
    func gameLaunch() {
        let gptkFEX = SteamClientARM64.gameLaunch(graphics: .gptk, gameEmulator: nil, clientEmulator: .fex, is32Bit: false)
        #expect(gptkFEX.environment == ["CX_GRAPHICS_BACKEND": "d3dmetal"])
        #expect(!gptkFEX.fourKPages)

        let dxmtCross = SteamClientARM64.gameLaunch(graphics: .dxmt, gameEmulator: nil, clientEmulator: .crossArch,
                                                    is32Bit: false)
        #expect(dxmtCross.environment == ["CX_GRAPHICS_BACKEND": "dxmt", "CX_X86_EMULATOR": "crossarch"])
        #expect(dxmtCross.fourKPages)

        // RE9: CrossArchitecture in its settings, the client on FEX.
        let game = SteamClientARM64.gameLaunch(graphics: .gptk, gameEmulator: .crossArch, clientEmulator: .fex,
                                               is32Bit: false)
        #expect(game.environment["CX_X86_EMULATOR"] == "crossarch")
        #expect(game.fourKPages)
        let gameFEX = SteamClientARM64.gameLaunch(graphics: .gptk, gameEmulator: .fex, clientEmulator: .crossArch,
                                                  is32Bit: false)
        #expect(gameFEX.environment["CX_X86_EMULATOR"] == nil)
        #expect(!gameFEX.fourKPages)

        let old = SteamClientARM64.gameLaunch(graphics: .dxmt, gameEmulator: .crossArch, clientEmulator: .crossArch,
                                              is32Bit: true)
        #expect(old.environment == ["CX_GRAPHICS_BACKEND": "dxmt"])
        #expect(!old.fourKPages)
    }
}
