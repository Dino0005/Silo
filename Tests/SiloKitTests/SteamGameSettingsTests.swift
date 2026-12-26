import Foundation
import JavaScriptCore
import Testing
@testable import SiloKit

struct SteamGameSettingsTests {
    @Test("The page gets every saved game's values, with the backend Automatic learned only when it still applies")
    func snapshot() throws {
        var state = AppState()
        state.backend.gptkRuntimeName = "GPTK-4"
        var tekken = state.config(for: 1778820); tekken.graphics = .dxmt
        var gow = state.config(for: 1593500); gow.learnedBackend = .dxmt; gow.learnedUnderRuntime = "GPTK-4"
        var old = state.config(for: 7); old.learnedBackend = .dxmt; old.learnedUnderRuntime = "GPTK-3"
        state.upsert(tekken); state.upsert(gow); state.upsert(old)
        let js = SteamGameSettings.snapshotScript(state: state, mediaFoundation: true)
        #expect(js.contains(#""1778820":{"advertiseAVX":"#))
        #expect(js.contains(#""graphics":"dxmt","is32":"0","learned":"","mediaFoundationNative":"0","metalBackend":"auto""#))
        #expect(js.contains(#""graphics":"auto","is32":"0","learned":"DXMT""#))
        #expect(js.contains(#""mediaFoundation":true"#))
        #expect(js.contains(#""defaults":{"#))
        #expect(js.hasPrefix("String(!!(window.__siloCompat && window.__siloCompat.setSettings"))
    }

    @Test("Changes from the page: read, applied to their own game, invalid ones skipped")
    func changes() throws {
        let reply = #"[{"appid":391220,"key":"graphics","value":"dxmt"},{"appid":391220,"key":"graphics","value":"bogus"},{"appid":391220,"key":"nope","value":"1"},{"appid":5,"key":"graphics","value":"gptk"}]"#
        let all = SteamGameSettings.changes(fromReply: reply)
        #expect(all.count == 4)
        #expect(SteamGameSettings.changes(fromReply: "not json").isEmpty)
        var config = AppState().config(for: 391220)
        let lines = SteamGameSettings.apply(all, to: &config)
        #expect(lines == ["settings 391220: graphics = dxmt"])
        #expect(config.graphics == .dxmt)
        // Every field round-trips through the page's text values.
        var edited = AppState().config(for: 1)
        let flips: [SteamGameSettings.Change] = [
            .init(appid: 1, key: "syncMode", value: "esync"), .init(appid: 1, key: "advertiseAVX", value: "0"),
            .init(appid: 1, key: "metalHUD", value: "1"), .init(appid: 1, key: "metalFX", value: "1"),
            .init(appid: 1, key: "dxr", value: "1"), .init(appid: 1, key: "metalBackend", value: "metal3"),
            .init(appid: 1, key: "depthFix", value: "1"), .init(appid: 1, key: "disableHidraw", value: "1"),
            .init(appid: 1, key: "mediaFoundationNative", value: "1"), .init(appid: 1, key: "dxr", value: "yes"),
        ]
        #expect(SteamGameSettings.apply(flips, to: &edited).count == 9)   // "yes" isn't a bit
        let f = edited.envFlags
        #expect(f.syncMode == .esync && !f.advertiseAVX && f.metalHUD && f.metalFX && f.dxr && f.metalBackend == .metal3)
        #expect(f.depthFix && f.disableHidraw && f.mediaFoundationNative)
        for field in SteamGameSettings.Field.allCases {
            #expect(SteamGameSettings.set(field, to: SteamGameSettings.value(field, of: edited), in: &edited))
        }
    }

    @Test("The game's Wine, x86 emulator and ARM64 DXMT: the same values as Silo's sheet, with the ARM64 Wines listed")
    func wineAndEmulator() throws {
        var state = AppState()
        state.backend.wineRuntimeName = "wine-cx-26.3.0"
        var game = state.config(for: 2651280)
        game.wineRuntimeName = "wine-crossover-arm64-27.0.0.41531"; game.x86Emulator = .crossArch
        state.upsert(game)
        let js = SteamGameSettings.snapshotScript(state: state, mediaFoundation: false,
                                                  arm64Wines: ["wine-crossover-arm64-27.0.0.41531"])
        #expect(js.contains(#""arm64Wines":["wine-crossover-arm64-27.0.0.41531"]"#))
        #expect(js.contains(#""defaultWine":"wine-cx-26.3.0""#))
        #expect(js.contains(#""wine":"wine-crossover-arm64-27.0.0.41531","x86Emulator":"crossArch""#))
        // Unset reads as Silo's Wine and FEX.
        let plain = AppState().config(for: 1)
        #expect(SteamGameSettings.value(.wine, of: plain) == "")
        #expect(SteamGameSettings.value(.x86Emulator, of: plain) == "fex")
        var config = AppState().config(for: 1)
        let lines = SteamGameSettings.apply([
            .init(appid: 1, key: "wine", value: "wine-crossover-arm64-27.0.0.41531"),
            .init(appid: 1, key: "x86Emulator", value: "crossArch"),
            .init(appid: 1, key: "arm64DXMT", value: "wine"),
            .init(appid: 1, key: "wine", value: "../wine"), .init(appid: 1, key: "wine", value: ".bridge"),
            .init(appid: 1, key: "x86Emulator", value: "rosetta"),
        ], to: &config)
        #expect(lines.count == 3)
        #expect(config.wineRuntimeName == "wine-crossover-arm64-27.0.0.41531")
        #expect(config.x86Emulator == .crossArch && config.envFlags.arm64DXMT == .wine)
        // Back to the default Wine.
        #expect(SteamGameSettings.set(.wine, to: "", in: &config) && config.wineRuntimeName == nil)
    }

    @Test("The injected page script parses as JavaScript")
    func pageScriptParses() throws {
        let js = SteamCompatibilityPage.script(tools: [(name: SiloCompatTool.name, display: "Silo")], windowsOnly: [], windowsBuild: [])
        let context = try #require(JSContext())
        // Wrapped in a function that is never called: only the syntax is checked, nothing of Steam's is needed.
        let result = context.evaluateScript("(function(){ return function(){\n" + js + "\n}; })(); 'ok'")
        #expect(context.exception == nil, "\(context.exception?.toString() ?? "")")
        #expect(result?.toString() == "ok")
    }

    @Test("The page script knows Silo's tool and carries the Silo section")
    func pageScript() {
        let js = SteamCompatibilityPage.script(tools: [(name: SiloCompatTool.name, display: "Silo")], windowsOnly: [], windowsBuild: [])
        #expect(js.contains("S.siloTool = '\(SiloCompatTool.name)';"))
        for needle in ["S.setSettings = ", "S.takeChanges = ", "S.changes.push({ appid, key, value })", "picker('metalBackend'", "picker('wine'", "picker('x86Emulator'", "picker('arm64DXMT'", "S.arm64Wines = ", "toggle('mediaFoundationNative'", "data-silo-settings"] {
            #expect(js.contains(needle), "\(needle)")
        }
    }
}
