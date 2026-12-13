import Foundation
import Testing
@testable import SiloKit

/// "DEP from the game's executable" (Silo Wine patch 0045, `WINE_NX_EXE_ONLY=1`): off by default, on by default only
/// for Batman: Arkham Origins, an explicit choice wins; offered for 32-bit games only.
@Suite("DEP from the game's executable")
struct NoExecFromExeTests {
    static let arkhamOrigins = 209_000

    @Test("Silo's default: on for Arkham Origins only, nothing emitted until resolved")
    func defaults() {
        #expect(EnvFlags().noExecFromExeOnly == nil)
        #expect(EnvFlags().environment()[EnvFlags.noExecFromExeOnlyKey] == nil)
        #expect(NoExecFromExe.isOn(EnvFlags(), steamAppID: Self.arkhamOrigins))
        #expect(!NoExecFromExe.isOn(EnvFlags(), steamAppID: 1_778_820))
        #expect(!NoExecFromExe.isOn(EnvFlags(), steamAppID: nil))
    }

    @Test("An explicit choice wins over the default, both ways")
    func explicitChoice() {
        #expect(!NoExecFromExe.isOn(EnvFlags(noExecFromExeOnly: false), steamAppID: Self.arkhamOrigins))
        #expect(NoExecFromExe.isOn(EnvFlags(noExecFromExeOnly: true), steamAppID: 1_778_820))
        #expect(NoExecFromExe.isOn(EnvFlags(noExecFromExeOnly: true), steamAppID: nil))
    }

    @Test("Resolved on: WINE_NX_EXE_ONLY=1 for the game and its host, under either backend; resolved off: nothing")
    func environment() {
        let on = NoExecFromExe.resolved(EnvFlags(), steamAppID: Self.arkhamOrigins)
        #expect(EnvFlags.noExecFromExeOnlyKey == "WINE_NX_EXE_ONLY")
        #expect(on.environment(graphics: .dxmt)[EnvFlags.noExecFromExeOnlyKey] == "1")
        #expect(on.environment(graphics: .gptk)[EnvFlags.noExecFromExeOnlyKey] == "1")
        #expect(LaunchOrchestrator.hostEnvironment(for: on)[EnvFlags.noExecFromExeOnlyKey] == "1")
        let off = NoExecFromExe.resolved(EnvFlags(), steamAppID: 1_778_820)
        #expect(off.noExecFromExeOnly == false)
        #expect(off.environment()[EnvFlags.noExecFromExeOnlyKey] == nil)
        #expect(LaunchOrchestrator.hostEnvironment(for: off)[EnvFlags.noExecFromExeOnlyKey] == nil)
    }

    @Test("The plan of a launch carries it")
    func plan() throws {
        let config = GameConfig(appID: Self.arkhamOrigins,
                                envFlags: NoExecFromExe.resolved(EnvFlags(), steamAppID: Self.arkhamOrigins))
        let plan = try LaunchOrchestrator.makePlan(
            config: config, backend: BackendConfig(), graphics: .dxmt, wine: URL(fileURLWithPath: "/w/bin/wine"),
            gameExe: URL(fileURLWithPath: "/g/BatmanOrigins.exe"), prefix: URL(fileURLWithPath: "/p"),
            logURL: URL(fileURLWithPath: "/l.log"))
        #expect(plan.environment[EnvFlags.noExecFromExeOnlyKey] == "1")
    }

    @Test("Unset stays unset through config.json; an explicit choice survives; an old config reads unset")
    func coding() throws {
        let old = try JSONDecoder().decode(EnvFlags.self, from: Data(#"{"syncMode":"msync"}"#.utf8))
        #expect(old.noExecFromExeOnly == nil)
        let unset = try JSONEncoder().encode(EnvFlags())
        #expect(!String(decoding: unset, as: UTF8.self).contains("noExecFromExeOnly"))
        for choice in [true, false] {
            let back = try JSONDecoder().decode(EnvFlags.self,
                                                from: JSONEncoder().encode(EnvFlags(noExecFromExeOnly: choice)))
            #expect(back.noExecFromExeOnly == choice)
        }
        let config = try JSONDecoder().decode(GameConfig.self, from: JSONEncoder().encode(
            GameConfig(appID: Self.arkhamOrigins, executableIs32Bit: true)))
        #expect(config.executableIs32Bit == true)
        #expect(try JSONDecoder().decode(GameConfig.self, from: Data(#"{"appID":1}"#.utf8)).executableIs32Bit == nil)
    }

    @Test("The Compatibility page in Steam shows the resolved value, changes it, and knows which games are 32-bit")
    func compatibilityPage() {
        var config = GameConfig(appID: Self.arkhamOrigins)
        #expect(SteamGameSettings.value(.noExecFromExeOnly, of: config) == "1")
        #expect(SteamGameSettings.set(.noExecFromExeOnly, to: "0", in: &config))
        #expect(config.envFlags.noExecFromExeOnly == false)
        #expect(SteamGameSettings.value(.noExecFromExeOnly, of: config) == "0")
        #expect(!SteamGameSettings.set(.noExecFromExeOnly, to: "maybe", in: &config))
        #expect(SteamGameSettings.value(.noExecFromExeOnly, of: GameConfig(appID: 1_778_820)) == "0")

        var state = AppState()
        state.games = [GameConfig(appID: Self.arkhamOrigins), GameConfig(appID: 10, executableIs32Bit: true),
                       GameConfig(appID: 20, executableIs32Bit: false), GameConfig(appID: 30)]
        let script = SteamGameSettings.snapshotScript(state: state, mediaFoundation: false)
        #expect(script.contains(#""209000":{"#))
        for (id, is32) in [(209_000, "1"), (10, "1"), (20, "0"), (30, "0")] {
            let start = script.range(of: "\"\(id)\":{")!
            let entry = script[start.upperBound...].prefix { $0 != "}" }
            #expect(entry.contains("\"is32\":\"\(is32)\""), "\(id)")
        }
        #expect(SteamCompatibilityPage.script(tools: [("silo", "Silo")], windowsOnly: [], windowsBuild: [], known: [])
            .contains("toggle('noExecFromExeOnly'"))
    }
}
