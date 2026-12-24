import Foundation
import CryptoKit

/// The shared "Steam bottle": one Wine prefix that hosts a logged-in **Windows Steam client** plus the
/// games that run co-resident with it. This is the post-revert model for Steamworks/DRM games —
/// Steamworks IPC is prefix-scoped, so the game and its Steam client must share a prefix.
///
/// Flow: `provision` (wineboot) → `installSteam` (silent SteamSetup.exe) → `launchSteam` → the user signs
/// in once (Steam caches it) → launch games in the same prefix. All process execution goes through the
/// `ProcessRunning` seam, so the orchestration unit-tests with no Wine/Steam present; the runtime
/// behaviour is validated on a real Mac.
public struct SteamBottle: Sendable {
    private let runner: ProcessRunning
    private let session: URLSession
    private let paths: AppPaths
    /// Pinned SHA-256 the downloaded-then-EXECUTED third-party artifacts are verified against before they run
    /// (core-font `.exe`s keyed by `coreFonts` entry; d3dcompiler cabs keyed by member). A missing key means
    /// "not pinned → don't verify" — production always passes the full `Silo` maps (a completeness test
    /// guarantees no gaps), while tests inject `[:]` to exercise the install flow with stub bytes.
    private let coreFontDigests: [String: String]
    private let d3dCabDigests: [String: String]
    // Computed (not stored): FileManager isn't Sendable, but the shared instance is fine to use.
    private var fileManager: FileManager { .default }

    /// Which bottle this instance operates on. Everything below — prefix, client dir, exe, CEF dir, log —
    /// follows from it, so the same type drives the normal bottle and its Media Foundation clone.
    public let kind: AppPaths.SteamBottleKind
    /// The imported ARM64 Wine this bottle belongs to (`AppPaths.steamBottleARM64(runtime:)`), or nil for the
    /// Intel bottles. Its client runs on that Wine, never on the Intel one.
    public let arm64Runtime: String?
    /// Where `disableWebHelperWrapperFlag` is read from. Injectable so a test can flip it without touching
    /// the process environment.
    private let environment: [String: String]

    public init(
        runner: ProcessRunning, session: URLSession = .shared, paths: AppPaths,
        kind: AppPaths.SteamBottleKind = .standard,
        arm64Runtime: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        coreFontDigests: [String: String] = Silo.coreFontSHA256,
        d3dCabDigests: [String: String] = [
            Silo.d3dCompiler47X64Member: Silo.d3dCompiler47X64CabSHA256,
            Silo.d3dCompiler47X86Member: Silo.d3dCompiler47X86CabSHA256,
        ]
    ) {
        self.runner = runner
        self.session = session
        self.paths = paths
        self.kind = kind
        self.arm64Runtime = arm64Runtime
        self.environment = environment
        self.coreFontDigests = coreFontDigests
        self.d3dCabDigests = d3dCabDigests
    }

    // The bottle's paths. The ARM64 bottle has the same layout under its own root.
    private var prefixDir: URL {
        arm64Runtime.map { paths.steamBottleARM64(runtime: $0) } ?? paths.steamBottleRoot(kind)
    }
    private var clientDir: URL {
        arm64Runtime.map { Self.arm64ClientDir(paths: paths, runtime: $0) } ?? paths.steamBottleClientDir(kind)
    }

    /// The Steam client's folder in the ARM64 Wine's bottle (`AppPaths.steamBottleARM64(runtime:)`).
    static func arm64ClientDir(paths: AppPaths, runtime: String) -> URL {
        paths.steamBottleARM64(runtime: runtime).appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
    }
    private var exe: URL { clientDir.appendingPathComponent("steam.exe") }
    private var cefDir: URL { clientDir.appendingPathComponent("bin/cef") }
    private var log: URL { arm64Runtime == nil ? paths.steamBottleLog(kind) : paths.steamBottleARM64Log }

    public enum BottleError: Error, Sendable, Equatable {
        case wineNotConfigured
        case winebootFailed(Int32)
        case installerDownloadFailed(Int)
        case steamInstallFailed(Int32)
        /// A user-guided, license-bearing component installer was cancelled/declined (its window closed
        /// without a successful install). Fatal to setup — the bottle would otherwise be half-provisioned —
        /// but leaves the component UNMARKED so the next Set up run re-prompts it.
        case componentCancelled(BottleComponent)
    }

    /// The bottle's Wine prefix.
    public var prefix: URL { prefixDir }
    /// The bottle's client log (Settings → Bottle log).
    public var logURL: URL { log }

    /// Steam is installed in the bottle once `steam.exe` exists.
    public var isSteamInstalled: Bool { fileManager.fileExists(atPath: exe.path) }

    /// Whether this bottle's root volume is currently mounted — a relocated external drive can be ejected.
    /// Guards setup from creating a PHANTOM bottle on the boot disk at the now-missing `/Volumes/...` path.
    public var isRootReachable: Bool { paths.bottlesRootReachable }

    /// The FULL client is downloaded: `steamui.dll` AND a CEF `steamwebhelper.exe` (the login UI) both
    /// present. A fresh bootstrapper has neither; the first-run self-update brings both. NB: Steam extracts
    /// these files WHILE the update is still downloading, so their presence alone is NOT "the update is
    /// done" — the warm-up ALSO waits for `isUpdateCommitted()` before shutting Steam down, or the
    /// incomplete update rolls back.
    var isClientFullyDownloaded: Bool {
        // This bottle's own client dir — the ARM64 bottle's too (it once read the Intel bottle's, so a warmed Intel
        // client made a fresh ARM64 setup skip its warm-up).
        Self.hasWarmedClient(clientDir: clientDir, fileManager: fileManager)
    }

    /// Whether the bottle has a WARMED Steam client on disk — steamui.dll AND a CEF steamwebhelper.exe —
    /// not just the ~2 MB bootstrapper (`steam.exe`). Pure path checks (no process/instance state), so the
    /// library can probe it OFF-MAIN without constructing a `SteamBottle`. A failed/interrupted first-run
    /// warm-up leaves only the bootstrapper, which must NOT read as "installed/ready" (else onboarding shows
    /// the step "Done" over a non-functional bottle).
    static func hasWarmedClient(
        paths: AppPaths, kind: AppPaths.SteamBottleKind = .standard,
        fileManager: FileManager = .default
    ) -> Bool {
        hasWarmedClient(clientDir: paths.steamBottleClientDir(kind), fileManager: fileManager)
    }

    /// `hasWarmedClient` for the Steam client in `clientDir` (`…/Program Files (x86)/Steam`).
    static func hasWarmedClient(clientDir client: URL, fileManager: FileManager = .default) -> Bool {
        guard fileManager.fileExists(atPath: client.appendingPathComponent("steamui.dll").path) else { return false }
        let cef = client.appendingPathComponent("bin/cef")
        let dirs = (try? fileManager.contentsOfDirectory(at: cef, includingPropertiesForKeys: nil)) ?? []
        return dirs.contains { fileManager.fileExists(atPath: $0.appendingPathComponent("steamwebhelper.exe").path) }
    }

    /// Truncate the bottle's Steam log. The warm-up calls this before its first launch so
    /// `isUpdateCommitted()` reflects only THIS run — the log lives outside the client dir and persists across
    /// setups, so a stale `Update complete` from a prior run would otherwise fire the warm-up's completion
    /// instantly.
    func resetLog() {
        try? Data().write(to: log)
    }

