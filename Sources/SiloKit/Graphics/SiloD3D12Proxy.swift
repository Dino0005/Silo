import Foundation

/// The one `d3d12.dll` in a bottle's system32 that Silo's per-game d3d12 proxies share: UNCHARTED's (`UnchartedFix`),
/// Spider-Man 2's (`SpiderMan2Fix`) and Forza Horizon 6's (`ForzaHorizon6Fix`). A bottle holds games of both (the macOS Steam bottle, the Windows Steam
/// bottle), so each game's launch puts its own proxy there first; only that launch says `d3d12=n,b`, so every other
/// launch in the bottle keeps Wine's builtin whatever the slot holds.
///
/// Every Silo proxy counts as Silo's: one replaces another without a backup, and turning a fix off takes out only its
/// own proxy. A native `d3d12.dll` that isn't Wine's own (nor Silo's) is kept aside under `backupName` and put back when
/// the slot is emptied; with nothing kept aside, Wine's placeholder goes back, as wineboot left it.
enum SiloD3D12Proxy {
    static let fileName = "d3d12.dll"
    static let backupName = "d3d12.dll.silo-backup"

    /// The markers of every Silo d3d12 proxy (each one's `silo_marker` string).
    static var markers: [Data] { [UnchartedFix.marker, SpiderMan2Fix.marker, ForzaHorizon6Fix.marker] }

    static func isSilos(_ data: Data) -> Bool { markers.contains { data.range(of: $0) != nil } }

    static func system32(_ prefix: URL) -> URL {
        prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
    }

    /// Put `proxy` in the slot; false when it was already there.
    static func install(_ proxy: Data, prefix: URL, fileManager fm: FileManager = .default) throws -> Bool {
        let dir = system32(prefix)
        let dst = dir.appendingPathComponent(fileName)
        let backup = dir.appendingPathComponent(backupName)
        let existing = fm.contents(atPath: dst.path)
        if existing == proxy { return false }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let existing, !isSilos(existing), !WinePlaceholderDLL.isBuiltin(existing),
           !WinePlaceholderDLL.isPlaceholder(existing), !fm.fileExists(atPath: backup.path) {
            try fm.moveItem(at: dst, to: backup)
        }
        try proxy.write(to: dst, options: .atomic)
        return true
    }

    /// Take the proxy carrying `marker` out of the slot; false when the slot holds anything else.
    static func remove(marker: Data, prefix: URL, fileManager fm: FileManager = .default) throws -> Bool {
        let dir = system32(prefix)
        let dst = dir.appendingPathComponent(fileName)
        let backup = dir.appendingPathComponent(backupName)
        guard let existing = fm.contents(atPath: dst.path), existing.range(of: marker) != nil else { return false }
        try fm.removeItem(at: dst)
        if fm.fileExists(atPath: backup.path) {
            try fm.moveItem(at: backup, to: dst)
        } else {
            try WinePlaceholderDLL.bytes.write(to: dst)
        }
        return true
    }
}
