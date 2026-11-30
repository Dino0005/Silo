import Foundation
import Testing
@testable import SiloKit

/// `DualSenseOptions`: the game's DualSense options for Silo's Wine, written before each Steam launch.
@Suite("DualSense options")
struct DualSenseOptionsTests {
    @Test("Every key is written, defaults too: a Bluetooth pad as wired, rumble on the motors, no XInput")
    func defaults() {
        #expect(DualSenseOptions.lines(for: EnvFlags()) == ["bluetooth=wired", "rumble=motors", "xinput=off", "pad_as=dualsense",
                                                              "lightbar=default"])
        var flags = EnvFlags()
        flags.dualSenseBluetoothAsWired = false
        flags.dualSenseRumbleOnActuators = true
        flags.dualSenseAsXInput = true
        flags.dualSenseAsDualShock4 = true
        flags.dualSenseLightbar = "#FFC800"
        #expect(DualSenseOptions.lines(for: flags) == ["bluetooth=off", "rumble=haptics", "xinput=pad", "pad_as=dualshock4",
                                                       "lightbar=ffc800"])
    }

    @Test("The game's file is replaced at each launch; pad.conf is written once and then left as it is")
    func write() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let folder = DualSenseOptions.folder(supportDir: tmp.url)
        #expect(folder.path.hasSuffix("/DualSense"))
        var flags = EnvFlags()
        flags.dualSenseRumbleOnActuators = true
        #expect(DualSenseOptions.write(flags, appID: 1_659_420, folder: folder)
                == "dualsense: bluetooth=wired, rumble=haptics, xinput=off, pad_as=dualsense, lightbar=default")
        let game = try String(contentsOf: folder.appendingPathComponent("pad.d/1659420.conf"), encoding: .utf8)
        #expect(game.hasSuffix("bluetooth=wired\nrumble=haptics\nxinput=off\npad_as=dualsense\nlightbar=default\n"))
        #expect(game.hasPrefix("#") && !game.components(separatedBy: "\n")[0].contains("="))   // a comment, never a setting
        let every = folder.appendingPathComponent("pad.conf")
        #expect(try String(contentsOf: every, encoding: .utf8).hasSuffix("bluetooth=wired\n"))
        try Data("bluetooth=off\n".utf8).write(to: every)
        flags.dualSenseRumbleOnActuators = false
        DualSenseOptions.write(flags, appID: 1_659_420, folder: folder)
        #expect(try String(contentsOf: every, encoding: .utf8) == "bluetooth=off\n")   // the user's own stays
        #expect(try String(contentsOf: folder.appendingPathComponent("pad.d/1659420.conf"), encoding: .utf8)
                    .contains("rumble=motors"))
    }

    @Test("DualSense as XInput also tells Silo's lsteamclient to report it to Steam Input, in the game and its host")
    func steamInputKey() {
        #expect(EnvFlags().environment()[EnvFlags.steamInputDualSenseKey] == nil)
        #expect(EnvFlags(dualSenseAsXInput: true).environment()[EnvFlags.steamInputDualSenseKey] == "1")
        #expect(LaunchOrchestrator.hostEnvironment(for: EnvFlags(dualSenseAsXInput: true))[EnvFlags.steamInputDualSenseKey] == "1")
        #expect(LaunchOrchestrator.hostEnvironment(for: EnvFlags(advertiseAVX: false)).isEmpty)
    }

    @Test("A light bar colour is six hex digits; anything else is the default blue")
    func lightbarColour() {
        #expect(DualSenseOptions.lightbarHex("ff0000") == "ff0000")
        #expect(DualSenseOptions.lightbarHex("#00FF80") == "00ff80")
        #expect(DualSenseOptions.lightbarHex("") == nil)
        #expect(DualSenseOptions.lightbarHex("red") == nil)
        #expect(DualSenseOptions.lightbarHex("12345") == nil)
    }

    @Test("Old configs read the DualSense options as their defaults, and the Compatibility page carries them")
    func decodingAndPage() throws {
        let old = try JSONDecoder().decode(EnvFlags.self, from: Data(#"{"syncMode":"msync"}"#.utf8))
        #expect(old.dualSenseBluetoothAsWired && !old.dualSenseRumbleOnActuators && !old.dualSenseAsXInput
                && !old.dualSenseAsDualShock4 && old.dualSenseLightbar.isEmpty)
        var config = GameConfig(appID: 1_778_820)
        #expect(SteamGameSettings.set(.dualSenseAsXInput, to: "1", in: &config))
        #expect(config.envFlags.dualSenseAsXInput)
        #expect(SteamGameSettings.value(.dualSenseBluetoothAsWired, of: config) == "1")
        #expect(SteamGameSettings.set(.dualSenseAsDualShock4, to: "1", in: &config))
        #expect(config.envFlags.dualSenseAsDualShock4)
    }

    @Test("The Compatibility page sets the light bar colour, clears it, and refuses what isn't a colour")
    func lightbarFromThePage() {
        var config = GameConfig(appID: 208_650)
        #expect(SteamGameSettings.value(.dualSenseLightbar, of: config) == "")
        #expect(SteamGameSettings.set(.dualSenseLightbar, to: "FF8000", in: &config))
        #expect(config.envFlags.dualSenseLightbar == "ff8000")
        #expect(SteamGameSettings.value(.dualSenseLightbar, of: config) == "ff8000")
        #expect(!SteamGameSettings.set(.dualSenseLightbar, to: "orange", in: &config))
        #expect(config.envFlags.dualSenseLightbar == "ff8000")
        #expect(SteamGameSettings.set(.dualSenseLightbar, to: "", in: &config))
        #expect(config.envFlags.dualSenseLightbar.isEmpty)
    }
}
