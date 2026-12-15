import Foundation

/// Silo's own cache of the pipelines D3DMetal compiles, for a game started from macOS Steam under GPTK:
/// `silo-pipeline-cache.dylib` (`Scripts/pipeline-cache` — MacGameFix's GPL-3.0 pipeline cache, run inside the game),
/// injected with Steam's libraries when the game's switch is on.
///
/// Metal's own cache is one file per app that stops at `ShaderCache.metalFileCap` and keeps what it holds; once full,
/// every shader it can't store is compiled again at each launch (UNCHARTED, 2026-11-23). This one keeps the compiled
/// pipelines as archives of its own — Metal 4's (a serializer on every compiler D3DMetal makes, looked up before
/// compiling) and the classic calls' (one archive per pipeline) — in a folder per game, GPU and macOS build.
public enum PipelineCache {
    static let relativePath = "Contents/Helpers/silo-pipeline-cache.dylib"
    /// The game the archives are filed under (a Steam app id), read by the library.
    static let gameEnvKey = "SILO_PIPELINE_CACHE_GAME"
    /// The folder under the user cache directory the library writes to (`silo_pipeline_cache.mm`).
    static let rootFolder = "io.github.dino0005.silo"

    /// The library in the running app, or nil (a `swift run` build has no `.app`).
    public static func library(inAppBundle appBundle: URL = Bundle.main.bundleURL,
                               fileManager: FileManager = .default) -> URL? {
        let url = appBundle.appendingPathComponent(relativePath)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    /// Pure: whether this launch gets the cache — the switch on, and D3DMetal doing the rendering (it is what the
    /// library hooks; under DXMT it would stay idle).
    static func applies(_ flags: EnvFlags, graphics: GraphicsBackend) -> Bool {
        flags.pipelineCache && graphics == .gptk
    }

    /// Pure: the variables the library needs for the game `appID`.
    static func environment(appID: Int) -> [String: String] {
        [gameEnvKey: String(appID)]
    }

    /// Where the archives of the game `id` are: one folder per GPU and macOS build below it.
    public static func folder(forID id: String, cacheRoot: URL = LegacyIdentifiers.userCacheDirectory) -> URL {
        cacheRoot.appendingPathComponent(rootFolder, isDirectory: true)
            .appendingPathComponent("pipelines", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    /// Pure: the end of the folder names the library makes on this macOS build — `-` and
    /// `NSProcessInfo.operatingSystemVersionString` with every non-alphanumeric character turned into `_`, as
    /// `sanitized` in `pipeline_cache.mm` does (`Version 27.3 (Build 26C62)` → `-Version_27_3__Build_26C62_`).
    static func buildSuffix(osVersion: String) -> String {
        "-" + String(String.UnicodeScalarView(osVersion.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) ? $0 : "_"
        }))
    }

    /// Removes the archives the game `id` keeps for other macOS builds. The library files them per GPU and macOS
    /// build and only ever opens the current build's folder, so after a macOS update the old one is never used
    /// again (TEKKEN 8: 2.0 GB left behind on 27.3, 2026-12-15). Called as the game starts, before the library
    /// runs, so nothing holds those folders. Returns the names of the folders removed.
    @discardableResult
    public static func removeOtherBuilds(forID id: String, osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
                                         cacheRoot: URL = LegacyIdentifiers.userCacheDirectory,
                                         fileManager: FileManager = .default) -> [String] {
        let folder = folder(forID: id, cacheRoot: cacheRoot)
        let suffix = buildSuffix(osVersion: osVersion)
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return [] }
        var removed: [String] = []
        for name in names.sorted() where !name.hasSuffix(suffix) {
            var isDirectory: ObjCBool = false
            let url = folder.appendingPathComponent(name, isDirectory: true)
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  name.contains("-Version_") else { continue }
            if (try? fileManager.removeItem(at: url)) != nil { removed.append(name) }
        }
        return removed
    }
}
