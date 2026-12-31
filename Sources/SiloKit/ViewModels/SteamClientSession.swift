import Foundation

/// The **single owner of the live bottle Steam client** — the one process that must be up + logged in for
/// games to reach Steamworks (IPC is prefix-scoped). Both the Library (operational: open Steam / launch a
/// game co-resident) and the Steam-bottle settings pane (admin: first sign-in) drive Steam through THIS
/// object, so the client is launched once and tracked in one place. Previously the lifecycle lived in
/// `GameLibraryViewModel` while `SteamBottleViewModel` spawned its own untracked copy — two owners with no
/// shared PID, so settings-launch + a game-launch could start two clients.
@MainActor
@Observable
public final class SteamClientSession {
    /// The bottle this client runs in (`SteamBottleViewModel.setUp` provisions it).
    let bottle: SteamBottle
    private let orchestrator: LaunchOrchestrator
    private var wineBinary: URL?

    /// The in-flight bring-up, so concurrent callers coalesce onto ONE launch instead of each starting Steam.
    private var steamLaunch: Task<Void, Never>?
    /// Last-resort failsafe (seconds) for the readiness wait so a missing signal can't hang a launch — NOT
    /// a fixed wait: a cold start resolves the instant Steam registers its `ActiveProcess` (event-driven,
    /// see `awaitSteamReady`). 0 disables the wait entirely (tests).
    ///
    /// Raised from 20 s after timing a cold start on-device: the Steam window appears at ~10 s but the
    /// client only finished signing in at ~26 s, so the old failsafe expired SIX seconds early and the game
    /// was launched against a client that wasn't ready — it then came up with the wrong settings, or asked
    /// to. Since the wait ends the moment Steam registers, a higher number costs nothing in the normal case;
    /// it only decides how long a launch waits before giving up on a signal that will never arrive.
    ///
    /// Trimmed to 25 s after a clean reinstall brought the same cold start down to ~15 s. It is now
    /// counted as IDLE time — see `awaitSteamReady` — so a slow start no longer expires it as long as
    /// Steam keeps touching its own folder; what expires it is 25 s of a client doing nothing at all.
    var readinessTimeout: Double = 25
    /// The last launch failure message (for the UI), cleared on a successful launch.
    public private(set) var launchError: String?
    /// Whether macOS Steam is running — then the Windows client is never started. The app passes
    /// `MacSteamProcess.isRunning`; the default (never) keeps tests independent of the machine's own Steam.
    private let macSteamRunning: @MainActor () -> Bool

    /// Shown instead of starting the Windows client while macOS Steam is open.
    static var macSteamOpenMessage: String {
        String(localized: "Steam for macOS is open, so Silo doesn't start Windows Steam. Quit Steam for macOS to play this game from Silo, or start it from Steam for macOS.")
    }

    public init(bottle: SteamBottle, orchestrator: LaunchOrchestrator,
                macSteamRunning: @escaping @MainActor () -> Bool = { false }) {
        self.bottle = bottle
        self.orchestrator = orchestrator
        self.macSteamRunning = macSteamRunning
        self.arm64 = nil
        self.cloner = nil
    }

    /// The client of the Windows Steam bottle on an imported ARM64 Wine (`SteamClientARM64`): `bottle` is that
    /// bottle (`SteamBottle(arm64Runtime:)`), cloned from the Intel one by `cloner` on the first start. Its Wine is
    /// the client's own "Steam" copy of the runtime, so `updateWine` doesn't apply to it.
    public init(arm64: SteamClientARM64, bottle: SteamBottle, cloner: BottleCloner, orchestrator: LaunchOrchestrator,
                macSteamRunning: @escaping @MainActor () -> Bool = { false }) {
        self.bottle = bottle
        self.orchestrator = orchestrator
        self.macSteamRunning = macSteamRunning
        self.arm64 = arm64
        self.cloner = cloner
        self.wineBinary = arm64.wine
    }

