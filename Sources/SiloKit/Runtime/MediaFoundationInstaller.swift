import Foundation

/// Installs a `MediaFoundationPackage` into a Wine prefix: the real Windows MF DLLs in place of Wine's
/// builtin stack, so games whose video comes up black under the builtin one can play it.
///
/// The recipe is not invented here — it's the community `mf-install.sh`/`mf-fix-cx.sh` procedure, run
/// step by step on-device until Soulcalibur VI's title video appeared, then pinned:
///
///  1. copy the nine DLLs into `system32` (64-bit) and `syswow64` (32-bit)
///  2. override those nine to `native` in `HKCU\Software\Wine\DllOverrides`
///  3. import `mf.reg` + `wmf.reg` — the CLSID→handler map (which component opens an `.mp4`, and so on)
///  4. `regsvr32` the three modules that expose COM classes
///
/// All four are required, and the order matters. The overrides come BEFORE `regsvr32` so registration
/// runs against the Microsoft DLLs rather than Wine's builtins. Step 4 is the one every earlier attempt
/// skipped: registering `msmpeg2vdec` is what writes the H.264 decoder's `InputTypes`/`OutputTypes`, and
/// without those Media Foundation enumerates no decoder for H.264 — audio plays, video stays black,
/// even with every DLL correctly in place.
///
/// Everything is bottle-wide, deliberately. A per-process override on top of a bottle-wide registry is
/// an incoherent state: it left `steamwebhelper.exe` calling a Wine `mfplat` stub
/// (`MFCreateVideoSampleAllocatorEx`) and aborting, which is how Steam ended up crash-looping mid-way
/// through this investigation.
///
/// Applies to ANY prefix — the duplicated Steam bottle, or a manual game's own isolated bottle, which
/// needs no duplicate since nothing else lives in it.
public struct MediaFoundationInstaller: Sendable {
    private let runner: ProcessRunning

    public init(runner: ProcessRunning) {
        self.runner = runner
    }

    public enum Stage: Sendable, Equatable {
        /// `repair` only: Wine's own pending prefix update, done before the recipe.
        case updatingBottle
        case copyingDLLs
        case writingOverrides
        case importingRegistry
        case registeringComponents
        case done
    }

    public enum InstallError: Error, Sendable, Equatable {
        case prefixMissing(URL)
        /// A wine step returned non-zero. `step` names it in terms a user can act on.
        case stepFailed(step: String, status: Int32, stderr: String)
    }

