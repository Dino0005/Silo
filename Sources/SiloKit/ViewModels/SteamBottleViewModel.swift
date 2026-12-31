import Foundation

/// Drives the Steam-bottle setup + launch (the path for Steamworks/DRM games): install Windows Steam into
/// the shared bottle and launch it (in a Wine virtual desktop with the software-GL CEF env + wrapper) for
/// a one-time sign-in, after which games run co-resident with it.
@MainActor
@Observable
public final class SteamBottleViewModel {
    public private(set) var status: String = ""
    public private(set) var busy = false

    private let bottle: SteamBottle
    /// The live Steam client is owned by the shared session (not spawned here), so the settings "Launch
    /// Steam" can't start a second, untracked client behind the Library's back.
    private let session: SteamClientSession
    private var wineBinary: URL?

    init(bottle: SteamBottle, session: SteamClientSession) {
        self.bottle = bottle
        self.session = session
    }

    public func updateWine(_ url: URL?) {
        wineBinary = url
        session.updateWine(url)   // the session launches Steam with this wine
    }

    /// Cached (probed off-main by `refreshInstalled`; set directly by a successful `setUp`) — the bottle
    /// can live on a slow/disconnected external volume, and this gates buttons in SwiftUI bodies.
    public private(set) var steamInstalled = false
    /// Fired after `setUp` completes a fresh install — AppEnvironment reloads the library so the
    /// onboarding gate (`steamReady`) flips without an app restart.
    public var onSteamInstalled: (() -> Void)?

    /// Re-probe whether the bottle's Steam is installed (off the main actor). Called at bootstrap.
    public func refreshInstalled() async {
        let bottle = (arm64Session() ?? session).bottle
        // The WARMED client (steamui.dll + webhelper), not the bootstrapper — a bottle with only steam.exe
        // (interrupted warm-up) is not usable and must not gate onboarding as "ready".
        steamInstalled = await Task.detached { bottle.isClientFullyDownloaded }.value
    }

    /// Wine configured and not already busy.
    public var canSetUp: Bool { (wineBinary != nil || arm64Chosen()) && !busy }

    /// True while the one-time Steam client self-update runs during setup (drives a progress indicator in
    /// the UI). The download can take a few minutes, so we show it's working.
    public private(set) var warmingUp = false