    /// Set for the ARM64 Wine's client (see the init that takes it); nil for the Intel bottles'.
    public let arm64: SteamClientARM64?
    private let cloner: BottleCloner?

    /// Defensive teardown: cancel any in-flight launch so it can't outlive the session (a process-lifetime
    /// singleton, so this normally never fires). It deliberately does NOT stop Steam — Silo leaves the client
    /// running when it quits, like CrossOver. `isolated` so it can touch `@MainActor` state.
    isolated deinit { steamLaunch?.cancel(); updateWatch?.cancel() }

    /// How often (seconds) a client Silo started is checked for having updated itself (`watchForSelfUpdate`).
    /// 0 disables the watch (tests).
    var updateWatchInterval: Double = 2
    /// The running watch, one at a time.
    private var updateWatch: Task<Void, Never>?
    /// When Silo last started the client: an update installed before then was already handled by that start.
    private var launchedAt: Date?
    /// A line for the bottle's client log, written once the next launch has started: the launch starts the
    /// log afresh, so a line written before it would be lost.
    private var pendingLogNote: String?

    public func updateWine(_ url: URL?) {
        guard arm64 == nil else { return }   // the ARM64 client runs on its own copy (`SteamClientARM64.wine`)
        wineBinary = url
    }

    /// Whether the bottle's Steam client is up right now — detected PID-free, NOT a PID Silo tracks (Silo
    /// launches Steam detached and lets it outlive the app). Two independent signals must BOTH hold, because
    /// the registry pid alone can go stale: Steam records a non-zero `ActiveProcess` pid in the prefix, but a
    /// hard crash / `taskkill /F` (e.g. setup's warm-up force-quit) can't clear it — so a stale pid would read
    /// as "up" and make `ensureRunning` skip the relaunch, launching a game against a dead client (a silent
    /// `SteamAPI_Init` failure). So it's ANDed with `WineServerProbe`: no live wineserver for the prefix ⇒
    /// nothing in the bottle is running, stale pid or not. (The registry pid is Steam's *Windows* pid, in
    /// Wine's own namespace — not host-`kill`able — so the wineserver socket is the correct host-side liveness
    /// signal, the same one Silo already uses to gate bottle moves.) Residual narrow gap: a co-resident game
    /// keeping the wineserver alive after Steam itself died would still read as up — rare, and not cheaply
    /// detectable without a Windows-pid bridge.
    public var isRunning: Bool {
        SteamReadiness.isReady(prefix: bottle.prefix) && WineServerProbe.isLive(prefix: bottle.prefix)
    }

    /// Whether a bring-up is in flight — from the click until Steam is ready (or the launch failed). What the
    /// Library's Steam button shows as a spinner, so a click on a slow start never looks like it did nothing.
    public var isLaunching: Bool { steamLaunch != nil }

    /// Bring the bottle's Steam client up (idempotent + coalesced): a no-op if it's already running, joins
    /// an in-flight launch, else launches it (re-applying the steamwebhelper wrapper) and tracks the PID.
    /// Returns whether the client is running after the call. Concurrent callers (two quick Play clicks, or
    /// Play + "Launch Steam") coalesce onto ONE launch via `steamLaunch`.
    /// - Parameter foreground: whether a cold start brings Steam's window to the front — yes when the user
    ///   asked for Steam, no when it's only coming up for a game (it would cover the game). A launch already in
    ///   flight keeps the choice it started with.
    @discardableResult
    func ensureRunning(foreground: Bool = true) async -> Bool {
        // Join an in-flight launch FIRST — it owns the cold-start readiness wait (`startSteam` awaits
        // `awaitSteamReady`). Checking readiness before this would let a caller racing the readiness window
        // (Steam up, but its `ActiveProcess` pid not yet in `user.reg`) return early and launch a game whose
        // `SteamAPI_Init` then loses to Steam's own init — the failure the readiness gate exists to prevent.
        // A launch was CONFIRMED READY only if Steam is already registered (`isRunning`) — otherwise we skip a
        // redundant relaunch (Steam single-instances anyway) but still report whether the client came up.
        if let inFlight = steamLaunch { await inFlight.value; return launchError == nil }
        if isRunning { return true }
        let task = Task { @MainActor in await startSteam(foreground: foreground) }
        steamLaunch = task
        await task.value
        // Safe to clear unconditionally: while `steamLaunch` is non-nil every other caller joins it via the
        // `if let inFlight` branch above instead of starting a new launch, so no newer launch can have
        // replaced this slot by the time we resume here.
        steamLaunch = nil
        // The client is "up" if the launch didn't error (`startSteam` clears `launchError` on a successful
        // spawn) — not "readiness confirmed", which the failsafe timeout may pre-empt. The readiness WAIT
        // still happened inside `startSteam`, so a game launched next has given Steam its window to register.
        return launchError == nil
    }

