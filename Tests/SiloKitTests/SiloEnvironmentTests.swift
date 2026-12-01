import Foundation
import Testing
@testable import SiloKit

@Suite("Silo.wineEnvironment")
struct SiloEnvironmentTests {

    @Test("Base wine env: isolated WINEPREFIX, build-gated logging, bundled DYLD fallback")
    func base() {
        let env = Silo.wineEnvironment(
            prefix: URL(fileURLWithPath: "/p/220"),
            wine: URL(fileURLWithPath: "/rt/bin/wine"))
        #expect(env["WINEPREFIX"] == "/p/220")
        #expect(env["WINEDEBUG"] == Silo.wineDebug)   // verbose in local builds, "-all" under CI
        // <wine root>/lib/silo-bundled is first (so wine's dlopen'd deps resolve from the hermetic bundle);
        // /usr/local/lib (Homebrew) is deliberately NOT on the path — it leaked a duplicate gtk into wine.
        #expect(env["DYLD_FALLBACK_LIBRARY_PATH"] == "/rt/lib/silo-bundled:/usr/lib")
        // A no-op for Silo's own self-compiled runtimes; a CrossOver-derived imported runtime's cx*
        // tooling (cxcompatdb, etc.) reads this to find its own root — without it: "CX_ROOT not set".
        #expect(env["CX_ROOT"] == "/rt")
        #expect(env.count == 4)   // base only — callers layer their own overrides
    }

    @Test("wineEnvironment adds CrossOver's apple_gptk/GStreamer env vars only when that runtime actually has a lib64 tree")
    func crossOverLib64Extras() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let prefix = URL(fileURLWithPath: "/p/220")

        // A runtime WITHOUT lib64 (a self-compiled build from before lib64) — no extras, matching upstream Wine.
        let plainWine = try tmp.write("plain/bin/wine", "#!/bin/sh")
        let plainEnv = Silo.wineEnvironment(prefix: prefix, wine: plainWine)
        #expect(plainEnv["CX_APPLEGPTK_LIBD3DSHARED_PATH"] == nil)
        #expect(plainEnv["GST_PLUGIN_SYSTEM_PATH"] == nil)
        #expect(plainEnv["GST_REGISTRY"] == nil)