    /// Provision the bottle in the fixed order: download Steam → create the bottle →
    /// install the component set (Core Fonts, Asian fonts, d3dcompiler_47, MSVC x86/x64, msync, then the
    /// user-guided Steam client) → force-quit any Steam the installer auto-launched → WARM UP the first-run
    /// self-update → wrap the steamwebhelper. The license-bearing components (first Core Font, MSVC, Steam)
    /// show a GUI the user clicks through; the warm-up then lands the first real launch on the login screen.
    ///
    /// With an ARM64 Wine chosen for Windows Steam (Settings → Steam) it sets up THAT client's bottle instead: cloned
    /// from the Intel bottle when there is one, else created from scratch on the ARM64 Wine — the same steps, run by
    /// the client's "Steam" copy of the Wine, plus the bottle's ARM64 preparation (`SteamClientARM64.prepareBottle`).
    public func setUp() async {
        guard !busy else { return }
        let target = arm64Session() ?? session
        let bottle = target.bottle
        // Refuse if the bottles' (relocated) drive is unplugged — provisioning would otherwise create a
        // phantom bottle on the boot disk at the now-missing /Volumes/... path.
        guard bottle.isRootReachable else {
            status = "Bottles drive not connected."
            return
        }
        // One account, one client: the ARM64 bottle may be cloned from the Intel one, which must not be live.
        if target !== session, session.isRunning {
            status = String(localized: "Windows Steam is running on the Intel Wine. Quit it first to set up Steam on the ARM64 Wine.")
            return
        }
        guard target.arm64 != nil || wineBinary != nil else { status = "Set up Wine first."; return }
        busy = true
        // Kick off EVERY component's download in the BACKGROUND the moment Set up is pressed, so the slow ones
        // (Asian fonts, ~360 MB) overlap the Steam download + wineboot + earlier install steps below instead of
        // stalling their own step. `provisionComponents` awaits only the component it's about to install, and
        // narrates "Downloading…" for one whose download hasn't finished by then.
        let downloads = bottle.startSetupDownloads()
        defer { busy = false; downloads.cleanup() }
        do {
            // The ARM64 client's bottle (cloned when possible) and its copy of the Wine; the Intel Wine otherwise.
            guard let wine = try await target.prepareARM64Setup() ?? wineBinary else {
                status = "Set up Wine first."; return
            }
            // Step 3: download the Steam installer up front so a network failure surfaces before booting.
            // Not when Steam is already there: the installer only runs for a missing client (and is deleted once it
            // has), so a re-run of Set up downloaded it again for nothing and left it in the bottle.
            if !bottle.isSteamInstalled {
                status = "Downloading Steam…"
                _ = try await bottle.downloadSteamInstaller()
            }
            // Step 4: create the bottle.
            status = "Creating bottle…"
            try await bottle.provision(wine: wine)
            // An ARM64 bottle: Wine's prefix update to its end and `Wow64\x86 = xtajit.dll`, before any 32-bit
            // installer runs (without the key they all die at once — see `SteamClientARM64`).
            if let arm64 = target.arm64 { _ = try await arm64.prepareBottle(wine: wine) }
            // Apply Silo's default Wine DLL overrides (the standard Windows-compatibility set).
            status = "Configuring bottle…"
            await bottle.applyWineDefaults(wine: wine)
            // Steps 5–11: the game-dependency component set, in order (fonts → d3dcompiler → MSVC → Steam).
            try await bottle.provisionComponents(wine: wine, downloads: downloads, onPhase: { [weak self] component, phase in
                self?.applyComponentPhase(component, phase)
            })
            // The user-guided Steam installer may auto-launch Steam with no CEF wrapper/virtual-desktop env
            // (→ black window) AND an untracked client. Kill whatever it spawned before the controlled warm-up.
            await bottle.forceQuit(wine: wine)
            // Fold Steam's first-run client download into setup (best-effort — never throws), then wrap the
            // steamwebhelper against the now-settled CEF dir.
            warmingUp = true
            await target.warmUpUpdate { [weak self] phase in self?.applyWarmUp(phase) }
            warmingUp = false
            try? bottle.installWebHelperWrapper(wine: wine)
            // Report "ready" only if the client actually WARMED (steamui.dll + webhelper). A failed or
            // interrupted warm-up leaves just the bootstrapper and must not flip the onboarding gate.
            steamInstalled = bottle.isClientFullyDownloaded
            // Most component installs are deliberately best-effort (a mirror 404, a declined licence, an
            // odd installer exit) so one bad artifact can't block the whole setup. But reporting plain
            // success over a bottle missing the MSVC runtime or its fonts is how a setup problem later
            // resurfaces as "games are broken" — so name what didn't install.
            let missing = await Task.detached { [bottle] in bottle.unsatisfiedComponents() }.value
            status = Self.setupOutcome(steamInstalled: steamInstalled, missing: missing)
            onSteamInstalled?()   // refresh the library's cached readiness (now reflects the warmed client)
        } catch {
            warmingUp = false
            status = Self.setupFailureMessage(error)
        }
    }

    /// The end-of-setup line: ready, ready-but-incomplete, or the Steam client never finished. Pure so the
    /// wording is table-testable.
    ///
    /// Picks between THREE complete sentences rather than concatenating fragments the way the English
    /// original does ("A and B" + " (and N more)" + " didn't install"). Italian can't take that shape: the
    /// verb agrees with number, so a glued sentence reads "Core Fonts e Asian Fonts non È STATO installato",
    /// and the tail would render as "altri 1". Whole sentences also give a translator the full context.
    /// Beyond two, only the first name is shown and the rest are counted.
    static func setupOutcome(steamInstalled: Bool, missing: [BottleComponent]) -> String {
        guard steamInstalled else {
            return String(localized: "Steam client didn't finish downloading. Run Set up again.")
        }
        let names = missing.map(\.title)
        switch names.count {
        case 0:
            return String(localized: "Steam is ready. Launch it and sign in once.")
        case 1:
            return String(localized:
                "Steam is ready, but \(names[0]) didn't install — run Set up again to finish.")
        case 2:
            return String(localized:
                "Steam is ready, but \(names[0]) and \(names[1]) didn't install — run Set up again to finish.")
        default:
            return String(localized:
                "Steam is ready, but \(names[0]) and \(names.count - 1) others didn't install — run Set up again to finish.")
        }
    }

    /// User-facing status for a setup that didn't complete. A cancelled license installer reads as a pause
    /// (the user chose to stop) with a clear "run Set up again" cue; anything else is a plain failure.
    static func setupFailureMessage(_ error: Error) -> String {
        if case SteamBottle.BottleError.componentCancelled(let component) = error {
            return String(localized: "You cancelled the \(component.title) installer. Run Set up again.")
        }
        return String(localized: "Setup failed: \((error as NSError).localizedDescription)")
    }