    /// Whether Steam's updater has COMMITTED the client, read from its log. Steam logs `Update complete` only
    /// after downloading, extracting, and committing the NTFS transaction (verified in a real run) — that's
    /// the definitive "the client is installed" signal the warm-up waits for before shutting Steam down;
    /// interrupting any EARLIER rolls the half-applied update all the way back.
    ///
    /// `Update complete` is English only, though: an Italian client logs "Aggiornamento completato" there, so on a Mac
    /// set to Italian the warm-up waited out its 20 minutes over a committed client (measured 2026-12-24, a fresh
    /// ARM64 bottle — and the console copy in Silo's log had stopped mid-download anyway). Steam's own
    /// `bootstrap_log.txt` is read too, for its `Committing NTFS transaction` line — English in every language (see
    /// `lastUpdateRestart`) — when dated from `since` on: that file outlives every run.
    func isUpdateCommitted(since start: Date? = nil) -> Bool {
        if let text = try? String(contentsOf: log, encoding: .utf8), text.contains("Update complete") { return true }
        guard let start, let text = try? String(contentsOf: bootstrapLog, encoding: .utf8),
              let commit = Self.lastCommit(bootstrapLog: text) else { return false }
        return commit >= start.addingTimeInterval(-5)   // the log's times are whole seconds
    }

    /// Pure: when Steam last committed a client update, from its bootstrap log; nil without one.
    static func lastCommit(bootstrapLog text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var commit: Date?
        for line in text.split(whereSeparator: \.isNewline) where line.contains("Committing NTFS transaction") {
            guard line.hasPrefix("["), line.count > 21,
                  let date = formatter.date(from: String(line.dropFirst().prefix(19))) else { continue }
            commit = date
        }
        return commit
    }

    // MARK: - Provision + install

    /// Boot the bottle prefix (idempotent). Delegates to the shared `WinePrefixProvisioner`, re-mapping its
    /// errors to `BottleError` so callers keep one error domain.
    public func provision(wine: URL?) async throws {
        do {
            try await WinePrefixProvisioner(runner: runner).provision(prefix: prefixDir, wine: wine)
        } catch WinePrefixProvisioner.ProvisionError.wineNotConfigured {
            throw BottleError.wineNotConfigured
        } catch WinePrefixProvisioner.ProvisionError.winebootFailed(let code) {
            throw BottleError.winebootFailed(code)
        }
    }

    /// Provision the bottle and run a SILENT Windows Steam install into it (idempotent — no-op if Steam is
    /// already present). A convenience wrapper over `downloadSteamInstaller` + `runSteamInstaller` for the
    /// silent path (the CLI + tests); the interactive onboarding flow drives those two directly (user-guided)
    /// with provision as its own separate step.
    public func installSteam(wine: URL?) async throws {
        guard let wine else { throw BottleError.wineNotConfigured }
        if isSteamInstalled { return }
        try await provision(wine: wine)
        try await runSteamInstaller(wine: wine, userGuided: false)
    }

    /// Run the (already-provisioned) Steam installer, downloading it first if needed. `userGuided: false`
    /// runs it silently (`/S`); `true` runs the interactive GUI (no `/S`) and BLOCKS until the user finishes
    /// the window (`ProcessRunning.run` waits for exit). Idempotent via `isSteamInstalled`. Drops the cached
    /// installer on success (kept on failure so a retry resumes without re-download).
    func runSteamInstaller(wine: URL?, userGuided: Bool) async throws {
        guard let wine else { throw BottleError.wineNotConfigured }
        if isSteamInstalled { return }
        let installer = try await downloadSteamInstaller()
        let args = userGuided ? [installer.path] : [installer.path, "/S"]
        let result = try await runner.run(
            executable: wine, arguments: args,
            environment: Silo.msyncWineEnvironment(prefix: prefixDir, wine: wine),
            currentDirectory: prefixDir)
        // A CLOSED wizard is not a failure: SteamSetup is NSIS, which exits 2 when the user cancels. Without
        // this the user got a raw exit code where the redist path already said "you cancelled it" — same
        // action, two different-looking outcomes. `Silo.installerCancelCodes` keeps the two from drifting.
        if !result.succeeded, Silo.installerCancelCodes.contains(result.exitCode) {
            throw BottleError.componentCancelled(.steamClient)
        }
        guard result.succeeded else { throw BottleError.steamInstallFailed(result.exitCode) }
        try? fileManager.removeItem(at: installer)
    }

    /// True only when EVERY core font actually installed. Keying on a single file (Arial.TTF) was a trap:
    /// Arial comes from the SECOND of eleven packages, so two landing made the component read satisfied —
    /// and a set interrupted partway (a flaky mirror, a quit mid-install) stayed missing the other nine
    /// PERMANENTLY, because every later Set up skipped the step as already done. An incomplete set now
    /// stays unsatisfied so the next run retries it (and `setUp` reports it — see `unsatisfiedComponents`).
    var hasCoreFonts: Bool {
        let installed = installedFontNames()
        return Silo.coreFonts.allSatisfy { package in
            guard let witness = Silo.coreFontWitness[package] else { return false }
            return installed.contains(witness.lowercased())
        }
    }

    /// Lowercased names of every file in the bottle's Fonts directory — the ARTIFACT the font components
    /// exist to produce, and the only thing worth asking about.
    private func installedFontNames() -> Set<String> {
        let dir = prefixDir.appendingPathComponent("drive_c/windows/Fonts")
        let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
        return Set(names.map { $0.lowercased() })
    }

