import Foundation

/// Everything that differs between the **Wine** and **DXMT** install flows, so ONE `RuntimeViewModel`
/// drives both settings tabs + the onboarding steps (no duplicated download/adopt code). NOT Sendable:
/// it holds MainActor-created closures and is only ever constructed + consumed on the MainActor VM.
@MainActor
public struct RuntimeKind {
    /// Display noun woven into every status string ("Wine" / "DXMT").
    let noun: String
    /// The CI workflow that publishes this runtime, named in the "nothing published yet" message.
    let workflowName: String
    /// Size hint appended to the "Downloading…" status ("(large file, ~250 MB)" / "(~7 MB)").
    let downloadHint: String
    /// Trailing clause for the "set default but the payload is missing" status ("no wine binary was found
    /// in" / "no x86_64-windows module folder was found in") — completed with the install's display name.
    let unusableWarning: String
    /// How many releases to fetch (Wine sits near the top; DXMT tags sit behind wine + app tags).
    let releaseLimit: Int
    /// Pick the release to install from the repo's list (newest-first) — the first `wine-*`, or the DXMT
    /// build matched to the configured wine.
    let pickRelease: ([GitHubRelease]) -> GitHubRelease?
    /// The installed runtimes of this kind (clone-filtered by `RuntimeManager`).
    let installed: () async -> [RuntimeInstall]
    /// Download + install a release's asset, returning the located install.
    let install: (_ name: String, _ url: URL, _ requireDigest: Bool) async throws -> RuntimeInstall
    /// Which of CrossOver's runtimes this tab imports, if any. Both kinds have one — CrossOver bundles a
    /// real standalone DXMT alongside its Wine — but they're separate runtimes and each tab takes its own.
    var crossOverComponent: CrossOverWineImporter.Component?
}

public extension RuntimeKind {
    /// The Wine flow: newest `wine-*` release → `installWine`.
    static func wine(manager: RuntimeManager) -> RuntimeKind {
        RuntimeKind(
            noun: "Wine",
            workflowName: "build-wine",
            downloadHint: "(large file, ~250 MB)",
            unusableWarning: "no wine binary was found in",
            releaseLimit: 15,
            pickRelease: { $0.first { $0.tagName.lowercased().hasPrefix("wine") } },
            installed: { await manager.installedWines().map(\.runtimeInstall) },
            install: { name, url, digest in
                try await manager.installWine(name: name, from: url, requireDigest: digest).runtimeInstall
            },
            crossOverComponent: .wine)
    }

    /// The DXMT flow: the `dxmt-*-cx<ver>` build matched to the configured wine (read live at click time
    /// so the winemetal.so↔wine ABI stays paired) → `installDXMT`.
    static func dxmt(manager: RuntimeManager, wineRuntimeName: @escaping () -> String?) -> RuntimeKind {
        RuntimeKind(
            noun: "DXMT",
            workflowName: "build-dxmt",
            downloadHint: "(~7 MB)",
            unusableWarning: "no x86_64-windows module folder was found in",
            releaseLimit: 30,
            pickRelease: { RuntimeManager.matchedDXMTRelease($0, forWine: wineRuntimeName()) },
            installed: { await manager.installedDXMT().map(\.runtimeInstall) },
            install: { name, url, digest in
                try await manager.installDXMT(name: name, from: url, requireDigest: digest).runtimeInstall
            },
            crossOverComponent: .dxmt)
    }
}

/// Drives a runtime settings tab (Wine or DXMT — see `RuntimeKind`): installs the latest prebuilt runtime
/// from Silo's CI releases and tracks the default used to launch games. Shared by the settings tabs AND
/// the Library onboarding steps.
@MainActor
@Observable
public final class RuntimeViewModel {
    public private(set) var installed: [RuntimeInstall] = []
    public var defaultName: String?
    public var statusMessage: String?
    public private(set) var isInstalling = false

    private let kind: RuntimeKind
    private let manager: RuntimeManager
    private let repo: String

    /// Called when the default changes so the backend config can adopt its payload (wine binary / DXMT
    /// lib dir).
    public var onDefaultChanged: ((RuntimeInstall) -> Void)?
    /// Called when the CURRENT default is removed, so the backend config can clear the now-dangling path
    /// (otherwise the readiness gates stay true against a deleted runtime and every launch fails).
    public var onDefaultRemoved: (() -> Void)?

