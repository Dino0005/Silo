import Foundation

/// One launch's worth of alt-loader setup: the per-game host `.app`, the registry gate, and the socket
/// Wine hands the new process over on.
///
/// **What this buys:** the process that ends up owning the game's macOS window is our own bundled host,
/// so Mission Control and Stage Manager show the game's icon instead of a blank sheet (measured, and
/// confirmed on screen 2026-09-23). See `GameHostBundle` and `AltLoaderWhitelist` for the two halves,
/// and `STATUS.md` for how the protocol was established.
///
/// **Always-on by design, with one global escape hatch.** There is deliberately no per-game setting: a
/// toggle would ask the user to understand a Wine internal to get an icon. `SILO_DISABLE_ALTLOADER=1`
/// turns the whole thing off if a game ever misbehaves — a per-game opt-out is worth adding only if a
/// real game demands it, not before.
///
/// **Every step degrades to "launch the old way".** No host in the bundle (a `swift run` dev build), an
/// unwritable `HostApps` dir, a registry import that fails, `open` refusing: `prepare` returns `nil`,
/// the caller sets no `CX_ALT_LOADER_SOCKET`, and Wine starts the game exactly as it does today. The
/// icon is cosmetic and must never be able to stop a game from starting.
public struct AltLoaderSession: Sendable {
    private let runner: ProcessRunning
    private let environment: [String: String]
    private let temporaryDirectory: URL
    private let socketWaitTimeout: Duration

    /// - Parameters:
    ///   - environment: where the host path and the kill switch are read from. Injectable so a test can
    ///     hand over a fake host without mutating the process environment.
    ///   - temporaryDirectory: where the hand-over socket is created.
    ///   - socketWaitTimeout: how long `prepare` waits for the host to `bind`. Zero means "don't wait",
    ///     which is what the unit tests use — no real host binds there.
    public init(runner: ProcessRunning,
                environment: [String: String] = ProcessInfo.processInfo.environment,
                temporaryDirectory: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
                socketWaitTimeout: Duration = .seconds(5)) {
        self.runner = runner
        self.environment = environment
        self.temporaryDirectory = temporaryDirectory
        self.socketWaitTimeout = socketWaitTimeout
    }

    /// What a launch needs in order to be handed to a host: the identity the window will carry, and
    /// where the per-game bundles live. Passing `nil` instead of a `Target` is how a caller opts out.
    public struct Target: Sendable {
        /// Shown as the process name and the bundle's `CFBundleName`.
        public let gameName: String
        /// Stable per-game token — a Steam app ID, or a manual game's UUID string.
        public let gameID: String
        /// Normally `AppPaths.hostAppsDir`.
        public let hostAppsDir: URL
        /// The game's `silo://play/…` link, written into the host bundle so that opening the bundle from
        /// outside Silo (Play in the Games app, Finder, Launchpad) asks Silo to launch the game.
        public let playLink: SiloDeepLink?

        public init(gameName: String, gameID: String, hostAppsDir: URL, playLink: SiloDeepLink? = nil) {
            self.gameName = gameName
            self.gameID = gameID
            self.hostAppsDir = hostAppsDir
            self.playLink = playLink
        }
    }

    /// Set to `1` to disable the alt loader entirely, for the whole app.
    static let disableFlag = "SILO_DISABLE_ALTLOADER"

    /// `/usr/bin/open`, so the host is started **by LaunchServices** — which is what gives it the bundle
    /// identity the window inherits. Launching the executable directly does NOT work: measured on
    /// CrossOver's own helper, which starts and then sits there (2026-09-20).
    static let openTool = URL(fileURLWithPath: "/usr/bin/open")

    /// The hard limit on an `AF_UNIX` path: `sockaddr_un.sun_path` is 104 bytes on Darwin, one of which
    /// is the terminator. **Exceeding it does not fail — it truncates**, and a truncated bind produces a
    /// socket under a *different* name than the one Wine connects to, so Wine falls back to `fork()` and
    /// the window stays icon-less. Measured 2026-09-24 on a manual game: the per-user `TMPDIR` (49 bytes)
    /// plus a 36-char UUID plus `silo-altloader-.sock` came to 105 — two bytes over, silently.
    static let maxSocketPathLength = 103