    /// Install Microsoft's core web fonts into the bottle (idempotent). Wine ships no TrueType MS fonts, so
    /// Steam's UI + many games render text with wrong/blank glyphs; this closes that gap. Each font ships as
    /// a self-extracting IExpress installer wrapping the Microsoft EULA. Installed in the FIXED order of
    /// `Silo.coreFonts` so "the first font" is deterministic: the FIRST font (Andale Mono) runs its installer
    /// **user-guided** (no flags) so the user sees + accepts the "core fonts for the Web" EULA once (blocks
    /// until closed); the rest extract silently (`/T /C /Q`) and are copied into `windows/Fonts`. Best-effort
    /// per font: a failed download/extract is skipped, never aborting setup.
    func installCoreFonts(wine: URL?, downloads: SetupDownloads) async throws {
        guard let wine else { throw BottleError.wineNotConfigured }
        let driveC = prefixDir.appendingPathComponent("drive_c")
        let fontsDir = driveC.appendingPathComponent("windows/Fonts")
        if hasCoreFonts { return }
        try fileManager.createDirectory(at: fontsDir, withIntermediateDirectories: true)

        // The installers were downloaded (+ SHA-verified) in the background from the moment "Set up" was
        // pressed; await that here — a warm set returns instantly, else the caller already showed "Downloading…".
        let cached = await downloads.coreFontFiles()   // font → local .exe (missing entries just skipped)

        // Install sequentially in fixed order. The msync env attaches each run to the bottle's ONE wineserver
        // (Silo.enforceMsync), so this can safely share the prefix with a running Steam.
        let extractDir = driveC.appendingPathComponent("silo-fonts")
        defer { try? fileManager.removeItem(at: extractDir) }
        // Show Microsoft's core-fonts LICENSE ONCE — on the FIRST font we actually install (not a hard-coded
        // index, so a failed download of the first font doesn't silently skip the license). `licensePending`
        // flips false after that font runs; on a resumed setup the marker already recorded acceptance, so no
        // font re-prompts. `hasCoreFonts` keys on a later font (Arial), so the marker is what suppresses a
        // re-prompt when a resumed run re-enters this loop.
        let eulaMarker = markerDir.appendingPathComponent("corefonts-eula")
        var licensePending = !fileManager.fileExists(atPath: eulaMarker.path)
        for font in Silo.coreFonts {
            guard let cachedExe = cached[font] else { continue }
            // Stage the cached installer into drive_c so Wine can run it by its `C:\…` path (the cache copy
            // stays for resume; the drive_c copy is removed once the run is done).
            let exe = driveC.appendingPathComponent("\(font).exe")
            try? fileManager.removeItem(at: exe)
            guard (try? fileManager.copyItem(at: cachedExe, to: exe)) != nil else { continue }
            // Extract each font's `.ttf` into our OWN dir via IExpress extract-only (`/C /T:<dir>`), then copy
            // it into Fonts — reliable under Wine, unlike relying on the installer to self-install or on its
            // EXIT CODE (an accepted core-font installer routinely exits non-zero under Wine, which previously
            // misfired as a "cancelled"). The license font runs WITHOUT `/Q` so IExpress shows the EULA; the
            // rest are silent. Accept vs decline is read from whether the `.ttf` actually extracted.
            let showLicense = licensePending
            try? fileManager.removeItem(at: extractDir)
            try? fileManager.createDirectory(at: extractDir, withIntermediateDirectories: true)
            var args = ["C:\\\(font).exe", "/T:C:\\silo-fonts", "/C"]
            if !showLicense { args.append("/Q") }   // silent for every font AFTER the one-time license prompt
            _ = try? await runner.run(
                executable: wine, arguments: args,
                environment: Silo.msyncWineEnvironment(prefix: prefixDir, wine: wine),
                currentDirectory: prefixDir)
            let ttfs = ((try? fileManager.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "ttf" }
            try? fileManager.removeItem(at: exe)   // drop the drive_c copy (the cache copy stays for resume)
            if showLicense {
                licensePending = false
                // A DECLINE extracts nothing → install NO core fonts (they all share this one license) and
                // stop, best-effort (never fails setup); the marker stays absent so the next Set up re-prompts.
                guard !ttfs.isEmpty else { break }
                try? fileManager.createDirectory(at: markerDir, withIntermediateDirectories: true)
                fileManager.createFile(atPath: eulaMarker.path, contents: Data())
            }
            for file in ttfs {
                let dest = fontsDir.appendingPathComponent(file.lastPathComponent)
                try? fileManager.removeItem(at: dest)
                try? fileManager.copyItem(at: file, to: dest)
            }
        }
    }

    /// Start the background download of every component's artifacts (core fonts, Source Han Sans, d3dcompiler
    /// cabs, MSVC redist) for one setup run. Call the MOMENT "Set up" is pressed so the slow ones overlap
    /// wineboot + the earlier install steps; hand the result to `provisionComponents`. No cache — a fresh temp
    /// dir per run (see `SetupDownloads`).
    func startSetupDownloads() -> SetupDownloads {
        let satisfied = Set(BottleComponent.allCases.filter { isSatisfied($0) })   // a re-run skips done work
        return SetupDownloads(session: session, tempDir: paths.setupDownloadsTmp,
                              coreFontDigests: coreFontDigests, d3dCabDigests: d3dCabDigests, skip: satisfied)
    }

    // MARK: - Game-dependency components (Asian fonts, d3dcompiler_47, MSVC redist)

    /// Silo-owned marker dir (sibling of `drive_c`, ignored by Wine) recording which components are
    /// installed. Used where a filesystem check is unreliable — Wine's `wineboot` drops a builtin/fakedll
    /// `msvcp140.dll` stub, so the real MSVC redist can't be detected by the DLL's presence — and where
    /// resumability matters (the ~360 MB Source Han Sans packs).
    private var markerDir: URL { prefixDir.appendingPathComponent(".silo-installed", isDirectory: true) }

    /// A DLL is the REAL Microsoft one (not a tiny Wine fakedll stub) if it's at least `minBytes`. `wineboot`
    /// pre-populates system32/syswow64 with placeholder DLLs for every builtin (incl. d3dcompiler_47), so a
    /// plain existence check would wrongly report the component installed and skip the real install.
    private func isRealDLL(_ path: URL, minBytes: Int) -> Bool {
        guard let size = (try? fileManager.attributesOfItem(atPath: path.path)[.size]) as? Int else { return false }
        return size >= minBytes
    }

    /// Whether all four Adobe Source Han Sans language packs are installed (per-pack markers present).
    var hasSourceHanSans: Bool {
        Silo.sourceHanSansPacks.allSatisfy {
            fileManager.fileExists(atPath: markerDir.appendingPathComponent($0).path)
        }
    }

    /// Install the four Adobe Source Han Sans language packs (J/K/SC/TC) into the bottle (idempotent, no
    /// wine, no EULA — OFL). Downloads the pending packs' ZIPs, extracts each with bsdtar, and copies every
    /// `.otf` into `windows/Fonts` (Wine auto-registers dropped fonts). Best-effort per pack; a per-pack
    /// marker makes the ~360 MB set resumable.
    func installSourceHanSans(downloads: SetupDownloads) async throws {
        if hasSourceHanSans { return }
        let driveC = prefixDir.appendingPathComponent("drive_c")
        let fontsDir = driveC.appendingPathComponent("windows/Fonts")
        try fileManager.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: markerDir, withIntermediateDirectories: true)

        let pending = Silo.sourceHanSansPacks.filter {
            !fileManager.fileExists(atPath: markerDir.appendingPathComponent($0).path)
        }
        // The ~360 MB packs were downloaded in the background from the moment "Set up" was pressed; await
        // that here (a warm set returns instantly, else the caller already showed "Downloading…").
        let downloaded = await downloads.sourceHanSansFiles()   // pack → local .zip (missing entries just skipped)

        // Extract + copy sequentially, in the fixed pack order, marking each on success.
        let extractDir = driveC.appendingPathComponent("silo-shs")
        defer { try? fileManager.removeItem(at: extractDir) }
        for pack in pending {
            guard let zip = downloaded[pack] else { continue }
            try? fileManager.removeItem(at: extractDir)
            try? fileManager.createDirectory(at: extractDir, withIntermediateDirectories: true)
            let result = try? await runner.run(
                executable: URL(fileURLWithPath: "/usr/bin/tar"),
                arguments: ["-xf", zip.path, "-C", extractDir.path],
                environment: [:], currentDirectory: nil)
            try? fileManager.removeItem(at: zip)
            guard result?.succeeded == true else { continue }
            // Copy every .otf (searched recursively) into Fonts.
            var copied = 0
            for rel in (try? fileManager.subpathsOfDirectory(atPath: extractDir.path)) ?? []
            where rel.lowercased().hasSuffix(".otf") {
                let src = extractDir.appendingPathComponent(rel)
                let dest = fontsDir.appendingPathComponent((rel as NSString).lastPathComponent)
                try? fileManager.removeItem(at: dest)
                if (try? fileManager.copyItem(at: src, to: dest)) != nil { copied += 1 }
            }
            // Only mark the pack satisfied if a font actually landed — a `tar` that exits 0 but yields no
            // `.otf` (truncated/misformatted archive) must be retried next run, not recorded as installed.
            guard copied > 0 else { continue }
            fileManager.createFile(atPath: markerDir.appendingPathComponent(pack).path, contents: Data())
        }
    }

