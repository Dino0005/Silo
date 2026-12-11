import Testing
@testable import SiloKit

@Suite("Controller button glyphs")
struct ControllerButtonGlyphTests {
    @Test("Only a PlayStation pad's Options pill gets the three lines above it")
    func optionsPill() {
        #expect(ControllerButtonGlyph.isPlayStationOptions("capsule.portrait"))
        #expect(ControllerButtonGlyph.isPlayStationOptions("capsule.portrait.fill"))
        for other in ["xmark.circle", "triangle.circle", "line.3.horizontal.circle", "a.circle", "capsule"] {
            #expect(!ControllerButtonGlyph.isPlayStationOptions(other))
        }
    }
}
