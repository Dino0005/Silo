import Foundation

/// The library's Play, Steam button and Uninstall handed to **macOS Steam** — the "Use Steam for macOS in Silo" option
/// (user, 2026-12-05). Windows Steam in the bottle and macOS Steam share one library, so with the option on every Steam
/// game goes through macOS Steam: no fallback to the bottle's client.
///
/// Steam is opened through "Steam (Silo)" when it isn't running, never by Silo directly: Steam inherits the launcher's
/// privacy grant (without it Steam Input's virtual gamepad isn't created) and starts with Silo's library inside.
///
/// The link waits for Steam to be READY, not just running: measured 2026-12-05, TEKKEN 8's `rungameid` sent 3 s after
/// `steam_osx` appeared was refused — `ExecuteSteamURL rungameid : not allowed yet` in `logs/console_log.txt` — and
/// Steam logged `System startup time:` a second later. So after starting Steam the hand-off waits for that line, and
/// after every link it reads the log again and sends once more if Steam refused it.
public struct MacSteamHandoff: Sendable {
    /// The option's switch (Settings → Steam for macOS); it applies only while Steam for macOS itself is on.
    public static let optionKey = "playViaMacSteam"

    public enum Outcome: Equatable, Sendable {
        /// The link went to Steam.
        case sent
        /// "Steam (Silo)" isn't installed: Settings → Steam for macOS sets it up.
        case launcherMissing
        /// Steam didn't come up in time.
        case steamDidNotStart
        /// `open` failed.
        case failed
        /// Steam kept refusing the link ("not allowed yet") however long it was given.
        case notReady
    }

    let launcherApp: URL
    private let runner: ProcessRunning
    private let isSteamRunning: @Sendable () -> Bool
    private let launcherExists: @Sendable () -> Bool
    private let poll: Duration
    private let timeout: Duration
    private let settle: Duration
    /// macOS Steam's `logs/console_log.txt`: where it says it's ready, and whether it took a link.
    private let consoleLog: URL
    /// How long Steam is given to log a refusal after a link, and the pause before sending it again.
    private let verifyDelay: Duration
    private let retryDelay: Duration
    static let maxAttempts = 5

    public init(launcherApp: URL, runner: ProcessRunning = SystemProcessRunner(),
                isSteamRunning: @escaping @Sendable () -> Bool = { MacSteamProcess.isRunning() },
                launcherExists: (@Sendable () -> Bool)? = nil,
                consoleLog: URL = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/Steam/logs/console_log.txt"),
                poll: Duration = .seconds(1), timeout: Duration = .seconds(120), settle: Duration = .seconds(1),
                verifyDelay: Duration = .seconds(2), retryDelay: Duration = .seconds(3)) {
        self.launcherApp = launcherApp
        self.runner = runner
        self.isSteamRunning = isSteamRunning
        self.launcherExists = launcherExists ?? { FileManager.default.fileExists(atPath: launcherApp.path) }
        self.consoleLog = consoleLog
        self.poll = poll
        self.timeout = timeout
        self.settle = settle
        self.verifyDelay = verifyDelay
        self.retryDelay = retryDelay
    }

    /// Pure: Steam's log says it finished starting (signed in, its URL handler open).
    static func isReady(log: String) -> Bool { log.contains("System startup time:") }
    /// Pure: Steam's log says it refused a link because it wasn't ready.
    static func refused(log: String) -> Bool { log.contains("not allowed yet") }

    /// Pure: the links Silo sends.
    static func playURL(appID: Int) -> String { "steam://rungameid/\(appID)" }
    static func uninstallURL(appID: Int) -> String { "steam://uninstall/\(appID)" }
    static let libraryURL = "steam://open/games"

    public func play(appID: Int) async -> Outcome { await send(Self.playURL(appID: appID)) }
    public func uninstall(appID: Int) async -> Outcome { await send(Self.uninstallURL(appID: appID)) }

    /// The toolbar's Steam button: opens Steam (Silo), or brings a running Steam to its library.
    public func openSteam() async -> Outcome {
        if isSteamRunning() { return await open(Self.libraryURL) ? .sent : .failed }
        return await startSteam()
    }

    /// Starts Steam through the launcher when needed, waits until it's ready, then hands it `link` — again if Steam
    /// refuses it for not being ready yet.
    func send(_ link: String) async -> Outcome {
        if !isSteamRunning() {
            let mark = logSize()
            let started = await startSteam()
            guard started == .sent else { return started }
            await waitUntilReady(since: mark)
            try? await Task.sleep(for: settle)
        }
        for attempt in 1...Self.maxAttempts {
            let mark = logSize()
            guard await open(link) else { return .failed }
            try? await Task.sleep(for: verifyDelay)
            guard Self.refused(log: logText(since: mark)) else { return .sent }
            if attempt < Self.maxAttempts { try? await Task.sleep(for: retryDelay) }
        }
        return .notReady
    }

    /// Waits (up to `timeout`) for Steam's log to say it finished starting. Without a log line in time, the link is
    /// sent anyway: the refusal check after it covers a Steam that still isn't ready.
    private func waitUntilReady(since mark: UInt64) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !Self.isReady(log: logText(since: mark)), clock.now < deadline {
            try? await Task.sleep(for: poll)
        }
    }

    private func logSize() -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: consoleLog.path))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// What Steam wrote to its log after `mark` (all of it if the log was rotated and is now shorter).
    private func logText(since mark: UInt64) -> String {
        guard let handle = try? FileHandle(forReadingFrom: consoleLog) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size >= mark ? mark : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    /// Opens "Steam (Silo)" and waits for Steam's client to run.
    private func startSteam() async -> Outcome {
        guard launcherExists() else { return .launcherMissing }
        guard await open(launcherApp.path) else { return .failed }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !isSteamRunning() {
            guard clock.now < deadline else { return .steamDidNotStart }
            try? await Task.sleep(for: poll)
        }
        return .sent
    }

    private func open(_ target: String) async -> Bool {
        let result = try? await runner.run(executable: URL(fileURLWithPath: "/usr/bin/open"), arguments: [target],
                                           environment: [:], currentDirectory: nil)
        return result?.succeeded == true
    }
}
