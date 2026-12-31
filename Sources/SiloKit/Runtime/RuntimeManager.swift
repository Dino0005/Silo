import Foundation

/// Downloads and manages Wine/GPTK runtimes under the Runtimes dir (Heroic-style), with zero
/// dependency on Homebrew. Metadata + download use `URLSession`; extraction uses `tar` via the
/// `ProcessRunning` seam so it's testable without a real archive.
public actor RuntimeManager {
    private let paths: AppPaths
    private let runner: ProcessRunning
    private let session: URLSession
    private let fileManager: FileManager

    public init(
        paths: AppPaths,
        runner: ProcessRunning,
        session: URLSession = .shared,
        fileManager: FileManager = .default
    ) {
        self.paths = paths
        self.runner = runner
        self.session = session
        self.fileManager = fileManager
    }

    public enum RuntimeError: Error, Sendable, Equatable {
        case badResponse(Int)
        case downloadFailed(Int)
        case extractionFailed(Int32)
        case checksumMismatch(expected: String, actual: String)
        /// No `<url>.sha256` was published but a digest is required for this repo (the built-in repo —
        /// see `requireDigest`). Never silently downgrade integrity for code we point users at.
        case checksumUnavailable
        /// The release name/tag couldn't be reduced to a safe single path component (path-traversal
        /// attempt, e.g. a release literally named `../../evil`). See `safeRuntimeComponent`.
        case unsafeRuntimeName(String)
        /// A bottle made for the Wine being removed is running (its wineserver is up): nothing was removed.
        case bottleInUse(String)
    }

    /// The bottles that exist only for the Wine `name`, so they go with it: Windows Steam's bottle on that ARM64 Wine
    /// (`steamBottleARM64`), the bottle of games launched from Steam for macOS on it (`NativeSteamARM64`) and its Media
    /// Foundation twin, and every manual game's own copy for it (`<id>@<name>`). Left behind, they were never opened
    /// again — the 41428 Preview's came to 9 GB (2026-12-24). A bottle shared across Wines (the Steam bottle, a manual game's own) is never here.
    static func bottles(ofWine name: String, paths: AppPaths, fileManager: FileManager = .default) -> [URL] {
        let manual = ((try? fileManager.contentsOfDirectory(atPath: paths.manualBottlesDir.path)) ?? [])
            .filter { $0.hasSuffix("@\(name)") }
            .sorted()
            .map { paths.manualBottlesDir.appendingPathComponent($0, isDirectory: true) }
        let steam = [paths.steamBottleARM64(runtime: name), paths.nativeSteamBottleARM64(runtime: name),
                     paths.nativeSteamBottleARM64MF(runtime: name)]
        return (steam + manual).filter { fileManager.fileExists(atPath: $0.path) }
    }

    /// `bottles(ofWine:)` for this manager's paths.
    public func bottlesOwned(byWine name: String) -> [URL] {
        guard let safe = Self.safeRuntimeComponent(name) else { return [] }
        return Self.bottles(ofWine: safe, paths: paths, fileManager: fileManager)
    }

    /// Delete `bottles(ofWine:)` — all or none: refused while any of them runs.
    private func removeBottles(ofWine name: String) throws {
        let bottles = Self.bottles(ofWine: name, paths: paths, fileManager: fileManager)
        if let live = bottles.first(where: { WineServerProbe.isLive(prefix: $0, fileManager: fileManager) }) {
            throw RuntimeError.bottleInUse(live.lastPathComponent)
        }
        for bottle in bottles { try fileManager.removeItem(at: bottle) }
    }

    /// A release tag is a flat label, never a path. Reduce it to a single safe path component
    /// (strip path separators, leading dots, NUL); returns nil if nothing safe remains.
    static func safeRuntimeComponent(_ raw: String) -> String? {
        let cleaned = raw.replacingOccurrences(of: "\0", with: "")
        guard !cleaned.contains("/"), cleaned != "." , cleaned != "..",
              !cleaned.hasPrefix(".."), !cleaned.isEmpty else { return nil }
        return cleaned
    }

    /// Install one of CrossOver's runtimes into `Runtimes/`, returning its name.
    @discardableResult
    public func importFromCrossOver(
        _ component: CrossOverWineImporter.Component,
        from appPath: String = CrossOverWineImporter.defaultAppPath
    ) async throws -> String {
        let into = component == .wineARM64 ? paths.runtimesARM64Dir : paths.runtimesDir
        return try await CrossOverWineImporter(runner: runner).install(component, from: appPath, into: into)
    }

    /// The ARM64 Wine trees imported so far (`AppPaths.runtimesARM64Dir`), newest name first.
    public func installedARM64Wine() -> [String] { Self.installedARM64Wine(in: paths.runtimesARM64Dir) }

    /// The imported ARM64 Wines in `dir` (`AppPaths.runtimesARM64Dir`), newest name first; also read by the guard.
    public static func installedARM64Wine(in dir: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted(by: >)
    }

    /// Remove an imported ARM64 Wine, the per-game copies derived from it (`.games/<name>`, a clone of the Wine per
    /// game — dead weight once the Wine is gone) and the bottles made only for it (`bottles(ofWine:)`; the caller
    /// asks first, they hold that Wine's Steam sign-in and the saves of games played there).
    public func removeARM64(name: String) throws {
        let safe = try Self.requireSafeComponent(name)
        try removeBottles(ofWine: safe)
        let dir = paths.runtimesARM64Dir.appendingPathComponent(safe, isDirectory: true)
        if fileManager.fileExists(atPath: dir.path) { try fileManager.removeItem(at: dir) }
        let copies = paths.runtimesARM64Dir.appendingPathComponent(".games", isDirectory: true)
            .appendingPathComponent(safe, isDirectory: true)
        if fileManager.fileExists(atPath: copies.path) { try fileManager.removeItem(at: copies) }
    }

    /// Add the libav + matroska add-on (`GStreamerAddOn`) to an installed runtime in CrossOver's lib64 layout —
    /// what an imported CrossOver Wine lacks for VC-1/WMV movies. Finds the `gst-libav-1.<minor>.*` release
    /// matching the runtime's own GStreamer in `repo`, downloads it through the same verified engine as a
    /// runtime (`install`, into a hidden `.addon-<tag>` dir that never lists as a runtime), merges it, then
    /// removes the download. Returns the add-on's tag, or nil when the runtime already had it.
    @discardableResult
    public func addGStreamerAddOn(toRuntime name: String, repo: String, requireDigest: Bool) async throws -> String? {
        let runtime = paths.runtimesDir.appendingPathComponent(try Self.requireSafeComponent(name), isDirectory: true)
        if GStreamerAddOn.isInstalled(inRuntime: runtime) { return nil }
        guard let minor = GStreamerAddOn.gstreamerMinor(ofRuntime: runtime) else { throw GStreamerAddOn.AddOnError.noGStreamer }

        var release: GitHubRelease?
        for page in 1...5 {   // add-on tags sit among the app and runtime releases (see availableReleases)
            let batch = try await availableReleases(repo: repo, limit: 30, page: page)
            if batch.isEmpty { break }
            if let found = GStreamerAddOn.release(in: batch, forMinor: minor) { release = found; break }
        }
        guard let release, let asset = Self.preferredAsset(release) else {
            throw GStreamerAddOn.AddOnError.noRelease(minor: minor)
        }
        let scratch = ".addon-\(release.tagName)"
        try await install(name: scratch, from: asset.browserDownloadUrl, requireDigest: requireDigest)
        let extracted = paths.runtimesDir.appendingPathComponent(scratch, isDirectory: true)
        defer { try? fileManager.removeItem(at: extracted) }
        guard let package = GStreamerAddOn.packageRoot(in: extracted) else { throw GStreamerAddOn.AddOnError.badPackage }
        try GStreamerAddOn.merge(package: package, intoRuntime: runtime, runtimeMinor: minor)
        return release.tagName
    }

    /// The ARM64 Wines' Steam bridge (`ARM64SteamBridge`).
    public var arm64BridgeDir: URL { paths.runtimesARM64Dir.appendingPathComponent(".bridge", isDirectory: true) }

    /// Install the ARM64 Wines' Steam bridge from `repo`, or update it when the published package changed (its
    /// `.sha256` differs from the installed one's). Verified like a runtime (`install`), checked for
    /// `ARM64SteamBridge.requiredFiles`, then swapped in whole. - Returns: the release tag when it was installed now,
    /// nil when already current.
    @discardableResult
    public func updateARM64Bridge(repo: String, requireDigest: Bool, preferringTag: String?) async throws -> String? {
        var found: (release: GitHubRelease, asset: GitHubRelease.Asset)?
        for page in 1...5 {   // the Wine release sits among the app's own and the other runtimes' (availableReleases)
            let batch: [GitHubRelease]
            do { batch = try await availableReleases(repo: repo, limit: 30, page: page) } catch {
                if found != nil { break } else { throw error }   // a later page failing keeps the newest found
            }
            if let hit = ARM64SteamBridge.release(in: batch, preferring: preferringTag), found == nil
                || hit.release.tagName == preferringTag { found = hit }
            if found?.release.tagName == preferringTag || (found != nil && preferringTag == nil) || batch.count < 30 { break }
        }
        guard let found else { throw ARM64SteamBridge.Failure.notPublished }

        let marker = arm64BridgeDir.appendingPathComponent(ARM64SteamBridge.digestFile)
        let published = await expectedSHA256(for: found.asset.browserDownloadUrl)
        let installed = (try? String(contentsOf: marker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let published, published == installed,
           ARM64SteamBridge.missingFiles(in: arm64BridgeDir, fileManager: fileManager).isEmpty {
            return nil
        }

        let scratch = ".arm64-bridge-download"
        try await install(name: scratch, from: found.asset.browserDownloadUrl, requireDigest: requireDigest)
        let extracted = paths.runtimesDir.appendingPathComponent(scratch, isDirectory: true)
        defer { try? fileManager.removeItem(at: extracted) }
        let missing = ARM64SteamBridge.missingFiles(in: extracted, fileManager: fileManager)
        guard missing.isEmpty else { throw ARM64SteamBridge.Failure.incomplete(missing) }
        if let published { try Data(published.utf8).write(to: extracted.appendingPathComponent(ARM64SteamBridge.digestFile)) }

        // Swapped in whole: never a mix of two builds' halves (the DLL and the .so come from one lsteamclient).
        try fileManager.createDirectory(at: paths.runtimesARM64Dir, withIntermediateDirectories: true)
        let previous = paths.runtimesARM64Dir.appendingPathComponent(".bridge.previous", isDirectory: true)
        try? fileManager.removeItem(at: previous)
        if fileManager.fileExists(atPath: arm64BridgeDir.path) { try fileManager.moveItem(at: arm64BridgeDir, to: previous) }
        do {
            try fileManager.moveItem(at: extracted, to: arm64BridgeDir)
        } catch {
            if fileManager.fileExists(atPath: previous.path) { try? fileManager.moveItem(at: previous, to: arm64BridgeDir) }
            throw error
        }
        try? fileManager.removeItem(at: previous)
        return found.release.tagName
    }

    /// The latest `limit` releases of `repo` (newest first) — for the Heroic-style Wine list.
    ///
    /// - Parameter page: 1-based page of the release list. **Load-bearing:** the runtime repo interleaves
    ///   the app's own `v*` releases with the runtime tags (`wine-cx-*`, `dxmt-*`), so the newest runtime
    ///   of a given kind steadily sinks as app releases are published. Fetching only page 1 meant that once
    ///   enough releases stacked above it, `pickRelease` found nothing and onboarding died with
    ///   "No Wine build published yet." — on a repo that has Wine published all along. Callers page until
    ///   they find their kind (see `RuntimeViewModel.installLatest`). On this fork both `Silo.wineRepo` and
    ///   `Silo.updateRepo` are Dino0005/Silo, where the runtime tags sink under the app's `v*` releases just
    ///   the same, so the paging applies unchanged.
    public func availableReleases(repo: String, limit: Int = 3, page: Int = 1) async throws -> [GitHubRelease] {
        let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=\(limit)&page=\(page)")!
        try DownloadGuard.requireHTTPS(url)   // defense-in-depth: every remote fetch goes through the guard
        let (data, response) = try await session.data(for: .github(url))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw RuntimeError.badResponse((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([GitHubRelease].self, from: data)
    }

    /// The installable archive asset of a release (prefers tar/zip archives). A release can also carry packages for an
    /// ARM64 Wine (`steam-bridge-arm64…`, `dxmt-arm64…`) and GitHub lists assets by name, so one of those can come
    /// first: they are never the release's main archive (seen 2026-12-26 — Settings → Wine downloaded the bridge).
    public static func preferredAsset(_ release: GitHubRelease) -> GitHubRelease.Asset? {
        let extensions = [".tar.xz", ".tar.gz", ".tgz", ".tar", ".zip"]
        return release.assets.first { asset in
            let name = asset.name.lowercased()
            return !name.contains("-arm64") && extensions.contains { name.hasSuffix($0) }
        }
    }

    /// Wine builds installed under the Runtimes dir (dirs containing a locatable wine binary). Excludes
    /// a backend's variant CLONE (`<base>-dxmt`): the clone carries a wine binary too, so without this
    /// filter a DXMT clone would masquerade as a separate installed Wine (see `RuntimeVariants`).
    public func installedWines() -> [WineInstall] {
        guard let dirs = try? fileManager.contentsOfDirectory(
            at: paths.runtimesDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return dirs.compactMap { dir -> WineInstall? in
            guard !dir.lastPathComponent.hasPrefix("."),        // crash-leftover staging tree, not an install
                  !RuntimeVariants.isVariantClone(dir.lastPathComponent),
                  let binary = Self.locateWineBinary(in: dir) else { return nil }
            return WineInstall(name: dir.lastPathComponent, installDir: dir, wineBinary: binary)
        }.sorted { $0.name > $1.name }   // newest tag first
    }

    /// Download + extract a Wine build and locate its binary. `requireDigest` mandates a published
    /// `<url>.sha256` (fail-closed) when installing from the built-in repo; pass `false` only for a
    /// user-overridden custom repo (best-effort, mirroring the legacy behavior).
    @discardableResult
    public func installWine(
        name: String, from downloadURL: URL, requireDigest: Bool = false
    ) async throws -> WineInstall {
        let safe = try Self.requireSafeComponent(name)
        _ = try await install(name: safe, from: downloadURL, requireDigest: requireDigest)
        let dir = paths.runtimesDir.appendingPathComponent(safe, isDirectory: true)
        return WineInstall(name: safe, installDir: dir, wineBinary: Self.locateWineBinary(in: dir))
    }

    /// `safeRuntimeComponent` or throw — the boundary check applied before any tag/name builds a path.
    private static func requireSafeComponent(_ name: String) throws -> String {
        guard let safe = safeRuntimeComponent(name) else {
            throw RuntimeError.unsafeRuntimeName(name)
        }
        return safe
    }

    /// Recursively find a `wine64`/`wine` loader, preferring one under a `bin` directory.
    /// Only matches files/symlinks — NOT directories (e.g. a GPTK runtime's `lib/wine` dir, which
    /// would otherwise make GPTK installs masquerade as Wine).
    public static func locateWineBinary(in dir: URL, fileManager: FileManager = .default) -> URL? {
        // Fast path: the standard runtime layout puts the loader at <root>/bin/wine64 (the walk's own top
        // preference). Return it directly so the common case doesn't enumerate the whole runtime (thousands
        // of lib/wine PE files) — a real cost at bootstrap, worse on a slow external volume.
        let standard = dir.appendingPathComponent("bin/wine64")
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: standard.path, isDirectory: &isDir), !isDir.boolValue { return standard }

        guard let enumerator = fileManager.enumerator(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return nil }
        var candidates: [URL] = []
        for case let url as URL in enumerator
        where url.lastPathComponent == "wine64" || url.lastPathComponent == "wine" {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isDir { candidates.append(url) }
        }
        func inBin(_ url: URL) -> Bool { url.deletingLastPathComponent().lastPathComponent == "bin" }
        return candidates.first { $0.lastPathComponent == "wine64" && inBin($0) }
            ?? candidates.first { $0.lastPathComponent == "wine64" }
            ?? candidates.first(where: inBin)
            ?? candidates.first
    }

    // MARK: - DXMT (reuses the same download+extract+harden engine as Wine)

    /// A DXMT runtime's module dir inside an extracted release — the `x86_64-windows` folder, found by its
    /// signature files (`d3d11.dll` + `winemetal.dll`) rather than assuming the exact tree depth. The DXMT
    /// counterpart of `locateWineBinary`.
    /// Whether `candidate` looks like a real DXMT module dir: `winemetal.dll` + `d3d11.dll` present, but
    /// `d3d12.dll` ABSENT. A real DXMT install never covers d3d12 (see GraphicsBackend.dllOverrides) —
    /// GPTK's own D3DMetal bridge does, AND also ships its own winemetal.dll under the same Wine-upstream
    /// naming convention (confirmed in practice: a CrossOver-derived base runtime carries GPTK's
    /// winemetal.dll + d3d12.dll side by side with d3d11.dll, which the d3d11+winemetal signature alone
    /// would misidentify as a DXMT install).
    private static func isRealDXMTModuleDir(_ candidate: URL, fileManager: FileManager) -> Bool {
        fileManager.fileExists(atPath: candidate.appendingPathComponent("winemetal.dll").path)
            && fileManager.fileExists(atPath: candidate.appendingPathComponent("d3d11.dll").path)
            && !fileManager.fileExists(atPath: candidate.appendingPathComponent("d3d12.dll").path)
    }

    /// The STANDARD DXMT layout only (`<root>/lib/wine/x86_64-windows`) — no recursive search. Used to
    /// list pre-existing runtime folders as "installed DXMT": a runtime that legitimately bundles its own
    /// DXMT somewhere nested (e.g. a CrossOver-derived copy's own `lib/dxmt/x86_64-windows`, a real DXMT
    /// build CrossOver ships alongside its GPTK integration) should NOT be surfaced as if it were a
    /// standalone DXMT install Silo itself manages — only `installDXMT`'s own extractions, which always
    /// land at this exact standard path, should be.
    static func standardDXMTLibDir(in dir: URL, fileManager: FileManager = .default) -> URL? {
        // A standalone DXMT release (what installDXMT extracts) has x86_64-windows directly at its own
        // top level — confirmed against a real installation's on-disk layout. NOT under lib/wine/: that
        // nesting only exists for a variant CLONE's overlay destination (<base>-dxmt/lib/wine/...), and
        // clones are already excluded by installedDXMT's isVariantClone guard before this is ever called.
        let standard = dir.appendingPathComponent("x86_64-windows")
        return isRealDXMTModuleDir(standard, fileManager: fileManager) ? standard : nil
    }

    /// Full recursive search — needed only right after extracting a FRESH DXMT archive (`installDXMT`),
    /// whose internal top-level directory nesting isn't known in advance. NOT used to list pre-existing
    /// runtime folders — see `standardDXMTLibDir` for that (a full recursive scan of an arbitrary,
    /// unrelated runtime folder is over-broad and can match a bundled DXMT that isn't Silo's own install).
    public static func locateDXMTLibDir(in dir: URL, fileManager: FileManager = .default) -> URL? {
        let standard = dir.appendingPathComponent("lib/wine/x86_64-windows")
        if isRealDXMTModuleDir(standard, fileManager: fileManager) { return standard }

        guard let enumerator = fileManager.enumerator(at: dir, includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in enumerator where url.lastPathComponent == "winemetal.dll" {
            let parent = url.deletingLastPathComponent()
            if isRealDXMTModuleDir(parent, fileManager: fileManager) { return parent }
        }
        return nil
    }

    /// DXMT builds installed under the Runtimes dir (dirs containing a locatable DXMT module dir).
    /// Excludes a backend's variant CLONE (`<base>-dxmt`): the clone has the DXMT modules overlaid into
    /// it, so without this filter it would masquerade as a standalone installed DXMT runtime.
    public func installedDXMT() -> [DXMTInstall] {
        guard let dirs = try? fileManager.contentsOfDirectory(
            at: paths.runtimesDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return dirs.compactMap { dir -> DXMTInstall? in
            guard !dir.lastPathComponent.hasPrefix("."),        // crash-leftover staging tree, not an install
                  !RuntimeVariants.isVariantClone(dir.lastPathComponent),
                  let lib = Self.standardDXMTLibDir(in: dir) else { return nil }
            return DXMTInstall(name: dir.lastPathComponent, installDir: dir, libDir: lib)
        }.sorted { $0.name > $1.name }   // newest tag first
    }

    /// Download + extract a DXMT build and locate its module dir — the DXMT counterpart of `installWine`,
    /// sharing the exact same `install` engine (HTTPS-only, mandatory/best-effort SHA-256, safe extract,
    /// de-quarantine + ad-hoc sign — `winemetal.so` needs the hardening just like Wine).
    @discardableResult
    public func installDXMT(
        name: String, from downloadURL: URL, requireDigest: Bool = false
    ) async throws -> DXMTInstall {
        let safe = try Self.requireSafeComponent(name)
        try await install(name: safe, from: downloadURL, requireDigest: requireDigest)
        let dir = paths.runtimesDir.appendingPathComponent(safe, isDirectory: true)
        return DXMTInstall(name: safe, installDir: dir, libDir: Self.locateDXMTLibDir(in: dir))
    }

    /// Pick the DXMT release to install for a given wine. DXMT releases are tagged
    /// `dxmt-<ver>-cx<wine version>`, so prefer the one built against `wineRuntimeName` (e.g.
    /// `wine-cx-26.2.0`) to keep the winemetal.so↔wine ABI paired; fall back to the newest `dxmt-*`
    /// (GitHub returns releases newest-first) when there's no exact match or no wine is set. Pure.
    public static func matchedDXMTRelease(
        _ releases: [GitHubRelease], forWine wineRuntimeName: String?
    ) -> GitHubRelease? {
        let dxmt = releases.filter { $0.tagName.lowercased().hasPrefix("dxmt") }
        if let cx = wineRuntimeName.flatMap(wineCXVersion),
           let matched = dxmt.first(where: { $0.tagName.hasSuffix("-cx\(cx)") }) {
            return matched
        }
        return dxmt.first
    }

    /// The source version embedded in a wine runtime name (`wine-cx-26.2.0` → `26.2.0`), or nil.
    static func wineCXVersion(_ runtimeName: String) -> String? {
        let prefix = "wine-cx-"
        return runtimeName.hasPrefix(prefix) ? String(runtimeName.dropFirst(prefix.count)) : nil
    }

    // MARK: - Shared download engine

    /// Download an asset and extract it into `Runtimes/<name>` (the shared download+extract engine;
    /// `installWine` / `installDXMT` wrap it and locate the binary / module dir). `name` is sanitized to a
    /// single safe path component before it builds any path (path-traversal defense). When `requireDigest`
    /// is true a published `<url>.sha256` is mandatory (fail-closed) — see the integrity check below.
    public func install(name: String, from downloadURL: URL, requireDigest: Bool = false) async throws {
        let safeName = try Self.requireSafeComponent(name)
        try DownloadGuard.requireHTTPS(downloadURL)   // reject http/file/other before any network call
        try fileManager.createDirectory(at: paths.runtimesDir, withIntermediateDirectories: true)

        let (tempFile, response) = try await session.download(from: downloadURL)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RuntimeError.downloadFailed(http.statusCode)
        }

        let archive = paths.runtimesDir.appendingPathComponent("\(safeName).archive")
        if fileManager.fileExists(atPath: archive.path) { try fileManager.removeItem(at: archive) }
        try fileManager.moveItem(at: tempFile, to: archive)
        defer { try? fileManager.removeItem(at: archive) }

        // Supply-chain integrity: an archive must match its published <url>.sha256 before we extract +
        // run ~250 MB of unsigned native code. For the built-in repo the digest is MANDATORY
        // (`requireDigest`) — never silently downgrade integrity for code we point users at; for a
        // user's own override it stays best-effort (skipped if no digest published). NB: a matching
        // digest defeats MITM/CDN tampering, NOT a compromised release (the digest ships from the same
        // place) — that requires notarization (separate, human-gated).
        if let expected = await expectedSHA256(for: downloadURL) {
            let actual = try FileDigest.sha256(ofFileAt: archive)
            guard actual == expected else {
                throw RuntimeError.checksumMismatch(expected: expected, actual: actual)
            }
        } else if requireDigest {
            throw RuntimeError.checksumUnavailable
        }

        let dest = paths.runtimesDir.appendingPathComponent(safeName, isDirectory: true)
        // Belt-and-suspenders: the extraction target must stay inside the Runtimes dir.
        let runtimesPath = paths.runtimesDir.standardizedFileURL.path
        guard dest.standardizedFileURL.path.hasPrefix(runtimesPath) else {
            throw RuntimeError.unsafeRuntimeName(name)
        }

        // Extract into a private staging dir, then publish to `dest` with an atomic rename — so a reinstall
        // of an existing name never merges stale files over the old tree, and a mid-extract failure leaves
        // any existing good install untouched (the old path extracted in place + removed `dest` on failure).
        let staging = paths.runtimesDir
            .appendingPathComponent(".\(safeName).extracting-\(UUID().uuidString)", isDirectory: true)
        try? fileManager.removeItem(at: staging)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }   // cleaned on any failure, or after the move

        // The name check above validates only the destination NAME; protection against `../` entries INSIDE
        // the archive rests on two layers: (1) the archive's integrity is verified first (mandatory SHA-256
        // for the built-in repo, `requireDigest`), and (2) macOS `bsdtar` (libarchive) refuses upward
        // traversal by default — we never pass `-P`/`--absolute-paths`. A custom repo with best-effort digests
        // still gets layer (2).
        let result = try await runner.run(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-xf", archive.path, "-C", staging.path],
            environment: [:], currentDirectory: nil
        )
        guard result.succeeded else { throw RuntimeError.extractionFailed(result.exitCode) }

        // NB: the runtime intentionally SHIPS libSDL2 (winebus's game-controller backend dlopens it). It's
        // the pinned SDL_VERSION built from source (see build-wine.sh / bundle-wine-dylibs.sh), NOT the
        // generic Homebrew libSDL2 that used to abort Wine off the main thread — so we no longer strip it.

        // Downloaded Wine is unsigned + quarantined → Gatekeeper blocks it until the quarantine flag is
        // stripped (x86_64 runs unsigned, so no signing is needed — see `deQuarantine`). Best-effort, but
        // remember a failure so the installing UI can warn instead of leaving a later block unexplained.
        lastHardeningIssue = await deQuarantine(staging, using: runner).issue(for: dest)

        // Atomic publish: replace any prior install only now that the staged tree is complete + hardened.
        if fileManager.fileExists(atPath: dest.path) { try fileManager.removeItem(at: dest) }
        try fileManager.moveItem(at: staging, to: dest)
    }

    /// The warning from the most recent install's hardening pass, or nil when it applied cleanly.
    public private(set) var lastHardeningIssue: String?

    /// Remove an installed runtime, plus any secondary-backend variant CLONE derived from it
    /// (`<name>-dxmt`). The clone is derived state: `RuntimeVariants.ensureClone` keeps an EXISTING clone
    /// untouched, so a clone whose base was removed can never be re-adopted — leaving it behind is
    /// permanent dead weight. (A launch re-derives a fresh clone from whatever base is current.)
    public func remove(name: String) throws {
        // A manual game's own copy for this Wine (`bottles(ofWine:)`) goes with it — an Intel Wine has no other.
        try removeBottles(ofWine: try Self.requireSafeComponent(name))
        let dir = paths.runtimesDir.appendingPathComponent(name, isDirectory: true)
        if fileManager.fileExists(atPath: dir.path) { try fileManager.removeItem(at: dir) }
        for backend in GraphicsBackend.allCases where backend != .gptk {
            let clone = paths.runtimesDir.appendingPathComponent(
                RuntimeVariants.cloneName(ofBase: name, backend: backend), isDirectory: true)
            if fileManager.fileExists(atPath: clone.path) { try fileManager.removeItem(at: clone) }
        }
    }

    /// Fetch the expected SHA-256 from a sibling `<url>.sha256` (shasum format: "<hex>  filename").
    /// Returns nil if none is published (best-effort verification).
    ///
    /// Retried once. This used to swallow EVERY failure into "no checksum published", so with
    /// `requireDigest` — always true for the built-in repo — a single DNS hiccup or timeout on the tiny
    /// sidecar threw away a COMPLETED ~250 MB download and told the user it couldn't be verified. A genuine
    /// 404 is conclusive and returns immediately; only transport failures get a second chance.
    private func expectedSHA256(for downloadURL: URL) async -> String? {
        let shaURL = downloadURL.appendingPathExtension("sha256")
        guard (try? DownloadGuard.requireHTTPS(shaURL)) != nil else { return nil }
        for attempt in 0..<2 {
            guard let (data, response) = try? await session.data(from: shaURL),
                  let http = response as? HTTPURLResponse else {
                if attempt == 0 { continue } else { return nil }   // transient — one retry
            }
            guard http.statusCode == 200 else { return nil }       // 404 etc. → genuinely not published
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            return text.split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map { $0.lowercased() }
        }
        return nil
    }

}
