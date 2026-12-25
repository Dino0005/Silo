import Foundation

/// A game's user data carried from one bottle into another: what a new ARM64 copy of a manual game's bottle starts
/// from, since an Intel prefix can't be cloned into an ARM64 one (`GameLibraryViewModel.ensureManualBottleCopy`). The
/// profile folders games save in — `Saved Games` and `AppData` — for every user of the source; `Documents` & co are
/// links to the Mac's own folders in either bottle, so they need nothing. Only files the destination lacks are
/// copied (clones on APFS), links and Wine's `Temp` are skipped: the new bottle's own files always win.
enum BottleUserData {
    static let profileFolders = ["Saved Games", "AppData/Roaming", "AppData/Local", "AppData/LocalLow"]
    static let skipped: Set<String> = ["Temp", ".DS_Store"]

    /// - Returns: how many files were copied.
    @discardableResult
    static func importProfiles(from source: URL, to destination: URL, fileManager fm: FileManager = .default) throws -> Int {
        let users = source.appendingPathComponent("drive_c/users", isDirectory: true)
        let names = (try? fm.contentsOfDirectory(atPath: users.path)) ?? []
        var copied = 0
        for user in names where user != "Public" && !skipped.contains(user) {
            for folder in profileFolders {
                let from = users.appendingPathComponent(user).appendingPathComponent(folder, isDirectory: true)
                let to = destination.appendingPathComponent("drive_c/users", isDirectory: true)
                    .appendingPathComponent(user).appendingPathComponent(folder, isDirectory: true)
                copied += try merge(from, into: to, fileManager: fm)
            }
        }
        return copied
    }

    /// Copies what `to` lacks from the real directory `from`, recursively; nothing through a link on either side.
    private static func merge(_ from: URL, into to: URL, fileManager fm: FileManager) throws -> Int {
        guard isRealDirectory(from, fm) else { return 0 }
        if fm.fileExists(atPath: to.path) {
            guard isRealDirectory(to, fm) else { return 0 }
        } else {
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
        }
        var copied = 0
        for name in try fm.contentsOfDirectory(atPath: from.path) where !skipped.contains(name) {
            let item = from.appendingPathComponent(name), target = to.appendingPathComponent(name)
            let type = (try? fm.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType) ?? nil
            switch type {
            case .typeDirectory?:
                copied += try merge(item, into: target, fileManager: fm)
            case .typeRegular?:
                let exists = (try? fm.attributesOfItem(atPath: target.path)) != nil
                if !exists {
                    try fm.copyItem(at: item, to: target)
                    copied += 1
                }
            default:
                continue   // links and anything else
            }
        }
        return copied
    }

    private static func isRealDirectory(_ url: URL, _ fm: FileManager) -> Bool {
        (try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }
}
