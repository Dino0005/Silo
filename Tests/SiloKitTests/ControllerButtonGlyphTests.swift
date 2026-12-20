import Testing
@testable import SiloKit

@Suite("Controller button glyphs")
struct ControllerButtonGlyphTests {
    @Test("Only a PlayStation pad's Options pill gets the three lines above it")
    func optionsPill() {
        #expect(ControllerButtonGlyph.isPlayStationOptions("capsule.portrait"))
        #expect(ControllerButtonGlyph.isPlayStationOptions("capsule.portrait.fill"))
        // macOS 27.3's name for a DualSense's Options button — not a symbol the system has.
        #expect(ControllerButtonGlyph.isPlayStationOptions("line.3.horizontal.capsule"))
        for other in ["xmark.circle", "triangle.circle", "line.3.horizontal.circle", "a.circle", "capsule"] {
            #expect(!ControllerButtonGlyph.isPlayStationOptions(other))
        }
    }

    @Test("A symbol the system lacks falls back; our Options drawing and real symbols are kept")
    func usable() {
        let has: @Sendable (String) -> Bool = { ["xmark.circle", "b.circle"].contains($0) }
        let real = ControllerButtonGlyph.usable("xmark.circle", else: "a.circle", exists: has)
        let missing = ControllerButtonGlyph.usable("no.such.symbol", else: "b.circle", exists: has)
        let none = ControllerButtonGlyph.usable(nil, else: "b.circle", exists: has)
        let options = ControllerButtonGlyph.usable("line.3.horizontal.capsule", else: "x", exists: has)
        #expect(real == "xmark.circle")
        #expect(missing == "b.circle")
        #expect(none == "b.circle")
        #expect(options == "line.3.horizontal.capsule")
        // The real check: the fallbacks Silo uses do exist.
        for name in ["a.circle", "b.circle", "y.circle", "line.3.horizontal.circle"] {
            let kept = ControllerButtonGlyph.usable(name, else: "none")
            #expect(kept == name)
        }
    }
}