    /// `ensureRunning`, then wait for Steam to be SIGNED IN — what a game's `SteamAPI_Init` needs. The one
    /// to call before launching a game: `ensureRunning` alone returns at once when the client process is
    /// already up, which after a fresh "Open Steam" can still be minutes from sign-in (or sitting on the
    /// login screen). Returns immediately when already signed in; otherwise the same readiness wait (and
    /// failsafe — it fails open) as a cold start. Returns whether the client is running.
    @discardableResult
    func ensureReadyForGame() async -> Bool {
        guard await ensureRunning(foreground: false) else { return false }
        await awaitSteamReady()
        return true
    }

    /// Ask this bottle's Steam to quit, and wait (bounded) for the prefix to go quiet.
    ///
    /// Returns true once nothing is left running in the prefix. False means the client was asked to quit
    /// but the wineserver is still alive — which, after Steam itself has gone, means a GAME is still
    /// running in there. Silo never force-kills in that case: the caller reports it instead, so a match
    /// in progress isn't pulled out from under the player.
    ///
    /// `steam.exe -shutdown` is a request, not a kill; the wait is what turns it into something the
    /// caller can act on, since launching the other bottle's client while this prefix is still live would
    /// leave two Steams fighting over one account.
    func quit(timeout: Duration = .seconds(20)) async -> Bool {
        guard let wineBinary else { return !isRunning }
        try? await bottle.shutdownSteam(wine: wineBinary)

        var waited = Duration.zero
        let step = Duration.milliseconds(500)
        while waited < timeout {
            if !WineServerProbe.isLive(prefix: bottle.prefix) { return true }
            try? await Task.sleep(for: step)
            waited += step
        }
        return !WineServerProbe.isLive(prefix: bottle.prefix)
    }

    /// Route a `steam://…` URL to the running client, bringing it up first. Throws if the client can't be
    /// reached (the caller surfaces a status message).
    func sendURL(_ url: String) async throws {
        await ensureRunning()
        try await bottle.sendURL(url, wine: wineBinary)
    }

    // MARK: - Warm-up (fold Steam's first-run self-update into setup)

    /// Phases of the one-time warm-up, surfaced to the UI so the user knows what the wait is.
    public enum WarmUpPhase: Sendable, Equatable {
        case downloading   // downloading the real client (steamui.dll + CEF)
        case finishing     // download committed + quiet; shutting Steam back down
    }