    /// Whether the recipe has already been applied to this prefix — the marker `apply` drops on success.
    /// A cheap check, so callers can show state without shelling out to wine.
    public static func isInstalled(inPrefix prefix: URL, fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: marker(inPrefix: prefix).path)
    }

    static func marker(inPrefix prefix: URL) -> URL {
        prefix.appendingPathComponent(".silo-media-foundation", isDirectory: false)
    }

    /// The Wine runtime the recipe was applied WITH, read back from the marker. nil when the marker is
    /// empty — every bottle built before the stamp existed — which callers must treat as "unknown", not as
    /// "mismatched".
    public static func builtRuntimeName(inPrefix prefix: URL,
                                        fileManager: FileManager = .default) -> String? {
        guard let text = try? String(contentsOf: marker(inPrefix: prefix), encoding: .utf8) else {
            return nil
        }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// The bottle was built under a DIFFERENT Wine than the one configured now.
    ///
    /// The recipe writes into the prefix — DLLs in system32/syswow64, imported .reg, overrides, registered
    /// COM modules — and a different runtime regenerates the prefix's fakedlls over the top of it, which is
    /// why CrossOver's own docs say to re-apply the MF fix after an update. The bottle then still LOOKS
    /// installed while the videos it exists for come up black again, with nothing pointing at the runtime
    /// as the cause.
    ///
    /// Fails SAFE in both unknown cases: a legacy (empty) marker, or no configured runtime name, reads as
    /// not stale. Telling someone with a working bottle to rebuild it, on no evidence, is worse than the
    /// defect this catches.
    public static func isStale(inPrefix prefix: URL, currentRuntime: String?,
                               fileManager: FileManager = .default) -> Bool {
        guard isInstalled(inPrefix: prefix, fileManager: fileManager),
              let built = builtRuntimeName(inPrefix: prefix, fileManager: fileManager),
              let current = currentRuntime else { return false }
        return built != current
    }

    /// Why a built bottle no longer has the recipe working.
    public enum RepairReason: Sendable, Equatable {
        /// Built under another Wine than the configured one.
        case otherWine
        /// Wine will update the prefix at its next start: the prefix's `.update-timestamp` isn't the runtime's
        /// `wine.inf` date (a Wine reinstalled under the SAME name, as for Silo 0.8.0). The update re-registers
        /// Wine's own modules over the recipe.
        case wineWillUpdate
        /// The update already happened: the MPEG-4 handler is Wine's `mfmp4srcsnk.dll` instead of the recipe's
        /// `mf.dll` (measured 2026-12-04, SoulCalibur VI's menu videos gone in `SteamNativeMF`).
        case handlerReplaced
    }

    /// A Media Foundation bottle's state.
    public enum Health: Sendable, Equatable {
        case notInstalled
        case ready
        case needsRepair(RepairReason)
    }

    /// Whether the recipe in `prefix` still works with the Wine at `wine` (`currentRuntime` its name). Reads files
    /// only. Each check fails safe: an unknown answer counts as fine.
    public static func health(inPrefix prefix: URL, wine: URL?, currentRuntime: String?,
                              fileManager: FileManager = .default) -> Health {
        guard isInstalled(inPrefix: prefix, fileManager: fileManager) else { return .notInstalled }
        if isStale(inPrefix: prefix, currentRuntime: currentRuntime, fileManager: fileManager) {
            return .needsRepair(.otherWine)
        }
        if let wine, wineWillUpdate(prefix: prefix, runtimeRoot: WineRuntimeLayout(wineBinary: wine).root,
                                    fileManager: fileManager) {
            return .needsRepair(.wineWillUpdate)
        }
        let registry = try? String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        if let handler = registry.flatMap(mpeg4Handler(systemReg:)),
           handler.split(separator: "\\").last?.lowercased() != "mf.dll" {
            return .needsRepair(.handlerReplaced)
        }
        return .ready
    }

    /// Pure: Wine updates a prefix whose `.update-timestamp` differs from its `wine.inf`'s modification time.
    static func wineWillUpdate(prefix: URL, runtimeRoot: URL, fileManager: FileManager = .default) -> Bool {
        guard let stamp = try? String(contentsOf: prefix.appendingPathComponent(".update-timestamp"), encoding: .utf8),
              let date = (try? fileManager.attributesOfItem(
                atPath: runtimeRoot.appendingPathComponent("share/wine/wine.inf").path))?[.modificationDate] as? Date
        else { return false }
        let value = stamp.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard let seconds = Int(value) else { return false }   // "disable", or unreadable
        return seconds != Int(date.timeIntervalSince1970)
    }

    /// The MPEG-4 byte-stream handler's class id: Microsoft's, in `mf.reg`.
    static let mpeg4HandlerCLSID = "{271C3902-6095-4C45-A22F-20091816EE9E}"

    /// Pure: the DLL registered for the MPEG-4 handler (64-bit view) in a prefix's `system.reg` text; nil without it.
    static func mpeg4Handler(systemReg text: String) -> String? {
        let header = "[Software\\\\Classes\\\\CLSID\\\\\(mpeg4HandlerCLSID)\\\\InprocServer32]".lowercased()
        var inKey = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("[") {
                if inKey { return nil }
                inKey = line.lowercased().hasPrefix(header)
            } else if inKey, line.hasPrefix("@=\"") {
                return String(line.dropFirst(3).dropLast(line.hasSuffix("\"") ? 1 : 0))
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
        }
        return nil
    }

    /// Apply the recipe again to a bottle that has it (`health` says why): first Wine's own pending update, so it
    /// can't come after and undo the recipe, then the whole recipe. Keeps the bottle and everything in it.
    public func repair(package: MediaFoundationPackage, inPrefix prefix: URL, wine: URL, runtimeName: String?,
                       progress: (@Sendable (Stage) -> Void)? = nil) async throws {
        if Self.wineWillUpdate(prefix: prefix, runtimeRoot: WineRuntimeLayout(wineBinary: wine).root) {
            progress?(.updatingBottle)
            var env = Silo.msyncWineEnvironment(prefix: prefix, wine: wine)
            env["WINEDLLOVERRIDES"] = Silo.winePrefixInitOverrides
            let result = try await runner.run(executable: wine, arguments: ["wineboot", "-u"],
                                              environment: env, currentDirectory: prefix)
            guard result.succeeded else {
                throw InstallError.stepFailed(step: "wineboot -u", status: result.exitCode, stderr: result.stderrString)
            }
        }
        try await install(package: package, intoPrefix: prefix, wine: wine, runtimeName: runtimeName,
                          progress: progress)
        // Wine writes system.reg when the prefix's wineserver exits, a few seconds after the last step: wait for it, so
        // a check right after (the Media Foundation tab's) reads the repaired registry (measured 2026-12-04: the
        // second bottle repaired still showed "Needs repair").
        _ = try? await runner.run(executable: WineRuntimeLayout(wineBinary: wine).wineserver, arguments: ["-w"],
                                  environment: Silo.msyncWineEnvironment(prefix: prefix, wine: wine),
                                  currentDirectory: prefix)
    }

    /// Before a game starts in an MF bottle: whether it can, repairing it first when Wine has changed under it — from
    /// Silo's library and from Steam for macOS alike. `notes` has one line per thing done, for the status bar or the
    /// game's log. Not ready when the bottle isn't built, or can't be repaired (no package, a step failed): the
    /// caller starts the game in the normal bottle.
    public static func readyForLaunch(prefix: URL, paths: AppPaths, wine: URL, runtimeName: String?,
                                      runner: ProcessRunning) async -> (ready: Bool, notes: [String]) {
        switch health(inPrefix: prefix, wine: wine, currentRuntime: runtimeName) {
        case .ready: return (true, [])
        case .notInstalled: return (false, [])
        case .needsRepair(let reason):
            guard let package = MediaFoundationImporter(paths: paths).installed() else {
                return (false, ["Media Foundation bottle needs repair (\(reason)), but the package is no longer imported"])
            }
            var notes = ["Media Foundation bottle needs repair (\(reason)): applying the recipe again"]
            do {
                try await MediaFoundationInstaller(runner: runner).repair(package: package, inPrefix: prefix, wine: wine,
                                                                        runtimeName: runtimeName)
            } catch {
                return (false, notes + ["Media Foundation repair failed: \(error)"])
            }
            let after = health(inPrefix: prefix, wine: wine, currentRuntime: runtimeName)
            notes.append(after == .ready ? "Media Foundation bottle repaired" : "Media Foundation bottle still not ready: \(after)")
            return (after == .ready, notes)
        }
    }

    /// Apply the whole recipe. Roughly a dozen wine invocations, each with its own start-up cost, so
    /// `progress` exists to drive a real indicator rather than a button that looks stuck.
    /// - Parameter runtimeName: the Wine runtime this is being applied with, stamped into the marker so a
    ///   later runtime change can be detected (see `isStale`). Defaults to nil — an unstamped marker, i.e.
    ///   the pre-stamp behaviour.
    public func install(
        package: MediaFoundationPackage,
        intoPrefix prefix: URL,
        wine: URL,
        runtimeName: String? = nil,
        progress: (@Sendable (Stage) -> Void)? = nil
    ) async throws {
        let fileManager = FileManager.default
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        guard fileManager.fileExists(atPath: driveC.path) else { throw InstallError.prefixMissing(prefix) }

        let env = Silo.msyncWineEnvironment(prefix: prefix, wine: wine)

        // 1 — DLLs. Wine ships some of these as symlinks to its own builtins, so the old entry is
        // removed rather than copied over.
        progress?(.copyingDLLs)
        for (sourceDir, windowsDir) in [(package.system32, "system32"), (package.syswow64, "syswow64")] {
            let destDir = driveC.appendingPathComponent("windows/\(windowsDir)", isDirectory: true)
            try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
            let available = (try? fileManager.contentsOfDirectory(atPath: sourceDir.path)) ?? []
            for name in available where name.lowercased().hasSuffix(".dll") {
                guard MediaFoundationPackage.dllNames.contains(
                    name.lowercased().replacingOccurrences(of: ".dll", with: "")) else { continue }
                let dest = destDir.appendingPathComponent(name)
                try? fileManager.removeItem(at: dest)
                try fileManager.copyItem(at: sourceDir.appendingPathComponent(name), to: dest)
            }
        }

        // 2 — overrides, as ONE .reg rather than nine `reg add` calls: nine wine start-ups for nine
        // values is most of a minute for no reason.
        progress?(.writingOverrides)
        var overrides = "REGEDIT4\r\n\r\n[HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]\r\n"
        for dll in MediaFoundationPackage.dllNames { overrides += "\"\(dll)\"=\"native\"\r\n" }
        try await importReg(contents: overrides, named: "silo-mf-overrides.reg",
                            driveC: driveC, wine: wine, env: env, wow64: false, step: "DLL overrides")

        // 3 — the CLSID→handler map, in BOTH architectures. A 32-bit process reads the redirected
        // `Wow6432Node` view, so an import done only 64-bit leaves 32-bit games seeing nothing.
        progress?(.importingRegistry)
        for reg in [(package.mfReg, "mf.reg"), (package.wmfReg, "wmf.reg")] {
            let contents = try Data(contentsOf: reg.0)
            for wow64 in [false, true] {
                try await importReg(data: contents, named: "silo-\(reg.1)", driveC: driveC,
                                    wine: wine, env: env, wow64: wow64, step: "registry import (\(reg.1))")
            }
        }

        // 4 — COM registration, likewise in both architectures.
        progress?(.registeringComponents)
        for module in MediaFoundationPackage.comModules {
            for wow64 in [false, true] {
                let args = (wow64 ? ["C:\\windows\\syswow64\\regsvr32.exe"] : ["regsvr32"])
                    + ["/s", "\(module).dll"]
                let result = try await runner.run(
                    executable: wine, arguments: args, environment: env, currentDirectory: prefix)
                guard result.succeeded else {
                    throw InstallError.stepFailed(
                        step: "regsvr32 \(module).dll\(wow64 ? " (32-bit)" : "")",
                        status: result.exitCode, stderr: result.stderrString)
                }
            }
        }

        fileManager.createFile(atPath: Self.marker(inPrefix: prefix).path,
                               contents: Data((runtimeName ?? "").utf8))
        progress?(.done)
    }

    // MARK: - registry helpers

    private func importReg(
        contents: String, named: String, driveC: URL, wine: URL,
        env: [String: String], wow64: Bool, step: String
    ) async throws {
        try await importReg(data: Data(contents.utf8), named: named, driveC: driveC,
                            wine: wine, env: env, wow64: wow64, step: step)
    }

    /// Stage the .reg inside `drive_c` and hand wine a `C:\…` path — the same trick
    /// `SteamBottle.applyWineDefaults` uses, which sidesteps unix→windows path translation entirely.
    private func importReg(
        data: Data, named: String, driveC: URL, wine: URL,
        env: [String: String], wow64: Bool, step: String
    ) async throws {
        let staged = driveC.appendingPathComponent(named)
        try data.write(to: staged)
        defer { try? FileManager.default.removeItem(at: staged) }

        let args = (wow64 ? ["C:\\windows\\syswow64\\regedit.exe"] : ["regedit"]) + ["/S", "C:\\\(named)"]
        let result = try await runner.run(
            executable: wine, arguments: args, environment: env,
            currentDirectory: driveC.deletingLastPathComponent())
        guard result.succeeded else {
            throw InstallError.stepFailed(
                step: step + (wow64 ? " (32-bit)" : ""),
                status: result.exitCode, stderr: result.stderrString)
        }
    }
}