    /// Trailing clause for an unusable install's row warning — surfaced by the shared list section.
    public var unusableWarning: String { kind.unusableWarning }

    public init(kind: RuntimeKind, manager: RuntimeManager, repo: String, defaultName: String? = nil) {
        self.kind = kind
        self.manager = manager
        self.repo = repo
        self.defaultName = defaultName
    }

    /// Convenience: the Wine kind (keeps every existing `RuntimeViewModel(manager:repo:)` call site valid).
    public convenience init(manager: RuntimeManager, repo: String, defaultName: String? = nil) {
        self.init(kind: .wine(manager: manager), manager: manager, repo: repo, defaultName: defaultName)
    }

    public func refresh() async {
        installed = await kind.installed()
        // Re-read here rather than from a view body: CrossOver can be installed or removed while Silo is
        // open, and detection touches the filesystem.
        crossOverWine = crossOverSource()
        // The preview only offers Wine (Intel + ARM64), on the Wine tab.
        crossOverPreview = kind.crossOverComponent == .wine
            ? CrossOverWineImporter.detect(at: CrossOverWineImporter.previewAppPath) : nil
        if kind.crossOverComponent == .wine { installedARM64 = await manager.installedARM64Wine() }
        if let name = defaultName, !installed.contains(where: { $0.name == name }) {
            // The default's runtime is GONE (deleted outside the app, a restore that copied only
            // config.json, or a crash mid-install). Clearing `defaultName` alone left the PERSISTED path
            // dangling, so the readiness gates — plain `!= nil` checks — stayed green: onboarding showed
            // "Done", runFullSetup skipped the install, and every launch failed against a path that isn't
            // there while this tab said "None installed". Tell the owner so the config is cleared and setup
            // re-surfaces the step. `remove()` already did this; only this path was missing it.
            defaultName = nil
            onDefaultRemoved?()
        }
    }

    /// How many pages of releases to walk looking for this kind's newest build (see `installLatest`).
    /// `releaseLimit` per page, so 5 pages covers 75–150 releases — far beyond any realistic backlog.
    private static let maxReleasePages = 5

    /// An installed CrossOver whose Wine could be imported — nil on the DXMT tab, which has no such
    /// source, and nil when CrossOver isn't installed.
    ///
    /// STORED and refreshed by `refresh()`, not computed: detection touches the filesystem, and a computed
    /// property would re-read it on every redraw of the settings pane.
    public private(set) var crossOverWine: CrossOverWineImporter.Found?
    /// CrossOver's preview, when installed (Wine tab only): its Intel Wine imports like CrossOver 26's, its
    /// ARM64 Wine into a list of its own (`installedARM64`), never as a game's runtime.
    public private(set) var crossOverPreview: CrossOverWineImporter.Found?
    /// ARM64 Wine trees imported from the preview — for trying by hand; games don't use them yet.
    public private(set) var installedARM64: [String] = []

    /// Import CrossOver's Wine instead of downloading one. Returns whether it worked, so a caller that has
    /// more to do (the onboarding runs setup afterwards) can stop on failure rather than carrying on with
    /// no Wine.
    /// The CrossOver this tab could import from — nil when CrossOver isn't installed, or when it has
    /// nothing for this kind (an older build with no bundled DXMT).
    private func crossOverSource() -> CrossOverWineImporter.Found? {
        guard let component = kind.crossOverComponent,
              let found = CrossOverWineImporter.detect() else { return nil }
        return (component == .dxmt && !found.hasDXMT) ? nil : found
    }

    /// Import from CrossOver's preview: its Intel Wine (a runtime like any other) or its ARM64 one (kept apart).
    @discardableResult
    public func importFromCrossOverPreview(arm64: Bool) async -> Bool {
        guard !isInstalling, kind.crossOverComponent == .wine else { return false }
        if arm64 {
            isInstalling = true
            statusMessage = String(localized: "Importing from CrossOver…")
            defer { isInstalling = false }
            do {
                let name = try await manager.importFromCrossOver(.wineARM64,
                                                                 from: CrossOverWineImporter.previewAppPath)
                await refresh()
                statusMessage = String(localized: "Imported \(name) from CrossOver.")
                Task { await updateARM64Bridge() }   // the first ARM64 Wine: its Steam games need the bridge
                return true
            } catch {
                statusMessage = String(localized:
                    "Couldn't import from CrossOver: \((error as NSError).localizedDescription)")
                return false
            }
        }
        return await importFromCrossOver(appPath: CrossOverWineImporter.previewAppPath)
    }