    /// Fold Steam's first-run self-update into setup so the user's FIRST real launch lands on the login
    /// screen — instead of the "failed to load steamui.dll" → black-window → login three-launch dance. A
    /// fresh `SteamSetup.exe /S` installs only the bootstrapper; the real client (steamui.dll + the
    /// CEF/steamwebhelper) is self-downloaded on first run. This launches Steam rootless in the BACKGROUND
    /// and waits for that download to COMMIT — not merely for the files to appear (Steam extracts them while
    /// still downloading, and shutting down then rolls the update back), but for Steam's own progress log to
    /// go quiet while the client is present — restarting Steam if it exits mid-way, then shuts it down so
    /// the caller can wrap the steamwebhelper against a settled CEF dir. Idempotent — a no-op once the client
    /// is present. Best-effort: never throws (a slow download just means setup took longer; re-running setup
    /// resumes). `onProgress` reports the phase.
    var warmUpPollInterval: Double = 2
    var warmUpTimeout: Double = 1200             // 20 min overall failsafe (best-effort)
    var warmUpMaxRelaunches = 3                  // resume attempts if Steam dies BEFORE committing
    var warmUpCefSettleSeconds: Double = 6       // CEF dir set unchanged this long ⇒ client finished creating them
    var warmUpBringUpTimeout: Double = 90        // cap on the post-download client bring-up
    var warmUpForceQuitSettle: Double = 2        // pause after force-quit for the wineserver to reap the procs
    var warmUpMaxUpdateRounds = 3                // ARM64: Steam restarts Silo does after an update (see warmUpUpdate)

    func warmUpUpdate(onProgress: @escaping @MainActor (WarmUpPhase) -> Void) async {
        guard let wine = wineBinary, !bottle.isClientFullyDownloaded else { return }
        // Never two Steams at once; setup resumes the warm-up on its next run.
        guard !macSteamRunning() else { return }
        // setUp force-quit whatever the interactive installer auto-launched right before calling us; let the
        // shared wineserver reap those procs before our fresh launch attaches to it (else the launch can race
        // the msync bootstrap / a half-dead client). Mirrors the settle in `bringUpClientCef`; 0 in tests.
        try? await Task.sleep(for: .seconds(warmUpForceQuitSettle))
        onProgress(.downloading)
        bottle.resetLog()   // so `committed` reflects THIS run, not a stale marker from a prior setup
        var started = Date()
        var updateRounds = 0
        var elapsed = 0.0
        var pid = try? await bottle.launchForUpdate(wine: wine, arm64: arm64?.launch)
        var relaunches = 0
        while elapsed < warmUpTimeout {
            try? await Task.sleep(for: .seconds(warmUpPollInterval))
            elapsed += warmUpPollInterval

            // COMMITTED: Steam's updater downloaded + installed + committed the client (logged "Update
            // complete"). Only now is it safe to shut Steam down — earlier interrupts a half-applied update
            // and Steam rolls it all back. This is the ONE reliable "done" signal (a single launch does the
            // whole download→install→commit; the files appear mid-download, so their presence alone lies).
            if bottle.isUpdateCommitted(since: started) && bottle.isClientFullyDownloaded {
                onProgress(.finishing)
                // On an ARM64 Wine the 32-bit bootstrapper never gets past "Update complete, starting Steam": it
                // hangs restarting itself (measured 2026-12-24, a fresh bottle on CrossOver Preview 41531, both
                // times — after the win32 client, then after the win64 one, which brings a 64-bit steam.exe).
                // So Silo stops the bottle and starts Steam again itself, once per update, until steam.exe is no
                // longer the 32-bit bootstrapper; the third start reached the login. No CEF bring-up: that is for
                // Silo's webhelper wrapper, and an ARM64 Wine runs Steam's own webhelper.
                if arm64 != nil {
                    await bottle.stopWineServer(wine: wine)
                    try? await Task.sleep(for: .seconds(warmUpForceQuitSettle))
                    guard WindowsExecutable.is32Bit(bottle.steamExecutable), updateRounds < warmUpMaxUpdateRounds
                    else { return }
                    updateRounds += 1
                    started = Date()
                    bottle.resetLog()
                    pid = try? await bottle.launchForUpdate(wine: wine, arm64: arm64?.launch)
                    continue
                }
                // The download is committed, but the client creates its runtime CEF dir (e.g. cef.win64 —
                // the one Steam's login UI actually uses) only on its FIRST full run, a beat AFTER the
                // update. Shutting down + wrapping now would miss it, so the webhelper Steam runs stays
                // UNWRAPPED → black login window on the user's first real launch (until a restart re-wraps).
                // Bring the client up once and wait for its CEF dirs to settle, so the caller's wrap covers
                // cef.win64.
                await bringUpClientCef(wine: wine)
                return
            }

            // Steam exited BEFORE committing (rare — a crash / interrupted download). Resume with a fresh
            // launch (bounded); let the wineserver settle first to avoid the msync bootstrap race.
            if pid == nil || !orchestrator.isRunning(pid: pid!) {
                guard relaunches < warmUpMaxRelaunches else { break }
                relaunches += 1
                try? await Task.sleep(for: .seconds(3))
                pid = try? await bottle.launchForUpdate(wine: wine, arm64: arm64?.launch)
            }
        }
        // Failsafe / exhausted — best-effort. Shut down whatever's running; a partial download resumes on the
        // next setup run (the guard sees the client isn't fully present).
        if let live = pid { await shutDown(pid: live, wine: wine) }
    }