    /// Whether the REAL native `d3dcompiler_47.dll` is present in BOTH `system32` (64-bit) and `syswow64`
    /// (32-bit). Size-gated: a fresh prefix has Wine's ~KB fakedll stub there; the real Microsoft DLL is
    /// multi-MB — so a plain existence check would wrongly skip the install.
    var hasD3DCompiler47: Bool {
        let driveC = prefixDir.appendingPathComponent("drive_c")
        return isRealDLL(driveC.appendingPathComponent("windows/system32/d3dcompiler_47.dll"), minBytes: 500_000)
            && isRealDLL(driveC.appendingPathComponent("windows/syswow64/d3dcompiler_47.dll"), minBytes: 500_000)
    }

    /// Install the native `d3dcompiler_47.dll` (HLSL shader compiler) for both ABIs (idempotent, no EULA).
    /// Extracts the DLL from Microsoft's own Windows-SDK cabinet files with `CabinetArchive` — a native
    /// reader, no wine and no cabextract: 64-bit → `system32`, 32-bit → `syswow64`. No DLL override is set — Wine's
    /// builtin (vkd3d-shader-backed) drives shader compilation for the vast majority of titles; the native
    /// file is kept for the odd app that loads it by explicit path and for dependency detection. Best-effort
    /// per ABI.
    func installD3DCompiler47(downloads: SetupDownloads) async throws {
        if hasD3DCompiler47 { return }
        let driveC = prefixDir.appendingPathComponent("drive_c")
        let cabs = await downloads.d3dCabFiles()   // member → local .cab (already SHA-verified)
        let targets: [(member: String, unixDir: String)] = [
            (Silo.d3dCompiler47X64Member, "windows/system32"),
            (Silo.d3dCompiler47X86Member, "windows/syswow64"),
        ]
        for (member, unixDir) in targets {
            // Extracted NATIVELY (`CabinetArchive`), not via `wine expand` — wine's `expand` has no
            // cabinet-member extraction and no `-F:` flag, so the old invocation exited 0 and wrote nothing,
            // leaving wine's own builtin in place on every machine. Worse, `expand` read `-F:<member>` as an
            // output FILENAME and dropped the DLL there: the `-F:fil…` files sitting in this bottle were
            // Microsoft's d3dcompiler_47, extracted to a nonsense path. Doing it here also means the
            // component needs no wine binary, no prefix and no exit code to interpret.
            // (From upstream a4a821e.)
            guard let src = cabs[member],
                  let cab = try? Data(contentsOf: src, options: .mappedIfSafe),
                  let dll = CabinetArchive.extract(member: member, from: cab) else { continue }
            let destDir = driveC.appendingPathComponent(unixDir)
            try? fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
            try? dll.write(to: destDir.appendingPathComponent("d3dcompiler_47.dll"))
        }
        // No DLL override: the native file is kept in system32/syswow64, but Wine's builtin d3dcompiler_47
        // (vkd3d-shader) drives shader compilation at runtime — the reliable, Wine-integrated choice.
    }

    /// Marker file recording a completed MSVC-redist install for `x86` (else x64).
    private func vcRedistMarker(x86: Bool) -> URL {
        markerDir.appendingPathComponent("vcredist-\(x86 ? "x86" : "x64")")
    }

    /// Whether the MSVC redistributable for `x86` (else x64) is installed — tracked by a **Silo marker**
    /// written after a successful install. NOT keyed on `msvcp140.dll` presence: Wine ships a builtin/fakedll
    /// `msvcp140.dll`, so a fresh prefix looks "installed" and the real user-guided redist would never run
    /// (the on-device symptom that motivated this).
    func isVCRedistInstalled(x86: Bool) -> Bool {
        fileManager.fileExists(atPath: vcRedistMarker(x86: x86).path)
    }

    /// Install the Microsoft Visual C++ 2015–2022 Redistributable (`x86` else x64) into the bottle,
    /// **user-guided** (idempotent). Downloads the official `aka.ms` bootstrapper and runs it with NO
    /// `/quiet` flag, so it shows its license (the user accepts) and installs — `ProcessRunning.run` BLOCKS
    /// until the window closes. Marks it done only on a success exit code (0 = ok, 3010 = ok + reboot,
    /// 1638 = a newer version already present); a user cancel (1602) or error leaves it UNMARKED so the next
    /// setup re-prompts. Best-effort otherwise.
    func installVCRedist(x86: Bool, wine: URL?, downloads: SetupDownloads) async throws {
        guard let wine else { throw BottleError.wineNotConfigured }
        if isVCRedistInstalled(x86: x86) { return }
        guard let src = await downloads.vcRedistFile(x86: x86) else { return }   // download failed → best-effort skip
        let driveC = prefixDir.appendingPathComponent("drive_c")
        try? fileManager.createDirectory(at: driveC, withIntermediateDirectories: true)
        let installer = driveC.appendingPathComponent("vc_redist.\(x86 ? "x86" : "x64").exe")
        try? fileManager.removeItem(at: installer)
        guard (try? fileManager.copyItem(at: src, to: installer)) != nil else { return }
        // User-guided: no `/install /quiet /norestart` → the bootstrapper shows the license + Install button.
        let result = try? await runner.run(
            executable: wine, arguments: [installer.path],
            environment: Silo.msyncWineEnvironment(prefix: prefixDir, wine: wine),
            currentDirectory: prefixDir)
        try? fileManager.removeItem(at: installer)
        // Success (0), success-needs-reboot (3010), or a newer version already present (1638) → mark done.
        if let code = result?.exitCode, [0, 3010, 1638].contains(code) {
            try? fileManager.createDirectory(at: markerDir, withIntermediateDirectories: true)
            fileManager.createFile(atPath: vcRedistMarker(x86: x86).path, contents: Data())
            return
        }
        // A user CANCEL is the one reliable "the user declined" signal — the MSVC MSI bootstrapper reports
        // ERROR_INSTALL_USER_EXIT (1602) / ERROR_CANCELLED (1223) deterministically — so THAT stops setup
        // (unmarked → the next Set up re-prompts). ANY OTHER outcome is BEST-EFFORT: under Wine an installer
        // that actually completed can still return a non-standard exit code (the same unreliability the
        // core-fonts path documents), so a weird code must NOT falsely halt setup before Steam. Leave it
        // unmarked (re-prompts next run) and continue.
        if let code = result?.exitCode, Silo.installerCancelCodes.contains(code) {
            throw BottleError.componentCancelled(x86 ? .vcRedistX86 : .vcRedistX64)
        }
    }

    // MARK: - Default Wine DLL overrides

    /// Silo marker recording that the default DLL overrides were applied to the bottle.
    private var wineDefaultsMarker: URL { markerDir.appendingPathComponent("wine-defaults") }

    /// Fingerprint of the override SET, written into the marker so the set is versioned by its own content.
    /// A bare existence flag meant an override added in a later release never reached bottles that were
    /// already set up — they kept the old set forever, and the only repair was deleting the bottle.
    /// MUST be stable across processes: `String.hashValue` is randomly seeded per run and would have
    /// re-applied every override on every single launch.
    static var wineDefaultsStamp: String {
        let joined = Silo.defaultDllOverrides.map { "\($0.0)=\($0.1)" }.sorted().joined(separator: ",")
        let digest = SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(Silo.defaultDllOverrides.count):\(digest)"
    }