    /// The ARM64 Wines' Steam bridge (`ARM64SteamBridge`), installed or brought up to date when an ARM64 Wine is
    /// there — at startup and after an ARM64 import. Taken from the release of the default Wine (built in the same
    /// run), and verified against its published `.sha256`. Best-effort: without it only Steam games started from
    /// Steam for macOS on an ARM64 Wine are affected, so a failure is kept in `arm64BridgeError`, not shown.
    public func updateARM64Bridge() async {
        guard kind.crossOverComponent == .wine, !installedARM64.isEmpty else { return }
        do {
            try await manager.updateARM64Bridge(repo: repo, requireDigest: true, preferringTag: defaultName)
            arm64BridgeError = nil
        } catch {
            arm64BridgeError = String(describing: error)
        }
    }
    /// Why the last `updateARM64Bridge` failed, nil when it didn't.
    public private(set) var arm64BridgeError: String?

    @discardableResult
    public func importFromCrossOver(appPath: String = CrossOverWineImporter.defaultAppPath) async -> Bool {
        guard !isInstalling, let component = kind.crossOverComponent else { return false }
        isInstalling = true
        statusMessage = String(localized: "Importing from CrossOver…")
        defer { isInstalling = false }
        do {
            let name = try await manager.importFromCrossOver(component, from: appPath)
            await refresh()
            // Adopt it if nothing else is set — the same courtesy `installLatest` does.
            if defaultName == nil, let new = installed.first(where: { $0.name == name }) {
                setDefault(new)
            }
            statusMessage = String(localized: "Imported \(name) from CrossOver.")
            if component == .wine { await addGStreamerAddOn(to: name) }
            return true
        } catch {
            statusMessage = String(localized:
                "Couldn't import from CrossOver: \((error as NSError).localizedDescription)")
            return false
        }
    }

    /// CrossOver ships GStreamer without libav/matroska, so an imported Wine can't play VC-1/WMV movies (Devil
    /// May Cry 5's) until the add-on is in. Best-effort: the import itself already succeeded, so a failure here
    /// is reported, never turned into a failed import.
    private func addGStreamerAddOn(to name: String) async {
        statusMessage = String(localized: "Imported \(name) from CrossOver. Adding the libav video decoders…")
        do {
            let tag = try await manager.addGStreamerAddOn(
                toRuntime: name, repo: repo, requireDigest: repo == Silo.wineRepo)
            statusMessage = tag.map { String(localized: "Imported \(name) from CrossOver, with \($0).") }
                ?? String(localized: "Imported \(name) from CrossOver.")
        } catch {
            statusMessage = String(localized:
                "Imported \(name) from CrossOver, but without the libav video decoders: \((error as NSError).localizedDescription)")
        }
    }

    /// Download + install the latest build of this kind published to Silo's releases. Self-contained —
    /// also used by the Library onboarding.
    public func installLatest() async {
        guard !isInstalling else { return }
        isInstalling = true
        defer { isInstalling = false }
        do {
            // The repo also hosts the app's own `v*` releases (and the other runtime kind), so the kind
            // picks its own newest release — and we PAGE until we find it. A single page silently broke as
            // soon as enough app releases stacked above the newest runtime tag (it sinks with every app
            // release), so onboarding would have started failing with "No <kind> build published yet." on a
            // repo that had the runtime published all along.
            var release: GitHubRelease?
            for page in 1...Self.maxReleasePages {
                // Page 1 failing is a real "can't reach GitHub" and propagates. A LATER page failing is not
                // worth discarding the search over — stop and use what we have, rather than turning a blip
                // on page 3 into an install failure.
                let batch: [GitHubRelease]
                if page == 1 {
                    batch = try await manager.availableReleases(repo: repo, limit: kind.releaseLimit, page: 1)
                } else if let more = try? await manager.availableReleases(
                    repo: repo, limit: kind.releaseLimit, page: page) {
                    batch = more
                } else { break }
                if batch.isEmpty { break }                    // ran off the end of the release list
                if let found = kind.pickRelease(batch) { release = found; break }
            }
            guard let release else {
                statusMessage = String(localized: "No \(kind.noun) build published yet.")
                return
            }
            // Already have the latest? Don't re-download — just say so (and adopt it as the default if none
            // is set).
            if let existing = installed.first(where: { $0.name == release.tagName }) {
                if defaultName == nil { setDefault(existing) }
                statusMessage = String(localized: "Latest \(kind.noun) (\(release.version)) is already installed.")
                return
            }
            guard let asset = RuntimeManager.preferredAsset(release) else {
                statusMessage = String(localized: "Latest \(kind.noun) release has no installable archive.")
                return
            }
            statusMessage = String(localized: "Downloading \(release.version)… \(kind.downloadHint)")
            // The built-in repo MUST publish a SHA-256 (fail-closed); a user's own override repo may not,
            // so the digest stays best-effort there.
            let requireDigest = repo == Silo.wineRepo
            _ = try await kind.install(release.tagName, asset.browserDownloadUrl, requireDigest)
            await refresh()
            if defaultName == nil, let new = installed.first(where: { $0.name == release.tagName }) {
                setDefault(new)
            }
            // A failed de-quarantine means Gatekeeper may block this runtime — warn now, at install time,
            // instead of leaving the eventual launch failure unexplained.
            let warning = await manager.lastHardeningIssue
            statusMessage = warning.map { String(localized: "Installed \(release.version) — ⚠️ \($0)") }
                ?? String(localized: "Installed \(release.version).")
        } catch {
            statusMessage = String(localized: "Couldn't install: \((error as NSError).localizedDescription)")
        }
    }

