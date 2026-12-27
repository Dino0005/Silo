import Foundation
import Testing
@testable import SiloKit

struct FEXx87Tests {
    @Test("A 32-bit game on an ARM64 Wine gets FEX's x87 in doubles, unless it is off or the game sets it itself")
    func applied() {
        var flags = EnvFlags()
        #expect(flags.fexX87ReducedPrecision)                       // on by default
        let addedFor32 = flags.applyFEXx87(is32Bit: true)
        #expect(addedFor32)
        #expect(flags.extra[EnvFlags.fexX87ReducedPrecisionKey] == "1")

        var x64 = EnvFlags()
        let addedFor64 = x64.applyFEXx87(is32Bit: false)
        #expect(!addedFor64)
        #expect(x64.extra.isEmpty)

        var off = EnvFlags(fexX87ReducedPrecision: false)
        let addedWhenOff = off.applyFEXx87(is32Bit: true)
        #expect(!addedWhenOff)
        #expect(off.extra.isEmpty)

        var own = EnvFlags(extra: [EnvFlags.fexX87ReducedPrecisionKey: "0"])
        let addedOverOwn = own.applyFEXx87(is32Bit: true)
        #expect(!addedOverOwn)
        #expect(own.extra[EnvFlags.fexX87ReducedPrecisionKey] == "0")
    }

    @Test("The option is not part of the ordinary environment: Intel launches never see it")
    func notInEnvironment() {
        #expect(EnvFlags().environment()[EnvFlags.fexX87ReducedPrecisionKey] == nil)
    }

    @Test("Saved and read back; a config without it reads as on")
    func codable() throws {
        let off = EnvFlags(fexX87ReducedPrecision: false)
        let data = try JSONEncoder().encode(off)
        #expect(try JSONDecoder().decode(EnvFlags.self, from: data).fexX87ReducedPrecision == false)
        let legacy = try JSONDecoder().decode(EnvFlags.self, from: Data("{}".utf8))
        #expect(legacy.fexX87ReducedPrecision)
    }

    @Test("The Steam page edits it like Silo's sheet")
    func pageField() {
        var config = AppState().config(for: 209000)
        #expect(SteamGameSettings.value(.fexX87ReducedPrecision, of: config) == "1")
        #expect(SteamGameSettings.set(.fexX87ReducedPrecision, to: "0", in: &config))
        #expect(!config.envFlags.fexX87ReducedPrecision)
    }
}