    /// Whether the CURRENT default `DllOverrides` set has been applied to the bottle. A marker holding an
    /// older stamp (or a legacy empty one) reads false, so the next run re-applies and re-stamps it.
    var hasWineDefaults: Bool {
        (try? String(contentsOf: wineDefaultsMarker, encoding: .utf8)) == Self.wineDefaultsStamp
    }

    /// Apply Silo's default `HKCU\Software\Wine\DllOverrides` set (`Silo.defaultDllOverrides` — the standard
    /// Windows-compatibility overrides a bare `wineboot` prefix omits) to the bottle (idempotent, best-effort)
    /// so games behave as they would on a real Windows install. Emits a single `.reg` file and imports it with
    /// ONE `wine regedit /S` call (far cheaper than ~58 `reg add`s). Marks success so it's a no-op on re-run.
    func applyWineDefaults(wine: URL?) async {
        guard let wine, !hasWineDefaults else { return }
        let driveC = prefixDir.appendingPathComponent("drive_c")
        try? fileManager.createDirectory(at: driveC, withIntermediateDirectories: true)
        // REGEDIT4 (ANSI) — the override names/modes contain no backslashes, so no escaping is needed.
        var reg = "REGEDIT4\r\n\r\n[HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]\r\n"
        for (name, mode) in Silo.defaultDllOverrides {
            reg += "\"\(name)\"=\"\(mode)\"\r\n"
        }
        let regFile = driveC.appendingPathComponent("silo-overrides.reg")
        guard (try? reg.write(to: regFile, atomically: true, encoding: .utf8)) != nil else { return }
        let result = try? await runner.run(
            executable: wine, arguments: ["regedit", "/S", "C:\\silo-overrides.reg"],
            environment: Silo.msyncWineEnvironment(prefix: prefixDir, wine: wine),
            currentDirectory: prefixDir)
        try? fileManager.removeItem(at: regFile)
        guard result?.succeeded == true else { return }
        try? fileManager.createDirectory(at: markerDir, withIntermediateDirectories: true)
        fileManager.createFile(atPath: wineDefaultsMarker.path,
                               contents: Data(Self.wineDefaultsStamp.utf8))
    }

    // MARK: - Ordered component provisioning

    /// Components still unsatisfied after a provisioning pass — i.e. ones whose install was best-effort and
    /// silently failed (a mirror 404, a declined licence, a bad exit code). `setUp` surfaces these instead of
    /// reporting unqualified success over a bottle that is missing, say, the MSVC runtime — which would later
    /// look like a Silo bug when every game dies with `vcruntime140.dll not found`.
    func unsatisfiedComponents() -> [BottleComponent] {
        BottleComponent.allCases.filter { !isSatisfied($0) }
    }

    /// Whether a component is already satisfied (installed, or a no-op like msync) — so `provisionComponents`
    /// can skip it (resumable/idempotent setup).
    func isSatisfied(_ component: BottleComponent) -> Bool {
        switch component {
        case .coreFonts:     hasCoreFonts
        case .sourceHanSans: hasSourceHanSans
        case .d3dcompiler47: hasD3DCompiler47
        case .vcRedistX86:   isVCRedistInstalled(x86: true)
        case .vcRedistX64:   isVCRedistInstalled(x86: false)
        case .msync:         true                    // launch-time env var (WINEMSYNC=1) — always satisfied
        case .steamClient:   isSteamInstalled
        }
    }

    private func install(_ component: BottleComponent, wine: URL, downloads: SetupDownloads) async throws {
        switch component {
        case .coreFonts:     try await installCoreFonts(wine: wine, downloads: downloads)
        case .sourceHanSans: try await installSourceHanSans(downloads: downloads)
        case .d3dcompiler47: try await installD3DCompiler47(downloads: downloads)
        case .vcRedistX86:   try await installVCRedist(x86: true, wine: wine, downloads: downloads)
        case .vcRedistX64:   try await installVCRedist(x86: false, wine: wine, downloads: downloads)
        case .msync:         break                   // env-only; nothing to install
        case .steamClient:   try await runSteamInstaller(wine: wine, userGuided: true)
        }
    }

    /// Install the game-dependency component set into the (already-booted) bottle, in `BottleComponent`'s
    /// fixed declared order: Core Fonts → Source Han Sans → d3dcompiler_47 → MSVC x86 → MSVC x64 → msync →
    /// Steam. `downloads` is the background artifact fetch started at "Set up" — each step awaits only its own
    /// artifact. Satisfied components are skipped (resumable). `onPhase` fires `.downloading` when a step's
    /// download is still in flight, then `.installing` (so the UI can narrate correctly). Best-effort per
    /// component — a failed font/redist is skipped — EXCEPT the terminal `.steamClient`, whose failure is fatal.
    func provisionComponents(
        wine: URL, downloads: SetupDownloads,
        onPhase: @escaping @MainActor @Sendable (BottleComponent, ComponentPhase) -> Void
    ) async throws {
        for component in BottleComponent.allCases {
            if isSatisfied(component) { continue }
            // Download still running when its step arrives → narrate "Downloading…" and wait; a warm one skips
            // straight to the install.
            if !downloads.isReady(component) { await onPhase(component, .downloading) }
            await downloads.awaitComponent(component)
            await onPhase(component, .installing)
            do {
                try await install(component, wine: wine, downloads: downloads)
            } catch {
                // A user cancel of a license-bearing installer is fatal — stop rather than build a
                // half-provisioned bottle (it re-prompts next run, since nothing was marked). The terminal
                // Steam install is likewise fatal. Everything else stays best-effort per component.
                if case BottleError.componentCancelled = error { throw error }
                if component == .steamClient { throw error }
            }
        }
    }

    // MARK: - steamwebhelper wrapper

    /// Forget any cached Steam login in the bottle so the next launch shows a FRESH login. Removes
    /// `loginusers.vdf` (the auto-login account list) and Steam Guard machine tokens (`ssfn*`). Necessary
    /// because a stale/seeded login auto-retries and fails ("Received logon failure response") forever,
    /// masking a clean login. Idempotent; safe if Steam isn't installed.
    public func resetLogin() throws {
        let client = clientDir
        let loginUsers = client.appendingPathComponent("config/loginusers.vdf")
        if fileManager.fileExists(atPath: loginUsers.path) { try fileManager.removeItem(at: loginUsers) }
        let entries = (try? fileManager.contentsOfDirectory(at: client, includingPropertiesForKeys: nil)) ?? []
        for entry in entries where entry.lastPathComponent.hasPrefix("ssfn") {
            try? fileManager.removeItem(at: entry)
        }
    }

