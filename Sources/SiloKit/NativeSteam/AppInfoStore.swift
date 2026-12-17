import Foundation

/// Steam's app-metadata cache in whichever layout the client uses (`AppInfoCache` reads and edits one file):
/// - up to the client of 2026-12-14: one file, `appcache/appinfo.vdf` (v28/v29);
/// - from it on (macOS Steam, measured 2026-12-17): 256 shards, `appcache/appinfo/appinfo_00.vdf` … `_ff.vdf`
///   (v30), each holding some of the apps. The update converts the old file and deletes it.
///
/// Reads every file once; an edit re-encodes only the shard that holds the app, and `write()` writes only the
/// files that changed (atomically, one by one). Like `AppInfoCache`, nothing here may run against a cache a
/// running Steam is about to write back — callers check that.
public struct AppInfoStore: Sendable {
    /// One cache file: where it is, its bytes, and whether an edit changed them.
    struct File: Sendable {
        let url: URL
        var data: Data
        var cache: AppInfoCache
        var changed = false
    }

    public enum Failure: Error, Equatable {
        /// Neither `appinfo.vdf` nor the `appinfo` folder is there (Steam has never run, or not at this root).
        case noCache
    }

    /// The single file or the shard folder this store was read from.
    public let location: URL
    public var isSharded: Bool { location.pathExtension != "vdf" }
    private(set) var files: [File]
    private var fileOfApp: [UInt32: Int]

    /// The cache Steam uses under `appcache`: the shard folder when it holds shards, else `appinfo.vdf`.
    public static func location(appCache: URL, fileManager: FileManager = .default) -> URL? {
        let folder = appCache.appendingPathComponent("appinfo", isDirectory: true)
        if !shardURLs(in: folder, fileManager: fileManager).isEmpty { return folder }
        let file = appCache.appendingPathComponent("appinfo.vdf")
        return fileManager.fileExists(atPath: file.path) ? file : nil
    }

    /// The `appinfo_XX.vdf` files in a shard folder, sorted.
    static func shardURLs(in folder: URL, fileManager: FileManager = .default) -> [URL] {
        ((try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("appinfo_") && $0.hasSuffix(".vdf") }
            .sorted()
            .map { folder.appendingPathComponent($0) }
    }

    /// The cache of the Steam installation at `steamRoot` (`<steamRoot>/appcache`).
    public init(steamRoot: URL, fileManager: FileManager = .default) throws {
        guard let location = Self.location(appCache: steamRoot.appendingPathComponent("appcache"),
                                           fileManager: fileManager) else { throw Failure.noCache }
        try self.init(at: location, fileManager: fileManager)
    }

    /// The cache at `location`: a single `.vdf` file or a folder of shards (e.g. a backup copy of either).
    public init(at location: URL, fileManager: FileManager = .default) throws {
        let urls: [URL]
        if location.pathExtension == "vdf" {
            urls = [location]
        } else {
            urls = Self.shardURLs(in: location, fileManager: fileManager)
            guard !urls.isEmpty else { throw Failure.noCache }
        }
        var files: [File] = []
        var fileOfApp: [UInt32: Int] = [:]
        for url in urls {
            guard let data = try? Data(contentsOf: url) else { throw Failure.noCache }
            let cache = try AppInfoCache(data: data)
            for id in cache.appIDs where fileOfApp[id] == nil { fileOfApp[id] = files.count }
            files.append(File(url: url, data: data, cache: cache))
        }
        self.location = location
        self.files = files
        self.fileOfApp = fileOfApp
    }

    /// Every app in the cache, file by file.
    public var appIDs: [UInt32] { files.flatMap(\.cache.appIDs) }

    /// The parsed entry for `appID`, or nil when the cache has no such app.
    public func app(_ appID: UInt32) throws -> AppInfoCache.App? {
        guard let i = fileOfApp[appID] else { return nil }
        return try files[i].cache.app(appID)
    }

    /// `app` written in place of its old entry, in memory; `write()` saves it.
    public mutating func replace(_ app: AppInfoCache.App) throws {
        guard let i = fileOfApp[app.appID] else { throw AppInfoCache.Failure.appNotFound(app.appID) }
        let data = try files[i].cache.replacing(app)
        files[i].cache = try AppInfoCache(data: data)
        files[i].data = data
        files[i].changed = true
    }

    /// Whether an edit is waiting for `write()`.
    public var hasChanges: Bool { files.contains(where: \.changed) }

    /// Writes every changed file (atomically each) and returns how many.
    @discardableResult
    public mutating func write() throws -> Int {
        var written = 0
        for i in files.indices where files[i].changed {
            try files[i].data.write(to: files[i].url, options: .atomic)
            files[i].changed = false
            written += 1
        }
        return written
    }

    /// Copies the cache as it is on disk to `destination` (a file, or a folder for shards) unless it is already
    /// there: Silo's untouched copy of Steam's own cache.
    public func backUp(to destination: URL, fileManager: FileManager = .default) throws {
        guard !fileManager.fileExists(atPath: destination.path) else { return }
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.copyItem(at: location, to: destination)
    }
}
