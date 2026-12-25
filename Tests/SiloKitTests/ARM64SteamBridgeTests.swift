import CryptoKit
import Foundation
import Testing
@testable import SiloKit

@Suite("ARM64 Steam bridge download")
struct ARM64SteamBridgeTests {
    private static func release(_ tag: String, bridge: Bool) -> GitHubRelease {
        let json = """
        {"tag_name":"\(tag)","name":null,"assets":\(bridge
            ? #"[{"name":"steam-bridge-arm64.tar.xz","browser_download_url":"https://e.com/\#(tag)/b.tar.xz"}]"#
            : "[]")}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try! decoder.decode(GitHubRelease.self, from: Data(json.utf8))
    }

    @Test("the default Wine's release first, else the newest that carries the asset")
    func picksTheRelease() {
        let releases = [Self.release("v0.8.8", bridge: false), Self.release("wine-cx-26.4.0", bridge: true),
                        Self.release("wine-cx-26.3.0", bridge: true)]
        #expect(ARM64SteamBridge.release(in: releases, preferring: "wine-cx-26.3.0")?.release.tagName == "wine-cx-26.3.0")
        #expect(ARM64SteamBridge.release(in: releases, preferring: "wine-crossover-26.3.0")?.release.tagName
                == "wine-cx-26.4.0")
        #expect(ARM64SteamBridge.release(in: releases, preferring: nil)?.release.tagName == "wine-cx-26.4.0")
        #expect(ARM64SteamBridge.release(in: [Self.release("v0.8.8", bridge: false)], preferring: nil) == nil)
    }

    /// A manager whose "tar" lays out `files` (relative paths) and a release list with the bridge on `wine-cx-26.3.0`.
    private static func setUp(_ tmp: TempDir, archive: Data, files: [String])
        -> (manager: RuntimeManager, paths: AppPaths, session: URLSession) {
        let session = FakeURLProtocol.makeSession()
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        let json = """
        [{"tag_name":"v0.8.8","name":null,"assets":[]},
         {"tag_name":"wine-cx-26.3.0","name":null,"assets":[
            {"name":"steam-bridge-arm64.tar.xz","browser_download_url":"https://e.com/steam-bridge-arm64.tar.xz"}]}]
        """
        FakeURLProtocol.stub("https://api.github.com/repos/acme/silo/releases?per_page=30&page=1",
                             data: Data(json.utf8), session: session)
        FakeURLProtocol.stub("https://e.com/steam-bridge-arm64.tar.xz", data: archive, session: session)
        FakeURLProtocol.stub("https://e.com/steam-bridge-arm64.tar.xz.sha256",
                             data: Data("\(digest)  steam-bridge-arm64.tar.xz\n".utf8), session: session)
        let fake = FakeProcessRunner()
        fake.onRun = { inv in
            guard inv.executable.lastPathComponent == "tar", let c = inv.arguments.firstIndex(of: "-C") else { return }
            let dest = URL(fileURLWithPath: inv.arguments[c + 1])
            for file in files {
                let url = dest.appendingPathComponent(file)
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                try? Data("NEW".utf8).write(to: url)
            }
        }
        return (RuntimeManager(paths: paths, runner: fake, session: session), paths, session)
    }

    @Test("installs into RuntimesARM64/.bridge, replacing a hand-made one; then current until the package changes")
    func installsAndReplaces() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (manager, paths, _) = Self.setUp(tmp, archive: Data("BRIDGE-1".utf8), files: ARM64SteamBridge.requiredFiles)
        let bridge = paths.runtimesARM64Dir.appendingPathComponent(".bridge")
        try FileManager.default.createDirectory(at: bridge, withIntermediateDirectories: true)
        try Data("OLD".utf8).write(to: bridge.appendingPathComponent("steam.exe"))
        try Data("OLD".utf8).write(to: bridge.appendingPathComponent("stale.txt"))

        #expect(try await manager.updateARM64Bridge(repo: "acme/silo", requireDigest: true,
                                                    preferringTag: "wine-cx-26.3.0") == "wine-cx-26.3.0")
        #expect(ARM64SteamBridge.missingFiles(in: bridge).isEmpty)
        #expect(try String(contentsOf: bridge.appendingPathComponent("steam.exe"), encoding: .utf8) == "NEW")
        #expect(!FileManager.default.fileExists(atPath: bridge.appendingPathComponent("stale.txt").path))   // whole swap
        #expect(!FileManager.default.fileExists(atPath: paths.runtimesARM64Dir.appendingPathComponent(".bridge.previous").path))
        #expect(!FileManager.default.fileExists(atPath: paths.runtimesDir.appendingPathComponent(".arm64-bridge-download").path))
        // Same published digest: nothing downloaded.
        #expect(try await manager.updateARM64Bridge(repo: "acme/silo", requireDigest: true,
                                                    preferringTag: "wine-cx-26.3.0") == nil)
        // A file gone from the installed bridge: installed again.
        try FileManager.default.removeItem(at: bridge.appendingPathComponent("aarch64-unix/lsteamclient.so"))
        #expect(try await manager.updateARM64Bridge(repo: "acme/silo", requireDigest: true,
                                                    preferringTag: "wine-cx-26.3.0") == "wine-cx-26.3.0")
    }

    @Test("an incomplete package leaves the installed bridge alone")
    func incompletePackage() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (manager, paths, _) = Self.setUp(tmp, archive: Data("BRIDGE-2".utf8), files: ["steam.exe"])
        let bridge = paths.runtimesARM64Dir.appendingPathComponent(".bridge")
        try FileManager.default.createDirectory(at: bridge, withIntermediateDirectories: true)
        try Data("OLD".utf8).write(to: bridge.appendingPathComponent("steam.exe"))

        await #expect(throws: ARM64SteamBridge.Failure.incomplete(
            ["x86_64-windows/lsteamclient.dll", "aarch64-unix/lsteamclient.so"])) {
            try await manager.updateARM64Bridge(repo: "acme/silo", requireDigest: true, preferringTag: "wine-cx-26.3.0")
        }
        #expect(try String(contentsOf: bridge.appendingPathComponent("steam.exe"), encoding: .utf8) == "OLD")
        #expect(!FileManager.default.fileExists(atPath: paths.runtimesDir.appendingPathComponent(".arm64-bridge-download").path))
    }

    @Test("no release carries it yet: notPublished")
    func notPublished() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let session = FakeURLProtocol.makeSession()
        FakeURLProtocol.stub("https://api.github.com/repos/acme/silo/releases?per_page=30&page=1",
                             data: Data(#"[{"tag_name":"v0.8.8","name":null,"assets":[]}]"#.utf8), session: session)
        let manager = RuntimeManager(paths: AppPaths(supportDir: tmp.url), runner: FakeProcessRunner(), session: session)
        await #expect(throws: ARM64SteamBridge.Failure.notPublished) {
            try await manager.updateARM64Bridge(repo: "acme/silo", requireDigest: true, preferringTag: nil)
        }
    }
}
