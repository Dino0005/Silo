import Foundation

/// A game's own copy of an imported ARM64 Wine's `wine.app`, carrying the game's name and icon — what gives the
/// game its identity in the Dock, Mission Control and Stage Manager on ARM64 (experimental).
///
/// The alt-loader host can't do it there: it is an x86_64 program that loads the Intel `ntdll.so`, and an arm64 one
/// would need Apple's cross-architecture entitlement, which only CodeWeavers' signed loader carries. So the game runs
/// in a copy of that loader's bundle, as NotProton does: `Info.plist` (name, identifier, icon) and `Resources` are
/// added and `_CodeSignature` (which seals the bundle's resources) is removed, while the executable — its code
/// signature, entitlements and embedded provisioning profile — stays exactly as CodeWeavers signed it. It is never
/// re-signed. Measured 2026-12-20 on CrossOver Preview 27.0.0.41428: such a copy still runs x86_64 code through FEX.
///
/// The loader resolves its own path and finds `ntdll.so`, the Windows modules, `share/wine/nls` and `bin/wineserver`
/// relative to it, so it can't be copied alone (a copy without `share` crashed, 139): the game gets a copy of the
/// whole `lib/wine` (an APFS clone — near-free) and links to everything else of the runtime.
///
/// Layout, under `<RuntimesARM64>/.games/<runtime>/<game id>/`:
/// - `lib/wine` — the clone; `lib/<other>` → the runtime's (`aarch64` holds FreeType & co.)
/// - `share` → the runtime's; `lib64` → its `lib/aarch64`
/// - `bin/wine64` → the loader in the cloned `wine.app`; `bin/wineserver` → the runtime's `wineserver-arm64`
enum ARM64GameApp {
    /// The loader inside a runtime (or a game's copy of it).
    static let loaderPath = CrossOverWineImporter.arm64Loader
    static let bundlePath = "lib/wine/aarch64-unix/wine.app"
    static let stampName = ".silo-source"
    /// The bundle's file name without `.app` — what its unlocalized names must equal (`writeIdentity`).
    static let unlocalizedName = "wine"
    /// Where the game's name is written as the localized one: `Base` and `en` cover every other language.
    static let localizations = ["Base", "en", "it"]

    /// The loader in the game's copy of `wine.app`, by its real path — what the game is exec'd by (`LaunchPlan.spawning`).
    static func loader(in dir: URL) -> URL {
        dir.appendingPathComponent(loaderPath)
    }

    /// The game's directory for `runtime` — hidden inside the ARM64 runtimes dir, so it never lists as a runtime.
    static func directory(runtimesARM64Dir: URL, runtime: String, gameID: String) -> URL {
        runtimesARM64Dir.appendingPathComponent(".games", isDirectory: true)
            .appendingPathComponent(runtime, isDirectory: true)
            .appendingPathComponent(gameID, isDirectory: true)
    }

    /// What the clone was made from: a re-imported runtime (new loader) gets a fresh clone.
    static func sourceStamp(runtimeRoot: URL, fileManager fm: FileManager = .default) -> String {
        let ntdll = runtimeRoot.appendingPathComponent("lib/wine/aarch64-unix/ntdll.so")
        let date = (try? fm.attributesOfItem(atPath: ntdll.path)[.modificationDate] as? Date) ?? nil
        return "\(runtimeRoot.path)|\(date?.timeIntervalSince1970 ?? 0)"
    }

