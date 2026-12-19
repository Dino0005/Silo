import Foundation
import Testing
@testable import SiloKit

/// Where Silo looks for Steam's cached artwork: the bottles' Windows Steam and Steam for macOS.
@Suite("Artwork client folders")
struct ArtworkClientDirsTests {
    @Test("Steam for macOS's folder sits beside Silo's support folder, after the bottles' clients")
    func dirs() {
        let paths = AppPaths(supportDir: URL(fileURLWithPath: "/u/Library/Application Support/Silo"))
        #expect(paths.macSteamDir.path == "/u/Library/Application Support/Steam")
        #expect(paths.artworkClientDirs.last == paths.macSteamDir)
        #expect(paths.artworkClientDirs.dropLast() == AppPaths.SteamBottleKind.allCases.map { paths.steamBottleClientDir($0) }[...])
    }

    @Test("A logo only Steam for macOS has (hashed folder) is found through it")
    func logoFromMacSteam() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let hashed = paths.macSteamDir.appendingPathComponent("appcache/librarycache/2483190/b494309a")
        try FileManager.default.createDirectory(at: hashed, withIntermediateDirectories: true)
        try Data("png".utf8).write(to: hashed.appendingPathComponent("logo.png"))
        #expect(SteamLibraryCache.logo(appID: 2483190, clientDirs: paths.artworkClientDirs)?.lastPathComponent == "logo.png")
    }
}
