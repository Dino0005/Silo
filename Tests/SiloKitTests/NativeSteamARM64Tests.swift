import Foundation
import Testing
@testable import SiloKit

@Suite("NativeSteamARM64")
struct NativeSteamARM64Tests {
    static let runtime = "wine-crossover-arm64-27.0.0.1"

    /// An imported ARM64 Wine, the normal Wine's bridge (development folder) and the arm64 unix half.
    func setUp(_ tmp: TempDir, unixBridge: Bool = true) throws -> AppPaths {
        let paths = AppPaths(supportDir: tmp.url)
        try tmp.makeDir("RuntimesARM64/\(Self.runtime)/lib/wine")
        for file in NativeSteamBottle.bridgeFiles {
            try tmp.write("Runtimes/native-steam-bridge/\(file)", "bridge:\(file)")
        }
        if unixBridge { try tmp.write("RuntimesARM64/.bridge/aarch64-unix/lsteamclient.so", "arm64 so") }
        return paths
    }

    @Test("Only a named, installed ARM64 Wine selects the ARM64 path")
    func selection() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = try setUp(tmp)
        #expect(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1)) == nil)
        #expect(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: "wine-cx-26.3.0")) == nil)
        #expect(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: ".bridge")) == nil)
        #expect(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: "../Runtimes")) == nil)
        let arm64 = try #require(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: Self.runtime)))
        #expect(arm64.prefix.path == paths.bottlesRoot.appendingPathComponent("SteamNativeARM64/\(Self.runtime)").path)
        #expect(arm64.gameDirectory(appID: 3764200).lastPathComponent == "steam-3764200")
    }

    @Test("The bridge goes in under both names: the game's lib/wine (x64 builtins in aarch64-windows) and the Steam folder")
    func stagesBothNames() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = try setUp(tmp)
        let arm64 = try #require(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: Self.runtime)))
        let game = tmp.url.appendingPathComponent("game")
        try arm64.stageBridge(source: .devFolder(paths.nativeSteamBridgeDir), gameDirectory: game)
        func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
        for name in ["lsteamclient", "steamclient64"] {
            #expect(read(game.appendingPathComponent("lib/wine/aarch64-windows/\(name).dll"))
                    == "bridge:x86_64-windows/lsteamclient.dll")
            #expect(read(game.appendingPathComponent("lib/wine/aarch64-unix/\(name).so")) == "arm64 so")
        }
        let steam = arm64.prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam")
        #expect(read(steam.appendingPathComponent("lsteamclient.dll")) == "bridge:x86_64-windows/lsteamclient.dll")
        // No Windows Steam in the classic bottle: the lsteamclient copy stands in for Valve's file.
        #expect(read(steam.appendingPathComponent("steamclient64.dll")) == "bridge:x86_64-windows/lsteamclient.dll")
        #expect(read(arm64.prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe")) == "bridge:steam.exe")
        // Nothing goes into the imported Wine itself.
        #expect(!FileManager.default.fileExists(
            atPath: arm64.runtimeRoot.appendingPathComponent("lib/wine/x86_64-windows").path))
    }

    @Test("A 32-bit game also gets the i386 lsteamclient as the builtin steamclient, and Valve's steamclient.dll on disk")
    func stages32Bit() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = try setUp(tmp)
        let arm64 = try #require(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: Self.runtime)))
        let game = tmp.url.appendingPathComponent("game")
        func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
        // Without the i386 module in the bridge, a 32-bit game is refused rather than started without Steam.
        try? FileManager.default.removeItem(at: paths.nativeSteamBridgeDir.appendingPathComponent(NativeSteamARM64.i386Module))
        #expect(throws: NativeSteamBottle.Failure.self) {
            try arm64.stageBridge(source: .devFolder(paths.nativeSteamBridgeDir), gameDirectory: game, is32Bit: true)
        }
        try tmp.write("RuntimesARM64/.bridge/i386-windows/lsteamclient.dll", "i386 dll")
        let valve32 = paths.steamBottle.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamclient.dll")
        try FileManager.default.createDirectory(at: valve32.deletingLastPathComponent(), withIntermediateDirectories: true)
        let valve = Data([0x4D, 0x5A]) + Data(repeating: 0, count: 62) + Data("VLV 32-bit client".utf8)
        try valve.write(to: valve32)
        #expect(try arm64.stageBridge(source: .devFolder(paths.nativeSteamBridgeDir), gameDirectory: game,
                                      is32Bit: true) == false)
        for name in ["lsteamclient", "steamclient"] {
            #expect(read(game.appendingPathComponent("lib/wine/i386-windows/\(name).dll")) == "i386 dll")
        }
        #expect(read(game.appendingPathComponent("lib/wine/aarch64-unix/steamclient.so")) == "arm64 so")
        let steam = arm64.prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam")
        #expect(try Data(contentsOf: steam.appendingPathComponent("steamclient.dll")) == valve)
        // The 64-bit pieces (the stand-in steam.exe is x86_64) are staged as for any game.
        #expect(read(steam.appendingPathComponent("steam.exe")) == "bridge:steam.exe")
        #expect(NativeSteamBridge.builtinSteamclientOverrides.contains("steamclient=b"))
    }

    @Test("Games find Valve's signed steamclient64.dll on disk, from the classic bottle's Windows Steam")
    func valveClientOnDisk() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = try setUp(tmp)
        let arm64 = try #require(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: Self.runtime)))
        let valve = Data([0x4D, 0x5A]) + Data(repeating: 0, count: 62) + Data("VLV signed client".utf8)
        let source = paths.steamBottle.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamclient64.dll")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try valve.write(to: source)
        try arm64.stageBridge(source: .devFolder(paths.nativeSteamBridgeDir), gameDirectory: tmp.url.appendingPathComponent("game"))
        let staged = arm64.prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamclient64.dll")
        #expect(try Data(contentsOf: staged) == valve)

        // A Wine module there (a client already replaced) is not Valve's.
        let wine = Data([0x4D, 0x5A]) + Data(repeating: 0, count: 62) + Data("Wine builtin DLL".utf8)
        try wine.write(to: source)
        #expect(NativeSteamARM64.valveClient(in: paths) == nil)
    }

    @Test("Valve's client is loaded and routed only with patch 0006 in lsteamclient and its dependencies at hand")
    func routesValveClient() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = try setUp(tmp)
        let arm64 = try #require(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: Self.runtime)))
        let source = NativeSteamBottle.BridgeSource.devFolder(paths.nativeSteamBridgeDir)
        let game = tmp.url.appendingPathComponent("game")
        let steam = arm64.prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam")
        let windows = paths.steamBottle.appendingPathComponent("drive_c/Program Files (x86)/Steam")
        try FileManager.default.createDirectory(at: windows, withIntermediateDirectories: true)
        try (Data([0x4D, 0x5A]) + Data(repeating: 0, count: 62) + Data("VLV".utf8))
            .write(to: windows.appendingPathComponent("steamclient64.dll"))

        // The normal Wine's lsteamclient has no patch 0006: the builtin.
        #expect(try arm64.stageBridge(source: source, gameDirectory: game) == false)

        // Patch 0006 in a hand-built one in .bridge, which wins over the normal Wine's, with steam.exe likewise.
        try tmp.write("RuntimesARM64/.bridge/x86_64-windows/lsteamclient.dll", "lsc with SILO_SC64_HOOK")
        try tmp.write("RuntimesARM64/.bridge/steam.exe", "hooked steam.exe")
        // Valve's dependencies missing: still the builtin.
        #expect(try arm64.stageBridge(source: source, gameDirectory: game) == false)

        for name in NativeSteamARM64.valveDependencies {
            try Data(name.utf8).write(to: windows.appendingPathComponent(name))
        }
        #expect(try arm64.stageBridge(source: source, gameDirectory: game) == true)
        func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
        #expect(read(steam.appendingPathComponent("lsteamclient.dll")) == "lsc with SILO_SC64_HOOK")
        #expect(read(steam.appendingPathComponent("steam.exe")) == "hooked steam.exe")
        #expect(read(game.appendingPathComponent("lib/wine/aarch64-windows/lsteamclient.dll")) == "lsc with SILO_SC64_HOOK")
        for name in NativeSteamARM64.valveDependencies {
            #expect(read(steam.appendingPathComponent(name)) == name)
        }
    }

    @Test("Without the arm64 unix half nothing is staged")
    func needsUnixBridge() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = try setUp(tmp, unixBridge: false)
        let arm64 = try #require(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: Self.runtime)))
        #expect(throws: NativeSteamARM64.Failure.unixBridgeMissing(arm64.unixBridge)) {
            try arm64.stageBridge(source: .devFolder(paths.nativeSteamBridgeDir),
                                  gameDirectory: tmp.url.appendingPathComponent("game"))
        }
        #expect(!FileManager.default.fileExists(atPath: arm64.prefix.path))
    }

    @Test("Steam's registry points steam_api at the staged steamclient64.dll, imported once")
    func registry() async throws {
        let reg = NativeSteamARM64.registry
        #expect(reg.hasPrefix("REGEDIT4\r\n"))
        #expect(reg.contains(#"[HKEY_CURRENT_USER\Software\Valve\Steam\ActiveProcess]"#))
        #expect(reg.contains(#""SteamClientDll64"="C:\\Program Files (x86)\\Steam\\steamclient64.dll""#))
        #expect(reg.contains(#""EmulateModeset"="y""#))
        // winedbg kept (Wine's default, undoing v3), without its dialog.
        #expect(reg.contains(#"[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion\AeDebug]"#
                             + "\r\n" + #""Debugger"="winedbg --auto %ld %ld""#))
        #expect(reg.contains(#"[HKEY_CURRENT_USER\Software\Wine\WineDbg]"# + "\r\n" + #""ShowCrashDialog"=dword:00000000"#))

        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = try setUp(tmp)
        let arm64 = try #require(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: Self.runtime)))
        try tmp.makeDir("SteamNativeARM64/\(Self.runtime)/drive_c")
        let runner = FakeProcessRunner()
        let wine = tmp.url.appendingPathComponent("bin/wine64")
        #expect(await arm64.ensureRegistry(wine: wine, runner: runner) == "steam registry: set now")
        #expect(await arm64.ensureRegistry(wine: wine, runner: runner) == "steam registry: already set")
        #expect(runner.invocations.count == 1)
        #expect(runner.invocations.first?.arguments == ["regedit", "/S", #"C:\silo-steam-arm64.reg"#])
        // The temporary .reg file is gone.
        #expect(!FileManager.default.fileExists(
            atPath: arm64.prefix.appendingPathComponent("drive_c/silo-steam-arm64.reg").path))
    }

    @Test("A failed import is retried next launch")
    func registryRetried() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = try setUp(tmp)
        let arm64 = try #require(NativeSteamARM64(paths: paths, config: GameConfig(appID: 1, wineRuntimeName: Self.runtime)))
        try tmp.makeDir("SteamNativeARM64/\(Self.runtime)/drive_c")
        let runner = FakeProcessRunner()
        runner.queueResult(ProcessResult(exitCode: 1))
        let wine = tmp.url.appendingPathComponent("bin/wine64")
        #expect(await arm64.ensureRegistry(wine: wine, runner: runner) == "steam registry: import failed")
        #expect(await arm64.ensureRegistry(wine: wine, runner: runner) == "steam registry: set now")
    }

    @Test("lsteamclient staged as steamclient64 (and steamclient, for 32-bit games) is loaded builtin")
    func routing() {
        let url = URL(fileURLWithPath: "/tmp/steam")
        #expect(NativeSteamBridge(clientInstallPath: url).dllRouting == "steamclient=n;steamclient64=n;lsteamclient=b")
        #expect(NativeSteamBridge(clientInstallPath: url, nativeVCRuntime: ["msvcp140"], steamclientIsBuiltin: true)
            .dllRouting == "steamclient=b;steamclient64=b;lsteamclient=b;msvcp140=n,b")
    }

    @Test("GameConfig keeps the ARM64 Wine and emulator; an unknown emulator falls back to the default")
    func configCoding() throws {
        let config = GameConfig(appID: 7, wineRuntimeName: Self.runtime, x86Emulator: .crossArch)
        let back = try JSONDecoder().decode(GameConfig.self, from: JSONEncoder().encode(config))
        #expect(back.wineRuntimeName == Self.runtime)
        #expect(back.x86Emulator == .crossArch)
        let json = #"{"appID":7,"wineRuntimeName":"x","x86Emulator":"rosetta9"}"#
        let odd = try JSONDecoder().decode(GameConfig.self, from: Data(json.utf8))
        #expect(odd.wineRuntimeName == "x")
        #expect(odd.x86Emulator == nil)
        let plain = try JSONDecoder().decode(GameConfig.self, from: Data(#"{"appID":7}"#.utf8))
        #expect(plain.wineRuntimeName == nil && plain.x86Emulator == nil)
    }
}
