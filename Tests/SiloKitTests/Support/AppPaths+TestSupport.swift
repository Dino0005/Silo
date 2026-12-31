import Foundation
@testable import SiloKit

extension AppPaths {
    /// Drop every core-font ARTIFACT into the bottle's Fonts dir. `hasCoreFonts` now requires all eleven
    /// witnesses (a single Arial.TTF used to be enough), so any test that wants coreFonts pre-satisfied has
    /// to seed the whole set. Test-only.
    func createCoreFontArtifacts(in prefix: URL? = nil) {
        let fm = FileManager.default
        let fonts = (prefix ?? steamBottle).appendingPathComponent("drive_c/windows/Fonts")
        try? fm.createDirectory(at: fonts, withIntermediateDirectories: true)
        for witness in Silo.coreFontWitness.values {
            fm.createFile(atPath: fonts.appendingPathComponent(witness).path, contents: Data())
        }
    }

    /// Create a WARMED Steam client on disk — steamui.dll + a CEF steamwebhelper.exe (what
    /// `SteamBottle.hasWarmedClient` / `steamReady` key on), not just the ~2 MB bootstrapper. Test-only.
    /// `prefix`: another bottle than the Intel Steam bottle (the ARM64 one), same layout.
    func createWarmedSteamClient(in prefix: URL? = nil) {
        let fm = FileManager.default
        let client = prefix.map { $0.appendingPathComponent("drive_c/Program Files (x86)/Steam") } ?? steamBottleClientDir
        try? fm.createDirectory(at: client, withIntermediateDirectories: true)
        fm.createFile(atPath: client.appendingPathComponent("steam.exe").path, contents: Data())
        fm.createFile(atPath: client.appendingPathComponent("steamui.dll").path, contents: Data())
        let cef = client.appendingPathComponent("bin/cef/cef.win7x64")
        try? fm.createDirectory(at: cef, withIntermediateDirectories: true)
        fm.createFile(atPath: cef.appendingPathComponent("steamwebhelper.exe").path, contents: Data())
        // Core fonts pre-satisfied so setUp() skips installCoreFonts (which would hit the real network).
        createCoreFontArtifacts(in: prefix)
    }

    /// Drop the markers for the NON-Steam bottle components (Core Fonts, Source Han Sans, d3dcompiler_47,
    /// MSVC x86/x64) so `provisionComponents` skips them — leaving only the Steam client to install. Lets a
    /// `setUp` test exercise the Steam path without downloading ~360 MB of fonts etc. Test-only. (Mirrors
    /// `SteamBottle`'s predicates: `Arial.TTF`, `.silo-fonts-installed/<pack>`, `d3dcompiler_47.dll`,
    /// `msvcp140.dll`.)
    func createComponentMarkers(in prefix: URL? = nil) {
        let fm = FileManager.default
        let bottle = prefix ?? steamBottle
        let driveC = bottle.appendingPathComponent("drive_c")
        createCoreFontArtifacts(in: prefix)                                                       // coreFonts
        let markers = bottle.appendingPathComponent(".silo-installed")
        try? fm.createDirectory(at: markers, withIntermediateDirectories: true)
        for pack in Silo.sourceHanSansPacks {
            fm.createFile(atPath: markers.appendingPathComponent(pack).path, contents: Data())      // sourceHanSans
        }
        for arch in ["x86", "x64"] {
            fm.createFile(atPath: markers.appendingPathComponent("vcredist-\(arch)").path, contents: Data())  // vcRedist
        }
        // Must carry the CURRENT stamp: `hasWineDefaults` compares content now, so an empty marker would
        // read as "an older override set" and setUp would re-apply the defaults mid-test.
        fm.createFile(atPath: markers.appendingPathComponent("wine-defaults").path,
                      contents: Data(SteamBottle.wineDefaultsStamp.utf8))                   // applyWineDefaults
        // d3dcompiler_47 is size-gated (the real DLL is multi-MB) — write a large-enough dummy to satisfy it.
        for dir in ["windows/system32", "windows/syswow64"] {
            let d = driveC.appendingPathComponent(dir)
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
            fm.createFile(atPath: d.appendingPathComponent("d3dcompiler_47.dll").path, contents: Data(count: 600_000))
        }
    }
}
