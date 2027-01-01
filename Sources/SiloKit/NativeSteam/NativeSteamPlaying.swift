import Darwin
import Foundation

/// "A game started from macOS Steam through Silo is running" — so Silo's guard leaves Steam's UI alone while
/// the user plays (user, 2026-11-09). The headless launcher (`NativeSteamLauncher`) drops one file per game,
/// named after the app id and holding its own pid, for as long as it waits for the game; a file whose pid is gone
/// (a crash) doesn't count and is cleaned up. The game's bottle goes into a second file, `<app id>.bottle`, so the pid
/// file stays what every earlier Silo reads: a guard of the previous version, still running while an update installs,
/// would take a pid file with more in it for a dead launcher and delete it.
public struct NativeSteamPlaying: Sendable {
    public let dir: URL

    public init(paths: AppPaths) {
        dir = paths.supportDir.appendingPathComponent("NativeSteam/playing", isDirectory: true)
    }

    static let bottleSuffix = ".bottle"

    public func begin(appID: Int, prefix: URL? = nil, pid: Int32 = getpid(), fileManager: FileManager = .default) {
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        if let prefix {
            try? Data(prefix.standardizedFileURL.path.utf8).write(to: bottleFile(appID), options: .atomic)
        }
        try? Data(String(pid).utf8).write(to: dir.appendingPathComponent(String(appID)), options: .atomic)
    }

    public func end(appID: Int, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: dir.appendingPathComponent(String(appID)))
        try? fileManager.removeItem(at: bottleFile(appID))
    }

    private func bottleFile(_ appID: Int) -> URL { dir.appendingPathComponent(String(appID) + Self.bottleSuffix) }

    /// Whether any recorded launcher is still alive.
    public func isPlaying(fileManager: FileManager = .default,
                          isAlive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) -> Bool {
        !playingAppIDs(fileManager: fileManager, isAlive: isAlive).isEmpty
    }

    /// The app ids of the games whose launcher is still alive, sorted; with `prefix`, only those that may be running in
    /// that bottle — a file without one (written by an older Silo) counts as maybe.
    public func playingAppIDs(inPrefix prefix: URL? = nil, fileManager: FileManager = .default,
                              isAlive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) -> [Int] {
        var ids: [Int] = []
        let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where !name.hasSuffix(Self.bottleSuffix) {
            let file = dir.appendingPathComponent(name)
            if let text = try? String(contentsOf: file, encoding: .utf8),
               let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0, isAlive(pid) {
                guard let id = Int(name) else { continue }
                let recorded = try? String(contentsOf: bottleFile(id), encoding: .utf8)
                if prefix.map({ recorded == nil || recorded == $0.standardizedFileURL.path }) ?? true { ids.append(id) }
            } else {
                try? fileManager.removeItem(at: file)
                if let id = Int(name) { try? fileManager.removeItem(at: bottleFile(id)) }
            }
        }
        // A bottle file whose game has no pid file (its launcher crashed between the two writes, or an older guard
        // cleaned the pid file up) is stale.
        for name in names where name.hasSuffix(Self.bottleSuffix) {
            let pidName = String(name.dropLast(Self.bottleSuffix.count))
            if !fileManager.fileExists(atPath: dir.appendingPathComponent(pidName).path) {
                try? fileManager.removeItem(at: dir.appendingPathComponent(name))
            }
        }
        return ids.sorted()
    }
}
