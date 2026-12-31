import Foundation
import Testing
@testable import SiloKit

/// The Swift port of `install-local-crossover-wine.sh`. The load-bearing parts are the version-derived
/// name (so a CrossOver update installs alongside, not over) and the wine64 → wineloader symlink, without
/// which Silo's runtime discovery sees a Perl script instead of a binary.
@Suite("CrossOver Wine import")
struct CrossOverWineImporterTests {

    private let fm = FileManager.default

    /// A CrossOver.app skeleton: Info.plist with a version, a Wine tree, and the real loader.
    @discardableResult
    private func makeCrossOver(_ url: URL, version: String?, loader: Bool = true,
                               wineTree: Bool = true) throws -> URL {
        try fm.createDirectory(at: url.appendingPathComponent("Contents"),
                               withIntermediateDirectories: true)
        var plist: [String: Any] = ["CFBundleName": "CrossOver"]
        if let version { plist["CFBundleShortVersionString"] = version }
        (plist as NSDictionary).write(to: url.appendingPathComponent("Contents/Info.plist"),
                                      atomically: true)
        if wineTree {
            let bin = url.appendingPathComponent("Contents/SharedSupport/CrossOver/bin")
            try fm.createDirectory(at: bin, withIntermediateDirectories: true)
            // CrossOver's own wine/wine64 are Perl scripts — the thing the symlink exists to bypass.
            fm.createFile(atPath: bin.appendingPathComponent("wine").path,
                          contents: Data("#!/usr/bin/perl\n".utf8))
            fm.createFile(atPath: bin.appendingPathComponent("wine64").path,
                          contents: Data("#!/usr/bin/perl\n".utf8))
            if loader {
                fm.createFile(atPath: bin.appendingPathComponent("wineloader").path,
                              contents: Data("MZ".utf8))
            }
        }
        return url
    }

    private func runner() -> FakeProcessRunner {
        let fake = FakeProcessRunner()
        // Stand in for /bin/cp: the real one isn't worth invoking, but the copy has to happen for the
        // symlink step to have something to work on.
        fake.onRun = { inv in
            guard inv.executable.lastPathComponent == "cp", inv.arguments.count >= 3 else { return }
            let from = URL(fileURLWithPath: inv.arguments[inv.arguments.count - 2])
            let to = URL(fileURLWithPath: inv.arguments[inv.arguments.count - 1])
            try? FileManager.default.copyItem(at: from, to: to)
        }
        return fake
    }

