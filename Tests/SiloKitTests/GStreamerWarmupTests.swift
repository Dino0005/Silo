import Foundation
import Testing
@testable import SiloKit

@Suite("GStreamer registry warm-up")
struct GStreamerWarmupTests {
    /// A runtime at `<tmp>/Runtimes/<name>` with a wine binary and, optionally, GStreamer plugins.
    private func makeRuntime(_ tmp: TempDir, _ name: String, plugins: Bool = true) throws -> URL {
        let wine = try tmp.write("Runtimes/\(name)/bin/wine64", "")
        if plugins { try tmp.makeDir("Runtimes/\(name)/lib64/gstreamer-1.0") }
        return wine
    }

    @Test("A missing registry is reported; an existing one, or no GST_REGISTRY at all, is not")
    func missingRegistry() throws {
        let tmp = try TempDir()
        let path = tmp.url.appendingPathComponent("registry.bin").path
        #expect(GStreamerWarmup.missingRegistry(environment: ["GST_REGISTRY": path])?.path == path)
        try tmp.write("registry.bin", "x")
        #expect(GStreamerWarmup.missingRegistry(environment: ["GST_REGISTRY": path]) == nil)
        #expect(GStreamerWarmup.missingRegistry(environment: [:]) == nil)
    }

    @Test("The DXMT clone is warmed too, but only when it exists")
    func runtimes() throws {
        let tmp = try TempDir()
        let base = try makeRuntime(tmp, "wine-cx")
        #expect(GStreamerWarmup.runtimes(baseWine: base) == [base])
        let clone = try makeRuntime(tmp, "wine-cx-dxmt")
        #expect(GStreamerWarmup.runtimes(baseWine: base).map(\.path) == [base.path, clone.path])
    }

    @Test("Runs the helper with a launch's GStreamer environment when the registry is missing")
    func runsWhenMissing() async throws {
        let tmp = try TempDir()
        let wine = try makeRuntime(tmp, "wine-cx")
        let prefix = try tmp.makeDir("Bottles/SteamNative")
        let helper = try tmp.write("silo-gst-warmup.exe", "")
        let runner = FakeProcessRunner()
        let ran = await GStreamerWarmup(runner: runner, helper: helper).warm(wine: wine, prefix: prefix)
        #expect(ran)
        let call = try #require(runner.lastInvocation)
        #expect(call.executable == wine)
        #expect(call.arguments == [helper.path])
        #expect(call.environment["WINEPREFIX"] == prefix.path)
        #expect(call.environment["WINEMSYNC"] == "1")
        #expect(call.environment["GST_REGISTRY"] == Silo.gstRegistry(
            runtimeRoot: WineRuntimeLayout(wineBinary: wine).root, prefix: prefix).path)
        #expect(call.environment["GST_PLUGIN_SYSTEM_PATH"]?.hasSuffix("lib64/gstreamer-1.0") == true)
    }

    @Test("Does nothing with a registry already there, a runtime without GStreamer, or no bottle")
    func skips() async throws {
        let tmp = try TempDir()
        let helper = try tmp.write("silo-gst-warmup.exe", "")
        let prefix = try tmp.makeDir("Bottles/SteamNative")
        let runner = FakeProcessRunner()
        let warmup = GStreamerWarmup(runner: runner, helper: helper)

        let ready = try makeRuntime(tmp, "ready")
        try tmp.write("Runtimes/ready/gstreamer-1.0-registry.x86_64.bin", "x")
        #expect(await warmup.warm(wine: ready, prefix: prefix) == false)

        let plain = try makeRuntime(tmp, "plain", plugins: false)
        #expect(await warmup.warm(wine: plain, prefix: prefix) == false)

        let fresh = try makeRuntime(tmp, "fresh")
        #expect(await warmup.warm(wine: fresh, prefix: tmp.url.appendingPathComponent("NoBottle")) == false)
        #expect(await GStreamerWarmup(runner: runner, helper: nil).warm(wine: fresh, prefix: prefix) == false)
        #expect(runner.invocations.isEmpty)
    }

    @Test("The helper ships in Silo's resources")
    func bundled() {
        #expect(GStreamerWarmup.bundledHelper != nil)
    }
}