        // A CrossOver-derived runtime WITH lib64/apple_gptk + lib64/gstreamer-1.0 — extras present, matching
        // exactly what CrossOver's own "bin/wine" Perl script sets before every launch.
        let cxWine = try tmp.write("cx/bin/wine", "#!/bin/sh")
        try tmp.write("cx/lib64/apple_gptk/external/libd3dshared.dylib", "DYLIB")
        try tmp.makeDir("cx/lib64/gstreamer-1.0")
        let cxRoot = cxWine.deletingLastPathComponent().deletingLastPathComponent()
        let cxEnv = Silo.wineEnvironment(prefix: prefix, wine: cxWine)
        #expect(cxEnv["CX_APPLEGPTK_LIBD3DSHARED_PATH"]
            == cxRoot.appendingPathComponent("lib64/apple_gptk/external/libd3dshared.dylib").path)
        #expect(cxEnv["GST_PLUGIN_SYSTEM_PATH"] == cxRoot.appendingPathComponent("lib64/gstreamer-1.0").path)
        #expect(cxEnv["GST_REGISTRY"] == cxRoot.appendingPathComponent("gstreamer-1.0-registry.x86_64.bin").path)
    }

    @Test("A self-compiled runtime with Silo's GPTK overlay gets CX_APPLEGPTK_LIBD3DSHARED_PATH from lib/external")
    func selfCompiledGPTKOverlay() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let wine = try tmp.write("own/bin/wine", "#!/bin/sh")
        let overlay = try tmp.write("own/lib/external/libd3dshared.dylib", "DYLIB")
        let env = Silo.wineEnvironment(prefix: URL(fileURLWithPath: "/p/220"), wine: wine)
        // Without it CrossOver's CX Hack 23015 stays off and D3DMetal's calls into ntdll take the wrong ABI —
        // TEKKEN 8 crashed at startup (measured 2026-09-29).
        #expect(env["CX_APPLEGPTK_LIBD3DSHARED_PATH"] == overlay.path)
    }

    @Test("CrossOver's own lib64/apple_gptk wins over Silo's overlay when both exist")
    func crossOverApplegptkWins() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let wine = try tmp.write("cx/bin/wine", "#!/bin/sh")
        try tmp.write("cx/lib/external/libd3dshared.dylib", "OVERLAY")
        let cx = try tmp.write("cx/lib64/apple_gptk/external/libd3dshared.dylib", "CX")
        let env = Silo.wineEnvironment(prefix: URL(fileURLWithPath: "/p/220"), wine: wine)
        #expect(env["CX_APPLEGPTK_LIBD3DSHARED_PATH"] == cx.path)
    }

    @Test("A self-compiled runtime in the lib64 layout gets the GStreamer vars but not the apple_gptk one")
    func selfCompiledLib64() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let prefix = URL(fileURLWithPath: "/p/220")
        // What Scripts/bundle-wine-dylibs.sh produces: lib64 + its plugin dir, no apple_gptk (GPTK is
        // overlaid into lib/wine from the user's own .dmg instead).
        let wine = try tmp.write("own/bin/wine", "#!/bin/sh")
        try tmp.makeDir("own/lib64/gstreamer-1.0")
        let root = wine.deletingLastPathComponent().deletingLastPathComponent()
        let env = Silo.wineEnvironment(prefix: prefix, wine: wine)
        #expect(env["GST_PLUGIN_SYSTEM_PATH"] == root.appendingPathComponent("lib64/gstreamer-1.0").path)
        #expect(env["GST_REGISTRY"] == root.appendingPathComponent("gstreamer-1.0-registry.x86_64.bin").path)
        #expect(env["CX_APPLEGPTK_LIBD3DSHARED_PATH"] == nil)
    }

    @Test("The GStreamer catalogue is one per runtime, shared by bottles; in the bottle when the runtime is read-only")
    func gstRegistryPerRuntime() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let root = try tmp.makeDir("rt")
        let a = URL(fileURLWithPath: "/p/a"), b = URL(fileURLWithPath: "/p/b")
        #expect(Silo.gstRegistry(runtimeRoot: root, prefix: a) == Silo.gstRegistry(runtimeRoot: root, prefix: b))
        #expect(Silo.gstRegistry(runtimeRoot: root, prefix: a).deletingLastPathComponent().path == root.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        #expect(Silo.gstRegistry(runtimeRoot: root, prefix: a)
            == a.appendingPathComponent("gstreamer-1.0-registry.x86_64.bin"))
    }

    @Test("enforceMsync sets WINEMSYNC and strips a user's WINEESYNC (the co-residency rule)")
    func enforceMsync() {
        var env = ["WINEESYNC": "1", "FOO": "bar"]
        Silo.enforceMsync(&env)
        #expect(env["WINEMSYNC"] == "1")
        #expect(env["WINEESYNC"] == nil)   // a split sync mode would fork a second wineserver
        #expect(env["FOO"] == "bar")       // everything else untouched
    }

    @Test("msyncWineEnvironment = the base wine env + the co-residency sync rule")
    func msyncEnvironment() {
        let wine = URL(fileURLWithPath: "/rt/bin/wine64")
        let env = Silo.msyncWineEnvironment(prefix: URL(fileURLWithPath: "/bottle"), wine: wine)
        #expect(env["WINEPREFIX"] == "/bottle")
        #expect(env["WINEMSYNC"] == "1")
        #expect(env["WINEESYNC"] == nil)
        #expect(env["DYLD_FALLBACK_LIBRARY_PATH"] == wine.siloDyldFallback)
    }
}