    /// Replace the bottle's `steamwebhelper.exe` with Silo's CEF wrapper so the UI paints. Idempotent and
    /// safe to call before every launch: handles a fresh install, a Steam update that restored the stock
    /// binary, AND a wrapper-VERSION change (e.g. new CEF flags) without corrupting the preserved original.
    /// A runtime that ships NO wrapper (a CrossOver-imported Wine, an older build) gets the real webhelper
    /// back instead — see `restoreRealWebHelpers`. No-op if Steam isn't installed yet.
    public func installWebHelperWrapper(wine: URL) throws {
        let wrapper = WineRuntimeLayout(wineBinary: wine).wrapperExe
        guard usesWebHelperWrapper(wine: wine) else { return try restoreRealWebHelpers() }
        // Wrap EVERY CEF dir's webhelper, not just one: a Steam update can add a new dir (e.g. cef.win64)
        // alongside the old (cef.win7x64) and switch to it, stranding a single-dir wrapper in the unused
        // one while Steam runs the unwrapped binary → black window.
        for helper in webHelpers() {
            if fileManager.contentsEqual(atPath: helper.path, andPath: wrapper.path) { continue }   // already wrapped
            // Unreadable: no way to tell a stale wrapper from Steam's own binary, and guessing "Steam's" would move a
            // wrapper over the preserved `…_orig.exe` and lose the real webhelper — leave the dir as it is.
            guard let isWrapper = Self.isSiloWebHelperWrapper(at: helper) else { continue }
            let dir = helper.deletingLastPathComponent()
            let real = dir.appendingPathComponent("steamwebhelper_orig.exe")
            // Stage the wrapper copy FIRST, then swap it in with renames only — so a copy failure (the one
            // step doing real byte I/O) disturbs nothing, and we can never strand the CEF dir with the real
            // webhelper preserved as `…_orig.exe` but no `steamwebhelper.exe` in place (→ black login, no
            // self-heal, since `webHelpers()` then skips the dir).
            let staged = dir.appendingPathComponent("steamwebhelper_wrap.tmp")
            if fileManager.fileExists(atPath: staged.path) { try fileManager.removeItem(at: staged) }
            try fileManager.copyItem(at: wrapper, to: staged)
            do {
                if isWrapper {
                    // A STALE wrapper (an older version of ours) over an already-preserved original: replace
                    // just it, so a wrapper is never moved over the genuine `…_orig.exe`.
                    try fileManager.removeItem(at: helper)
                } else {
                    // `helper` is the REAL webhelper — a fresh install, or a Steam update that put its own
                    // binary back. It becomes the preserved original, replacing any older one: keying this on
                    // "`…_orig.exe` already exists" (as before 2026-10-14) deleted the NEW webhelper a Steam
                    // update had just installed and kept running the old one next to the updated client.
                    if fileManager.fileExists(atPath: real.path) { try fileManager.removeItem(at: real) }
                    try fileManager.moveItem(at: helper, to: real)
                }
                try fileManager.moveItem(at: staged, to: helper)   // atomic publish (same-dir rename)
            } catch {
                try? fileManager.removeItem(at: staged)
                throw error
            }
        }
    }

    /// Undo the wrapper, for a runtime that doesn't ship one: put each preserved `steamwebhelper_orig.exe` back
    /// as `steamwebhelper.exe`. Without this the bottle kept the wrapper the last from-source runtime installed,
    /// and its software-GL/`--in-process-gpu` flags hid Steam's "shutting down" window even on the imported
    /// CrossOver Wine, which paints Steam's UI fine on the real webhelper (measured 2026-09-30).
    /// Only Silo's own wrapper is replaced (`isSiloWebHelperWrapper`): if a Steam update has put a newer real
    /// webhelper in place, the older `_orig` must not overwrite it. The next from-source launch re-wraps.
    func restoreRealWebHelpers() throws {
        for helper in webHelpers() {
            let real = helper.deletingLastPathComponent().appendingPathComponent("steamwebhelper_orig.exe")
            guard fileManager.fileExists(atPath: real.path), Self.isSiloWebHelperWrapper(at: helper) == true else { continue }
            _ = try fileManager.replaceItemAt(helper, withItemAt: real)   // moves `_orig` into place
        }
    }

