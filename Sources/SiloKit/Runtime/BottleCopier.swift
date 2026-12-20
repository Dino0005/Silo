import Foundation
import Darwin

/// Copies a Wine bottle for a game's own Wine (`GameLibraryViewModel.ensureManualBottleCopy`).
///
/// An APFS copy-on-write clone (`clonefile`) when source and destination share a volume, so the copy is
/// near-free; a deep copy otherwise. Built in a hidden staging dir and published with one rename, so the
/// destination only ever appears complete — a copy cut short (Silo quit, disk full) leaves an ignored
/// `.…copying-*` dir rather than a half bottle a later launch would take for a real one. Symlinks (the
/// prefix's `dosdevices`, its user folders) are copied as links, as `clonefile` and `copyItem` both do.
enum BottleCopier {
    enum CopyError: Error, Equatable {
        case sourceMissing(URL)
        case destinationExists(URL)
    }

    static func clone(_ source: URL, to destination: URL, fileManager: FileManager = .default) throws {
        guard fileManager.fileExists(atPath: source.path) else { throw CopyError.sourceMissing(source) }
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw CopyError.destinationExists(destination)
        }
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(
            ".\(destination.lastPathComponent).copying-\(UUID().uuidString)", isDirectory: true)
        let rc = source.path.withCString { s in staging.path.withCString { d in clonefile(s, d, 0) } }
        if rc != 0 {
            do {
                try fileManager.copyItem(at: source, to: staging)
            } catch {
                try? fileManager.removeItem(at: staging)
                throw error
            }
        }
        do {
            try fileManager.moveItem(at: staging, to: destination)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }
}
