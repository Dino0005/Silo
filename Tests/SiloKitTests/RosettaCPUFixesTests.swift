import Foundation
import Testing
@testable import SiloKit

/// The per-game switch for Silo Wine patches 0038-0041 (Rosetta CPU fixes for copy protection): on by default, which
/// emits nothing (the patched Wine has them on); off emits `WINE_ROSETTA_CPUID7_OR=0`, in the game's environment AND in
/// its host's, since the host process is the game and its `ntdll.so` reads the variable when it starts.
@Suite("Rosetta CPU fixes switch")
struct RosettaCPUFixesTests {
    @Test("On by default: nothing emitted, so Wine keeps the fixes on")
    func onByDefault() {
        #expect(EnvFlags().rosettaCPUFixes)
        #expect(EnvFlags().environment()[EnvFlags.rosettaCPUFixesKey] == nil)
        #expect(LaunchOrchestrator.hostEnvironment(for: EnvFlags())[EnvFlags.rosettaCPUFixesKey] == nil)
    }

    @Test("Off: WINE_ROSETTA_CPUID7_OR=0 for the game and its host, under either backend")
    func offEmitsZero() {
        let flags = EnvFlags(rosettaCPUFixes: false)
        #expect(EnvFlags.rosettaCPUFixesKey == "WINE_ROSETTA_CPUID7_OR")
        #expect(flags.environment(graphics: .gptk)[EnvFlags.rosettaCPUFixesKey] == "0")
        #expect(flags.environment(graphics: .dxmt)[EnvFlags.rosettaCPUFixesKey] == "0")
        #expect(LaunchOrchestrator.hostEnvironment(for: flags)[EnvFlags.rosettaCPUFixesKey] == "0")
    }

    @Test("An old config reads the switch as on; it survives a round trip")
    func coding() throws {
        let old = try JSONDecoder().decode(EnvFlags.self, from: Data(#"{"syncMode":"msync"}"#.utf8))
        #expect(old.rosettaCPUFixes)
        let off = try JSONDecoder().decode(EnvFlags.self, from: JSONEncoder().encode(EnvFlags(rosettaCPUFixes: false)))
        #expect(!off.rosettaCPUFixes)
    }

    @Test("The Compatibility page in Steam shows and changes it")
    func compatibilityPage() {
        var config = GameConfig(appID: 1_778_820)
        #expect(SteamGameSettings.value(.rosettaCPUFixes, of: config) == "1")
        #expect(SteamGameSettings.set(.rosettaCPUFixes, to: "0", in: &config))
        #expect(!config.envFlags.rosettaCPUFixes)
        #expect(!SteamGameSettings.set(.rosettaCPUFixes, to: "maybe", in: &config))
        #expect(SteamCompatibilityPage.script(tools: [("silo", "Silo")], windowsOnly: [], windowsBuild: [], known: [])
            .contains("toggle('rosettaCPUFixes'"))
    }
}