    /// Gracefully shut the warm-up Steam down and wait (bounded) for it to actually exit, so the caller can
    /// safely rewrite the steamwebhelper afterward. Waits for BOTH the tracked pid AND Steam's live
    /// `ActiveProcess` pid to clear — the updater re-execs a client we didn't spawn, and a lingering client
    /// holds `cef.win64/steamwebhelper.exe` open, making the wrap's file-move fail (→ unwrapped webhelper →
    /// black login window). Force-terminates the tracked pid if it overstays.
    private func shutDown(pid: Int32, wine: URL) async {
        try? await bottle.shutdownSteam(wine: wine)
        var waited = 0.0
        while orchestrator.isRunning(pid: pid) || SteamReadiness.isReady(prefix: bottle.prefix), waited < 25 {
            try? await Task.sleep(for: .milliseconds(500)); waited += 0.5
        }
        if orchestrator.isRunning(pid: pid) { orchestrator.terminate(pid: pid) }
        // Terminating the tracked pid is not enough: the updater re-execs a client Silo never spawned (see
        // above), whose host pid nothing here knows. Measured after a clean onboarding — two `steam.exe`
        // and a `wineserver` still alive at the end, so the next press of Open Steam quietly added a third.
        // `forceQuit` kills by IMAGE NAME, which catches the re-exec'd copy and its webhelpers.
        //
        // Only as a fallback: the graceful `-shutdown` above stays the normal path, because it lets Steam
        // flush its config on the way out. Liveness comes from `WineServerProbe`, which now asks who holds
        // the wineserver lock rather than trusting files that outlive the process.
        if WineServerProbe.isLive(prefix: bottle.prefix) {
            await bottle.forceQuit(wine: wine)
            try? await Task.sleep(for: .seconds(warmUpForceQuitSettle))   // let the wineserver reap them
        }
    }

    /// Bring the (already-downloaded) client fully up ONCE so it creates its runtime CEF dir (cef.win64,
    /// the webhelper Steam's login UI uses), then shut down — so the caller's wrap covers that webhelper
    /// rather than leaving it unwrapped (→ black login window on the first real launch). Waits for the CEF
    /// dir set to stop growing (all dirs created + steady), or the client to exit, or a timeout.
    private func bringUpClientCef(wine: URL) async {
        guard !macSteamRunning() else { return }
        let baseline = bottle.webHelpers().count
        // Ensure a client is up creating cef.win64 (if the updater already re-exec'd one, single-instance
        // forwarding just makes this exit — the running client is what matters, so we don't track the pid).
        _ = try? await bottle.launchForUpdate(wine: wine, arm64: arm64?.launch)
        var lastCount = baseline, stableFor = 0.0, elapsed = 0.0
        while elapsed < warmUpBringUpTimeout {
            try? await Task.sleep(for: .seconds(warmUpPollInterval)); elapsed += warmUpPollInterval
            let count = bottle.webHelpers().count
            if count > baseline, count == lastCount {
                stableFor += warmUpPollInterval
                if stableFor >= warmUpCefSettleSeconds { break }   // a new CEF dir appeared and held steady
            } else if count != lastCount {
                stableFor = 0
            }
            lastCount = count
        }
        // Force-kill the client + its webhelpers (they hold cef.win64 open) so the caller's wrap can move
        // the files — a graceful -shutdown leaves them alive under Wine.
        await bottle.forceQuit(wine: wine)
        try? await Task.sleep(for: .seconds(warmUpForceQuitSettle))   // let the wineserver reap the killed procs
    }

