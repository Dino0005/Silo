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

    /// A stand-in for Steam's console_log.txt, which the hand-off reads for "ready" and "not allowed yet".
    private static func makeLog() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("console_log-\(UUID().uuidString).txt")
        try? Data().write(to: url)
        return url
    }

    private static func append(_ line: String, to log: URL) {
        guard let handle = try? FileHandle(forWritingTo: log) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }

    /// `onLink` runs for every `steam://` link opened — it can write what Steam would log.
    private func handoff(_ runner: FakeProcessRunner, steam: FakeSteam, launcherExists: Bool = true,
                         startsWithLauncher: Bool = true, log: URL = makeLog(),
                         readyOnStart: Bool = true,
                         onLink: @escaping @Sendable (String, URL) -> Void = { _, _ in }) -> MacSteamHandoff {
        let launcherPath = launcher.path
        runner.onRun = { invocation in
            if invocation.arguments == [launcherPath] {
                guard startsWithLauncher else { return }
                steam.start()
                if readyOnStart { Self.append("[x] System startup time: 3.23 seconds", to: log) }
            } else if let link = invocation.arguments.first {
                onLink(link, log)
            }
        }
        return MacSteamHandoff(launcherApp: launcher, runner: runner, isSteamRunning: { steam.isRunning },
                               launcherExists: { launcherExists }, consoleLog: log,
                               poll: .milliseconds(1), timeout: .milliseconds(50), settle: .zero,
                               verifyDelay: .zero, retryDelay: .zero)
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

    @Test("A link Steam refuses as \"not allowed yet\" is sent again until it's taken")
    func retriesRefusedLink() async {
        let runner = FakeProcessRunner()
        final class Count: @unchecked Sendable { var value = 0; let lock = NSLock() }   // test double, under its lock
        let sent = Count()
        let outcome = await handoff(runner, steam: FakeSteam(running: true)) { link, log in
            let n = sent.lock.withLock { sent.value += 1; return sent.value }
            if n < 3 { Self.append("Assertion Failed: ExecuteSteamURL rungameid : not allowed yet", to: log) }
        }.play(appID: 1778820)
        #expect(outcome == .sent)
        #expect(opened(runner) == Array(repeating: ["steam://rungameid/1778820"], count: 3))
    }

    @Test("A Steam that never accepts the link ends as not ready, after a bounded number of tries")
    func givesUp() async {
        let runner = FakeProcessRunner()
        let outcome = await handoff(runner, steam: FakeSteam(running: true)) { _, log in
            Self.append("rungameid : not allowed yet", to: log)
        }.play(appID: 1)
        #expect(outcome == .notReady)
        #expect(opened(runner).count == MacSteamHandoff.maxAttempts)
    }

    @Test("Readiness and refusal are read from Steam's own log lines")
    func logLines() {
        #expect(MacSteamHandoff.isReady(log: "[2026-12-05 19:11:30] System startup time: 3.23 seconds"))
        #expect(!MacSteamHandoff.isReady(log: "[2026-12-05 19:11:28] Added HIDAPI device"))
        #expect(MacSteamHandoff.refused(log: "CSteamURLController::ExecuteSteamURL rungameid : not allowed yet"))
        #expect(!MacSteamHandoff.refused(log: "ExecuteSteamURL: \"steam://open/steam://rungameid/1778820\""))
    }

    @Test("A failing open is reported")
    func openFails() async {
        let runner = FakeProcessRunner()
        runner.defaultResult = ProcessResult(exitCode: 1)
        #expect(await handoff(runner, steam: FakeSteam(running: true)).play(appID: 1) == .failed)
    }
}
