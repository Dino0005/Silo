import Foundation

/// The library's Play, Steam button and Uninstall handed to **macOS Steam** — the "Use Steam for macOS in Silo" option
/// (user, 2026-12-05). Windows Steam in the bottle and macOS Steam share one library, so with the option on every Steam
/// game goes through macOS Steam: no fallback to the bottle's client.
///
/// Steam is opened through "Steam (Silo)" when it isn't running, never by Silo directly: Steam inherits the launcher's
/// privacy grant (without it Steam Input's virtual gamepad isn't created) and starts with Silo's library inside. The
/// `steam://` link follows once the client is up — the same sequence as a start from the Games app
/// (`Scripts/game-loader`: wait for `steam_osx`, then a few seconds, then the link).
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
    }

    let launcherApp: URL
    private let runner: ProcessRunning
    private let isSteamRunning: @Sendable () -> Bool
    private let launcherExists: @Sendable () -> Bool
    private let poll: Duration
    private let timeout: Duration
    private let settle: Duration

    public init(launcherApp: URL, runner: ProcessRunning = SystemProcessRunner(),
                isSteamRunning: @escaping @Sendable () -> Bool = { MacSteamProcess.isRunning() },
                launcherExists: (@Sendable () -> Bool)? = nil,
                poll: Duration = .seconds(1), timeout: Duration = .seconds(120), settle: Duration = .seconds(3)) {
        self.launcherApp = launcherApp
        self.runner = runner
        self.isSteamRunning = isSteamRunning
        self.launcherExists = launcherExists ?? { FileManager.default.fileExists(atPath: launcherApp.path) }
        self.poll = poll
        self.timeout = timeout
        self.settle = settle
    }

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

    /// Starts Steam through the launcher when needed, then hands it `link`.
    func send(_ link: String) async -> Outcome {
        if !isSteamRunning() {
            let started = await startSteam()
            guard started == .sent else { return started }
            try? await Task.sleep(for: settle)
        }
        return await open(link) ? .sent : .failed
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
