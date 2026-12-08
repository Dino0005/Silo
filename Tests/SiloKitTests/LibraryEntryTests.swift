import Foundation
import Testing
@testable import SiloKit

@Suite("LibraryEntry")
struct LibraryEntryTests {

    private func steam(_ appID: Int, _ name: String) -> SteamApp {
        SteamApp(appID: appID, name: name, installDir: name, stateFlags: StateFlags(rawValue: 4),
                 sizeOnDisk: 0, libraryPath: URL(fileURLWithPath: "/lib"))
    }

    private func manual(_ name: String) -> ManualGame {
        ManualGame(name: name, executablePath: URL(fileURLWithPath: "/g/\(name).exe"))
    }

    @Test("All merges both kinds into one alphabetical list")
    func allMergesAlphabetically() {
        let entries = LibraryEntry.merged(
            steam: [steam(1, "Devil May Cry 5"), steam(2, "TEKKEN 8")],
            manual: [manual("God of War"), manual("Batman Arkham Knight")],
            filter: .all)
        #expect(entries.map(\.name) == ["Batman Arkham Knight", "Devil May Cry 5", "God of War", "TEKKEN 8"])
    }

    @Test("The comparison ignores case")
    func caseInsensitive() {
        let entries = LibraryEntry.merged(steam: [steam(1, "UNCHARTED")], manual: [manual("batman")],
                                          filter: .all)
        #expect(entries.map(\.name) == ["batman", "UNCHARTED"])
    }

    @Test("Steam keeps only Steam games, Non-Steam only manual ones")
    func kindFilters() {
        let s = [steam(1, "B")], m = [manual("A")]
        #expect(LibraryEntry.merged(steam: s, manual: m, filter: .steam).map(\.id) == ["steam-1"])
        #expect(LibraryEntry.merged(steam: s, manual: m, filter: .nonSteam).map(\.id)
                == ["manual-\(m[0].id.uuidString)"])
    }

    @Test("Equal names keep a stable order")
    func stableTies() {
        let m = manual("Same")
        let first = LibraryEntry.merged(steam: [steam(7, "Same")], manual: [m], filter: .all)
        let again = LibraryEntry.merged(steam: [steam(7, "Same")], manual: [m], filter: .all)
        #expect(first.map(\.id) == again.map(\.id))
        #expect(first.count == 2)
    }

    @Test("Raw values are persisted — they must not change")
    func rawValues() {
        #expect(LibraryKindFilter.allCases.map(\.rawValue) == ["all", "steam", "nonSteam", "recent"])
    }

    @Test("Recent puts played games of both kinds first, newest first, name on a tie; never played last")
    func recent() {
        let never = steam(1, "Never Played"), old = steam(2, "Old"), tieB = steam(3, "B Tie")
        let fresh = manual("Fresh"), tieA = manual("A Tie"), added = manual("Just Added")
        let t = Date(timeIntervalSince1970: 1_000_000)
        let dates: [String: Date] = [
            LibraryEntry.steam(old).id: t,
            LibraryEntry.manual(fresh).id: t.addingTimeInterval(500),
            LibraryEntry.steam(tieB).id: t.addingTimeInterval(100),
            LibraryEntry.manual(tieA).id: t.addingTimeInterval(100),
        ]
        let entries = LibraryEntry.merged(steam: [never, old, tieB], manual: [fresh, tieA, added], filter: .recent,
                                          lastPlayed: { dates[$0.id] })
        let names = entries.map(\.name)
        #expect(names == ["Fresh", "A Tie", "B Tie", "Old", "Just Added", "Never Played"])
    }

    @Test("Without play dates, Recent lists every game by name — and the other filters ignore the dates")
    func recentWithoutDates() {
        let s = [steam(1, "B")], m = [manual("A")]
        #expect(LibraryEntry.merged(steam: s, manual: m, filter: .recent).map(\.name) == ["A", "B"])
        let backwards = LibraryEntry.merged(steam: s, manual: m, filter: .all,
                                            lastPlayed: { $0.name == "B" ? Date() : .distantPast })
        #expect(backwards.map(\.name) == ["A", "B"])
    }
}