    public func remove(_ install: RuntimeInstall) async {
        do {
            try await manager.remove(name: install.name)
            let wasDefault = defaultName == install.name
            if wasDefault { defaultName = nil }
            await refresh()
            if wasDefault { onDefaultRemoved?() }   // clear the dangling path in the persisted config
            statusMessage = String(localized: "Removed \(install.displayName).")
        } catch {
            statusMessage = String(localized: "Couldn't remove: \((error as NSError).localizedDescription)")
        }
    }

    /// A manual game's name by id (AppEnvironment wires it), for the question before a removal.
    public var manualGameName: (@MainActor (UUID) -> String?)?

    /// What removing the Wine `name` also deletes (`RuntimeManager.bottles(ofWine:)`), one line per bottle; empty when
    /// nothing — then the Wine goes without a question, as before.
    public func bottlesRemoved(with name: String) async -> [String] {
        let bottles = await manager.bottlesOwned(byWine: name)
        return bottles.map { Self.describe(bottle: $0, gameName: manualGameName) }
    }

    /// Pure: how the removal question names a bottle.
    static func describe(bottle: URL, gameName: (@MainActor (UUID) -> String?)?) -> String {
        switch bottle.deletingLastPathComponent().lastPathComponent {
        case "SteamBottleARM64": return String(localized: "Windows Steam, with its sign-in")
        case "SteamNativeARM64": return String(localized: "The games started from Steam for macOS")
        case "SteamNativeARM64MF": return String(localized: "The games started from Steam for macOS, with Media Foundation")
        default:
            let id = bottle.lastPathComponent.split(separator: "@").first.flatMap { UUID(uuidString: String($0)) }
            let name = id.flatMap { gameName?($0) }
            return name.map { String(localized: "\($0), its copy for this Wine") }
                ?? String(localized: "A manual game's copy for this Wine")
        }
    }

    /// What is still set to an ARM64 Wine (`ARM64RuntimeUsage`) — wired by the app; nil = nothing checks.
    public var arm64Users: (@MainActor (String) async -> [String])?

    /// Remove an imported ARM64 Wine — refused while a game or the Windows Steam client is set to it, since their
    /// launch would then fail on a missing Wine.
    public func removeARM64(_ name: String) async {
        let users = await arm64Users?(name) ?? []
        guard users.isEmpty else {
            statusMessage = String(localized:
                "Can't remove \(name): \(users.joined(separator: ", ")) still use it. Choose another Wine for them first.")
            return
        }
        do {
            try await manager.removeARM64(name: name)
            await refresh()
            statusMessage = String(localized: "Removed \(name).")
        } catch {
            statusMessage = String(localized: "Couldn't remove: \((error as NSError).localizedDescription)")
        }
    }

    public func setDefault(_ install: RuntimeInstall) {
        defaultName = install.name
        onDefaultChanged?(install)
        statusMessage = install.isUsable
            ? String(localized: "Default \(kind.noun): \(install.displayName).")
            : String(localized: "Set default, but \(kind.unusableWarning) \(install.displayName).")
    }

    public func isDefault(_ install: RuntimeInstall) -> Bool { defaultName == install.name }
}