    /// User-facing status for a component-install phase. Pure + testable; user-guided steps ask the user to
    /// accept the license (the install blocks on the GUI), the rest just narrate progress.
    static func componentStatus(_ component: BottleComponent) -> String {
        if component == .steamClient { return "Installing Steam — follow its installer…" }   // a wizard, not a license
        return component.isUserGuided
            ? "Accept the \(component.title) license…"
            : "Installing \(component.title)…"
    }

    private func applyComponentPhase(_ component: BottleComponent, _ phase: ComponentPhase) {
        status = phase == .downloading ? "Downloading \(component.title)…" : Self.componentStatus(component)
    }

    /// Map a warm-up phase to the UI status text.
    private func applyWarmUp(_ phase: SteamClientSession.WarmUpPhase) {
        switch phase {
        case .downloading: status = "Steam is updating itself…"
        case .finishing:   status = "Finishing up…"
        }
    }

    /// Forget the bottle's cached/seeded Steam login so the next launch shows a fresh login.
    public func resetLogin() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            try (arm64Session() ?? session).bottle.resetLogin()
            status = "Cleared the saved login. Launch Steam to sign in again."
        } catch {
            status = "Couldn't reset login: \(message(error))"
        }
    }

    /// Launch the bottle's Steam client. Fire-and-forget: Steam's own window is the feedback, so this shows
    /// NO spinner and NO status on success — only a failure surfaces a message. Routes through the shared
    /// session so a game launched afterwards reuses this client instead of starting a second one.
    public func launchSteam() async {
        guard !busy else { return }        // don't launch over an in-progress setup / warm-up
        status = ""                        // launching is silent; also clears any lingering setup status
        // With an ARM64 Wine chosen for Windows Steam, its own client — never beside the Intel one (one account).
        let target = arm64Session() ?? session
        if target !== session, session.isRunning {
            status = String(localized: "Windows Steam is running on the Intel Wine. Quit it first to open it on the ARM64 Wine.")
            return
        }
        if await target.ensureRunning() == false {
            status = "Couldn't start Steam: \(target.launchError ?? "unknown error")."
        }
    }

    /// The ARM64 Wine's Steam client when Settings chose one (`GameLibraryViewModel.arm64Session`); AppEnvironment
    /// wires it. nil = the Intel bottle's client.
    var arm64Session: @MainActor () -> SteamClientSession? = { nil }
    /// The bottle Settings → Steam acts on: the ARM64 Wine's when one is chosen. For button actions, not view bodies
    /// (`arm64Session` makes and caches a session).
    public var actingBottle: SteamBottle { (arm64Session() ?? session).bottle }

    /// What Show in Finder selects: the bottle, else the nearest folder of it that exists (a bottle not set up yet —
    /// selecting a missing folder did nothing at all). Pure.
    nonisolated static func finderTarget(for prefix: URL, fileManager: FileManager = .default) -> URL {
        var url = prefix
        while !fileManager.fileExists(atPath: url.path), url.pathComponents.count > 1 { url.deleteLastPathComponent() }
        return url
    }

    /// Where Settings → Steam → Repair opens its Wine tools when an ARM64 Wine is chosen for Windows Steam: that
    /// client's bottle, run by its "Steam" copy of the Wine (made first when the client hasn't started yet). nil for
    /// the Intel bottle — `AppEnvironment.openWineTool` resolves that one.
    func arm64ToolTarget() async -> (prefix: URL, wine: URL)? {
        guard let target = arm64Session(), let client = target.arm64 else { return nil }
        let steamExe = target.bottle.steamExecutable
        guard let wine = try? await Task.detached(priority: .userInitiated, operation: {
            try client.prepareWine(steamExe: steamExe)
        }).value else { return nil }
        return (client.prefix, wine)
    }

    /// Whether Repair's Wine tools have a bottle to open on: a set-up client, and a Wine to run them.
    public var canOpenWineTools: Bool { steamInstalled && (wineBinary != nil || arm64Chosen()) }

    /// Whether Settings chose an ARM64 Wine for Windows Steam — read by `canSetUp` in view bodies, so it only reads
    /// the config (`arm64Session` makes and caches a session). AppEnvironment wires it.
    var arm64Chosen: @MainActor () -> Bool = { false }

    private func message(_ error: Error) -> String { (error as NSError).localizedDescription }
}
