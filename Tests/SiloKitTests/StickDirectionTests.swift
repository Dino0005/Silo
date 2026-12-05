import Testing
import GameController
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

@Suite("ControllerBattery")
struct ControllerBatteryTests {

    @Test("Unknown state is no reading; the level becomes a rounded percentage")
    func reading() {
        #expect(ControllerBattery(level: 0, state: .unknown) == nil)
        #expect(ControllerBattery(level: 0.734, state: .discharging)?.percent == 73)
        #expect(ControllerBattery(level: 1.2, state: .full)?.percent == 100)
        #expect(ControllerBattery(level: 0.5, state: .charging)?.charging == true)
        #expect(ControllerBattery(level: 0.5, state: .discharging)?.charging == false)
    }

    @Test("The symbol follows the nearest quarter, and the bolt while charging")
    func symbols() {
        func symbol(_ level: Float, _ state: GCDeviceBattery.State = .discharging) -> String? {
            ControllerBattery(level: level, state: state)?.symbol
        }
        #expect(symbol(0.95) == "battery.100percent")
        #expect(symbol(0.70) == "battery.75percent")
        #expect(symbol(0.50) == "battery.50percent")
        #expect(symbol(0.20) == "battery.25percent")
        #expect(symbol(0.05) == "battery.0percent")
        #expect(symbol(0.30, .charging) == "battery.100percent.bolt")
    }
}
