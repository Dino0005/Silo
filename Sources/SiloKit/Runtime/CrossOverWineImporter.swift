import Foundation

/// Installs CrossOver's own Wine into Silo's runtimes, from an installed CrossOver.app.
///
/// The Swift port of `Scripts/install-local-crossover-wine.sh`, so it works from the shipped app: someone
/// who downloaded a release and has CrossOver shouldn't have to clone the repository to run a shell script
/// before the first launch.
///
/// Worth having over a downloaded Wine for two reasons: CrossOver's tree carries GStreamer with its plugin
/// directory (the built Wine can't — `bundle-wine-dylibs.sh` deliberately excludes the media stack, because
/// a bundled copy and a system copy loading into one process clash over ObjC classes and glib types), and
/// it carries `lib64/apple_gptk`, which Silo detects and wires up.
///
/// The copy is self-contained. `otool` over the installed tree — `wineloader`, `libd3dshared`, a sample of
/// modules — shows no reference to /Applications/CrossOver.app, /opt/homebrew or /usr/local: only @rpath
/// and system frameworks. CrossOver can be uninstalled afterwards, and there are no Homebrew dylibs worth
/// bundling (which is why this skips the script's bundling step entirely).
public struct CrossOverWineImporter: Sendable {
    public static let defaultAppPath = "/Applications/CrossOver.app"
    /// CrossOver's preview (27, 2026-12): a separate app, installed next to the release one. Its Wine comes in
    /// two builds in one tree — Intel (`lib/wine/x86_64-unix`, run under Rosetta like CrossOver 26's) and ARM64
    /// (`lib/wine/aarch64-unix/wine.app`, the loader CodeWeavers signs with the cross-architecture permission).
    public static let previewAppPath = "/Applications/CrossOver Preview.app"

    public enum ImportError: Error, Equatable {
        case notFound(String)
        case notACrossOverBundle
        case noVersion
        case noWineTree
        case noLoader
        case copyFailed(Int32)
    }

    /// Which of CrossOver's two runtimes to take. They're installed separately because Silo treats them
    /// separately: one is the Wine to run under, the other an optional graphics backend.
    public enum Component: Sendable, Equatable {
        case wine
        /// The preview's ARM64 Wine: the whole tree, kept apart from the Wine runtimes (`AppPaths.runtimesARM64Dir`)
        /// because nothing in Silo can run a game with it yet — only listed, for trying it by hand.
        case wineARM64
        case dxmt

        /// Where it lives inside `Contents/SharedSupport/CrossOver`.
        var sourceSubpath: String { self == .dxmt ? "lib/dxmt" : "" }
        var namePrefix: String {
            switch self {
            case .wine: "wine-crossover-"
            case .wineARM64: "wine-crossover-arm64-"
            case .dxmt: "dxmt-crossover-"
            }
        }
    }

    /// What an installed CrossOver offers.
    public struct Found: Sendable, Equatable {
        public let version: String
        public let appURL: URL
        /// Whether this CrossOver bundles a DXMT worth extracting. Older builds may not, and the DXMT tab
        /// must not offer an import that would find nothing.
        public let hasDXMT: Bool
        /// Whether it carries an ARM64 Wine (the preview's `aarch64-unix/wine.app`).
        public var hasARM64: Bool = false

        /// `wine-crossover-<version>` — the same naming the script uses, so a CrossOver update installs
        /// ALONGSIDE the previous runtime instead of overwriting it.
        public var runtimeName: String { name(for: .wine) }
        public func name(for component: Component) -> String { component.namePrefix + version }
    }

    private let runner: any ProcessRunning
    // Computed (not stored): FileManager isn't Sendable, but the shared instance is fine to use.
    private var fileManager: FileManager { .default }

    public init(runner: any ProcessRunning) {
        self.runner = runner
    }

