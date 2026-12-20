import Foundation
import Testing
@testable import SiloKit

/// `PipelineCache`: Silo's own cache of D3DMetal's pipelines, for a game started from macOS Steam.
@Suite("Pipeline cache")
struct PipelineCacheTests {
    @Test("Only with its switch on, and only under GPTK")
    func applies() {
        var flags = EnvFlags()
        #expect(!flags.pipelineCache)   // off by default while it is being measured
        #expect(!PipelineCache.applies(flags, graphics: .gptk))
        flags.pipelineCache = true
        #expect(PipelineCache.applies(flags, graphics: .gptk))
        #expect(!PipelineCache.applies(flags, graphics: .dxmt))
    }

    @Test("The library is told the game it files the archives under")
    func environment() {
        #expect(PipelineCache.environment(appID: 1_659_420) == ["SILO_PIPELINE_CACHE_GAME": "1659420"])
    }

    @Test("The archives' folder is the one the library writes, and its size counts every GPU and macOS build")
    func folderAndSize() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let folder = PipelineCache.folder(forID: "1659420", cacheRoot: tmp.url)
        #expect(folder.path.hasSuffix("/io.github.dino0005.silo/pipelines/1659420"))
        #expect(ShaderCache.status(forID: "1659420", cacheRoot: tmp.url).pipelines.bytes == 0)
        for (sub, size) in [("Apple_M4_Max-Version_27_2/archive-1-0.bin", 300),
                            ("Apple_M4_Max-Version_27_2/classic/ab/ab-1-0.bin", 20),
                            ("Apple_M4_Max-Version_27_1/archive-9-0.bin", 5)] {
            let file = folder.appendingPathComponent(sub)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: size).write(to: file)
        }
        #expect(ShaderCache.status(forID: "1659420", cacheRoot: tmp.url).pipelines.bytes == 325)
        #expect(ShaderCache.status(forID: "1778820", cacheRoot: tmp.url).pipelines.bytes == 0)
    }

    @Test("The build suffix is the library's sanitized macOS version")
    func buildSuffix() {
        #expect(PipelineCache.buildSuffix(osVersion: "Version 27.3 (Build 26C62)") == "-Version_27_3__Build_26C62_")
        // The folder measured on this Mac before the update.
        #expect("Apple_M3_Pro-Version_27_2_1__Build_26B131_"
            .hasSuffix(PipelineCache.buildSuffix(osVersion: "Version 27.2.1 (Build 26B131)")))
    }

    @Test("After a macOS update the archives of earlier builds go; the current build's and the other games' stay")
    func removeOtherBuilds() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let folder = PipelineCache.folder(forID: "1778820", cacheRoot: tmp.url)
        let other = PipelineCache.folder(forID: "1659420", cacheRoot: tmp.url)
        for sub in ["Apple_M3_Pro-Version_27_2_1__Build_26B131_/archive-1-0.bin",
                    "Apple_M3_Pro-Version_27_3__Build_26C62_/archive-2-0.bin",
                    "Apple_M3_Pro-Version_27_1__Build_26A1_/classic/ab/ab-1-0.bin"] {
            for base in [folder, other] {
                let file = base.appendingPathComponent(sub)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(count: 10).write(to: file)
            }
        }
        // Something that isn't a build folder is not touched.
        try Data(count: 1).write(to: folder.appendingPathComponent("notes.txt"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("misc"), withIntermediateDirectories: true)

        let removed = PipelineCache.removeOtherBuilds(forID: "1778820", osVersion: "Version 27.3 (Build 26C62)",
                                                      cacheRoot: tmp.url)
        #expect(removed == ["Apple_M3_Pro-Version_27_1__Build_26A1_", "Apple_M3_Pro-Version_27_2_1__Build_26B131_"])
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(left == ["Apple_M3_Pro-Version_27_3__Build_26C62_", "misc", "notes.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path).count == 3)
        // Nothing to do the next time, and a game with no cache folder is fine.
        #expect(PipelineCache.removeOtherBuilds(forID: "1778820", osVersion: "Version 27.3 (Build 26C62)",
                                                cacheRoot: tmp.url).isEmpty)
        #expect(PipelineCache.removeOtherBuilds(forID: "42", cacheRoot: tmp.url).isEmpty)
    }

    @Test("A config written before the switch existed reads it as off, and it round-trips")
    func decoding() throws {
        let old = try JSONDecoder().decode(EnvFlags.self, from: Data(#"{"syncMode":"msync"}"#.utf8))
        #expect(!old.pipelineCache)
        var flags = EnvFlags()
        flags.pipelineCache = true
        let back = try JSONDecoder().decode(EnvFlags.self, from: JSONEncoder().encode(flags))
        #expect(back.pipelineCache)
    }

    @Test("Silo's archives are a cache of their own in the Shader cache section: listed, cleared alone or with the rest")
    func clearing() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let archive = PipelineCache.folder(forID: "1778820", cacheRoot: tmp.url)
            .appendingPathComponent("Apple_M3_Pro-Version_27_2_1/archive-1-0.bin")
        try FileManager.default.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 64).write(to: archive)
        let metal = tmp.url.appendingPathComponent(GameHostBundle.gameAppIDPrefix + "1778820/com.apple.metal/1/functions.data")
        try FileManager.default.createDirectory(at: metal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 10).write(to: metal)
        let status = ShaderCache.status(forID: "1778820", cacheRoot: tmp.url)
        #expect(status.present == [.steam, .pipelines])
        #expect(!status.pipelines.isFull && status.bytes == 74)

        // The game running from macOS Steam (Metal holds its cache) blocks clearing Silo's archives too.
        let fd = open(metal.path, O_RDONLY | O_CLOEXEC)   // CLOEXEC: a process another test spawns must not inherit the lock
        #expect(flock(fd, LOCK_EX) == 0)
        #expect(ShaderCache.clear([.pipelines], forID: "1778820", cacheRoot: tmp.url) == .inUse)
        close(fd)

        // Failed twice on 2026-12-20, each time on the first run after a build, and not in the 12 runs after — the
        // cause isn't known (O_CLOEXEC above didn't remove it). Say what the clear returned, and who holds the cache.
        let outcome = ShaderCache.clear([.pipelines], forID: "1778820", cacheRoot: tmp.url)
        #expect(outcome == .cleared(freed: 64),
                "clear returned \(outcome); Metal cache held: \(LegacyIdentifiers.isHeld(metal)), archive held: \(LegacyIdentifiers.isHeld(archive))")
        #expect(!FileManager.default.fileExists(atPath: archive.path))
        #expect(ShaderCache.status(forID: "1778820", cacheRoot: tmp.url).present == [.steam])
    }
}
