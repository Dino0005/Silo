import Foundation

/// Whether a game ships NVIDIA DLSS — its `nvngx_dlss.dll`, the DLSS model the game hands to the driver's
/// `nvngx`. Under DXMT, Silo's MetalFX option means DLSS on MetalFX's temporal scaler for such a game and the
/// spatial MetalFX upscale of the swapchain for any other (the user's decision, 2026-10-21): enabling DXMT's
/// NVIDIA extensions makes the GPU look like an NVIDIA one, which a game without DLSS gains nothing from.
///
/// Where the file sits: next to the exe (God of War, `<install>/nvngx_dlss.dll`), or — for Unreal — in a
/// plugin folder of the project or the engine (`<root>/Engine/Plugins/Runtime/Nvidia/DLSS/Binaries/ThirdParty/
/// Win64/`, `<root>/<Project>/Plugins/DLSS/…`). Unreal's exe is either the launcher at `<root>` or
/// `<root>/<Project>/Binaries/Win64/…-Shipping.exe`, so the search starts at `<root>` in both cases. Bounded
/// (depth and entry count): it runs before every DXMT launch with MetalFX on, and must never walk a whole
/// library when a game's exe sits high up.
enum DLSSDetector {
    static let fileName = "nvngx_dlss.dll"
    static let maxDepth = 9
    static let maxEntries = 50_000

    static func gameShipsDLSS(exe: URL, fileManager: FileManager = .default) -> Bool {
        let root = searchRoot(forExe: exe, fileManager: fileManager)
        guard let walker = fileManager.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return false }
        var seen = 0
        for case let url as URL in walker {
            seen += 1
            if seen > maxEntries { return false }
            if walker.level >= maxDepth { walker.skipDescendants() }
            if url.lastPathComponent.lowercased() == fileName { return true }
        }
        return false
    }

    /// The game's root for the search. A `Binaries/Win64` exe: the folder above `Binaries` — the game's own folder
    /// for an Unreal Engine 3 game (`<root>/Binaries/Win64`, Batman: Arkham Knight) — or one more level up when
    /// that one holds Unreal 4/5's `Engine` folder (`<root>/<Project>/Binaries/Win64`). Going up unconditionally
    /// made a UE3 game search its whole library folder and take a sibling game's DLSS for its own (measured
    /// 2026-12-26: Arkham Knight found God of War's, so MetalFX went the DLSS way and never showed). Else the
    /// exe's own folder.
    static func searchRoot(forExe exe: URL, fileManager: FileManager = .default) -> URL {
        let dir = exe.deletingLastPathComponent()
        let parent = dir.deletingLastPathComponent()
        guard dir.lastPathComponent.lowercased() == "win64", parent.lastPathComponent.lowercased() == "binaries"
        else { return dir }
        let project = parent.deletingLastPathComponent()
        let root = project.deletingLastPathComponent()
        var isDir: ObjCBool = false
        let engine = root.appendingPathComponent("Engine", isDirectory: true)
        if fileManager.fileExists(atPath: engine.path, isDirectory: &isDir), isDir.boolValue { return root }
        return project
    }
}