    /// Make a host still waiting on `socket` quit: connect and hang up at once. The host reads the request
    /// type first, finds none, and returns (`host.c`: "nessun tipo") — it exits instead of lingering as a
    /// Dock tile until its wait runs out. A host that has already adopted its process removed the file
    /// when it accepted, and a stale file has no listener, so neither is touched.
    /// - Returns: whether a waiting host was there to dismiss.
    @discardableResult
    static func dismissWaitingHost(at socket: URL) -> Bool {
        let path = Array(socket.path.utf8)
        guard path.count <= maxSocketPathLength else { return false }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path) }   // zero-filled: terminated
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return connected == 0
    }

    /// Where a launch's hand-over socket lives. One per game, under the per-user temp dir (never `/tmp`:
    /// a world-writable path would let a local squatter receive the fds Wine passes, including the
    /// wineserver socket). A stale file from a crashed run is simply overwritten — the host `unlink`s it
    /// before binding.
    ///
    /// The name is kept **short on purpose**, because of `maxSocketPathLength`: a readable head from the
    /// id plus a hash of the whole id, which keeps it unique for ids that share a prefix (manual games'
    /// UUIDs do not, but a Steam app id and a UUID starting with the same digits could).
    public static func socketPath(forGameID id: String, temporaryDirectory: URL) -> URL {
        let safe = bundleSafe(id)
        let head = String(safe.prefix(8))
        return temporaryDirectory.appendingPathComponent("silo-al-\(head)-\(shortHash(id)).sock")
    }

    /// FNV-1a, 64-bit, as 16 hex digits. Not a cryptographic need: this only has to keep two games'
    /// sockets apart, and be the same value on every launch of the same game.
    private static func shortHash(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return String(h, radix: 16)
    }

    /// Why a hand-over could not be prepared — written into the game's log, so a launch that went the old way
    /// says so (a silent one cost a hung, window-less Batman on 2026-11-30, the first launch after a Wine
    /// reinstall, while Wine was updating the bottle).
    public enum Failure: Error, Sendable, Equatable {
        case disabled
        case noHost
        case bundleNotWritten
        /// `nil`: wine could not be run at all.
        case registryImportFailed(exitCode: Int32?)
        case socketPathTooLong
        case openFailed(exitCode: Int32?)
        case hostDidNotBind

        /// Whether another attempt could go differently. A disabled or missing host, or a path that cannot
        /// fit, fails the same way every time; the rest can be a passing state of the bottle or the system.
        public var isRetryable: Bool {
            switch self {
            case .disabled, .noHost, .socketPathTooLong: false
            case .bundleNotWritten, .registryImportFailed, .openFailed, .hostDidNotBind: true
            }
        }

        public var logText: String {
            switch self {
            case .disabled: "disabled (\(AltLoaderSession.disableFlag)=1)"
            case .noHost: "no host binary in Silo's bundle"
            case .bundleNotWritten: "could not write the host bundle"
            case .registryImportFailed(let code):
                "the registry import failed (\(code.map { "wine exit code \($0)" } ?? "wine did not run"))"
            case .socketPathTooLong: "the socket path is too long"
            case .openFailed(let code):
                "open could not start the host (\(code.map { "exit code \($0)" } ?? "did not run"))"
            case .hostDidNotBind: "the host did not get ready within the wait"
            }
        }
    }

    /// Prepare the hand-over and return the socket to publish as `CX_ALT_LOADER_SOCKET`, or `nil` to
    /// launch the old way. `prepareGame` is the same with the reason when there is no socket.
    ///
    /// - Parameters:
    ///   - gameName: shown as the process name and the bundle's `CFBundleName`.
    ///   - gameID: stable per-game token (Steam app ID, or a manual game's UUID).
    ///   - gameExe: the Windows executable; its **base name** is what goes in the whitelist, because
    ///     that is what Wine matches on (`AltLoaderWhitelist.exeName`).
    ///   - iconICO: the exe's icon from `PEIcon`, if any.
    ///   - playLink: the game's `silo://play/…` link for the bundle (see `GameHostBundle.playLink`).
    ///   - syncMode: the sync mode the game will launch with. The registry import's wineserver is still
    ///     up when the game starts, so it must match (see `Silo.syncWineEnvironment`): `.msync` in the
    ///     shared Steam bottle, the game's own setting in a manual game's isolated bottle.
    public func prepare(
        gameName: String,
        gameID: String,
        gameExe: URL,
        iconICO: Data?,
        playLink: SiloDeepLink? = nil,
        prefix: URL,
        wine: URL,
        hostAppsDir: URL,
        syncMode: SyncMode = .msync,
        hostEnvironment: [String: String] = [:],
        serverEnvironment: [String: String] = [:],
        alsoWhitelisted: [URL] = [],
        fileManager: FileManager = .default
    ) async -> URL? {
        try? await prepareGame(
            gameName: gameName, gameID: gameID, gameExe: gameExe, iconICO: iconICO, playLink: playLink,
            prefix: prefix, wine: wine, hostAppsDir: hostAppsDir, syncMode: syncMode,
            hostEnvironment: hostEnvironment, serverEnvironment: serverEnvironment,
            alsoWhitelisted: alsoWhitelisted, fileManager: fileManager
        ).get()
    }

    public func prepareGame(
        gameName: String,
        gameID: String,
        gameExe: URL,
        iconICO: Data?,
        playLink: SiloDeepLink? = nil,
        prefix: URL,
        wine: URL,
        hostAppsDir: URL,
        syncMode: SyncMode = .msync,
        hostEnvironment: [String: String] = [:],
        serverEnvironment: [String: String] = [:],
        alsoWhitelisted: [URL] = [],
        fileManager: FileManager = .default
    ) async -> Result<URL, Failure> {
        // Gate Wine's hand-over to THIS exe. Without it the socket is consumed by the first process the
        // prefix creates — on a cold bottle `wineboot.exe --init`, which owns no window (measured).
        // `alsoWhitelisted`: further exes of which exactly one will run (a launcher's possible children).
        await prepare(
            bundle: GameHostBundle(name: gameName, id: gameID, playLink: playLink),
            whitelist: ([gameExe] + alsoWhitelisted).map { AltLoaderWhitelist.exeName(for: $0.lastPathComponent) },
            iconICO: iconICO, socketID: gameID, syncMode: syncMode, hostEnvironment: hostEnvironment,
            serverEnvironment: serverEnvironment,
            prefix: prefix, wine: wine, hostAppsDir: hostAppsDir, fileManager: fileManager)
    }

    /// The Steam client's hand-over: the bottle's `steamwebhelper` — the process that owns Steam's
    /// window — goes to a host bundle named "Steam", carrying Steam's icon and no games category (see
    /// `GameHostBundle.category`).
    ///
    /// - Parameters:
    ///   - webHelperName: the exe name Wine will see for the window-owning webhelper (`argv[0]` of its
    ///     command line, which is what Wine matches): `steamwebhelper_orig` when Silo's wrapper sits in
    ///     front of it — the wrapper itself is `steamwebhelper`, owns no window, and must NOT take the
    ///     one-shot host — and `steamwebhelper` when the runtime ships no wrapper.
    ///     See `SteamBottle.webHelperHostExeName(wine:)`.
    ///   - clientID: per-bottle token, so the normal and the Media Foundation bottle get a bundle and a
    ///     socket each.
    ///   - steamIconICO: `steam.exe`'s icon, if it could be read.
    ///   - activate: bring the host — and so Steam's window — to the front. `open` activates by default, which
    ///     is right when the user asked for Steam; when Steam is only being started for a game, it would cover
    ///     the game coming up, so the host is opened in the background instead (`open -g`).
    public func prepareSteamClient(
        clientID: String,
        webHelperName: String,
        steamIconICO: Data?,
        activate: Bool = true,
        prefix: URL,
        wine: URL,
        hostAppsDir: URL,
        fileManager: FileManager = .default
    ) async -> URL? {
        try? await prepare(
            bundle: GameHostBundle(name: "Steam", id: clientID, category: nil),
            whitelist: [webHelperName], iconICO: steamIconICO, socketID: clientID,
            hostWaitSeconds: Self.steamClientHostWait, activate: activate, prefix: prefix, wine: wine,
            hostAppsDir: hostAppsDir, fileManager: fileManager).get()
    }

    /// How long the Steam client's host waits for its webhelper. Steam only creates it after its start-up
    /// checks — and an update, when there is one — which can run past the host's default minute. The cost
    /// of a long wait is only a "Steam" Dock tile lingering when the launch dies before that point.
    static let steamClientHostWait = 300

    /// The shared part: write the host bundle, whitelist `exeNames`, start the host and wait for it to bind.
    /// - Parameter hostWaitSeconds: passed to the host as how long to wait for a connection; `nil` keeps
    ///   the host's own default (a minute — plenty for a game, which is created right after the launch).
    /// - Parameter activate: `false` opens the host without bringing it to the front (`open -g`).
    private func prepare(
        bundle: GameHostBundle,
        whitelist exeNames: [String],
        iconICO: Data?,
        socketID: String,
        hostWaitSeconds: Int? = nil,
        activate: Bool = true,
        syncMode: SyncMode = .msync,
        hostEnvironment: [String: String] = [:],
        serverEnvironment: [String: String] = [:],
        prefix: URL,
        wine: URL,
        hostAppsDir: URL,
        fileManager: FileManager
    ) async -> Result<URL, Failure> {
        guard environment[Self.disableFlag] != "1" else { return .failure(.disabled) }
        guard let host = AltLoaderHost.resolved(environment: environment, fileManager: fileManager)
        else { return .failure(.noHost) }

        guard let hostInBundle = try? bundle.write(
            into: hostAppsDir, hostBinary: host, iconICO: iconICO, fileManager: fileManager)
        else { return .failure(.bundleNotWritten) }
        _ = hostInBundle   // the bundle is what we launch; the path is only useful for diagnostics

        let imported = await applyRegistry(AltLoaderWhitelist.enableReg(exeNames: exeNames) + ModesetEmulation.regLines,
                                           named: "silo-altloader.reg", prefix: prefix, wine: wine,
                                           syncMode: syncMode, extraEnvironment: serverEnvironment,
                                           fileManager: fileManager)
        guard imported?.succeeded == true else { return .failure(.registryImportFailed(exitCode: imported?.exitCode)) }

        let socket = Self.socketPath(forGameID: socketID, temporaryDirectory: temporaryDirectory)
        // Better no hand-over than a truncated one: a truncated bind looks like it worked and then
        // silently costs the icon (see `maxSocketPathLength`).
        guard socket.path.utf8.count <= Self.maxSocketPathLength else {
            await cleanup(prefix: prefix, wine: wine, syncMode: syncMode, fileManager: fileManager)
            return .failure(.socketPathTooLong)
        }
        // Remove any socket left by an earlier run BEFORE starting the host. The host cannot clean up
        // after itself — it becomes the game and never returns — so the file outlives it. Left in place
        // it makes the readiness wait below a lie: the game then connects to a socket nobody accepts on
        // and **hangs** waiting for the reply (measured 2026-09-24 on God of War's second launch).
        // A host from an earlier start that is STILL waiting on this path goes first: once the file is
        // gone nobody can reach it, and it would sit in the Dock for its whole wait (measured 2026-12-21:
        // Steam updated itself before creating its webhelper, Silo started it again, and the first "Steam"
        // host stayed behind for its 300 s).
        Self.dismissWaitingHost(at: socket)
        try? fileManager.removeItem(at: socket)

        let app = bundle.bundleURL(in: hostAppsDir)
        let opened = try? await runner.run(
            executable: Self.openTool,
            // `-n` forces a NEW instance. Without it LaunchServices sees an app with this bundle id
            // already running — the previous run of the same game, or a leftover that outlived it — and
            // merely activates that one, so nothing binds the new socket and the launch silently goes
            // back to the old path (measured 2026-09-24: a second launch adopted nothing while the first
            // game's host was still alive).
            // `--env`: what the host's OWN process needs at exec. The game's environment reaches the host
            // later, through the socket, which is too late for Rosetta: it reads `ROSETTA_ADVERTISE_AVX` when
            // the process starts. Launched without it, every adopted game saw no AVX/AVX2 (measured
            // 2026-11-01 with an x86_64 probe app: 0/0/0/0 via plain `open -n -a`, 1/1/1/1 with `--env`), and
            // UNCHARTED's `u4.exe` fell back to its non-AVX2 `u4-l.exe`.
            arguments: ["-n"] + (activate ? [] : ["-g"])
                + hostEnvironment.sorted { $0.key < $1.key }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
                + ["-a", app.path, "--args", socket.path]
                + (hostWaitSeconds.map { [String($0)] } ?? []),
            environment: [:], currentDirectory: nil)
        guard opened?.succeeded == true else {
            await cleanup(prefix: prefix, wine: wine, syncMode: syncMode, fileManager: fileManager)
            return .failure(.openFailed(exitCode: opened?.exitCode))
        }

        // `open` returns as soon as LaunchServices has taken the request — the host still has to start
        // and `bind`. The spawn follows within milliseconds, so without this wait the game can reach
        // `connect()` first, get ENOENT, and fork. Waiting for the socket file to appear IS the readiness
        // signal: it comes into existence at `bind`, and `listen` follows immediately.
        guard await waitForSocket(socket, fileManager: fileManager) else {
            await cleanup(prefix: prefix, wine: wine, syncMode: syncMode, fileManager: fileManager)
            return .failure(.hostDidNotBind)
        }
        return .success(socket)
    }

    /// Poll for the host's socket. A zero timeout means "don't wait" — what the unit tests use, since no
    /// real host binds there.
    private func waitForSocket(_ socket: URL, fileManager: FileManager) async -> Bool {
        guard socketWaitTimeout > .zero else { return true }
        let deadline = ContinuousClock.now.advanced(by: socketWaitTimeout)
        while ContinuousClock.now < deadline {
            if fileManager.fileExists(atPath: socket.path) { return true }
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return false }
        }
        return fileManager.fileExists(atPath: socket.path)
    }

    /// Remove the whitelist key. **Always call this once the launch has been handed over**, including on
    /// failure paths.
    ///
    /// Leaving the key behind is not neutral: an `UseAltLoader` that exists but no longer lists the exe
    /// matches nothing, which would silently exclude *every* executable from the alt loader — the state a
    /// half-finished `reg delete` produced during the experiments. `disableReg` deletes the key outright.
    public func cleanup(prefix: URL, wine: URL, syncMode: SyncMode = .msync,
                        fileManager: FileManager = .default) async {
        _ = await applyRegistry(AltLoaderWhitelist.disableReg(),
                                named: "silo-altloader-off.reg", prefix: prefix, wine: wine,
                                syncMode: syncMode, fileManager: fileManager)
    }

    /// Import a `.reg` through `wine regedit /S`, the same way `SteamBottle.applyWineDefaults` does —
    /// one import instead of per-value `reg add` calls, which hung repeatedly when driven by hand.
    /// `extraEnvironment`: for the bottle's services this import starts, which the game then joins — `winebus.sys`
    /// reads the game's DualSense settings from their environment (`serverEnvironment` in `prepare`).
    private func applyRegistry(_ text: String, named name: String, prefix: URL, wine: URL,
                               syncMode: SyncMode, extraEnvironment: [String: String] = [:],
                               fileManager: FileManager) async -> ProcessResult? {
        let driveC = prefix.appendingPathComponent("drive_c")
        try? fileManager.createDirectory(at: driveC, withIntermediateDirectories: true)
        let file = driveC.appendingPathComponent(name)
        guard (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil else { return nil }
        let result = try? await runner.run(
            executable: wine, arguments: ["regedit", "/S", "C:\\\(name)"],
            environment: Silo.syncWineEnvironment(prefix: prefix, wine: wine, syncMode: syncMode)
                .merging(extraEnvironment) { _, extra in extra },
            currentDirectory: prefix)
        try? fileManager.removeItem(at: file)
        return result
    }

    /// Filesystem-safe token for the socket file name.
    private static func bundleSafe(_ s: String) -> String {
        String(s.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" ? Character($0) : "-"
        })
    }
}