    private func startSteam(foreground: Bool) async {
        // A pid left by a Steam that was killed would make the readiness wait below pass before the new
        // client exists. Cleared only if the bottle is down — see `SteamReadiness.clearStalePid`.
        SteamReadiness.clearStalePid(prefix: bottle.prefix)
        launchedAt = Date()
        guard await launchSteamProcess(foreground: foreground) != nil else { return }   // detached; PID untracked
        launchError = nil
        if let note = pendingLogNote { bottle.note(note); pendingLogNote = nil }
        watchForSelfUpdate()
        // NOT gated on the readiness result, and that is deliberate. Upstream bacb7a1 turned a readiness
        // TIMEOUT into a launch failure; ported here, it refused the first launch every single time — this
        // Steam takes longer than the 20 s failsafe to come up cold (big bottle, external drive, the CEF
        // webhelper), and a second attempt then "worked" only because Steam had finished in the meantime.
        //
        // `readinessTimeout` is a failsafe against HANGING, not a verdict on success — see its doc comment.
        // Treating it as a verdict inverts what it's for, and repeats the mistake upstream had just
        // written up for its ssfn sign-in gate: a check built on an INFERRED signal must fail OPEN, or a
        // rare failure becomes a total one. A Steam that truly never starts still surfaces — the game
        // fails its own SteamAPI_Init — and that is the rarer, cheaper error of the two.
        await awaitSteamReady()
    }

