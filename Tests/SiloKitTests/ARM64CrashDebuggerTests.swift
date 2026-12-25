import Foundation
import Testing
@testable import SiloKit

@Suite("Wine's crash debugger on ARM64 launches")
struct ARM64CrashDebuggerTests {
    @Test("off on CrossArchitecture only; FEX keeps winedbg for its report in the log")
    func perEmulator() {
        #expect(X86Emulator.crossArch.crashDebuggerOverride == "winedbg.exe=d")
        #expect(X86Emulator.fex.crashDebuggerOverride == nil)
    }

    @Test("appended after the game's own overrides, nothing added for nil")
    func appends() {
        var flags = EnvFlags()
        flags.appendDLLOverride(nil)
        #expect(flags.extra["WINEDLLOVERRIDES"] == nil)
        flags.appendDLLOverride("winedbg.exe=d")
        #expect(flags.extra["WINEDLLOVERRIDES"] == "winedbg.exe=d")
        flags.extra["WINEDLLOVERRIDES"] = "foo=d"
        flags.appendDLLOverride("winedbg.exe=d")
        #expect(flags.extra["WINEDLLOVERRIDES"] == "foo=d;winedbg.exe=d")
    }

    @Test("a Windows-Steam game reports the emulator it runs on (32-bit always FEX)")
    func gameLaunchEmulator() {
        #expect(SteamClientARM64.gameLaunch(graphics: .gptk, gameEmulator: .crossArch, clientEmulator: .fex,
                                            is32Bit: false).emulator == .crossArch)
        #expect(SteamClientARM64.gameLaunch(graphics: .gptk, gameEmulator: .crossArch, clientEmulator: .fex,
                                            is32Bit: true).emulator == .fex)
    }

    @Test("an ARM64 launch plan (no overlay) carries the override into WINEDLLOVERRIDES")
    func reachesThePlan() throws {
        var backend = BackendConfig()
        backend.wineBinaryPath = URL(fileURLWithPath: "/a/bin/wine64")   // ARM64: no GPTK/DXMT lib dirs
        var cfg = GameConfig(appID: 1659420)
        cfg.envFlags.extra["CX_X86_EMULATOR"] = "crossarch"
        cfg.envFlags.appendDLLOverride(X86Emulator.crossArch.crashDebuggerOverride)
        let env = try LaunchOrchestrator.makePlan(
            config: cfg, backend: backend, graphics: .gptk, gameExe: URL(fileURLWithPath: "/g/u4.exe"),
            prefix: URL(fileURLWithPath: "/p"), logURL: URL(fileURLWithPath: "/l.log"), sharedBottle: false).environment
        #expect(env["WINEDLLOVERRIDES"]?.split(separator: ";").contains("winedbg.exe=d") == true)
    }
}
