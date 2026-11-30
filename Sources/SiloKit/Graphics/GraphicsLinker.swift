import Foundation

/// Wires GPTK / D3DMetal into the wine runtime so wine loads D3DMetal-backed Direct3D directly.
///
/// **GPTK / D3DMetal** (`overlayGPTK`) — Apple's D3DMetal d3d modules are *overlaid into the wine
/// runtime's own `lib/wine` tree*. Wine pairs a PE d3d dll with the unix `.so` it finds in its OWN
/// `lib/wine/x86_64-unix`, so GPTK's D3DMetal-backed `.so` must physically replace wine's `wined3d`
/// one there. Merely putting GPTK's PE dll on `WINEDLLPATH` (or symlinking it into `system32`) loads
/// the dll but keeps wine's OpenGL backend, and `D3D11CreateDevice` fails (`0x80004005`). Verified
/// on-device: the overlay is what makes a native DX11 game create a real D3DMetal device.
public struct GraphicsLinker: Sendable {
    public init() {}
    // Computed (not stored): FileManager isn't Sendable, but the shared instance is fine to use.
    private var fileManager: FileManager { .default }

    public enum LinkError: Error, Sendable, Equatable {
        case sourceMissing(URL)
    }

    // MARK: - GPTK / D3DMetal overlay

    /// The modules GPTK ships in its `lib/wine` tree — and only these: the Direct3D/DXGI translation
    /// (`d3d*`, `dxgi*`) plus the NVIDIA shims that back MetalFX upscaling (`nv*` — `nvapi64`,
    /// `nvngx-on-metalfx`, the latter activated under its plain `nvngx` name by `copyModules`). Used to
    /// select what to overlay, and as a guard so we never clobber an unrelated wine module should a
    /// future GPTK ship more than its d3d tree.
    static func isGPTKModule(_ name: String) -> Bool {
        isOverlayModule(name, prefixes: ["d3d", "dxgi", "nv"])
    }

    /// The shared module filter both backends parameterize: a `.dll`/`.so` whose basename starts with one
    /// of that backend's module prefixes — selects what to overlay AND guards against clobbering an
    /// unrelated wine module.
    static func isOverlayModule(_ name: String, prefixes: [String]) -> Bool {
        let n = name.lowercased()
        guard n.hasSuffix(".dll") || n.hasSuffix(".so") else { return false }
        return prefixes.contains { n.hasPrefix($0) }
    }

    /// Overlay Apple GPTK's D3DMetal modules into the **wine runtime** (not a game prefix) so wine loads
    /// D3DMetal-backed Direct3D directly. For each GPTK graphics module the PE `.dll` is copied into
    /// `<wine>/lib/wine/x86_64-windows` and its unix `.so` (a *relative* symlink to
    /// `../../external/libd3dshared.dylib`) is recreated in `<wine>/lib/wine/x86_64-unix`; GPTK's
    /// `lib/external` (`libd3dshared.dylib` + `D3DMetal.framework`) is copied into `<wine>/lib/external`.
    /// Critically, `D3DMetal.framework` is ALSO symlinked into `x86_64-unix` (see `linkD3DMetalFramework`):
    /// wine loads the d3d `.so` from there, so dyld resolves libd3dshared's `@loader_path`-relative `@rpath`
    /// against that dir — and that's where libd3dshared dlopens `D3DMetal.framework`. The runtime is then
    /// self-contained for D3DMetal: GPTK isn't consulted at launch.
    ///
    /// Idempotent: a no-op once the runtime already carries this GPTK's modules, so it's safe to call
    /// before every launch — it re-applies only after a runtime re-download or a GPTK update.
    ///
    /// - Parameters:
    ///   - wineBinary: the runtime's wine binary (`<wine>/bin/wine64`), used to locate `<wine>/lib`.
    ///   - gptkLibDir: GPTK's PE module dir (`<gptk>/lib/wine/x86_64-windows`).
    public func overlayGPTK(wineBinary: URL, gptkLibDir: URL) throws {
        guard fileManager.fileExists(atPath: gptkLibDir.path) else { throw LinkError.sourceMissing(gptkLibDir) }
        let gptkLib = gptkLibDir.deletingLastPathComponent().deletingLastPathComponent()   // <gptk>/lib
        let gptkUnixDir = gptkLib.appendingPathComponent("wine/x86_64-unix")
        let gptkExternal = gptkLib.appendingPathComponent("external")

        let wineLayout = WineRuntimeLayout(wineBinary: wineBinary)
        let wineWinDir = wineLayout.windowsModulesDir
        let wineUnixDir = wineLayout.unixModulesDir
        let wineExternal = wineLayout.externalDir

        let modules = try fileManager.contentsOfDirectory(at: gptkLibDir, includingPropertiesForKeys: nil)
            .filter { Self.isGPTKModule($0.lastPathComponent) }
        guard !modules.isEmpty else { return }

        // Ensure D3DMetal.framework is reachable from the unix-modules dir. Runs on EVERY call (idempotent)
        // so a runtime overlaid before this fix self-repairs — it MUST precede the witness early-return
        // below, which would otherwise skip a runtime whose modules are in place but whose framework link
        // is missing (the silent-wined3d-fallback regression).
        try linkD3DMetalFramework(unixDir: wineUnixDir, externalDir: wineExternal)

        // A CrossOver-derived runtime loads GPTK from its OWN tree, not from lib/ — overlay that too. Like
        // the framework link above, this MUST precede the witness early-return: a runtime whose lib/ is
        // already up to date would otherwise never get its apple_gptk tree repaired, which is exactly the
        // state that had Silo installing GPTK 4 and running GPTK 3.
        try overlayAppleGPTKTree(layout: wineLayout, modules: modules,
                                 gptkUnixDir: gptkUnixDir, gptkExternal: gptkExternal)

        // Idempotent: if a witness module is already byte-identical, the runtime carries THIS GPTK — skip.
        // The Steam-overlay patch runs first so a runtime overlaid before it existed self-repairs (dxgi.dll is
        // never the witness while d3d11.dll ships, so patching it doesn't defeat the check).
        if witnessMatches(modules, in: wineWinDir) {
            try patchDXGIForSteamOverlay(in: wineWinDir)
            try syncDepthFixRealModule(in: wineWinDir)
            return
        }

        try fileManager.createDirectory(at: wineExternal, withIntermediateDirectories: true)
        // Keep Wine's own copies first (once, on a runtime GPTK hasn't touched yet): the DXMT clone of this
        // runtime puts them back (`restoreWineModules`).
        try preserveWineModules(modules, layout: wineLayout)
        // Each PE dll + its matching unix `.so` — GPTK's D3DMetal bridge (relative symlinks preserved).
        try copyModules(modules, unixSource: gptkUnixDir, toWin: wineWinDir, toUnix: wineUnixDir)
        // libd3dshared.dylib + D3DMetal.framework (the Metal backend the `.so` symlinks resolve against).
        for item in (try? fileManager.contentsOfDirectory(at: gptkExternal, includingPropertiesForKeys: nil)) ?? [] {
            try replace(item, in: wineExternal)
        }
        // Now that D3DMetal.framework is in lib/external, link it into the unix-modules dir (the pre-witness
        // call above was a no-op on a fresh runtime where the framework didn't exist yet).
        try linkD3DMetalFramework(unixDir: wineUnixDir, externalDir: wineExternal)
        try patchDXGIForSteamOverlay(in: wineWinDir)
        try syncDepthFixRealModule(in: wineWinDir)
    }

