import AppKit
import Testing
@testable import SiloKit

/// The Dashboard's choice of shadow for a title logo (`LogoTone`).
@Suite("Logo tone")
struct LogoToneTests {
    /// A 32×32 image: the left half `color`, the right half transparent.
    private func image(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { _ in
            color.setFill()
            NSRect(x: 0, y: 0, width: 16, height: 32).fill()
            return true
        }
    }

    @Test("Black ink is dark, white and saturated red are not; transparent pixels don't count")
    func tones() {
        #expect(LogoTone.isDark(image(.black)))
        #expect(LogoTone.isDark(image(NSColor(white: 0.2, alpha: 1))))
        #expect(!LogoTone.isDark(image(.white)))
        #expect(!LogoTone.isDark(image(NSColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))))
    }

    @Test("A fully transparent image is not called dark")
    func empty() {
        #expect(!LogoTone.isDark(image(.clear)))
    }
}
