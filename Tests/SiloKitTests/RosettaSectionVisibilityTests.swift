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
}