    /// Silo's wrapper names the binary it launches (`kRealExe` in Scripts/steamwebhelper-wrapper.c, a wide
    /// string); Steam's real webhelper never contains it.
    /// nil when the file can't be read (a guess either way could cost the real webhelper; upstream 4b59324 too).
    static func isSiloWebHelperWrapper(at url: URL) -> Bool? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return data.range(of: Data("steamwebhelper_orig.exe".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })) != nil
    }

    // MARK: - Steam's own update restart

    /// Steam's bootstrapper log in the bottle — where the client records installing an update.
    var bootstrapLog: URL { clientDir.appendingPathComponent("logs/bootstrap_log.txt") }

    /// Whether a CEF dir's `steamwebhelper.exe` is Steam's own binary again on a runtime that wraps it — what a
    /// client update leaves: it extracts its new webhelper over Silo's wrapper and restarts itself, outside
    /// Silo, so that Steam runs unwrapped (measured 2026-11-16, 1792618285 → 1794536281: black window). An
    /// unreadable file doesn't count (`isSiloWebHelperWrapper` nil): nothing is decided on a guess.
    func webHelperReplaced(wine: URL) -> Bool {
        usesWebHelperWrapper(wine: wine) && webHelpers().contains { Self.isSiloWebHelperWrapper(at: $0) == false }
    }

    /// Appends one line to the bottle's client log, so what Silo did shows next to Steam's own output.
    func note(_ line: String) {
        guard let handle = try? FileHandle(forWritingTo: log) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data("[silo] \(line)\n".utf8))
    }

    /// Pure: when Steam last installed a client update AND started again after it, read from its bootstrap log
    /// (`[yyyy-MM-dd HH:mm:ss] …`, local time). The markers are English in every Steam language (measured on an
    /// Italian client): `Committing NTFS transaction` ends the install, a later `Startup - ` line is the restart.
    /// nil when no update was followed by a start.
    static func lastUpdateRestart(bootstrapLog text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var commit: Date?, restart: Date?
        for line in text.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("["), line.count > 21,
                  let date = formatter.date(from: String(line.dropFirst().prefix(19))) else { continue }
            if line.contains("Committing NTFS transaction") { commit = date }
            else if line.contains("] Startup - "), let committed = commit { restart = committed; commit = nil }
        }
        return restart
    }

    /// Every `steamwebhelper.exe` across the bottle's CEF dirs. The leaf name is Steam-version-dependent
    /// (`cef.win64`, `cef.win7x64`, …) and a Steam UPDATE can add a new dir alongside the old one, so we
    /// wrap them ALL — otherwise the wrapper can sit in an orphaned dir while Steam runs the unwrapped one.
    func webHelpers() -> [URL] {
        guard let dirs = try? fileManager.contentsOfDirectory(
            at: cefDir, includingPropertiesForKeys: nil) else { return [] }
        return dirs
            .map { $0.appendingPathComponent("steamwebhelper.exe") }
            .filter { fileManager.fileExists(atPath: $0.path) }
    }

    // MARK: - Launch

    /// `steam.exe` flags that route its CEF UI onto software rendering so it paints under Wine (without
    /// them it's a black window). This is the **verified** Vineport set (MelonForAll/vineport, working on
    /// Apple-Silicon macOS 2026): `-cef-in-process-gpu` folds the GPU into the browser process (NOT
    /// `--single-process`, which also breaks Chromium's network service → login Transport Error), the
    /// `-cef-disable-*` flags force software GL, and `-noverifyfiles -norepairfiles` skip Steam's slow
    /// self-repair. On Silo's own runtime the flag that matters reaches the webhelper through the wrapper
    /// (`--in-process-gpu`, see `installWebHelperWrapper`); the imported CrossOver Wine paints without it.
    public static let cefRenderArgs = [
        "-cef-disable-gpu", "-cef-disable-gpu-compositing", "-cef-in-process-gpu",
        "-cef-disable-sandbox", "-no-cef-sandbox", "-noverifyfiles", "-norepairfiles",
    ]

    /// Wine virtual-desktop geometry for the Steam client. On Silo's `winemac.drv`, the virtual-desktop ROOT
    /// window presents reliably, whereas a rootless CEF surface (SwiftShader-rendered but composited as a
    /// layered/child window) does NOT paint — it stays black even though rendering succeeds. So Steam is
    /// launched inside `explorer /desktop=` to get a presentable window. (Vineport runs rootless because
    /// Gcenx's winemac.drv handles it; ours doesn't.) Games still launch rootless under GPTK.
    ///
    /// FALLBACK ONLY as of 2026-07-25 — see `launchSteam(wine:desktopGeometry:)`. This fixed 1440×900 used
    /// to be the desktop's ACTUAL size unconditionally, which is what broke GPTK games' fullscreen: every
    /// Steam game runs INSIDE this same virtual desktop (shared bottle/wineserver with the Steam client —
    /// see `Silo.enforceMsync`), so a game's window can never exceed whatever size this desktop happens to
    /// be, no matter what resolution it asks for. Confirmed on-device (Tekken 8 WINEDEBUG log: its window
    /// grows to the real screen's `1728x1117`, then gets clamped straight back to `1440x933` — exactly this
    /// constant plus the title bar) and by hand (maximizing the Steam window itself doesn't help — Wine's
    /// virtual-desktop canvas has a fixed internal size, dragging the macOS window around it doesn't grow
    /// it). `SteamClientSession` now passes the real screen's resolution instead; this constant only fires
    /// when that can't be determined (headless / no main screen).
    public static let desktopGeometry = "1440x900"

    /// Launch the bottle's Steam client detached, inside a Wine virtual desktop (so CEF presents on our
    /// `winemac.drv` — see `desktopGeometry`), with the verified software-GL CEF flags + env.
    /// - Parameter desktopGeometry: `"<width>x<height>"` in real screen pixels — every game launched from
    ///   this Steam client inherits THIS desktop's bounds as its own effective screen (see the doc comment
    ///   on `desktopGeometry` above), so passing anything smaller than the real screen caps every game at
    ///   that size regardless of what resolution the game itself requests. Defaults to the fixed
    ///   `desktopGeometry` fallback only when the caller has no real resolution to give it.
    /// - Parameter altLoaderSocket: the Steam host's hand-over socket (`AltLoaderSession.prepareSteamClient`),
    ///   or `nil` to launch without one. Published as `CX_ALT_LOADER_SOCKET`, so the whitelisted webhelper is
    ///   handed to the host and Steam's window carries the host's name and icon.
    @discardableResult
    public func launchSteam(wine: URL?, desktopGeometry: String? = nil,
                            altLoaderSocket: URL? = nil, arm64: ARM64Launch? = nil) async throws -> Int32 {
        guard let wine else { throw BottleError.wineNotConfigured }
        let geometry = desktopGeometry.flatMap { $0.isEmpty ? nil : $0 } ?? Self.desktopGeometry
        // On an ARM64 Wine the client runs rootless, as CrossOver runs Steam: its own `winemac.drv` paints CEF without
        // a virtual desktop, and a game started from Silo next to a client in one (measured 2026-12-24, Spider-Man on
        // CrossOver Preview 41531) came up as an ordinary window pushed under the menu bar — no full screen, the
        // Window menu's full-screen items disabled — while the same game without that client went full screen.
        let args = (arm64 == nil ? ["explorer", "/desktop=Silo,\(geometry)"] : []) + [exe.path]
            + Self.cefRenderArgs
        var env = steamEnvironment(wine: wine)
        if let altLoaderSocket {
            env["CX_ALT_LOADER_SOCKET"] = altLoaderSocket.path
            // The hand-over carries no working directory (see `LaunchOrchestrator.makePlan`); the host
            // `chdir`s here instead of staying in LaunchServices' `/`.
            env["SILO_HOST_CWD"] = clientDir.path
        }
        if let arm64 {
            if let value = arm64.emulator.cxValue { env["CX_X86_EMULATOR"] = value }
            // As measured (2026-12-23): should Wine still find its prefix update pending, it must not stop on the
            // Mono/Gecko prompts under Steam. `SteamClientARM64.prepareBottle` normally ran it already.
            env["WINEDLLOVERRIDES"] = Silo.winePrefixInitOverrides
            if arm64.emulator.needs4KPages {
                return try await runner.spawnDetached4KPages(
                    executable: arm64.loader, arguments: args,
                    environment: env, currentDirectory: clientDir, logURL: log)
            }
        }
        return try await runner.spawnDetached(
            executable: arm64?.loader ?? wine, arguments: args,
            environment: env, currentDirectory: clientDir, logURL: log)
    }

    /// How the client starts on an imported ARM64 Wine (`SteamClientARM64`): exec'd by the loader in its "Steam"
    /// copy of `wine.app` (its Dock name and icon — the alt-loader host is x86_64 and can't serve it), under the
    /// chosen x86 emulator; CrossArchitecture also needs 4 KB pages.
    public struct ARM64Launch: Sendable, Equatable {
        public let loader: URL
        public let emulator: X86Emulator
        public init(loader: URL, emulator: X86Emulator) {
            self.loader = loader
            self.emulator = emulator
        }
    }

    // MARK: - Steam client host (alt loader)

    /// `steam.exe`, whose icon the Steam client's host bundle carries.
    public var steamExecutable: URL { exe }
    /// Where host bundles live (`AppPaths.hostAppsDir`).
    public var hostAppsDir: URL { paths.hostAppsDir }
    /// The per-bottle token for the Steam client's host bundle and socket: the two bottles each run their
    /// own client, so each gets its own host.
    public var steamHostID: String { Self.steamHostID(for: kind) }

    static func steamHostID(for kind: AppPaths.SteamBottleKind) -> String {
        kind == .standard ? "steam-client" : "steam-client-mf"
    }

    /// Whether a process command line is the Steam client's webhelper running inside its host — part of
    /// Steam's tree, not a game, even though it shares the host binary every adopted game runs in. The
    /// host bundle sits at `<hostAppsDir>/<steamHostID>/Steam.app` (`GameHostBundle.bundleURL`).
    static func isSteamHostProcess(_ command: String) -> Bool {
        AppPaths.SteamBottleKind.allCases.contains { command.contains("/\(steamHostID(for: $0))/Steam.app/") }
    }

    /// The exe name Wine will see for the webhelper that owns Steam's window — the name to whitelist for
    /// the Steam host. Wine matches on `argv[0]` of the command line. With Silo's wrapper in place the
    /// wrapper is `steamwebhelper` and starts the real one as `steamwebhelper_orig`
    /// (`Scripts/steamwebhelper-wrapper.c`); the wrapper owns no window and must not take the one-shot
    /// host. Without a wrapper (`installWebHelperWrapper` restores the real binary) it's `steamwebhelper`.
    public func webHelperHostExeName(wine: URL) -> String {
        usesWebHelperWrapper(wine: wine) ? "steamwebhelper_orig" : "steamwebhelper"
    }

    /// Set to `1` to run Steam WITHOUT the steamwebhelper wrapper even on a runtime that ships one: the
    /// bottle gets the real webhelper back, exactly as on a runtime with no wrapper. The switch for measuring
    /// whether a runtime still needs the wrapper (Silo patch 0004, Wine bug 60263) — the wrapper stays the
    /// default until that is shown.
    static let disableWebHelperWrapperFlag = "SILO_DISABLE_WEBHELPER_WRAPPER"

    /// Whether Steam runs behind Silo's wrapper on `wine`'s runtime: the runtime ships one and it isn't
    /// switched off (`disableWebHelperWrapperFlag`). `installWebHelperWrapper` and the Steam host's
    /// whitelist both follow it, so they can't disagree about which webhelper owns the window.
    func usesWebHelperWrapper(wine: URL) -> Bool {
        environment[Self.disableWebHelperWrapperFlag] != "1"
            && fileManager.fileExists(atPath: WineRuntimeLayout(wineBinary: wine).wrapperExe.path)
    }

    /// Launch Steam for a one-time first-run self-update, ROOTLESS (no `explorer /desktop`) so no window is
    /// presented in the user's face during setup. TWO deliberate flag choices (both verified on-device):
    /// - **No `-silent`**: it starts Steam minimized and skips the interactive first-run bootstrap, so the
    ///   client never downloads (the bootstrapper just idles).
    /// - **No `-noverifyfiles`/`-norepairfiles`**: on a fresh bootstrapper those skip the verification that
    ///   detects the missing client and triggers the download — Steam then tries to load the not-yet-present
    ///   UI and pops the "failed to load steamui.dll" FATAL dialog before quitting. Dropping them lets Steam
    ///   verify → download → repair → install in ONE clean launch, no dialog.
    /// The download needs no window; Steam still registers its `ActiveProcess` pid regardless.
    /// On an ARM64 Wine (`arm64`) it starts the way `launchSteam` does there: from the "Steam" copy's loader, under
    /// the client's x86 emulator.
    @discardableResult
    func launchForUpdate(wine: URL?, arm64: ARM64Launch? = nil) async throws -> Int32 {
        guard let wine else { throw BottleError.wineNotConfigured }
        let args = [exe.path] + Self.cefRenderArgs.filter { $0 != "-noverifyfiles" && $0 != "-norepairfiles" }
        var env = steamEnvironment(wine: wine)
        if let arm64 {
            if let value = arm64.emulator.cxValue { env["CX_X86_EMULATOR"] = value }
            env["WINEDLLOVERRIDES"] = Silo.winePrefixInitOverrides
            if arm64.emulator.needs4KPages {
                return try await runner.spawnDetached4KPages(
                    executable: arm64.loader, arguments: args,
                    environment: env, currentDirectory: clientDir, logURL: log)
            }
        }
        return try await runner.spawnDetached(
            executable: arm64?.loader ?? wine, arguments: args,
            environment: env, currentDirectory: clientDir, logURL: log)
    }

    /// Force-kill every Steam process in this bottle (`wine taskkill /F` on steamwebhelper.exe + steam.exe).
    /// Used to stop the warm-up's brought-up client: it re-execs a client Silo didn't spawn and its
    /// webhelpers hold `cef.win64/steamwebhelper.exe` open, so a graceful `-shutdown` can't reliably free
    /// the files for the wrap (verified — `-shutdown` left 7 processes alive). taskkill by image name kills
    /// them all. Runs with the bottle's msync env so it attaches to the same wineserver.
    func forceQuit(wine: URL?) async {
        guard let wine else { return }
        for image in Self.steamProcessImages {
            _ = try? await runner.run(
                executable: wine, arguments: ["taskkill", "/F", "/IM", image],
                environment: steamEnvironment(wine: wine), currentDirectory: clientDir)
        }
    }

    /// Stop every process in the bottle (`wineserver -k`) and wait for its wineserver to exit (`-w`) — for a client
    /// `taskkill` can't reach: the ARM64 Wine's hung bootstrapper (`SteamClientSession.warmUpUpdate`).
    func stopWineServer(wine: URL) async {
        let server = WineRuntimeLayout(wineBinary: wine).wineserver
        for argument in ["-k", "-w"] {
            _ = try? await runner.run(executable: server, arguments: [argument], environment: steamEnvironment(wine: wine),
                                      currentDirectory: prefixDir)
        }
    }

    /// The Steam process images `forceQuit` kills by name. steamwebhelper first — it's the CEF tree a plain
    /// loader-SIGTERM leaves alive; `steam.exe` is the client (and any re-exec'd copy the updater spawned).
    static let steamProcessImages = ["steamwebhelper.exe", "steam.exe"]

    /// Ask the running bottle Steam to quit gracefully (`steam.exe -shutdown` — lets it flush its config).
    /// Runs to completion (the transient forwarder exits quickly); the caller then waits for the client
    /// process itself to die before proceeding.
    func shutdownSteam(wine: URL?) async throws {
        guard let wine else { throw BottleError.wineNotConfigured }
        _ = try await runner.run(
            executable: wine, arguments: [exe.path, "-shutdown"],
            environment: steamEnvironment(wine: wine), currentDirectory: clientDir)
    }

    /// Hand a `steam://…` URL to the (already-running) bottle Steam. A plain `steam.exe <url>` — no CEF
    /// flags — so Steam's single-instance forwarder routes the URL to the running client and the transient
    /// process exits, rather than standing up a second client.
    @discardableResult
    public func sendURL(_ url: String, wine: URL?) async throws -> Int32 {
        guard let wine else { throw BottleError.wineNotConfigured }
        return try await runner.spawnDetached(
            executable: wine, arguments: [exe.path, url],
            environment: steamEnvironment(wine: wine),
            currentDirectory: clientDir, logURL: log)
    }

    // MARK: - Helpers

    /// Environment for launching the Steam client — only what's load-bearing.
    ///
    /// *(Removed 2026-10-04: `STEAM_CEF_COMMAND_LINE` and `STEAM_DISABLE_GPU_PROCESS`, inherited from
    /// upstream's Vineport recipe. Measured on both runtimes: current Steam ignores them — none of their
    /// flags reach any steamwebhelper, the GPU process stays separate without the wrapper, and with them unset
    /// Steam paints exactly as before. What keeps the UI from going black on Silo's own runtime is the
    /// wrapper's `--in-process-gpu`; CrossOver sets neither variable.)*
    ///
    /// `WINEMSYNC=1` matches the per-game launch env so Steam + co-hosted games share one wineserver (the
    /// co-residency Steamworks relies on). No `WINEDLLOVERRIDES` here: the Steam client needs no
    /// graphics-backend override (its CEF UI paints in software, not through GPTK/DXMT).
    private func steamEnvironment(wine: URL) -> [String: String] {
        Silo.msyncWineEnvironment(prefix: prefixDir, wine: wine)
    }

    /// Download the Steam installer into the bottle (idempotent — returns the cached `SteamSetup.exe`). The
    /// onboarding flow calls this as its own early "download only" step so a network failure surfaces before
    /// the prefix is booted.
    func downloadSteamInstaller() async throws -> URL {
        let dest = prefixDir.appendingPathComponent("SteamSetup.exe")
        if fileManager.fileExists(atPath: dest.path) { return dest }
        // The onboarding flow downloads BEFORE `provision` (wineboot) creates the prefix, so ensure it exists.
        try fileManager.createDirectory(at: prefixDir, withIntermediateDirectories: true)
        try DownloadGuard.requireHTTPS(Silo.steamInstallerURL)   // https-only download
        let (tempFile, response) = try await session.download(from: Silo.steamInstallerURL)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw BottleError.installerDownloadFailed(http.statusCode)
        }
        try fileManager.moveItem(at: tempFile, to: dest)
        return dest
    }
}
