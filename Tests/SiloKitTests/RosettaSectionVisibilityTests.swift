import Testing
@testable import SiloKit

/// The Rosetta CPU fixes live in Silo's Intel Wine: a Steam game's settings offer them only while some way of
/// starting it still uses that Wine.
@MainActor
struct RosettaSectionVisibilityTests {
    let arm = ["wine-crossover-arm64-27.0.0.41531"]

    @Test func allIntel() {
        #expect(GameSettingsSheet.launchesOnIntelWine(gameWine: nil, macSteamEnabled: true, windowsSteamWine: nil,
                                                      installedARM64: arm))
    }

    @Test func macSteamOnARMButWindowsSteamOnIntel() {
        #expect(GameSettingsSheet.launchesOnIntelWine(gameWine: arm[0], macSteamEnabled: true, windowsSteamWine: nil,
                                                      installedARM64: arm))
    }

    @Test func bothOnARM() {
        #expect(!GameSettingsSheet.launchesOnIntelWine(gameWine: arm[0], macSteamEnabled: true,
                                                       windowsSteamWine: arm[0], installedARM64: arm))
    }

    @Test func windowsSteamOnARMWithoutMacSteam() {
        #expect(!GameSettingsSheet.launchesOnIntelWine(gameWine: nil, macSteamEnabled: false,
                                                       windowsSteamWine: arm[0], installedARM64: arm))
    }

    @Test func removedARMWineCountsAsIntel() {
        #expect(GameSettingsSheet.launchesOnIntelWine(gameWine: arm[0], macSteamEnabled: true,
                                                      windowsSteamWine: arm[0], installedARM64: []))
    }

    @Test("The ARM64 DXMT section shows when a launch of the game runs on an ARM64 Wine")
    func arm64DXMTSectionVisibility() {
        let arm = ["wine-crossover-arm64-27.0.0.41531"]
        #expect(!GameSettingsSheet.launchesOnARM64Wine(gameWine: nil, macSteamEnabled: true, windowsSteamWine: nil,
                                                      installedARM64: arm))
        #expect(GameSettingsSheet.launchesOnARM64Wine(gameWine: arm[0], macSteamEnabled: true, windowsSteamWine: nil,
                                                     installedARM64: arm))
        #expect(!GameSettingsSheet.launchesOnARM64Wine(gameWine: arm[0], macSteamEnabled: false, windowsSteamWine: nil,
                                                      installedARM64: arm))   // its Wine is only for Steam for macOS
        #expect(GameSettingsSheet.launchesOnARM64Wine(gameWine: nil, macSteamEnabled: false, windowsSteamWine: arm[0],
                                                     installedARM64: arm))
        #expect(!GameSettingsSheet.launchesOnARM64Wine(gameWine: nil, macSteamEnabled: false, windowsSteamWine: arm[0],
                                                      installedARM64: []))    // that Wine was removed
    }

    @Test("With Silo's Play sent to Steam for macOS, Windows Steam's Wine starts nothing")
    func playUsesMacSteamIgnoresWindowsSteam() {
        // Game on the Intel Wine for Steam for macOS, Windows Steam on ARM64: only the Intel Wine is used.
        #expect(!GameSettingsSheet.launchesOnARM64Wine(gameWine: nil, macSteamEnabled: true, windowsSteamWine: arm[0],
                                                      installedARM64: arm, playUsesMacSteam: true))
        #expect(GameSettingsSheet.launchesOnIntelWine(gameWine: nil, macSteamEnabled: true, windowsSteamWine: arm[0],
                                                     installedARM64: arm, playUsesMacSteam: true))
        // Game on ARM64 for Steam for macOS, Windows Steam on Intel: only ARM64 is used.
        #expect(!GameSettingsSheet.launchesOnIntelWine(gameWine: arm[0], macSteamEnabled: true, windowsSteamWine: nil,
                                                      installedARM64: arm, playUsesMacSteam: true))
        #expect(GameSettingsSheet.launchesOnARM64Wine(gameWine: arm[0], macSteamEnabled: true, windowsSteamWine: nil,
                                                     installedARM64: arm, playUsesMacSteam: true))
    }

}
