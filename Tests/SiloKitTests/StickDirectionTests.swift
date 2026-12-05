import Testing
@testable import SiloKit

@Suite("StickDirection")
struct StickDirectionTests {

    @Test("A light push doesn't count; past the press threshold it does")
    func pressThreshold() {
        #expect(StickDirection.none.next(x: 0.4) == .none)
        #expect(StickDirection.none.next(x: -0.5) == .none)
        #expect(StickDirection.none.next(x: 0.7) == .right)
        #expect(StickDirection.none.next(x: -0.9) == .left)
    }

    @Test("Hysteresis: a held direction lasts until the stick comes back inside the release zone")
    func hysteresis() {
        // Between release (0.35) and press (0.6): stays held, and doesn't start from centre.
        #expect(StickDirection.right.next(x: 0.45) == .right)
        #expect(StickDirection.none.next(x: 0.45) == .none)
        #expect(StickDirection.left.next(x: -0.45) == .left)
        // Back inside: released.
        #expect(StickDirection.right.next(x: 0.2) == .none)
        #expect(StickDirection.left.next(x: -0.1) == .none)
    }

    @Test("Flicked straight across, it turns without a stop in between")
    func reversal() {
        #expect(StickDirection.right.next(x: -0.8) == .left)
        #expect(StickDirection.left.next(x: 0.8) == .right)
    }

    @Test("Steps: left -1, centre 0, right +1")
    func steps() {
        #expect([StickDirection.left, .none, .right].map(\.step) == [-1, 0, 1])
    }
}
