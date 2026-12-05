import Foundation
import Testing
@testable import SiloKit

@Suite("MacSteamHandoff")
struct MacSteamHandoffTests {

    /// A Steam that is running from the start, or comes up once "Steam (Silo)" is opened.
    final class FakeSteam: @unchecked Sendable {   // test double: only touched under its lock
        private let lock = NSLock()
        private var running: Bool
        init(running: Bool) { self.running = running }
        var isRunning: Bool { lock.withLock { running } }
        func start() { lock.withLock { running = true } }
    }

    private let launcher = URL(fileURLWithPath: "/Users/me/Applications/Steam (Silo).app")

    private func handoff(_ runner: FakeProcessRunner, steam: FakeSteam, launcherExists: Bool = true,
                         startsWithLauncher: Bool = true) -> MacSteamHandoff {
        if startsWithLauncher {
            runner.onRun = { invocation in
                if invocation.arguments == [self.launcher.path] { steam.start() }
            }
        }
        return MacSteamHandoff(launcherApp: launcher, runner: runner, isSteamRunning: { steam.isRunning },
                               launcherExists: { launcherExists },
                               poll: .milliseconds(1), timeout: .milliseconds(50), settle: .zero)
    }

    private func opened(_ runner: FakeProcessRunner) -> [[String]] {
        runner.invocations.filter { $0.executable.path == "/usr/bin/open" }.map(\.arguments)
    }

    @Test("With Steam running, Play sends the link straight away")
    func playWhileRunning() async {
        let runner = FakeProcessRunner()
        let outcome = await handoff(runner, steam: FakeSteam(running: true)).play(appID: 544750)
        #expect(outcome == .sent)
        #expect(opened(runner) == [["steam://rungameid/544750"]])
    }

    @Test("With Steam closed, Play opens Steam (Silo) first, then sends the link")
    func playStartsSteam() async {
        let runner = FakeProcessRunner()
        let outcome = await handoff(runner, steam: FakeSteam(running: false)).play(appID: 544750)
        #expect(outcome == .sent)
        #expect(opened(runner) == [[launcher.path], ["steam://rungameid/544750"]])
    }

    @Test("Uninstall goes to Steam's own uninstall link")
    func uninstall() async {
        let runner = FakeProcessRunner()
        _ = await handoff(runner, steam: FakeSteam(running: true)).uninstall(appID: 3764200)
        #expect(opened(runner) == [["steam://uninstall/3764200"]])
    }

    @Test("The Steam button opens Steam (Silo), or the library of a Steam already running")
    func openSteam() async {
        let closed = FakeProcessRunner()
        #expect(await handoff(closed, steam: FakeSteam(running: false)).openSteam() == .sent)
        #expect(opened(closed) == [[launcher.path]])
        let running = FakeProcessRunner()
        #expect(await handoff(running, steam: FakeSteam(running: true)).openSteam() == .sent)
        #expect(opened(running) == [["steam://open/games"]])
    }

    @Test("Without the launcher nothing is opened — never Valve's Steam.app behind Silo's back")
    func launcherMissing() async {
        let runner = FakeProcessRunner()
        let outcome = await handoff(runner, steam: FakeSteam(running: false), launcherExists: false).play(appID: 1)
        #expect(outcome == .launcherMissing)
        #expect(opened(runner).isEmpty)
    }

    @Test("Steam that never comes up times out, and the link isn't sent")
    func steamDidNotStart() async {
        let runner = FakeProcessRunner()
        let outcome = await handoff(runner, steam: FakeSteam(running: false), startsWithLauncher: false).play(appID: 1)
        #expect(outcome == .steamDidNotStart)
        #expect(opened(runner) == [[launcher.path]])
    }

    @Test("A failing open is reported")
    func openFails() async {
        let runner = FakeProcessRunner()
        runner.defaultResult = ProcessResult(exitCode: 1)
        #expect(await handoff(runner, steam: FakeSteam(running: true)).play(appID: 1) == .failed)
    }
}
