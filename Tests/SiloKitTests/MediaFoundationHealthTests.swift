import Foundation
import Testing
@testable import SiloKit

@Suite("Media Foundation bottle health and repair")
struct MediaFoundationHealthTests {
    /// A built MF bottle under a runtime at `tmp/wine`: the marker, the prefix's update stamp matching the runtime's
    /// `wine.inf`, and the recipe's MPEG-4 handler in `system.reg`.
    private func fixture(_ tmp: TempDir, handler: String = "mf.dll") throws -> (prefix: URL, wine: URL) {
        let prefix = try tmp.makeDir("bottle")
        try tmp.makeDir("bottle/drive_c/windows/system32")
        try tmp.makeDir("bottle/drive_c/windows/syswow64")
        try tmp.write("bottle/.silo-media-foundation", "wine-cx-26.3.0")
        let inf = try tmp.write("wine/share/wine/wine.inf", "[Version]")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_796_001_208)],
                                              ofItemAtPath: inf.path)
        try tmp.write("bottle/.update-timestamp", "1796001208\n")
        try tmp.write("bottle/system.reg", """
            WINE REGISTRY Version 2

            [Software\\\\Classes\\\\CLSID\\\\{271C3902-6095-4C45-A22F-20091816EE9E}] 1786369839
            @="MPEG4 Byte Stream Handler"

            [Software\\\\Classes\\\\CLSID\\\\{271C3902-6095-4C45-A22F-20091816EE9E}\\\\InprocServer32] 1796406340
            #time=1dd8417471ae868
            @="\(handler)"
            "ThreadingModel"="Both"

            """)
        return (prefix, tmp.url.appendingPathComponent("wine/bin/wine64"))
    }

    @Test("A bottle as the recipe left it is ready")
    func ready() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (prefix, wine) = try fixture(tmp)
        #expect(MediaFoundationInstaller.health(inPrefix: prefix, wine: wine, currentRuntime: "wine-cx-26.3.0") == .ready)
        #expect(MediaFoundationInstaller.health(inPrefix: tmp.url.appendingPathComponent("none"), wine: wine,
                                                currentRuntime: "wine-cx-26.3.0") == .notInstalled)
    }

    @Test("The MPEG-4 handler back on Wine's module needs repair (SoulCalibur VI, 2026-12-04)")
    func handlerReplaced() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (prefix, wine) = try fixture(tmp, handler: #"C:\\windows\\system32\\mfmp4srcsnk.dll"#)
        #expect(MediaFoundationInstaller.health(inPrefix: prefix, wine: wine, currentRuntime: "wine-cx-26.3.0")
                == .needsRepair(.handlerReplaced))
        let text = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        #expect(MediaFoundationInstaller.mpeg4Handler(systemReg: text) == #"C:\windows\system32\mfmp4srcsnk.dll"#)
    }

    @Test("A Wine reinstalled under the same name is caught by its wine.inf date")
    func wineWillUpdate() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (prefix, wine) = try fixture(tmp)
        try tmp.write("bottle/.update-timestamp", "1793445181\n")
        #expect(MediaFoundationInstaller.health(inPrefix: prefix, wine: wine, currentRuntime: "wine-cx-26.3.0")
                == .needsRepair(.wineWillUpdate))
        // Wine's own opt-out, or no stamp at all: no guess.
        try tmp.write("bottle/.update-timestamp", "disable\n")
        #expect(!MediaFoundationInstaller.wineWillUpdate(prefix: prefix, runtimeRoot: tmp.url.appendingPathComponent("wine")))
        try FileManager.default.removeItem(at: prefix.appendingPathComponent(".update-timestamp"))
        #expect(!MediaFoundationInstaller.wineWillUpdate(prefix: prefix, runtimeRoot: tmp.url.appendingPathComponent("wine")))
    }

    @Test("Another Wine still reads as needing repair, before the other checks")
    func otherWine() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (prefix, wine) = try fixture(tmp)
        #expect(MediaFoundationInstaller.health(inPrefix: prefix, wine: wine, currentRuntime: "crossover-26.1")
                == .needsRepair(.otherWine))
    }

    @Test("Repair runs Wine's pending update first, then the whole recipe")
    func repairUpdatesFirst() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (prefix, wine) = try fixture(tmp)
        try tmp.write("bottle/.update-timestamp", "1793445181\n")
        let pkg = try tmp.makeDir("mf")
        for dir in ["system32", "syswow64"] {
            for dll in MediaFoundationPackage.dllNames { try tmp.write("mf/\(dir)/\(dll).dll", "PE") }
        }
        try tmp.write("mf/mf.reg", "REGEDIT4")
        try tmp.write("mf/wmf.reg", "REGEDIT5")
        let fake = FakeProcessRunner()

        try await MediaFoundationInstaller(runner: fake).repair(
            package: MediaFoundationPackage(installDir: pkg), inPrefix: prefix, wine: wine, runtimeName: "wine-cx-26.3.0")

        #expect(fake.invocations.first?.arguments == ["wineboot", "-u"])
        #expect(fake.invocations.contains { $0.arguments.first == "regedit" })
        #expect(fake.invocations.contains { $0.arguments.first == "regsvr32" })
        // Then it waits for the bottle's wineserver, which writes the registry on its way out.
        #expect(fake.invocations.last?.executable.lastPathComponent == "wineserver")
        #expect(fake.invocations.last?.arguments == ["-w"])

        // Nothing pending: straight to the recipe.
        try tmp.write("bottle/.update-timestamp", "1796001208\n")
        let again = FakeProcessRunner()
        try await MediaFoundationInstaller(runner: again).repair(
            package: MediaFoundationPackage(installDir: pkg), inPrefix: prefix, wine: wine, runtimeName: "wine-cx-26.3.0")
        #expect(!again.invocations.contains { $0.arguments == ["wineboot", "-u"] })
    }
}