    /// Apply `SteamOverlayDXGIPatch` to the overlaid `dxgi.dll` in `winDir`, so the Steam overlay — and Steam
    /// Input, which needs it — can hook GPTK 4's DXGI. Only ever the runtime's copy, never GPTK's own file; a
    /// no-op for any dxgi.dll the patch doesn't target, or one already patched.
    func patchDXGIForSteamOverlay(in winDir: URL) throws {
        let dxgi = winDir.appendingPathComponent("dxgi.dll")
        guard let data = fileManager.contents(atPath: dxgi.path),
              let patched = SteamOverlayDXGIPatch.apply(to: data) else { return }
        try patched.write(to: dxgi, options: .atomic)
    }

    /// Overlay the same GPTK modules into a CrossOver-derived runtime's `lib64/apple_gptk` tree.
    ///
    /// CrossOver's wine loads D3DMetal from THERE, not from `lib/` — its own launcher points
    /// `CX_APPLEGPTK_LIBD3DSHARED_PATH` at `lib64/apple_gptk/external/libd3dshared.dylib`, and the modules
    /// beside it are the ones that end up running. Overlaying only `lib/` therefore installed the chosen
    /// GPTK while the runtime kept executing the one CrossOver shipped: measured on-device, GPTK 4.0 beta 2
    /// selected in Settings and Tekken 8's HUD reporting "Game Porting Toolkit 3.0", with the NVIDIA bridge
    /// and the Metal 3/4 selector both belonging to the older build.
    ///
    /// Same `copyModules` as `lib/`, so the `nvngx-on-metalfx` → `nvngx` rename, the recreated relative
    /// `.so` symlinks and the witness-copied-last ordering all carry over. The symlinks' relative target
    /// (`../../external/libd3dshared.dylib`) sits at the same depth in both trees, so it resolves
    /// identically.
    ///
    /// A no-op on a runtime without `lib64/apple_gptk` — one built by `build-wine.sh` has a single tree.
    private func overlayAppleGPTKTree(
        layout: WineRuntimeLayout, modules: [URL], gptkUnixDir: URL, gptkExternal: URL
    ) throws {
        let root = layout.root.appendingPathComponent("lib64/apple_gptk", isDirectory: true)
        guard fileManager.fileExists(atPath: root.path) else { return }   // not CrossOver-derived

        let winDir = root.appendingPathComponent("wine/x86_64-windows", isDirectory: true)
        let unixDir = root.appendingPathComponent("wine/x86_64-unix", isDirectory: true)
        let external = root.appendingPathComponent("external", isDirectory: true)
        // Its own witness: this tree can be stale while lib/ is current, and vice versa.
        if witnessMatches(modules, in: winDir) {
            try patchDXGIForSteamOverlay(in: winDir)
            try syncDepthFixRealModule(in: winDir)
            return
        }

        for dir in [winDir, unixDir, external] {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try copyModules(modules, unixSource: gptkUnixDir, toWin: winDir, toUnix: unixDir)
        for item in (try? fileManager.contentsOfDirectory(at: gptkExternal, includingPropertiesForKeys: nil)) ?? [] {
            try replace(item, in: external)
        }
        try linkD3DMetalFramework(unixDir: unixDir, externalDir: external)
        try patchDXGIForSteamOverlay(in: winDir)
        try syncDepthFixRealModule(in: winDir)
    }

    // MARK: - Depth fix (Correzione profondità)

    /// The name the runtime's `d3d11.dll` — D3DMetal's, or DXMT's in the DXMT runtime — is ALSO kept under, beside
    /// itself, for Silo's depth-fix proxy: the proxy is the game's `d3d11.dll`, and Wine won't load a second module
    /// of that base name, so it reaches the real one through this copy (measured 2026-10-12 on D3DMetal: it works
    /// without a matching `.so`). The "d3dm" is from when only D3DMetal had it.
    public static let depthFixRealModuleName = "d3dm_d3d11.dll"
    /// The string the proxy carries (`Proxy/d3d11-depth-fix/proxy.c`) — how Silo tells its own file apart.
    static let depthFixMarker = Data("Silo depth-fix d3d11 proxy".utf8)
    /// Where a foreign native `d3d11.dll` found in `system32` is kept while the proxy stands in for it.
    static let depthFixBackupName = "d3d11.dll.silo-depth-fix-backup"

    /// The proxy shipped in Silo's resources (built by `Scripts/build-depth-proxy.sh`).
    public static var bundledDepthFixProxy: URL? {
        Bundle.module.url(forResource: "silo-depth-fix-d3d11", withExtension: "dll")
    }

    static func isDepthFixProxy(_ data: Data) -> Bool { data.range(of: depthFixMarker) != nil }

    /// Put a copy of `proxy` at `<dir>/d3d11.dll` (`AppPaths.depthFixDir`) unless the same bytes are already
    /// there — for NotProton, which runs Silo's Wine and takes the proxy from that fixed place. Replaced
    /// atomically, so a game starting at that moment never reads half a file.
    public func stageDepthFixProxy(into dir: URL, proxy: URL?) throws {
        guard let proxy, fileManager.fileExists(atPath: proxy.path) else {
            throw LinkError.sourceMissing(proxy ?? dir)
        }
        let dst = dir.appendingPathComponent("d3d11.dll")
        if fileManager.contentsEqual(atPath: proxy.path, andPath: dst.path) { return }
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let staged = dir.appendingPathComponent(".d3d11.dll.\(UUID().uuidString)")
        try fileManager.copyItem(at: proxy, to: staged)
        guard rename(staged.path, dst.path) == 0 else {
            try? fileManager.removeItem(at: staged)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Keep `d3dm_d3d11.dll` and `d3dm_d3d12.dll` byte-identical to the `d3d11.dll` / `d3d12.dll` beside them — run
    /// with every GPTK overlay, so a re-imported or updated GPTK never leaves a stale copy. The second one is for the
    /// Uncharted fix's proxy (`UnchartedFix`), which stands in for the game's `d3d12.dll` the same way. A no-op for a
    /// module that isn't there.
    func syncDepthFixRealModule(in winDir: URL) throws {
        for (module, copyName) in [("d3d11.dll", Self.depthFixRealModuleName),
                                   ("d3d12.dll", UnchartedFix.realModuleName)] {
            let original = winDir.appendingPathComponent(module)
            let copy = winDir.appendingPathComponent(copyName)
            guard fileManager.fileExists(atPath: original.path),
                  !fileManager.contentsEqual(atPath: original.path, andPath: copy.path) else { continue }
            if fileManager.fileExists(atPath: copy.path) { try fileManager.removeItem(at: copy) }
            try fileManager.copyItem(at: original, to: copy)
        }
    }

    /// Make the bottle's `system32\d3d11.dll` match this launch: the proxy when `enabled`, otherwise back to
    /// what it was. Run before EVERY launch (GPTK or DXMT), so the file always reflects the game being started
    /// — in a shared bottle another game's `d3d11=b` loads the builtin regardless (measured 2026-10-13), and a
    /// game already running keeps the module it mapped. `wineboot -u` leaves a native file alone (measured).
    ///
    /// Installing never loses anything: Wine's own builtin copy or placeholder is simply replaced (it is
    /// rebuilt as a placeholder on removal), a FOREIGN native `d3d11.dll` is moved aside and put back.
    /// Removal touches the file only if it is Silo's proxy.
    public func syncDepthFixProxy(prefix: URL, enabled: Bool, proxy: URL?) throws {
        let system32 = prefix.appendingPathComponent("drive_c/windows/system32")
        let dst = system32.appendingPathComponent("d3d11.dll")
        let backup = system32.appendingPathComponent(Self.depthFixBackupName)
        let existing = fileManager.contents(atPath: dst.path)
        let isOurs = existing.map(Self.isDepthFixProxy) ?? false

        if enabled {
            guard let proxy, fileManager.fileExists(atPath: proxy.path) else { throw LinkError.sourceMissing(proxy ?? dst) }
            if isOurs, fileManager.contentsEqual(atPath: proxy.path, andPath: dst.path) { return }
            try fileManager.createDirectory(at: system32, withIntermediateDirectories: true)
            if let existing, !isOurs {
                let wineOwn = WinePlaceholderDLL.isBuiltin(existing) || WinePlaceholderDLL.isPlaceholder(existing)
                if !wineOwn, !fileManager.fileExists(atPath: backup.path) {
                    try fileManager.moveItem(at: dst, to: backup)
                }
            }
            if fileManager.fileExists(atPath: dst.path) { try fileManager.removeItem(at: dst) }
            try fileManager.copyItem(at: proxy, to: dst)
        } else {
            guard isOurs else { return }
            try fileManager.removeItem(at: dst)
            if fileManager.fileExists(atPath: backup.path) {
                try fileManager.moveItem(at: backup, to: dst)
            } else {
                try WinePlaceholderDLL.bytes.write(to: dst)
            }
        }
    }

    // MARK: - Wine's own modules under the GPTK overlay

    /// Where `overlayGPTK` keeps Wine's own copy of every module it replaces in `lib/wine/x86_64-windows`,
    /// plus `touched.txt` naming every module it writes (incl. ones Wine doesn't ship: nvapi64, nvngx…).
    static let wineOriginalsDirName = "silo-wine-originals"

    private func wineOriginalsDir(_ layout: WineRuntimeLayout) -> URL {
        layout.windowsModulesDir.deletingLastPathComponent()
            .appendingPathComponent(Self.wineOriginalsDirName, isDirectory: true)
    }

    /// Every name `copyModules` writes for `modules` (the nvngx shim also lands under its plain name).
    private func overlaidNames(_ modules: [URL]) -> [String] {
        modules.flatMap { m in [m.lastPathComponent] + [Self.plainNVNGXName(for: m.lastPathComponent)].compactMap { $0 } }
    }

    /// Whether `unixDir/<stem>.so` is GPTK's bridge — a symlink into `libd3dshared.dylib`. Wine's own
    /// d3d10/d3d11/d3d12/dxgi are PE-only and have no `.so` at all, so this marks a module GPTK replaced.
    private func isGPTKBridge(_ moduleName: String, unixDir: URL) -> Bool {
        let so = unixDir.appendingPathComponent((moduleName as NSString).deletingPathExtension + ".so")
        guard let target = try? fileManager.destinationOfSymbolicLink(atPath: so.path) else { return false }
        return target.hasSuffix("libd3dshared.dylib")
    }

    /// Save Wine's own copies of the modules GPTK is about to replace — once, and only on a runtime GPTK has
    /// never touched (no module there is a GPTK bridge yet): on one overlaid before this existed, what sits
    /// there is D3DMetal, and keeping THAT as "Wine's" would be wrong. Such a runtime gets no originals; it
    /// regains them when reinstalled.
    func preserveWineModules(_ modules: [URL], layout: WineRuntimeLayout) throws {
        let dir = wineOriginalsDir(layout)
        let names = overlaidNames(modules)
        guard !fileManager.fileExists(atPath: dir.path) else {
            try preserveNewWineModules(names, in: dir, layout: layout)
            return
        }
        guard !names.contains(where: { isGPTKBridge($0, unixDir: layout.unixModulesDir) }) else { return }
        let staging = dir.deletingLastPathComponent().appendingPathComponent(".\(Self.wineOriginalsDirName).tmp")
        try? fileManager.removeItem(at: staging)
        let win = staging.appendingPathComponent("x86_64-windows", isDirectory: true)
        try fileManager.createDirectory(at: win, withIntermediateDirectories: true)
        for name in names {
            let own = layout.windowsModulesDir.appendingPathComponent(name)
            if fileManager.fileExists(atPath: own.path) { try fileManager.copyItem(at: own, to: win.appendingPathComponent(name)) }
        }
        try Data(names.joined(separator: "\n").utf8).write(to: staging.appendingPathComponent("touched.txt"))
        try fileManager.moveItem(at: staging, to: dir)   // published complete, or not at all
    }

    /// The originals are kept on the FIRST overlay, so a newer GPTK can bring a module that list has never
    /// seen — GPTK 4.0 beta 3 adds `d3d12core.dll`, which Wine also ships (found 2026-10-14). Unrecorded, the
    /// overlay would replace Wine's copy unsaved and `restoreWineModules` would leave D3DMetal's in the DXMT
    /// clone: the "DXMT game probing D3D12 finds D3DMetal" crash. So, before the overlay writes them: save
    /// Wine's own copy of each new name (only if what sits there is still Wine's — not a GPTK bridge) and add
    /// the name to `touched.txt`. A new name with no Wine copy is recorded anyway, so the clone drops it.
    private func preserveNewWineModules(_ names: [String], in dir: URL, layout: WineRuntimeLayout) throws {
        let listURL = dir.appendingPathComponent("touched.txt")
        guard let list = try? String(contentsOf: listURL, encoding: .utf8) else { return }   // not ours: leave it
        let known = list.split(separator: "\n").map(String.init)
        let knownLower = Set(known.map { $0.lowercased() })
        let new = names.filter { !knownLower.contains($0.lowercased()) }
        guard !new.isEmpty else { return }
        let win = dir.appendingPathComponent("x86_64-windows", isDirectory: true)
        try fileManager.createDirectory(at: win, withIntermediateDirectories: true)
        for name in new where !isGPTKBridge(name, unixDir: layout.unixModulesDir) {
            let own = layout.windowsModulesDir.appendingPathComponent(name)
            let saved = win.appendingPathComponent(name)
            if fileManager.fileExists(atPath: own.path), !fileManager.fileExists(atPath: saved.path) {
                try fileManager.copyItem(at: own, to: saved)
            }
        }
        // The list last, atomically: a copy is never left unlisted by a failure halfway.
        try Data((known + new).joined(separator: "\n").utf8).write(to: listURL, options: .atomic)
    }

    /// Put Wine's own modules back into a variant runtime (the DXMT clone) wherever GPTK's overlay of the base
    /// replaced them, reading the originals the BASE kept (`preserveWineModules`). Modules Wine doesn't ship
    /// are removed, and every GPTK `.so` bridge goes. Names in `except` (the ones the variant's own
    /// backend ships, e.g. DXMT's d3d11/dxgi) are left to that backend's overlay.
    ///
    /// Why: the clone copies the base as it is, so a clone made AFTER the base got GPTK carried D3DMetal's
    /// `d3d12.dll`/`d3d10.dll` beside DXMT's dxgi — and a DXMT game probing D3D12 (Unreal does, even under
    /// `-d3d11`) loaded D3DMetal there and crashed calling address 0 (Fatal Fury, DMC5 on DXMT — measured
    /// 2026-10-01; with Wine's own d3d12 back it starts). A clone made BEFORE the overlay happened to work.
    /// Idempotent; a no-op when the base has no originals (overlaid before they were kept).
    public func restoreWineModules(into variantWine: URL, originalsFrom baseWine: URL, except: Set<String> = []) throws {
        let dir = wineOriginalsDir(WineRuntimeLayout(wineBinary: baseWine))
        guard let list = try? String(contentsOf: dir.appendingPathComponent("touched.txt"), encoding: .utf8) else { return }
        let layout = WineRuntimeLayout(wineBinary: variantWine)
        let skip = Set(except.map { $0.lowercased() })
        for name in list.split(separator: "\n").map(String.init) {
            // GPTK's `.so` bridge goes for every touched name, the variant backend's too (DXMT's PEs have none).
            if isGPTKBridge(name, unixDir: layout.unixModulesDir) {
                try fileManager.removeItem(at: layout.unixModulesDir.appendingPathComponent(
                    (name as NSString).deletingPathExtension + ".so"))
            }
            guard !skip.contains(name.lowercased()) else { continue }
            let dst = layout.windowsModulesDir.appendingPathComponent(name)
            let own = dir.appendingPathComponent("x86_64-windows").appendingPathComponent(name)
            if fileManager.fileExists(atPath: own.path) {
                if !fileManager.contentsEqual(atPath: own.path, andPath: dst.path) {
                    if fileManager.fileExists(atPath: dst.path) { try fileManager.removeItem(at: dst) }
                    try fileManager.copyItem(at: own, to: dst)
                }
            } else if fileManager.fileExists(atPath: dst.path) {
                try fileManager.removeItem(at: dst)   // GPTK-only (nvapi64, nvngx…): not Wine's
            }
        }
    }

    // MARK: - DXMT overlay

    /// The modules DXMT ships in its `lib/wine` tree: its Direct3D 10/11 translation (`d3d11`, `d3d10core`,
    /// `dxgi`), the `winemetal` Metal bridge (PE `winemetal.dll` + unix `winemetal.so`) and, in a release
    /// built with DXMT's NVIDIA extensions, `nvapi64` + `nvngx` (DLSS → MetalFX temporal scaler; 64-bit
    /// only). DXMT is D3D10/11 only — it ships no `d3d12` and no `d3d9`. Used to select what to overlay, to
    /// keep `restoreWineModules` off these names in the clone, and as a guard so we never clobber an
    /// unrelated wine module.
    static func isDXMTModule(_ name: String) -> Bool {
        isOverlayModule(name, prefixes: ["d3d", "dxgi", "winemetal", "nvapi64", "nvngx"])
    }

    /// Overlay 3Shain's DXMT modules into the **wine runtime** (not a game prefix) so wine loads DXMT's
    /// Metal-backed Direct3D directly, exactly as `overlayGPTK` does for D3DMetal. For each DXMT PE module
    /// the `.dll` is copied into `<wine>/lib/wine/<arch>-windows`; the only matching unix `.so` is DXMT's
    /// `winemetal.so` (its Metal bridge), recreated in `<wine>/lib/wine/x86_64-unix` (the `d3d*`/`dxgi`
    /// PEs are pure forwarders to `winemetal` and have no `.so`). Unlike GPTK, DXMT ships nothing in
    /// `lib/external` — `winemetal.so` links the system `Metal.framework` — so there is no framework
    /// symlink to maintain. The translated modules are forced to builtin at launch
    /// (`GraphicsBackend.dxmt.dllOverrides`, incl. `winemetal=b`) so wine loads these overlaid versions.
    ///
    /// **Both ABIs, auto-selected.** DXMT ships its d3d translation for BOTH `x86_64-windows` and
    /// `i386-windows` (when the release includes 32-bit libs). We overlay every `<arch>-windows` sibling the
    /// release carries; wine then loads DXMT's d3d11 from the tree matching the game's PE machine type — a
    /// 64-bit game from `x86_64-windows`, a 32-bit game from `i386-windows` — with no arch detection on
    /// Silo's side. The unix `.so` is host-arch only (new-WoW64): the single `x86_64-unix/winemetal.so`
    /// serves both PE arches, so the i386 tree needs no `.so` of its own. A 64-bit-only release (no i386
    /// sibling) overlays exactly as before.
    ///
    /// Idempotent: a no-op once the runtime already carries this DXMT's modules, so it's safe to call
    /// before every launch — it re-applies only after a runtime re-download or a DXMT update.
    ///
    /// - Parameters:
    ///   - wineBinary: the runtime's wine binary (`<wine>/bin/wine64`), used to locate `<wine>/lib`.
    ///   - dxmtLibDir: DXMT's x86_64 PE module dir (`<dxmt>/lib/wine/x86_64-windows`); its `<arch>-windows`
    ///     / `<arch>-unix` siblings are the source for the other ABIs.
    public func overlayDXMT(wineBinary: URL, dxmtLibDir: URL) throws {
        guard fileManager.fileExists(atPath: dxmtLibDir.path) else { throw LinkError.sourceMissing(dxmtLibDir) }
        let sourceRoot = dxmtLibDir.deletingLastPathComponent()   // holds <arch>-windows + <arch>-unix
        let wineLayout = WineRuntimeLayout(wineBinary: wineBinary)

        for arch in WineArch.allCases {
            let srcWin = sourceRoot.appendingPathComponent("\(arch.rawValue)-windows")
            guard fileManager.fileExists(atPath: srcWin.path),
                  let modules = try? fileManager.contentsOfDirectory(at: srcWin, includingPropertiesForKeys: nil)
                    .filter({ Self.isDXMTModule($0.lastPathComponent) }),
                  !modules.isEmpty
            else { continue }   // this ABI isn't in the release — skip it

            let wineWinDir = wineLayout.windowsModulesDir(arch)
            // Idempotent: if a witness module is already byte-identical, the runtime carries THIS DXMT — skip.
            // Every module must also be there: a release adding a module (the NVIDIA ones) with an unchanged
            // d3d11.dll would otherwise never be copied in.
            if witnessMatches(modules, in: wineWinDir),
               modules.allSatisfy({ fileManager.fileExists(
                   atPath: wineWinDir.appendingPathComponent($0.lastPathComponent).path) }) {
                try syncDepthFixRealModule(in: wineWinDir)
                continue
            }

            let srcUnix = sourceRoot.appendingPathComponent("\(arch.rawValue)-unix")
            let wineUnixDir = wineLayout.unixModulesDir(arch)
            try fileManager.createDirectory(at: wineWinDir, withIntermediateDirectories: true)
            // Only stand up the unix-modules dir when this ABI actually ships a `.so`. Under new-WoW64 only
            // x86_64 does — the i386 PE winemetal.dll thunks into the shared x86_64-unix/winemetal.so — so
            // the 32-bit pass overlays PEs only and never fabricates an empty `i386-unix`.
            if fileManager.fileExists(atPath: srcUnix.path) {
                try fileManager.createDirectory(at: wineUnixDir, withIntermediateDirectories: true)
            }
            try copyModules(modules, unixSource: srcUnix, toWin: wineWinDir, toUnix: wineUnixDir)
            // The depth fix's proxy reaches DXMT's d3d11 through this copy. The DXMT runtime is a clone of the
            // GPTK-overlaid one, so until this runs the copy there is D3DMetal's.
            try syncDepthFixRealModule(in: wineWinDir)
        }
    }

    /// Place DXMT's `winemetal.dll` into the game **prefix** so wine can actually load it. Load-bearing +
    /// non-obvious: `winemetal` is a 3rd-party builtin, so wineboot creates NO fakedll placeholder for it in
    /// the prefix (unlike `d3d11`/`dxgi`, which are standard wine names and DO get one). Wine's import loader
    /// won't consult the `lib/wine` builtin for a DLL it can't first resolve to a file on the Windows search
    /// path — so `dxgi`'s import of `winemetal.dll` fails with `c0000135` (STATUS_DLL_NOT_FOUND) and DXMT
    /// silently falls back to wined3d (→ "no supported feature levels" → the game's graphics-init fails).
    /// Dropping the winemetal PE into `system32` (x86_64) / `syswow64` (i386) makes the search resolve; the
    /// `winemetal=b` override then loads the real builtin + its `winemetal.so` unixlib. Placed for every ABI
    /// the release ships, so wine picks the one matching each game's PE machine type — 32-bit and 64-bit
    /// games both get DXMT with no per-game selection. Idempotent.
    ///
    /// A release built with DXMT's NVIDIA extensions also gets `system32\nvngx.dll` and `system32\nvapi64.dll`
    /// seeded, for the DLSS path (`LaunchOrchestrator.makePlan`). Same trap as winemetal — a bottle booted by
    /// the base runtime has no file for either name — plus NGX opens `system32\nvngx.dll` itself before
    /// loading it. Only when the name is ABSENT: with `nvngx=b` Wine loads the runtime's builtin whatever sits
    /// there (measured 2026-10-21 on God of War with GPTK's shim AND with DXMT's own file in system32 — DLSS
    /// worked both times), so an existing file — GPTK's, in the shared Steam bottle — is left alone and the two
    /// backends never rewrite each other's. `nvngx` gets DXMT's real file, `nvapi64` a Wine placeholder, as
    /// `installGPTKPrefixLoaders` does for GPTK. 64-bit only, like the extensions.
    ///
    /// - Parameters:
    ///   - prefix: the game's Wine prefix (`<bottle>` — its `drive_c/windows/{system32,syswow64}` are seeded).
    ///   - dxmtLibDir: DXMT's x86_64 PE module dir; its `<arch>-windows` siblings are the source per ABI.
    public func installDXMTPrefixLoaders(prefix: URL, dxmtLibDir: URL) throws {
        let sourceRoot = dxmtLibDir.deletingLastPathComponent()
        let windows = prefix.appendingPathComponent("drive_c/windows")
        // 64-bit DLLs live in system32, 32-bit in syswow64 (wine's WoW64 layout).
        let dest: [WineArch: URL] = [
            .x86_64: windows.appendingPathComponent("system32"),
            .i386: windows.appendingPathComponent("syswow64"),
        ]
        for arch in WineArch.allCases {
            let src = sourceRoot.appendingPathComponent("\(arch.rawValue)-windows/winemetal.dll")
            guard let destDir = dest[arch], fileManager.fileExists(atPath: src.path) else { continue }
            let dst = destDir.appendingPathComponent("winemetal.dll")
            if fileManager.contentsEqual(atPath: src.path, andPath: dst.path) { continue }   // already placed
            try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: dst.path) { try fileManager.removeItem(at: dst) }
            try fileManager.copyItem(at: src, to: dst)
        }

        let system32 = windows.appendingPathComponent("system32")
        let x64 = sourceRoot.appendingPathComponent("\(WineArch.x86_64.rawValue)-windows")
        let nvngx = x64.appendingPathComponent("nvngx.dll")
        let nvngxDst = system32.appendingPathComponent("nvngx.dll")
        if fileManager.fileExists(atPath: nvngx.path), !fileManager.fileExists(atPath: nvngxDst.path) {
            try fileManager.createDirectory(at: system32, withIntermediateDirectories: true)
            try fileManager.copyItem(at: nvngx, to: nvngxDst)
        }
        let nvapiDst = system32.appendingPathComponent("nvapi64.dll")
        if fileManager.fileExists(atPath: x64.appendingPathComponent("nvapi64.dll").path),
           !fileManager.fileExists(atPath: nvapiDst.path) {
            try fileManager.createDirectory(at: system32, withIntermediateDirectories: true)
            try WinePlaceholderDLL.bytes.write(to: nvapiDst)
        }
    }

    /// Seed GPTK's NVIDIA shims into the game **prefix** so wine can resolve them by name — the same trap
    /// `installDXMTPrefixLoaders` documents for `winemetal`, for the same reason.
    ///
    /// `wineboot` creates a `system32` fakedll placeholder only for names wine itself knows. A bottle is
    /// booted against the BASE runtime, which ships neither `nvapi64` nor `nvngx` — they arrive later, when
    /// `overlayGPTK` runs at first launch — so on such a runtime neither name resolves on the Windows search
    /// path and the `=b` override never gets the chance to load the builtin.
    ///
    /// A CrossOver-derived runtime carries both from the moment it's imported, so `wineboot` DOES create the
    /// stubs there. This is insurance for the runtime that isn't CrossOver's — one built by `build-wine.sh`,
    /// or a future one that stops shipping them.
    ///
    /// The two shims need OPPOSITE treatment — both measured 2026-10-05 on RESIDENT EVIL requiem (Streamline):
    ///
    /// - **`nvapi64` gets a Wine placeholder** (`WinePlaceholderDLL`), exactly what `wineboot` would have made.
    ///   With GPTK's real `nvapi64.dll` in `system32` (what this used to copy, over wineboot's own stub),
    ///   Streamline loads nvapi64, gets a failed `NvAPI_Initialize`, unloads it and the game offers FSR only;
    ///   with the placeholder, nvapi64 loads from the runtime's GPTK tree, stays loaded and Streamline reports
    ///   "NVIDIA driver 561.9" — as in CrossOver, whose bottles carry the same placeholder. A real builtin copy
    ///   left by an earlier Silo is replaced; a native DLL someone put there is left alone.
    /// - **`nvngx` gets the real `-on-metalfx` shim**, under the plain name `copyModules` gives it in the
    ///   runtime tree. NGX reads `system32\nvngx.dll` itself and rejects a placeholder ("failed to load
    ///   NGXCore: -2146885623", 0x80092009) on the from-source runtime. CrossOver's Wine never sees the
    ///   placeholder there — its cxcompatdb redirects that path to D3DMetal's file (`redirect_nvngx_to_d3dmetal`)
    ///   — which is why a placeholder for both looked right on the imported runtime only. A placeholder an
    ///   earlier build left is replaced too.
    ///
    /// GPTK is 64-bit only (Apple ships no i386 D3DMetal), so `system32` alone — no `syswow64` twin, unlike
    /// the dual-ABI DXMT seed. Idempotent, and a no-op for a module this GPTK doesn't ship.
    ///
    /// - Parameters:
    ///   - prefix: the game's Wine prefix (its `drive_c/windows/system32` is seeded).
    ///   - gptkLibDir: GPTK's PE module dir (`<gptk>/lib/wine/x86_64-windows`).
    public func installGPTKPrefixLoaders(prefix: URL, gptkLibDir: URL) throws {
        let system32 = prefix.appendingPathComponent("drive_c/windows/system32")

        // nvapi64: a placeholder, replacing only a builtin copy (ours) — never a native DLL.
        if fileManager.fileExists(atPath: gptkLibDir.appendingPathComponent("nvapi64.dll").path) {
            let dst = system32.appendingPathComponent("nvapi64.dll")
            let existing = fileManager.contents(atPath: dst.path)
            if existing.map(WinePlaceholderDLL.isBuiltin) ?? true {
                try fileManager.createDirectory(at: system32, withIntermediateDirectories: true)
                if existing != nil { try fileManager.removeItem(at: dst) }
                try WinePlaceholderDLL.bytes.write(to: dst)
            }
        }

        // nvngx: the real shim, under the name wine looks up.
        let shim = gptkLibDir.appendingPathComponent("nvngx-on-metalfx.dll")
        if fileManager.fileExists(atPath: shim.path) {
            let dst = system32.appendingPathComponent("nvngx.dll")
            if !fileManager.contentsEqual(atPath: shim.path, andPath: dst.path) {
                try fileManager.createDirectory(at: system32, withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: dst.path) { try fileManager.removeItem(at: dst) }
                try fileManager.copyItem(at: shim, to: dst)
            }
        }
    }

    // MARK: - Helpers

    /// The idempotency check shared by both overlays: if a representative module (preferring `d3d11.dll`)
    /// is already byte-identical inside the runtime's windows-modules dir, the runtime carries THIS
    /// backend build and the overlay can be skipped. One witness suffices — a backend's modules ship and
    /// update as a set.
    /// `d3d11.dll` alone isn't always enough: a CrossOver-derived runtime can already have its OWN native
    /// d3d11.dll (bundled by CrossOver itself, not by any prior Silo overlay) that happens to be
    /// byte-identical to the imported GPTK's own d3d11.dll — the whole overlay then looks "already done"
    /// and gets skipped, even though the nvngx rename specifically (see `copyModules`) was never performed
    /// on THIS runtime. When the module set includes an nvngx-on-metalfx shim, also require its plain-name
    /// companion to already exist — that companion only ever gets created by Silo's own overlay, so its
    /// absence means the overlay genuinely hasn't run here, regardless of what d3d11.dll alone suggests.
    func witnessMatches(_ modules: [URL], in winDir: URL) -> Bool {
        guard let witness = modules.first(where: { $0.lastPathComponent == "d3d11.dll" }) ?? modules.first
        else { return false }
        guard fileManager.contentsEqual(
            atPath: witness.path,
            andPath: winDir.appendingPathComponent(witness.lastPathComponent).path)
        else { return false }
        if let nvngx = modules.first(where: { Self.plainNVNGXName(for: $0.lastPathComponent) != nil }),
           let plainName = Self.plainNVNGXName(for: nvngx.lastPathComponent) {
            return fileManager.fileExists(atPath: winDir.appendingPathComponent(plainName).path)
        }
        return true
    }

    /// The per-module copy loop shared by both overlays: each PE `.dll` into the runtime's
    /// windows-modules dir and — when the backend ships one — the matching unix `.so` (symlinks
    /// recreated via `replace`, never dereferenced) into the unix-modules dir.
    private func copyModules(_ modules: [URL], unixSource: URL, toWin winDir: URL, toUnix unixDir: URL) throws {
        // Copy the idempotency witness (`witnessMatches` prefers `d3d11.dll`) LAST: a mid-copy failure then
        // leaves the witness stale, so the next pre-launch overlay re-copies the whole set — instead of a
        // freshly-copied witness wrongly classifying a partially-updated tree as "already installed".
        for dll in witnessLast(modules) {
            try replace(dll, in: winDir)
            let so = unixSource.appendingPathComponent(
                (dll.lastPathComponent as NSString).deletingPathExtension + ".so")
            if isSymlink(so) || fileManager.fileExists(atPath: so.path) { try replace(so, in: unixDir) }

            // GPTK ships its NVIDIA/DLSS shim inert, under "*-on-metalfx" names — its own README says the
            // DLSS→MetalFX bridge only activates once these are ALSO present under their plain names
            // (nvngx-on-metalfx.dll → nvngx.dll, same for the .so). Without this, the file sits in the
            // tree unused, nothing ever answers as an NVIDIA adapter, and the game/GPTK reports its
            // fallback (AMD) vendor identity instead — the "MetalFX upscaling" toggle then has nothing to
            // hook into even though D3DM_ENABLE_METALFX=1 is set at launch.
            if let plainName = Self.plainNVNGXName(for: dll.lastPathComponent) {
                try replace(dll, in: winDir, destinationName: plainName)
                let plainSOName = (plainName as NSString).deletingPathExtension + ".so"
                if isSymlink(so) || fileManager.fileExists(atPath: so.path) {
                    try replace(so, in: unixDir, destinationName: plainSOName)
                }
            }
        }
    }

    /// "nvngx-on-metalfx.dll" → "nvngx.dll" (case-insensitive); nil for anything else, incl. "nvapi64.dll"
    /// (already shipped under its real name — only the NVNGX half of the shim needs this un-suffixing).
    static func plainNVNGXName(for fileName: String) -> String? {
        let ext = (fileName as NSString).pathExtension
        let stem = (fileName as NSString).deletingPathExtension
        guard stem.lowercased() == "nvngx-on-metalfx" else { return nil }
        return "nvngx.\(ext)"
    }

    /// `modules` reordered so the idempotency witness (`d3d11.dll` — both backends ship it) is copied last.
    private func witnessLast(_ modules: [URL]) -> [URL] {
        guard let idx = modules.firstIndex(where: { $0.lastPathComponent == "d3d11.dll" }) else { return modules }
        var ordered = modules
        ordered.append(ordered.remove(at: idx))
        return ordered
    }

    /// The relative symlink target from `<wine>/lib/wine/x86_64-unix` to the overlaid framework.
    static let d3dMetalUnixLinkTarget = "../../external/D3DMetal.framework"

    /// Make `D3DMetal.framework` reachable from the unix-modules dir. wine loads GPTK's d3d `.so` via a
    /// symlink in `x86_64-unix`, so dyld resolves libd3dshared's `@loader_path` (its only `@rpath`) to THAT
    /// dir; libd3dshared then dlopens `@rpath/D3DMetal.framework/D3DMetal`, which must therefore resolve
    /// from `x86_64-unix`. Without this link the dlopen fails (`"Failed to dlopen D3DMetal"`) and wine
    /// silently falls back to wined3d — GPTK never engages. Idempotent; a no-op until the framework exists
    /// in `lib/external` (so the first, pre-copy call on a fresh runtime does nothing) and once correctly
    /// linked.
    private func linkD3DMetalFramework(unixDir: URL, externalDir: URL) throws {
        guard fileManager.fileExists(atPath: externalDir.appendingPathComponent("D3DMetal.framework").path)
        else { return }
        let link = unixDir.appendingPathComponent("D3DMetal.framework")
        if (try? fileManager.destinationOfSymbolicLink(atPath: link.path)) == Self.d3dMetalUnixLinkTarget {
            return   // already correctly linked
        }
        if isSymlink(link) || fileManager.fileExists(atPath: link.path) { try fileManager.removeItem(at: link) }
        try fileManager.createDirectory(at: unixDir, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(atPath: link.path, withDestinationPath: Self.d3dMetalUnixLinkTarget)
    }

    /// Place `src` into `dir` under its own name, replacing any existing entry. A symlink is **recreated**
    /// with the same (relative) target — not dereferenced — so GPTK's `.so` links keep resolving against
    /// the wine tree rather than collapsing into a standalone dylib whose `@rpath` framework lookup breaks.
    /// Regular files and directories (e.g. `D3DMetal.framework`) are copied recursively.
    private func replace(_ src: URL, in dir: URL) throws {
        try replace(src, in: dir, destinationName: src.lastPathComponent)
    }

    private func replace(_ src: URL, in dir: URL, destinationName: String) throws {
        let dest = dir.appendingPathComponent(destinationName)
        if fileManager.fileExists(atPath: dest.path) || isSymlink(dest) { try fileManager.removeItem(at: dest) }
        if isSymlink(src) {
            let target = try fileManager.destinationOfSymbolicLink(atPath: src.path)
            try fileManager.createSymbolicLink(atPath: dest.path, withDestinationPath: target)
        } else {
            try fileManager.copyItem(at: src, to: dest)
        }
    }

    private func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }
}
