import Foundation

/// Silo's per-game graphics proxies on an imported ARM64 Wine (UNCHARTED, Forza Horizon 6, Spider-Man 2 on d3d12; God
/// of War's depth fix on d3d11). On Intel each proxy reaches its backend through the renamed copy `GraphicsLinker`
/// keeps in the runtime (`d3dm_d3d11.dll`/`d3dm_d3d12.dll`); an ARM64 Wine has no overlay — its D3DMetal and DXMT are
/// CrossOver's own, under `lib/apple_gptk` and `lib/dxmt`, picked by `CX_GRAPHICS_BACKEND` — so the copy is made here,
/// from those, into the game's copy of the Wine, and the launch is told where it is. The proxies are x64 and load the
/// arm64 module fine (measured 2026-12-25, UNCHARTED: the quit crash gone, on FEX and on CrossArchitecture).
enum ARM64ProxyFixes {
    enum Module: String, Sendable {
        case d3d11, d3d12

        /// The renamed copy's name: under its own it would collide with the proxy, itself `d3d11.dll`/`d3d12.dll`.
        var realName: String {
            switch self {
            case .d3d11: GraphicsLinker.depthFixRealModuleName
            case .d3d12: UnchartedFix.realModuleName
            }
        }

        var environmentKey: String { "SILO_REAL_\(rawValue.uppercased())" }
    }

    /// The backend's module in an ARM64 Wine (or a game's copy of it, whose `lib/apple_gptk`/`lib/dxmt` link to the
    /// runtime's), relative to its root; nil where the backend has none (DXMT is D3D10/11 only).
    static func source(_ module: Module, graphics: GraphicsBackend) -> String? {
        switch (graphics, module) {
        case (.gptk, _): "lib/apple_gptk/wine/aarch64-windows/\(module.rawValue).dll"
        case (.dxmt, .d3d11): "lib/dxmt/aarch64-windows/d3d11.dll"
        case (.dxmt, .d3d12): nil
        }
    }

    /// The backend's module copied into the game's copy of the Wine under `realName`, beside the Wine's own Windows
    /// modules; copied again only when it differs. - Returns: the copy.
    static func stage(_ module: Module, graphics: GraphicsBackend, gameDirectory dir: URL,
                      fileManager fm: FileManager = .default) throws -> URL {
        guard let relative = source(module, graphics: graphics) else { throw Failure.noModule(module, graphics) }
        let source = dir.appendingPathComponent(relative).resolvingSymlinksInPath()
        let target = dir.appendingPathComponent("lib/wine/aarch64-windows", isDirectory: true)
            .appendingPathComponent(module.realName)
        try NativeSteamBottle.copyIfDifferent(source, to: target, fileManager: fm)
        return target
    }

    enum Failure: Error, Sendable, Equatable {
        case noModule(Module, GraphicsBackend)
    }

    /// Which of the game's fixes apply to this launch (its own settings, `original`) and on which module.
    /// `d3d12Fixes` false for a manual game: its launch has no sync for the d3d12 proxies (Steam games only).
    static func wanted(_ original: EnvFlags, graphics: GraphicsBackend, gameExe: URL, d3d12Fixes: Bool = true)
        -> (d3d12: [String], depthFix: Bool) {
        var d3d12: [String] = []
        if graphics == .gptk, d3d12Fixes {
            if original.unchartedFix, UnchartedFix.isThisGame(gameExe) { d3d12.append("UNCHARTED") }
            if original.forzaHorizon6Fix, ForzaHorizon6Fix.isThisGame(gameExe) { d3d12.append("Forza Horizon 6") }
            if original.spiderMan2Fix,
               gameExe.lastPathComponent.caseInsensitiveCompare(SpiderMan2Fix.executableName) == .orderedSame {
                d3d12.append("Spider-Man 2")
            }
        }
        return (d3d12, DepthFix.applies(original, gameExe: gameExe))
    }

    /// Turns the game's fixes back on in `flags` (the ARM64 launch's, `withoutARM64UnsupportedFixes`) for those whose
    /// real module could be staged, with the overrides and paths their proxies read; the fixes' syncs then put the
    /// proxies in the bottle's system32 as on Intel. A fix whose module can't be staged stays off — the game runs
    /// without it. - Returns: lines for the launch log.
    static func apply(original: EnvFlags, to flags: inout EnvFlags, graphics: GraphicsBackend, gameExe: URL,
                      gameDirectory: URL, spiderMan2FilesDir: URL, d3d12Fixes: Bool = true,
                      fileManager fm: FileManager = .default) -> [String] {
        let (d3d12, depthFix) = wanted(original, graphics: graphics, gameExe: gameExe, d3d12Fixes: d3d12Fixes)
        var log: [String] = []
        if !d3d12.isEmpty {
            do {
                let real = try stage(.d3d12, graphics: graphics, gameDirectory: gameDirectory, fileManager: fm)
                flags.unchartedFix = d3d12.contains("UNCHARTED")
                flags.forzaHorizon6Fix = d3d12.contains("Forza Horizon 6")
                flags.spiderMan2Fix = d3d12.contains("Spider-Man 2")
                if flags.spiderMan2Fix { flags.extra["SILO_SM2_FIX_DIR"] = LaunchOrchestrator.dosPath(for: spiderMan2FilesDir) }
                flags.appendDLLOverride("d3d12=n,b")
                flags.extra[Module.d3d12.environmentKey] = LaunchOrchestrator.dosPath(for: real)
                log.append("\(d3d12.joined(separator: ", ")) fix: proxy on D3DMetal \(real.path)")
            } catch {
                log.append("\(d3d12.joined(separator: ", ")) fix: D3DMetal's d3d12 not staged (\(error)), "
                           + "the game runs without the fix")
            }
        }
        if depthFix {
            do {
                let real = try stage(.d3d11, graphics: graphics, gameDirectory: gameDirectory, fileManager: fm)
                flags.depthFix = true
                flags.appendDLLOverride("d3d11=n,b")
                flags.extra[Module.d3d11.environmentKey] = LaunchOrchestrator.dosPath(for: real)
                log.append("depth fix: proxy on \(graphics) \(real.path)")
            } catch {
                log.append("depth fix: the backend's d3d11 not staged (\(error)), the game runs without the fix")
            }
        }
        return log
    }
}
