import Testing
@testable import SiloKit

@Suite("Details sheet layout")
struct GameDetailSheetLayoutTests {
    @Test("The header's height comes from the sheet's width, not from the space the scroll bar leaves")
    func heroHeight() {
        #expect(GameDetailSheetLayout.contentWidth == 520)
        // A Steam header (460 × 215) is sized for the width left with a scroll bar (505).
        #expect(GameDetailSheetLayout.heroHeight(aspect: 460.0 / 215.0) == 236)
        // A square cover gets a square box; a broken aspect can't make the box taller than four times the width.
        #expect(GameDetailSheetLayout.heroHeight(aspect: 1) == 505)
        #expect(GameDetailSheetLayout.heroHeight(aspect: 0) == 2020)
    }

    @Test("The scroll bar shows only when more than the bottom margin is out of sight")
    func scrollBar() {
        #expect(!GameDetailSheetLayout.showsScrollBar(overflow: -50))   // fits
        #expect(!GameDetailSheetLayout.showsScrollBar(overflow: 12))    // only the empty margin is past the edge
        #expect(!GameDetailSheetLayout.showsScrollBar(overflow: 20))
        #expect(GameDetailSheetLayout.showsScrollBar(overflow: 21))     // real content is hidden
    }
}
