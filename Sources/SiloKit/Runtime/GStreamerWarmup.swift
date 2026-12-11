import Foundation

/// Builds GStreamer's plugin registry (`GST_REGISTRY`, see `Silo.gstRegistry`) for a Wine runtime before any game
/// needs it.
///
/// The registry lives at the runtime's root, so a newly installed Wine has none, and winegstreamer starts GStreamer
/// only when a program first asks it for a class. GStreamer then loads every plugin to write the registry — under
/// Rosetta, with plugins it has never translated, that takes seconds — and it happened in the middle of the first
/// game video: FATAL FURY's intro stayed black behind its sound, then ran late (2026-12-09, launch 12:30:09,
/// registry written 12:30:50). Spider-Man 2, started first, never loads winegstreamer, so it didn't help.
///
/// `silo-gst-warmup.exe` (`Proxy/gst-warmup`, built by `Scripts/build-gst-warmup.sh`) asks winegstreamer for a
/// class and exits; Silo runs it in the background right after a Wine install and at startup, with exactly a
/// launch's environment, so the registry a game would build is already there.
public struct GStreamerWarmup: Sendable {
    let runner: any ProcessRunning
    let helper: URL?

    public init(runner: any ProcessRunning, helper: URL? = GStreamerWarmup.bundledHelper) {
        self.runner = runner
        self.helper = helper
    }

    public static var bundledHelper: URL? {
        Bundle.module.url(forResource: "silo-gst-warmup", withExtension: "exe")
    }

    /// The registry a launch with `environment` would use, when it has to be built. Nil when there is nothing to
    /// build: the runtime ships no GStreamer plugins (no `GST_REGISTRY` in the environment), or the file is there
    /// and lists this runtime's plugins.
    ///
    /// A file that names no plugin in this runtime's plugin dir counts as missing: the DXMT clone is a copy of the
    /// base runtime, registry included, and that copy lists the BASE's plugin paths — GStreamer would scan every
    /// plugin again at the clone's first video (found 2026-12-11).
    static func missingRegistry(environment: [String: String], fileManager: FileManager = .default) -> URL? {
        guard let path = environment["GST_REGISTRY"] else { return nil }
        let registry = URL(fileURLWithPath: path)
        guard let contents = fileManager.contents(atPath: path) else { return registry }
        guard let pluginDir = environment["GST_PLUGIN_SYSTEM_PATH"], !pluginDir.isEmpty else { return nil }
        let marker = Data((pluginDir.hasSuffix("/") ? pluginDir : pluginDir + "/").utf8)
        return contents.range(of: marker) == nil ? registry : nil
    }

    /// The runtimes a Wine install brings, each with a registry of its own: the base and, when it exists, its DXMT
    /// clone (`RuntimeVariants`), whose root — and so whose registry — is separate.
    static func runtimes(baseWine: URL, fileManager: FileManager = .default) -> [URL] {
        let root = WineRuntimeLayout(wineBinary: baseWine).root
        let clone = root.deletingLastPathComponent()
            .appendingPathComponent(RuntimeVariants.cloneName(ofBase: root.lastPathComponent, backend: .dxmt),
                                    isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent(baseWine.lastPathComponent)
        return fileManager.fileExists(atPath: clone.path) ? [baseWine, clone] : [baseWine]
    }

    /// Build `wine`'s registry by running the helper in `prefix`, when the registry is missing. Returns whether the
    /// helper ran. Best-effort: a failure only means the first game video builds the registry, as before.
    @discardableResult
    public func warm(wine: URL, prefix: URL) async -> Bool {
        guard let helper, FileManager.default.fileExists(atPath: prefix.path) else { return false }
        var env = Silo.msyncWineEnvironment(prefix: prefix, wine: wine)
        guard Self.missingRegistry(environment: env) != nil else { return false }
        env["WINEDEBUG"] = "-all"
        _ = try? await runner.run(executable: wine, arguments: [helper.path], environment: env, currentDirectory: nil)
        return true
    }

    /// `warm` for every runtime of the Wine at `baseWine` (see `runtimes`), one after the other.
    public func warmAll(baseWine: URL, prefix: URL) async {
        for wine in Self.runtimes(baseWine: baseWine) {
            await warm(wine: wine, prefix: prefix)
        }
    }

    /// `warmAll`, after first making the DXMT clone when DXMT is set up (`dxmtLibDir`). A Wine reinstall deletes
    /// the clone and the first DXMT launch used to recreate it, so its registry waited for the next Silo start —
    /// or for that game's first video. `prepare` is what every DXMT launch runs anyway (idempotent), so the clone
    /// is the one the game will get. Best-effort: if it can't be made, the base is still warmed.
    public func warmAll(baseWine: URL, prefix: URL, dxmtLibDir: URL?,
                        variants: RuntimeVariants = RuntimeVariants()) async {
        if let dxmtLibDir {
            _ = try? variants.prepare(backend: .dxmt, baseWine: baseWine, libDir: dxmtLibDir)
        }
        await warmAll(baseWine: baseWine, prefix: prefix)
    }
}