    /// Inspect an installed CrossOver, or nil if it isn't there / isn't usable.
    ///
    /// Static and runner-free so a caller can ask without holding the actor that does the installing —
    /// it's two `fileExists` and a plist read. Still file I/O, so callers cache it (see
    /// `RuntimeViewModel.crossOverWine`) rather than calling it from a view body on every redraw.
    public static func detect(at path: String = defaultAppPath) -> Found? {
        let fm = FileManager.default
        let app = URL(fileURLWithPath: path)
        guard fm.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path),
              fm.fileExists(atPath: app.appendingPathComponent(
                  "Contents/SharedSupport/CrossOver").path),
              let version = version(ofBundle: app) else { return nil }
        let tree = app.appendingPathComponent("Contents/SharedSupport/CrossOver")
        let dxmt = tree.appendingPathComponent("lib/dxmt/x86_64-windows")
        return Found(version: version, appURL: app,
                     hasDXMT: fm.fileExists(atPath: dxmt.path),
                     hasARM64: fm.fileExists(atPath: tree.appendingPathComponent(arm64Loader).path))
    }

    /// `CFBundleShortVersionString` (the human "26.3.0"), falling back to `CFBundleVersion` for a build that
    /// only sets one of the two — same order as the script. A short version that isn't dotted is a date, not a
    /// version: the preview's is "20261211", its `CFBundleVersion` "27.0.0.41428" — that one names it.
    static func version(ofBundle app: URL) -> String? {
        guard let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        else { return nil }
        return version(short: plist["CFBundleShortVersionString"] as? String,
                       build: plist["CFBundleVersion"] as? String)
    }

    static func version(short: String?, build: String?) -> String? {
        func clean(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
            return value
        }
        let short = clean(short), build = clean(build)
        if let short, !short.contains("."), let build, build.contains(".") { return build }
        return short ?? build
    }

    /// Inside the tree: the ARM64 loader bundle (signed by CodeWeavers, imported intact) and the Intel loader of
    /// the preview's layout, which has no `bin/wineloader`.
    static let arm64Loader = "lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine"
    static let splitIntelLoader = "lib/wine/x86_64-unix/wine"

    /// Copy one of CrossOver's runtimes into `runtimesDir` and return the installed runtime's name.
    ///
    /// DXMT is copied as a runtime of its OWN, with `x86_64-windows` at the root — not left where it sits
    /// inside the Wine tree (`lib/dxmt/`), where `standardDXMTLibDir` deliberately won't look: a DXMT
    /// nested under an unrelated subfolder isn't an install, it's a runtime's private copy.
    @discardableResult
    public func install(_ component: Component = .wine,
                        from path: String = defaultAppPath, into runtimesDir: URL) async throws -> String {
        let app = URL(fileURLWithPath: path)
        guard fileManager.fileExists(atPath: app.path) else { throw ImportError.notFound(path) }
        guard fileManager.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path)
        else { throw ImportError.notACrossOverBundle }
        guard let version = Self.version(ofBundle: app) else { throw ImportError.noVersion }

        var source = app.appendingPathComponent("Contents/SharedSupport/CrossOver", isDirectory: true)
        if !component.sourceSubpath.isEmpty {
            source = source.appendingPathComponent(component.sourceSubpath, isDirectory: true)
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw ImportError.noWineTree }

        let name = component.namePrefix + version
        let destination = runtimesDir.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: runtimesDir, withIntermediateDirectories: true)
        try? fileManager.removeItem(at: destination)          // re-import replaces the same version

        // `cp -Rc` clones on APFS, so a multi-hundred-MB tree costs almost nothing and no extra disk;
        // `-R` is the fallback for a filesystem that can't (same pair BottleCloner uses).
        var result = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/cp"),
            arguments: ["-Rc", source.path, destination.path],
            environment: [:], currentDirectory: nil)
        if !result.succeeded {
            try? fileManager.removeItem(at: destination)
            result = try await runner.run(
                executable: URL(fileURLWithPath: "/bin/cp"),
                arguments: ["-R", source.path, destination.path],
                environment: [:], currentDirectory: nil)
        }
        guard result.succeeded else {
            try? fileManager.removeItem(at: destination)
            throw ImportError.copyFailed(result.exitCode)
        }

        switch component {
        case .wine:
            do { try Self.adaptIntelLayout(destination, fileManager: fileManager) } catch {
                try? fileManager.removeItem(at: destination)  // half an install is worse than none
                throw error
            }
        case .wineARM64:
            do { try Self.adaptARM64Layout(destination, fileManager: fileManager) } catch {
                try? fileManager.removeItem(at: destination)
                throw error
            }
        case .dxmt:
            break
        }

        return name
    }

    /// Give an imported ARM64 Wine the layout Silo runs: `bin/wine64` → the signed loader inside
    /// `wine.app`, `bin/wineserver` → `wineserver-arm64`, `lib64` → `lib/aarch64` (its GStreamer).
    ///
    /// The same links CrossOver's own script sets as `WINELOADER`/`WINESERVER` for an arm64 bottle. The loader
    /// resolves its own path, so it still runs from its bundle (and keeps the cross-architecture entitlement its
    /// code signature carries) and finds `ntdll.so` next to it; Wine then finds `bin/wineserver` relative to that
    /// (measured 2026-12-20: without the link it stops at "could not exec wineserver"). Idempotent — run again
    /// before each launch, so an ARM64 Wine imported before this existed gets it too.
    public static func adaptARM64Layout(_ root: URL, fileManager fm: FileManager = .default) throws {
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(path).path) }
        func linkIfMissing(_ path: String, to target: String) throws {
            let url = root.appendingPathComponent(path)
            if (try? fm.destinationOfSymbolicLink(atPath: url.path)) == target { return }
            try? fm.removeItem(at: url)
            try fm.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        }
        guard exists(arm64Loader) else { throw ImportError.noLoader }
        try linkIfMissing("bin/wine64", to: "../" + arm64Loader)
        if exists("bin/wineserver-arm64") { try linkIfMissing("bin/wineserver", to: "wineserver-arm64") }
        if exists("lib/aarch64") { try linkIfMissing("lib64", to: "lib/aarch64") }
    }

    /// Give an imported Intel Wine the layout Silo runs: the loader at `bin/wine64`, the server at
    /// `bin/wineserver`, the libraries at `lib64`.
    ///
    /// CrossOver's own `wine` / `wine64` are Perl dispatcher scripts, not Mach-O binaries. CrossOver 26 has the
    /// real loader at `bin/wineloader` and its libraries in `lib64` — only the `wine64` link is missing (the fix
    /// the shell script documents). The preview has neither: the loader is `lib/wine/x86_64-unix/wine`, the
    /// server `bin/wineserver-x86` (next to `-arm64`) and the libraries `lib/x86_64`, which is what its own
    /// script points Wine at for a win64 bottle. Links, so the files stay where the loader expects them: it
    /// resolves its own path and finds `ntdll.so` and the Windows modules from there.
    static func adaptIntelLayout(_ root: URL, fileManager fm: FileManager = .default) throws {
        func link(_ path: String, to target: String) throws {
            let url = root.appendingPathComponent(path)
            try? fm.removeItem(at: url)
            try fm.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        }
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(path).path) }

        if exists("bin/wineloader") {
            try link("bin/wine64", to: "wineloader")
        } else if exists(splitIntelLoader) {
            try link("bin/wine64", to: "../" + splitIntelLoader)
            if !exists("bin/wineserver"), exists("bin/wineserver-x86") {
                try link("bin/wineserver", to: "wineserver-x86")
            }
            if !exists("lib64"), exists("lib/x86_64") {
                try link("lib64", to: "lib/x86_64")
            }
        } else {
            throw ImportError.noLoader
        }
    }
}

extension CrossOverWineImporter.ImportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notFound(let path):
            String(localized: "CrossOver isn't installed at \(path).")
        case .notACrossOverBundle:
            String(localized: "That doesn't look like a CrossOver app bundle.")
        case .noVersion:
            String(localized: "Couldn't read CrossOver's version.")
        case .noWineTree:
            String(localized: "This CrossOver doesn't contain a Wine tree where Silo expects one.")
        case .noLoader:
            String(localized: "CrossOver's Wine loader wasn't where Silo expects it — its layout may have changed.")
        case .copyFailed(let code):
            String(localized: "Copying CrossOver's Wine failed (cp exit \(code)).")
        }
    }
}