    @Test("detect reads the version and derives the runtime name")
    func detectReadsVersion() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let app = try makeCrossOver(tmp.url.appendingPathComponent("CrossOver.app"), version: "26.3.0")
        let found = try #require(CrossOverWineImporter.detect(at: app.path))
        #expect(found.version == "26.3.0")
        // Named after the version, so importing after a CrossOver update lands beside the old runtime.
        #expect(found.runtimeName == "wine-crossover-26.3.0")
    }

    @Test("detect returns nil when CrossOver is absent, or has no Wine tree")
    func detectFailsClosed() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        #expect(CrossOverWineImporter.detect(at: tmp.url.appendingPathComponent("Nope.app").path) == nil)

        let noTree = try makeCrossOver(tmp.url.appendingPathComponent("NoTree.app"),
                                       version: "26.3.0", wineTree: false)
        #expect(CrossOverWineImporter.detect(at: noTree.path) == nil)
    }

    @Test("DXMT is installed as its OWN runtime, with x86_64-windows at the root")
    func dxmtBecomesItsOwnRuntime() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let app = try makeCrossOver(tmp.url.appendingPathComponent("CrossOver.app"), version: "26.3.0")
        // CrossOver keeps its DXMT inside the Wine tree — where `standardDXMTLibDir` won't look.
        let dxmt = app.appendingPathComponent(
            "Contents/SharedSupport/CrossOver/lib/dxmt/x86_64-windows")
        try fm.createDirectory(at: dxmt, withIntermediateDirectories: true)
        for dll in ["d3d11.dll", "winemetal.dll"] {
            fm.createFile(atPath: dxmt.appendingPathComponent(dll).path, contents: Data("x".utf8))
        }
        let runtimes = tmp.url.appendingPathComponent("Runtimes")

        let found = try #require(CrossOverWineImporter.detect(at: app.path))
        #expect(found.hasDXMT)
        let name = try await CrossOverWineImporter(runner: runner())
            .install(.dxmt, from: app.path, into: runtimes)
        #expect(name == "dxmt-crossover-26.3.0")

        // At the ROOT of the new runtime — the layout the DXMT listing recognises.
        #expect(fm.fileExists(atPath: runtimes
            .appendingPathComponent("\(name)/x86_64-windows/winemetal.dll").path))
        // And no wine binary: this is a backend, not a runtime to launch under.
        #expect(!fm.fileExists(atPath: runtimes.appendingPathComponent("\(name)/bin/wine64").path))
    }

    @Test("a CrossOver with no bundled DXMT reports hasDXMT false")
    func noBundledDXMT() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let app = try makeCrossOver(tmp.url.appendingPathComponent("CrossOver.app"), version: "26.3.0")
        let found = try #require(CrossOverWineImporter.detect(at: app.path))
        #expect(!found.hasDXMT)     // the DXMT tab offers nothing rather than a doomed import
    }

    @Test("install copies the tree and points bin/wine64 at the REAL loader")
    func installLinksTheLoader() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let app = try makeCrossOver(tmp.url.appendingPathComponent("CrossOver.app"), version: "26.3.0")
        let runtimes = tmp.url.appendingPathComponent("Runtimes")

        let name = try await CrossOverWineImporter(runner: runner()).install(from: app.path,
                                                                            into: runtimes)
        #expect(name == "wine-crossover-26.3.0")

        let wine64 = runtimes.appendingPathComponent("\(name)/bin/wine64")
        let attributes = try fm.attributesOfItem(atPath: wine64.path)
        #expect(attributes[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try fm.destinationOfSymbolicLink(atPath: wine64.path) == "wineloader")
        // Relative link, so the runtime stays valid if the whole tree is moved.
        #expect(try String(contentsOf: wine64, encoding: .utf8) == "MZ")
    }

    @Test("a CrossOver with no wineloader leaves NOTHING behind")
    func missingLoaderLeavesNoPartialInstall() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let app = try makeCrossOver(tmp.url.appendingPathComponent("CrossOver.app"),
                                    version: "26.3.0", loader: false)
        let runtimes = tmp.url.appendingPathComponent("Runtimes")

        await #expect(throws: CrossOverWineImporter.ImportError.noLoader) {
            try await CrossOverWineImporter(runner: runner()).install(from: app.path, into: runtimes)
        }
        // Half an install would be listed as a runtime and adopted — worse than none.
        #expect(!fm.fileExists(atPath: runtimes.appendingPathComponent("wine-crossover-26.3.0").path))
    }

    @Test("a version-less Info.plist is refused before anything is copied")
    func missingVersionIsRefused() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let app = try makeCrossOver(tmp.url.appendingPathComponent("CrossOver.app"), version: nil)
        await #expect(throws: CrossOverWineImporter.ImportError.noVersion) {
            try await CrossOverWineImporter(runner: runner())
                .install(from: app.path, into: tmp.url.appendingPathComponent("Runtimes"))
        }
    }

    @Test("every import error reads as a sentence, not as Cocoa's fallback")
    func errorsAreReadable() {
        let errors: [CrossOverWineImporter.ImportError] = [
            .notFound("/Applications/CrossOver.app"), .notACrossOverBundle, .noVersion,
            .noWineTree, .noLoader, .copyFailed(1),
        ]
        for error in errors {
            let text = (error as NSError).localizedDescription
            #expect(!text.contains("couldn't be completed"))
            #expect(!text.isEmpty)
        }
    }

    // MARK: - CrossOver Preview (27): Intel + ARM64 in one tree

    /// A CrossOver Preview.app skeleton, in its own layout: a date as short version, no bin/wineloader, the
    /// Intel loader in lib/wine/x86_64-unix, the ARM64 one in a wine.app, two wineservers, lib/x86_64.
    @discardableResult
    private func makePreview(_ url: URL, arm64: Bool = true) throws -> URL {
        try fm.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleShortVersionString": "20261211", "CFBundleVersion": "27.0.0.41428"]
        (plist as NSDictionary).write(to: url.appendingPathComponent("Contents/Info.plist"), atomically: true)
        let root = url.appendingPathComponent("Contents/SharedSupport/CrossOver")
        for dir in ["bin", "lib/wine/x86_64-unix", "lib/wine/x86_64-windows", "lib/x86_64"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        fm.createFile(atPath: root.appendingPathComponent("bin/wine").path, contents: Data("#!/usr/bin/perl\n".utf8))
        fm.createFile(atPath: root.appendingPathComponent("bin/wineserver-x86").path, contents: Data("x86".utf8))
        fm.createFile(atPath: root.appendingPathComponent("bin/wineserver-arm64").path, contents: Data("arm".utf8))
        fm.createFile(atPath: root.appendingPathComponent("lib/wine/x86_64-unix/wine").path, contents: Data("MZ".utf8))
        if arm64 {
            let macOS = root.appendingPathComponent("lib/wine/aarch64-unix/wine.app/Contents/MacOS")
            try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
            fm.createFile(atPath: macOS.appendingPathComponent("wine").path, contents: Data("arm64".utf8))
            try fm.createDirectory(at: root.appendingPathComponent("lib/aarch64"), withIntermediateDirectories: true)
        }
        return url
    }

    @Test("a date as short version is passed over for the dotted build version")
    func previewVersion() {
        #expect(CrossOverWineImporter.version(short: "20261211", build: "27.0.0.41428") == "27.0.0.41428")
        #expect(CrossOverWineImporter.version(short: "26.3.0", build: "26.3.0.38123") == "26.3.0")
        #expect(CrossOverWineImporter.version(short: "20261211", build: nil) == "20261211")
        #expect(CrossOverWineImporter.version(short: nil, build: "27.0.0.41428") == "27.0.0.41428")
        #expect(CrossOverWineImporter.version(short: " ", build: nil) == nil)
    }

    @Test("detect finds the preview, its version and its ARM64 Wine")
    func detectPreview() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let app = try makePreview(tmp.url.appendingPathComponent("CrossOver Preview.app"))
        let found = try #require(CrossOverWineImporter.detect(at: app.path))
        #expect(found.version == "27.0.0.41428")
        #expect(found.hasARM64)
        let intelOnly = try makePreview(tmp.url.appendingPathComponent("Old Preview.app"), arm64: false)
        #expect(CrossOverWineImporter.detect(at: intelOnly.path)?.hasARM64 == false)
    }

    @Test("the preview's Intel Wine gets Silo's layout: wine64, wineserver and lib64 as links")
    func previewIntelLayout() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let app = try makePreview(tmp.url.appendingPathComponent("CrossOver Preview.app"))
        let runtimes = tmp.url.appendingPathComponent("Runtimes")
        let name = try await CrossOverWineImporter(runner: runner()).install(.wine, from: app.path, into: runtimes)
        #expect(name == "wine-crossover-27.0.0.41428")
        let root = runtimes.appendingPathComponent(name)
        #expect(try fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("bin/wine64").path)
                == "../lib/wine/x86_64-unix/wine")
        #expect(try fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("bin/wineserver").path)
                == "wineserver-x86")
        #expect(try fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("lib64").path) == "lib/x86_64")
        // The links resolve: the runtime discovery finds the real loader, the server is the Intel one.
        #expect(try String(contentsOf: root.appendingPathComponent("bin/wine64"), encoding: .utf8) == "MZ")
        #expect(try String(contentsOf: root.appendingPathComponent("bin/wineserver"), encoding: .utf8) == "x86")
        #expect(RuntimeManager.locateWineBinary(in: root)?.lastPathComponent == "wine64")
    }

    @Test("the preview's ARM64 Wine is copied where the Wine list won't look, linked to its own loader and server")
    func previewARM64Import() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let app = try makePreview(tmp.url.appendingPathComponent("CrossOver Preview.app"))
        let arm = tmp.url.appendingPathComponent("RuntimesARM64")
        let name = try await CrossOverWineImporter(runner: runner()).install(.wineARM64, from: app.path, into: arm)
        #expect(name == "wine-crossover-arm64-27.0.0.41428")
        let root = arm.appendingPathComponent(name)
        #expect(fm.fileExists(atPath: root.appendingPathComponent(CrossOverWineImporter.arm64Loader).path))
        #expect(try fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("bin/wine64").path)
                == "../" + CrossOverWineImporter.arm64Loader)
        #expect(try String(contentsOf: root.appendingPathComponent("bin/wine64"), encoding: .utf8) == "arm64")
        #expect(try String(contentsOf: root.appendingPathComponent("bin/wineserver"), encoding: .utf8) == "arm")
        #expect(try fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("lib64").path) == "lib/aarch64")
        #expect(RuntimeManager.locateWineBinary(in: root)?.lastPathComponent == "wine64")
        // Idempotent: run again before a launch, it leaves the links as they are.
        try CrossOverWineImporter.adaptARM64Layout(root)
        #expect(try fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("bin/wineserver").path)
                == "wineserver-arm64")

        // A tree without the ARM64 loader is refused and leaves nothing behind.
        let intelOnly = try makePreview(tmp.url.appendingPathComponent("Intel Preview.app"), arm64: false)
        let other = tmp.url.appendingPathComponent("Other")
        await #expect(throws: CrossOverWineImporter.ImportError.noLoader) {
            try await CrossOverWineImporter(runner: runner()).install(.wineARM64, from: intelOnly.path, into: other)
        }
        #expect(!fm.fileExists(atPath: other.appendingPathComponent(name).path))
    }
}