    /// Make (or refresh) the game's copy and return its loader, to launch as the game's Wine (`bin/wine64`).
    /// - Parameters:
    ///   - iconICO: the game exe's icon (`PEIcon`); nil just leaves the default icon, the name still applies.
    @discardableResult
    static func prepare(runtimeRoot: URL, at dir: URL, name: String, id: String, iconICO: Data?,
                        fileManager fm: FileManager = .default) throws -> URL {
        guard fm.fileExists(atPath: runtimeRoot.appendingPathComponent(loaderPath).path) else {
            throw CrossOverWineImporter.ImportError.noLoader
        }
        let lib = dir.appendingPathComponent("lib", isDirectory: true)
        let wine = lib.appendingPathComponent("wine", isDirectory: true)
        let stamp = sourceStamp(runtimeRoot: runtimeRoot, fileManager: fm)
        let stampURL = dir.appendingPathComponent(stampName)
        let current = try? String(contentsOf: stampURL, encoding: .utf8)
        if current != stamp || !fm.fileExists(atPath: dir.appendingPathComponent(loaderPath).path) {
            try? fm.removeItem(at: wine)
            try fm.createDirectory(at: lib, withIntermediateDirectories: true)
            try BottleCopier.clone(runtimeRoot.appendingPathComponent("lib/wine", isDirectory: true), to: wine,
                                   fileManager: fm)
        }

        // Everything else of the runtime, linked (absolute: the game dir lives elsewhere).
        func link(_ url: URL, to target: String) throws {
            if (try? fm.destinationOfSymbolicLink(atPath: url.path)) == target { return }
            try? fm.removeItem(at: url)
            try fm.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        }
        let runtimeLib = runtimeRoot.appendingPathComponent("lib", isDirectory: true)
        for entry in (try? fm.contentsOfDirectory(atPath: runtimeLib.path)) ?? [] where entry != "wine" {
            try link(lib.appendingPathComponent(entry), to: runtimeLib.appendingPathComponent(entry).path)
        }
        try link(dir.appendingPathComponent("share"), to: runtimeRoot.appendingPathComponent("share").path)
        try link(dir.appendingPathComponent("lib64"), to: runtimeLib.appendingPathComponent("aarch64").path)
        let bin = dir.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try link(bin.appendingPathComponent("wine64"), to: "../" + loaderPath)
        try link(bin.appendingPathComponent("wineserver"),
                 to: runtimeRoot.appendingPathComponent("bin/wineserver-arm64").path)

        try writeIdentity(bundle: dir.appendingPathComponent(bundlePath, isDirectory: true),
                          name: name, id: id, iconICO: iconICO, fileManager: fm)
        try Data(stamp.utf8).write(to: stampURL, options: .atomic)
        return bin.appendingPathComponent("wine64")
    }

    /// `Info.plist` + icon on the copied bundle, its resource seal removed; the executable is left untouched.
    static func writeIdentity(bundle: URL, name: String, id: String, iconICO: Data?,
                              fileManager fm: FileManager = .default) throws {
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        // `LSUIElement`: every process of the game runs from this bundle — Wine's `explorer.exe /desktop` too — and
        // each would otherwise get its own Dock tile (measured 2026-12-20: two "Batman" tiles). As a UI element a
        // process stays off the Dock until Wine's Mac driver brings it forward for a window of its own, which only
        // the game does (notepad: Foreground, explorer: UIElement).
        let base = GameHostBundle(name: name, id: id, executable: GameAppLoader.loaderName,
                                  idPrefix: GameHostBundle.gameAppIDPrefix).infoPlist()
        guard var plist = try PropertyListSerialization.propertyList(from: Data(base.utf8), format: nil)
            as? [String: Any] else { throw CocoaError(.propertyListReadCorrupt) }
        plist["LSUIElement"] = true
        // The name, as a *localized* one. The Dock labels a tile with the bundle's file name, and this bundle has
        // to stay `wine.app`: the loader and `ntdll.so` look for that name, and Wine re-execs the process that owns
        // the window from it (measured 2026-12-20: a copy named after the game failed to find `ntdll.so`, and with
        // a link to it the window still came from `wine.app`). macOS shows a bundle's localized display name only
        // while its file name matches the unlocalized one — so those say "wine", and `InfoPlist.strings` the
        // game's name. Measured: the Dock tile then reads the game's name.
        plist["CFBundleName"] = unlocalizedName
        plist["CFBundleDisplayName"] = unlocalizedName
        plist["LSHasLocalizedDisplayName"] = true
        plist["CFBundleDevelopmentRegion"] = "en"
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"), options: .atomic)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        let strings = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleName": name, "CFBundleDisplayName": name], format: .xml, options: 0)
        for language in localizations {
            let lproj = resources.appendingPathComponent("\(language).lproj", isDirectory: true)
            try fm.createDirectory(at: lproj, withIntermediateDirectories: true)
            try strings.write(to: lproj.appendingPathComponent("InfoPlist.strings"), options: .atomic)
        }
        if let iconICO, let icns = GameHostBundle.icnsData(fromICO: iconICO) {
            try icns.write(to: resources.appendingPathComponent("AppIcon.icns"), options: .atomic)
        }
        try? fm.removeItem(at: contents.appendingPathComponent("_CodeSignature", isDirectory: true))
        // LaunchServices keeps what it read from a bundle until the bundle's own date changes.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: bundle.path)
    }
}
