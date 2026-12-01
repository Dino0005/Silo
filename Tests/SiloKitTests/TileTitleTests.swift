import Testing
@testable import SiloKit

/// `TileStyle.displayTitle`: hyphens inside words don't break, so a wrapped title keeps "Spider-Man" whole.
struct TileTitleTests {
    @Test func aHyphenInsideAWordBecomesNonBreaking() {
        #expect(TileStyle.displayTitle("Marvel’s Spider-Man Remastered") == "Marvel’s Spider\u{2011}Man Remastered")
        #expect(TileStyle.displayTitle("F1-2026") == "F1\u{2011}2026")
    }

    @Test func otherHyphensAndTitlesStayAsTheyAre() {
        #expect(TileStyle.displayTitle("Batman - Arkham Knight") == "Batman - Arkham Knight")
        #expect(TileStyle.displayTitle("-Title-") == "-Title-")
        #expect(TileStyle.displayTitle("God of War") == "God of War")
        #expect(TileStyle.displayTitle("") == "")
    }
}
