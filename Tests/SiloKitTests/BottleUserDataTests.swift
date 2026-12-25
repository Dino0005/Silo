import Foundation
import Testing
@testable import SiloKit

@Suite("A game's user data into a new bottle")
struct BottleUserDataTests {
    @Test("Saves and AppData come over; the new bottle's files, links and Temp are left alone")
    func importsProfiles() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let fm = FileManager.default
        let user = "drive_c/users/crossover"
        try tmp.write("intel/\(user)/Saved Games/God of War/3203383023/game.sav", "OLD-PROGRESS")
        try tmp.write("intel/\(user)/AppData/Local/Game/settings.ini", "INTEL")
        try tmp.write("intel/\(user)/AppData/Local/Temp/junk.tmp", "x")
        try tmp.write("intel/\(user)/AppData/Roaming/Kept/a.cfg", "A")
        try tmp.write("intel/\(user)/.DS_Store", "x")
        try tmp.write("intel/drive_c/users/Public/Documents/p.txt", "P")
        let outside = try tmp.makeDir("outside")
        try tmp.write("outside/secret.txt", "S")
        try fm.createSymbolicLink(at: tmp.url.appendingPathComponent("intel/\(user)/AppData/Local/Linked"),
                                  withDestinationURL: outside)
        try tmp.write("arm/\(user)/AppData/Local/Game/settings.ini", "ARM")   // the new bottle's own

        let copied = try BottleUserData.importProfiles(from: tmp.url.appendingPathComponent("intel"),
                                                       to: tmp.url.appendingPathComponent("arm"))
        let arm = tmp.url.appendingPathComponent("arm/\(user)")
        #expect(copied == 2)
        #expect(fm.contents(atPath: arm.appendingPathComponent("Saved Games/God of War/3203383023/game.sav").path)
                == Data("OLD-PROGRESS".utf8))
        #expect(fm.contents(atPath: arm.appendingPathComponent("AppData/Roaming/Kept/a.cfg").path) == Data("A".utf8))
        #expect(fm.contents(atPath: arm.appendingPathComponent("AppData/Local/Game/settings.ini").path) == Data("ARM".utf8))
        #expect(!fm.fileExists(atPath: arm.appendingPathComponent("AppData/Local/Temp/junk.tmp").path))
        #expect(!fm.fileExists(atPath: arm.appendingPathComponent("AppData/Local/Linked").path))
        #expect(!fm.fileExists(atPath: tmp.url.appendingPathComponent("arm/drive_c/users/Public").path))
    }

    @Test("A source with no users copies nothing")
    func emptySource() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        #expect(try BottleUserData.importProfiles(from: tmp.url.appendingPathComponent("none"),
                                                  to: tmp.url.appendingPathComponent("arm")) == 0)
    }
}
