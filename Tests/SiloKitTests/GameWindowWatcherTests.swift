import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import SiloKit

struct GameWindowWatcherTests {
    /// A probe that plays back `snapshots` one per poll (the last one repeats) and records the ids it was asked.
    final class Script: Sendable {
        let snapshots: [GameWindowWatcher.Snapshot]
        let calls = Mutex(0)
        let asked = Mutex<[String]>([])
        init(_ snapshots: [GameWindowWatcher.Snapshot]) { self.snapshots = snapshots }
        var probe: GameWindowWatcher.Probe {
            { ids in
                self.asked.withLock { $0 = ids }
                let i = self.calls.withLock { n in defer { n += 1 }; return n }
                return self.snapshots[min(i, self.snapshots.count - 1)]
            }
        }
    }

    private func watcher(_ script: Script, timeout: Duration = .seconds(5),
                         appear: Duration = .milliseconds(30)) -> GameWindowWatcher {
        GameWindowWatcher(timeout: timeout, appearDeadline: appear, pollInterval: .milliseconds(5),
                          probe: script.probe)
    }

    @Test func bundleIdentifiersCoverHostAndARM64Copy() {
        let ids = GameWindowWatcher.bundleIdentifiers(forGameID: "209000")
        #expect(ids == [GameHostBundle.bundleIDPrefix + "209000", GameHostBundle.gameAppIDPrefix + "209000"])
    }

    @Test func returnsOnceTheWindowShows() async {
        let script = Script([.init(running: false, hasWindow: false), .init(running: true, hasWindow: false),
                             .init(running: true, hasWindow: true)])
        #expect(await watcher(script).waitForWindow(gameID: "42") == .window)
        #expect(script.calls.withLock { $0 } == 3)
        #expect(script.asked.withLock { $0 } == GameWindowWatcher.bundleIdentifiers(forGameID: "42"))
    }

    @Test func givesUpWhenNoProcessEverAppears() async {
        let script = Script([.init(running: false, hasWindow: false)])
        #expect(await watcher(script).waitForWindow(gameID: "42") == .noProcess)
    }

    @Test func runningWithoutAWindowTimesOut() async {
        let script = Script([.init(running: true, hasWindow: false)])
        #expect(await watcher(script, timeout: .milliseconds(40), appear: .milliseconds(10))
            .waitForWindow(gameID: "42") == .timedOut)
    }

    @Test func helperWindowsDontCount() {
        #expect(!GameWindowWatcher.isGameSized(CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(GameWindowWatcher.isGameSized(CGRect(x: 0, y: 0, width: 1280, height: 720)))
    }
}