    /// Wait until the co-resident Steam client is ready for a game's Steamworks — i.e. the prefix's
    /// `user.reg` shows a live `ActiveProcess` pid AND a signed-in `ActiveUser` (`SteamReadiness.isSignedIn`;
    /// the pid alone arrives before sign-in, see there). Resolves
    /// the INSTANT that happens via a kqueue watch on `user.reg`: no fixed wait, no polling. The
    /// `readinessTimeout` is purely a failsafe so a missing signal can't hang a launch — in normal operation
    /// the event resolves first. Returns immediately when readiness is already present or disabled (tests).
    /// - Returns: true if Steam actually signalled readiness; false if only the failsafe fired.
    @discardableResult
    private func awaitSteamReady() async -> Bool {
        guard readinessTimeout > 0 else { return true }
        let prefix = bottle.prefix
        if SteamReadiness.isSignedIn(prefix: prefix) { return true }
        let timeout = readinessTimeout
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let gate = ReadyGate(continuation)
            // Event-driven: resolve the moment user.reg shows Steam signed in (pid + ActiveUser).
            gate.watch = FileWatch(url: SteamReadiness.userReg(prefix: prefix)) {
                if SteamReadiness.isSignedIn(prefix: prefix) { Task { @MainActor in gate.finish() } }
            }
            // Arm-then-check: kqueue is edge-triggered (it fires only on writes AFTER the watch is armed),
            // so a pid written in the window between the pre-check above and arming here would be missed
            // and stall the launch on the failsafe. Re-checking once after arming closes that gap.
            if SteamReadiness.isSignedIn(prefix: prefix) { gate.finish(); return }
            // Failsafe only — guards against a never-arriving signal (or Steam dying mid-boot). It counts
            // IDLE time, not elapsed time: every time Steam touches its own folder the countdown restarts,
            // so a client that's busy updating is waited out instead of being declared hung. Without this
            // the launch went ahead at exactly 25 s with the update still running, and the game met a
            // client that wasn't there — measured.
            gate.failsafe = Task { @MainActor in
                let tick = min(1.0, timeout / 5)      // scaled, so sub-second timeouts in tests stay quick
                var seen = SteamReadiness.lastActivity(prefix: prefix)
                var idle = 0.0
                while idle < timeout {
                    try? await Task.sleep(for: .seconds(tick))
                    if Task.isCancelled { return }
                    // Readiness is checked HERE too, not left to the watch alone. Wine doesn't rewrite
                    // user.reg in place — it writes a temp file and replaces the original — so a kqueue
                    // watch holding the old vnode never fires. Measured: pid present at 00:06:35, launch
                    // at 00:07:10; the signal was there and only the failsafe ended the wait. The bug
                    // predates the idle countdown, which merely stopped hiding it.
                    if SteamReadiness.isSignedIn(prefix: prefix) { gate.finish(); return }
                    let now = SteamReadiness.lastActivity(prefix: prefix)
                    if now != seen { seen = now; idle = 0 } else { idle += tick }
                }
                gate.finish()
            }
        }
        return SteamReadiness.isSignedIn(prefix: prefix)   // false ⇒ the failsafe fired, never signed in
    }

    /// While the client Silo started is up: if it installs a client update and restarts itself (Steam does both
    /// at its start, without Silo), its new `steamwebhelper.exe` has replaced the wrapper and the restarted
    /// client shows a black window, or quits altogether (both measured 2026-11-16). Then the bottle is stopped
    /// and Steam started again through Silo, which wraps the new webhelper — what quitting and reopening by
    /// hand did. It acts only once Steam's log shows the restart after the install (stopping Steam
    /// mid-extraction would roll the update back) and only on an update newer than Silo's own start, so once
    /// per update. The bottle going down does NOT end the watch while such an update is pending: Steam quits
    /// and restarts during it, and the restarted client may quit for good. It ends on a bottle that stays down.
    private func watchForSelfUpdate() {
        guard updateWatchInterval > 0, updateWatch == nil else { return }
        updateWatch = Task { @MainActor [weak self] in
            var downTicks = 0
            while !Task.isCancelled {
                guard let interval = self?.updateWatchInterval else { return }
                try? await Task.sleep(for: .seconds(interval))
                guard let self else { return }
                let live = WineServerProbe.isLive(prefix: bottle.prefix)
                if let wine = wineBinary, let started = launchedAt, bottle.webHelperReplaced(wine: wine),
                   let text = try? String(contentsOf: bottle.bootstrapLog, encoding: .utf8),
                   Self.restartedAfterUpdate(bootstrapLog: text, since: started) {
                    pendingLogNote = "Steam updated itself and its new webhelper replaced the wrapper "
                        + "(bottle \(live ? "up" : "down")): started again through Silo"
                    if live {
                        await bottle.forceQuit(wine: wine)
                        try? await Task.sleep(for: .seconds(warmUpForceQuitSettle))   // let the wineserver reap them
                    }
                    // Directly, not `ensureRunning`: a launch still waiting for sign-in would be joined instead.
                    // Wraps the new webhelper and sets a new `launchedAt`, so this update is handled once.
                    await startSteam(foreground: true)
                    downTicks = 0
                    continue
                }
                downTicks = live ? 0 : downTicks + 1
                if downTicks >= 3 { break }   // down for good, with no update to answer
            }
            self?.updateWatch = nil
        }
    }

    /// Pure: whether Steam's log shows an update installed and restarted after `start` (Silo's own launch). Log
    /// times are whole seconds, so a margin of 5 s keeps an update installed in the launch's first second.
    nonisolated static func restartedAfterUpdate(bootstrapLog text: String, since start: Date) -> Bool {
        guard let updated = SteamBottle.lastUpdateRestart(bootstrapLog: text) else { return false }
        return updated >= start.addingTimeInterval(-5)
    }

    /// Launch the bottle's Steam client (re-applying the steamwebhelper wrapper first); returns the PID,
    /// or nil after recording `launchError`.
    private func launchSteamProcess(foreground: Bool) async -> Int32? {
        // Never two Steams at once: with macOS Steam open the Windows client stays down.
        if macSteamRunning() {
            launchError = Self.macSteamOpenMessage
            return nil
        }
        if let arm64 { return await launchARM64(arm64) }
        do {
            var hostSocket: URL?
            if let wine = wineBinary {
                try bottle.installWebHelperWrapper(wine: wine)
                // After the wrapper step, which decides which webhelper name owns the window.
                hostSocket = await orchestrator.prepareSteamClientHost(
                    bottle: bottle, wine: wine, activate: foreground)
            }
            return try await bottle.launchSteam(wine: wineBinary, desktopGeometry: ScreenGeometry.nativeResolution(),
                                                altLoaderSocket: hostSocket)
        } catch {
            launchError = (error as NSError).localizedDescription
            return nil
        }
    }

    /// `launchSteamProcess` on an ARM64 Wine: the bottle (cloned once), the client's "Steam" copy of the Wine, the
    /// bottle's preparation (`SteamClientARM64.prepareBottle`), then Steam — no alt-loader host (it's x86_64).
    private func launchARM64(_ arm64: SteamClientARM64) async -> Int32? {
        do {
            if let cloner, try await arm64.ensureBottle(cloner: cloner) {
                appendLogNote("bottle cloned from the Intel Steam bottle")
            }
            let steamExe = bottle.steamExecutable
            let wine = try await Task.detached(priority: .userInitiated) { try arm64.prepareWine(steamExe: steamExe) }.value
            wineBinary = wine
            for step in try await arm64.prepareBottle(wine: wine) { appendLogNote(step) }
            try bottle.installWebHelperWrapper(wine: wine)
            return try await bottle.launchSteam(wine: wine, desktopGeometry: ScreenGeometry.nativeResolution(),
                                                arm64: arm64.launch)
        } catch let failure as SteamClientARM64.Failure {
            launchError = Self.message(for: failure)
            return nil
        } catch {
            launchError = (error as NSError).localizedDescription
            return nil
        }
    }

    /// Setup on the ARM64 Wine (`SteamBottleViewModel.setUp`): the bottle from the Intel one when there is one to clone
    /// (login and client come along), else left for setup to create from scratch; then the client's "Steam" copy of
    /// the Wine, whose `bin/wine64` the setup steps run. nil for an Intel bottle's session.
    func prepareARM64Setup() async throws -> URL? {
        guard let arm64 else { return nil }
        if let cloner {
            do {
                if try await arm64.ensureBottle(cloner: cloner) { appendLogNote("bottle cloned from the Intel Steam bottle") }
            } catch SteamClientARM64.Failure.noBottleToClone {
                appendLogNote("no Intel Steam bottle to clone: bottle created on \(arm64.runtime)")
            }
        }
        let steamExe = bottle.steamExecutable
        let wine = try await Task.detached(priority: .userInitiated) { try arm64.prepareWine(steamExe: steamExe) }.value
        wineBinary = wine
        return wine
    }

    private func appendLogNote(_ line: String) {
        pendingLogNote = pendingLogNote.map { $0 + "; " + line } ?? line
    }

    static func message(for failure: SteamClientARM64.Failure) -> String {
        switch failure {
        case .noBottleToClone:
            String(localized: "Set up Windows Steam first: Settings → Steam → Bottle setup.")
        case .intelBottleRunning:
            String(localized: "Windows Steam is running on the Intel Wine. Quit it first: the ARM64 Wine's Steam starts from a copy of that bottle.")
        case .stepFailed(let step, let status):
            String(localized: "Preparing the ARM64 Wine's Steam bottle failed (\(step), exit \(status)).")
        }
    }
}

/// Resumes a readiness continuation exactly once (whichever of the kqueue signal / failsafe fires first),
/// tearing down the watch + cancelling the failsafe so nothing lingers. `@MainActor` so the single-resume
/// check is race-free.
@MainActor
private final class ReadyGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var watch: FileWatch?
    var failsafe: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

    func finish() {
        guard let continuation else { return }
        self.continuation = nil
        watch = nil
        failsafe?.cancel(); failsafe = nil
        continuation.resume()
    }
}

