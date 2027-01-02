import Foundation

/// Wine thread-synchronization primitive. Mutually exclusive — you pick one. **MSync** is the
/// Apple-Silicon default (maps to native Mach semaphores; lower CPU than ESync's emulated eventfd and
/// no file-descriptor limits — it's what modern macOS Wine wrappers default to).
public enum SyncMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case msync, esync, none

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .msync: "MSync (recommended)"
        case .esync: "ESync"
        case .none: "Off"
        }
    }
}

/// Per-game performance + environment tuning applied at launch. Defaults reflect the known-good GPTK
/// configuration for Apple Silicon (MSync + advertise-AVX).
/// Which renderer D3DMetal's **DirectX 12** path translates through. GPTK 4.0 beta 1 shipped the Metal 4
/// backend as opt-in (`D3DM_MTL4=1`); beta 2 makes it the default on macOS 27 and later, with
/// `D3DM_MTL4=0` as the way back to the Metal 3 backend. Which of those two Apple's default resolves to
/// therefore depends on BOTH the GPTK version and the OS — so `.auto` deliberately emits **nothing** and
/// lets D3DMetal decide. That keeps `makePlan` pure (no OS-version probe) and means a config written today
/// can't silently pin an old renderer once macOS 27 ships.
///
/// This is a *backend* selector, not a feature toggle (compare `metalFX`/`dxr`, which add a capability),
/// so it gets the Automatic-plus-members shape Silo already uses for `GraphicsChoice` and `SyncMode`.
/// (From upstream 27dde3f.)
public enum MetalBackendChoice: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Emit no `D3DM_MTL4` — Apple's default for this GPTK + OS combination.
    case auto
    /// `D3DM_MTL4=1` — force the Metal 4 backend (the opt-in on macOS 26).
    case metal4
    /// `D3DM_MTL4=0` — force the Metal 3 backend. The first thing to try when a game regresses on a
    /// newer GPTK.
    case metal3

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .auto: "Automatic"
        case .metal4: "Metal 4"
        case .metal3: "Metal 3 (compatibility)"
        }
    }
}

/// Which DXMT a game uses on an imported ARM64 Wine when its graphics backend is DXMT: Silo's own build for arm64
/// (`ARM64OwnDXMT` — the same DXMT tag and patches as Silo's Intel DXMT, e.g. God of War's right picture with FSR 2),
/// or the one that comes with the Wine (CrossOver's). Silo's is the default; without it installed the game uses the
/// Wine's.
public enum ARM64DXMTChoice: String, Codable, Sendable, CaseIterable, Identifiable {
    case silo
    case wine

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .silo: "Silo's (with Silo's fixes)"
        case .wine: "This Wine's (CrossOver)"
        }
    }
}

public struct EnvFlags: Codable, Sendable, Hashable {
    /// Sync primitive (`WINEMSYNC`/`WINEESYNC`). Defaults to `.msync` on Apple Silicon.
    public var syncMode: SyncMode
    /// `ROSETTA_ADVERTISE_AVX=1` — make Rosetta advertise AVX so games that gate features on AVX run
    /// (the whole x86 Wine runs under Rosetta, so this applies to every backend). Default on.
    public var advertiseAVX: Bool
    /// `MTL_HUD_ENABLED=1` — Apple's Metal performance HUD (FPS / frame time overlay). The perf metric.
    public var metalHUD: Bool
    /// MetalFX upscaling. GPTK/D3DMetal: `D3DM_ENABLE_METALFX` (the game's DLSS on MetalFX's temporal scaler),
    /// emitted by `environment(graphics:)`. DXMT, emitted by `LaunchOrchestrator.makePlan` because it depends
    /// on the game and the installed DXMT: the same DLSS-on-MetalFX for a game that ships DLSS when DXMT ships
    /// its NVIDIA extensions (`nvapi64`/`nvngx` + `DXMT_ENABLE_NVEXT`), else MetalFX's spatial upscale of the
    /// swapchain (`DXMT_METALFX_SPATIAL_SWAPCHAIN`) — the user's decision, 2026-10-21.
    public var metalFX: Bool
    /// `D3DM_SUPPORT_DXR=1` — expose DirectX Raytracing in D3DMetal's DX12 layer. GPTK only (DXMT is
    /// D3D10/11, no DX12), so it's emitted only for the GPTK backend.
    public var dxr: Bool
    /// Which renderer D3DMetal's DX12 path uses (`D3DM_MTL4`). GPTK only, and `.auto` (the default)
    /// emits nothing — see `MetalBackendChoice`.
    public var metalBackend: MetalBackendChoice
    /// Run this game in the **Media Foundation bottle** (a copy of the Steam bottle with the real Windows
    /// MF DLLs installed) instead of the normal one. Off by default.
    ///
    /// Turn it on for a title whose in-game video comes up black under Wine's own builtin (GStreamer-
    /// backed) MF stack — confirmed on Soulcalibur VI, where the video decodes fine (Wine even picks
    /// macOS's hardware H.264 decoder) but the frames never reach the game, because the game asks the MF
    /// media source for services Wine doesn't implement.
    ///
    /// It's a whole separate bottle rather than a per-game switch inside one bottle because the two
    /// configurations are mutually exclusive, measured on-device (2026-07-30): the native MF stack that
    /// makes Soulcalibur VI's video work also stops Devil May Cry 5 and Mortal Kombat from starting at
    /// all, and no subset splits the difference — with only the three decoder modules native, SC6 goes
    /// black again while DMC5 still hangs.
    ///
    /// Nothing is emitted from `environment(graphics:)` for this flag; it's read where the launch prefix
    /// is resolved. Games are discovered from the normal Steam bottle either way, so the library shows one
    /// entry per game regardless of which bottle it runs in.
    public var mediaFoundationNative: Bool
    /// **Depth fix** ("Correzione profondità"): run a read-only `DepthFunc = EQUAL` depth test as
    /// `GREATER_EQUAL`. Off by default, and only for reverse-Z games that draw an EQUAL pass after a depth
    /// prepass — on Metal a few pixels round differently between the two passes and fail EQUAL (God of War
    /// 2018's white specks, verified on both backends 2026-10-12). On another game it can draw through things.
    ///
    /// On both backends Silo's own d3d11 proxy goes in the bottle's system32 and the launch uses `d3d11=n,b`
    /// (`GraphicsLinker.installDepthFixProxy`, `LaunchOrchestrator.makePlan`); on DXMT the old all-draws option of
    /// Silo's former DXMT patch 0003 is switched off (`DXMT_CONFIG`) for a DXMT that still carries it. Like
    /// `mediaFoundationNative`, nothing is emitted from `environment(graphics:)`: it's applied in `makePlan`,
    /// which knows the runtime. God of War only (`DepthFix`): on by default, and does nothing for any other game.
    public var depthFix: Bool
    /// "Disattiva hidraw": `WineBus` `DisableHidraw=1` in the game's bottle, so Wine reads every pad through SDL
    /// instead of directly (Xbox glyphs) — for a pad that misbehaves over hidraw, meant with Steam Input off. Silo
    /// removes the value again only if it set it. macOS Steam launches only (NotProton's `NOTPROTON_DISABLE_HIDRAW`).
    public var disableHidraw: Bool
    /// "Correzione Spider-Man 2": Silo's d3d12 proxy for macprotips' T-pose fix, in the bottle's system32, with its
    /// shaders in Silo's own folder — nothing in Marvel's Spider-Man 2's folder (`SpiderMan2Fix`, synced before each
    /// launch). On by default; does nothing for any other game, or under DXMT.
    public var spiderMan2Fix: Bool
    /// "Correzione Uncharted": Silo's d3d12 proxy for UNCHARTED: Legacy of Thieves Collection, in the bottle's system32
    /// (`UnchartedFix`, synced before each launch), which makes the game's extra resource Releases harmless — no more
    /// crash when it is quit from its menu. On by default; does nothing for any other game, or under DXMT.
    public var unchartedFix: Bool
    /// "Correzione Forza Horizon 6": Silo's d3d12 proxy carrying Highball's D3DMetal shim (`ForzaHorizon6Fix`, via
    /// MetalHorizon X), in the bottle's system32 — the shader-model answer behind "graphics card not supported"
    /// (FH205/FH206), the depth resolve that froze character select, appended input-layout offsets (liveries),
    /// SV_ShadingRate pixel shaders, blending without a render target, timestamp queries. On by default; does nothing
    /// for any other game, or under DXMT.
    public var forzaHorizon6Fix: Bool
    /// "Cache delle pipeline": Silo's own cache of the pipelines D3DMetal compiles (`PipelineCache`), for when Metal's
    /// per-app cache is full. macOS Steam launches under GPTK only; off by default while it is being measured.
    public var pipelineCache: Bool
    /// DualSense options of Silo's Wine (`DualSenseOptions`, MacGameFix's modules), for a pad Wine reads itself —
    /// Steam Input off for the game. A Bluetooth DualSense shown to the game as the wired pad (on by default: the
    /// game's Sony code then reads it, as UNCHARTED's does);
    public var dualSenseBluetoothAsWired: Bool
    /// over Bluetooth, the game's rumble played on the HD actuators while it plays no haptics of its own (stronger);
    public var dualSenseRumbleOnActuators: Bool
    /// the pad also offered to XInput, for a game that reads only XInput (TEKKEN 8 with Steam Input off).
    public var dualSenseAsXInput: Bool
    /// The DualSense shown to the game as a USB DualShock 4 (Silo Wine patch 0031's `pad_as=dualshock4`): for games
    /// whose Sony library predates the DualSense, such as Batman: Arkham Knight's `libScePad`.
    public var dualSenseAsDualShock4: Bool
    /// The DualSense's light bar for this game while Wine has the pad, `RRGGBB`; empty = the DualSense blue (Silo Wine
    /// patch 0037's `lightbar=`). A colour the game sets itself still wins; black from the game counts as none.
    public var dualSenseLightbar: String
    /// "Correzioni CPU di Rosetta": Silo Wine patches 0038-0041 (Hrava's and MacGameFix's) make Rosetta's CPU look like the
    /// one copy protection such as Denuvo checks for — CPUID leaf 7 bits, CLWB/RDPID emulated, execution breakpoints,
    /// the Windows report of a non-canonical address, the cpuid Rosetta skips after self-modifying code. On in Wine for
    /// every game; off emits `WINE_ROSETTA_CPUID7_OR=0`, which with patch 0041 turns all of them off for this game.
    /// Silo's own Wine only: a Wine imported from CrossOver has none of them, so the switch does nothing there.
    public var rosettaCPUFixes: Bool
    /// "DEP dall'eseguibile del gioco": with Silo Wine patch 0045 (`WINE_NX_EXE_ONLY=1`), a DLL marked as not
    /// DEP-compatible no longer makes the whole process's memory executable — only the game's .exe decides, as on
    /// Windows. Under Rosetta every write to executable memory traps, so old 32-bit games with such DLLs stutter
    /// (Batman: Arkham Origins: 50-80 ms hitches and multi-second freezes, all gone). nil = Silo's default for the game
    /// (`NoExecFromExe.isOn`: on only for the games in `NoExecFromExe.defaultOnAppIDs`); offered for 32-bit games only.
    public var noExecFromExeOnly: Bool?
    /// The DXMT of a DXMT game on an ARM64 Wine (`ARM64DXMTChoice`).
    public var arm64DXMT: ARM64DXMTChoice
    /// "Calcoli x87 veloci (FEX)": a 32-bit game on an ARM64 Wine runs under FEX, which by default computes the x87
    /// unit's 80-bit numbers in software; on, `FEX_X87REDUCEDPRECISION=1` makes it use 64-bit doubles. Old games do
    /// much of their math there (Mullion #751: 32-bit Unigine Heaven 94 -> 175 FPS; Batman: Arkham Origins faster on
    /// device, 2026-12-27). Rarely, a game that needs the full precision misbehaves: then turn it off.
    /// Applied by `applyFEXx87` on an ARM64 launch of a 32-bit game only.
    public var fexX87ReducedPrecision: Bool
    /// Free-form extra environment variables — a config.json-only escape hatch (no UI). Merged last in
    /// `environment()`, so it overrides the flags above — EXCEPT the sync keys (`WINEMSYNC`/`WINEESYNC`),
    /// which `LaunchOrchestrator.makePlan` force-overrides afterward for shared-bottle co-residency.
    public var extra: [String: String]

    public init(
        syncMode: SyncMode = .msync,
        advertiseAVX: Bool = true,
        metalHUD: Bool = false,
        metalFX: Bool = false,
        dxr: Bool = false,
        metalBackend: MetalBackendChoice = .auto,
        mediaFoundationNative: Bool = false,
        depthFix: Bool = true,
        disableHidraw: Bool = false,
        spiderMan2Fix: Bool = true,
        unchartedFix: Bool = true,
        forzaHorizon6Fix: Bool = true,
        pipelineCache: Bool = false,
        dualSenseBluetoothAsWired: Bool = true,
        dualSenseRumbleOnActuators: Bool = false,
        dualSenseAsXInput: Bool = false,
        dualSenseAsDualShock4: Bool = false,
        dualSenseLightbar: String = "",
        rosettaCPUFixes: Bool = true,
        noExecFromExeOnly: Bool? = nil,
        arm64DXMT: ARM64DXMTChoice = .silo,
        fexX87ReducedPrecision: Bool = true,
        extra: [String: String] = [:]
    ) {
        self.syncMode = syncMode
        self.advertiseAVX = advertiseAVX
        self.metalHUD = metalHUD
        self.metalFX = metalFX
        self.dxr = dxr
        self.metalBackend = metalBackend
        self.mediaFoundationNative = mediaFoundationNative
        self.depthFix = depthFix
        self.disableHidraw = disableHidraw
        self.spiderMan2Fix = spiderMan2Fix
        self.unchartedFix = unchartedFix
        self.forzaHorizon6Fix = forzaHorizon6Fix
        self.pipelineCache = pipelineCache
        self.dualSenseBluetoothAsWired = dualSenseBluetoothAsWired
        self.dualSenseRumbleOnActuators = dualSenseRumbleOnActuators
        self.dualSenseAsXInput = dualSenseAsXInput
        self.dualSenseAsDualShock4 = dualSenseAsDualShock4
        self.dualSenseLightbar = dualSenseLightbar
        self.rosettaCPUFixes = rosettaCPUFixes
        self.noExecFromExeOnly = noExecFromExeOnly
        self.arm64DXMT = arm64DXMT
        self.fexX87ReducedPrecision = fexX87ReducedPrecision
        self.extra = extra
    }

    /// Read by the unix half of Silo's lsteamclient (`Scripts/lsteamclient-patches/0004`).
    public static let steamInputDualSenseKey = "SILO_STEAM_INPUT_DUALSENSE"
    /// Read by the same patch: hide Steam's overlay callbacks from the game (implied by `steamInputDualSenseKey`).
    /// Set alone when Steam Input holds the DualSense of a game with "DualSense as an XInput controller" on.
    public static let steamQuietOverlayKey = "SILO_STEAM_QUIET_OVERLAY"
    /// Read by Silo's Wine (patches 0038-0041) in each process's `ntdll.so` at start: "0" = no Rosetta CPU fix.
    public static let rosettaCPUFixesKey = "WINE_ROSETTA_CPUID7_OR"
    /// Read by Silo's Wine (patch 0045) in each process's PE ntdll: "1" = only the main EXE's NX_COMPAT decides no-exec.
    public static let noExecFromExeOnlyKey = "WINE_NX_EXE_ONLY"
    /// Read by FEX (x87 in 64-bit doubles), see `fexX87ReducedPrecision`.
    public static let fexX87ReducedPrecisionKey = "FEX_X87REDUCEDPRECISION"

    /// Adds `FEX_X87REDUCEDPRECISION=1` for an ARM64 launch of a 32-bit game with the option on, unless the game's
    /// own `extra` already sets it. - Returns: whether it was added.
    @discardableResult
    public mutating func applyFEXx87(is32Bit: Bool) -> Bool {
        guard is32Bit, fexX87ReducedPrecision, extra[Self.fexX87ReducedPrecisionKey] == nil else { return false }
        extra[Self.fexX87ReducedPrecisionKey] = "1"
        return true
    }

    /// Environment variables contributed by these flags, for the game's graphics backend (the MetalFX /
    /// DXR vars differ between GPTK's D3DMetal and DXMT). `extra` is merged last so it can override anything.
    public func environment(graphics: GraphicsBackend = .gptk) -> [String: String] {
        var env: [String: String] = [:]
        switch syncMode {
        case .msync: env["WINEMSYNC"] = "1"
        case .esync: env["WINEESYNC"] = "1"
        case .none: break
        }
        if advertiseAVX { env["ROSETTA_ADVERTISE_AVX"] = "1" }   // x86 Wine runs under Rosetta
        if metalHUD { env["MTL_HUD_ENABLED"] = "1" }             // Apple's Metal HUD — any Metal backend
        // Silo's lsteamclient (patch 0004): with Steam Input off, Steam Input reports this DualSense (XInput slot 0)
        // as a PS5 controller, so a game that takes the controller type from Steam shows PlayStation prompts.
        if dualSenseAsXInput { env[Self.steamInputDualSenseKey] = "1" }
        if !rosettaCPUFixes { env[Self.rosettaCPUFixesKey] = "0" }
        // Only an explicit on: nil is resolved per game before a launch (`NoExecFromExe.resolved`).
        if noExecFromExeOnly == true { env[Self.noExecFromExeOnlyKey] = "1" }
        // DXMT's half of `metalFX` depends on the game and the installed DXMT, so `makePlan` emits it.
        if metalFX, graphics == .gptk { env["D3DM_ENABLE_METALFX"] = "1" }
        if dxr, graphics == .gptk { env["D3DM_SUPPORT_DXR"] = "1" }   // DX12 raytracing — GPTK only
        if graphics == .gptk {
            // D3DMetal's DX12 renderer. `.auto` emits nothing so Apple's own default applies (Metal 3 on
            // macOS 26, Metal 4 on 27+ with GPTK 4.0b2) — DXMT has no Metal-4 concept.
            switch metalBackend {
            case .auto: break
            case .metal4: env["D3DM_MTL4"] = "1"
            case .metal3: env["D3DM_MTL4"] = "0"
            }
        }
        // NOTE: `mediaFoundationNative` deliberately emits NOTHING here. It used to add a per-process
        // `WINEDLLOVERRIDES=...=n` for the MF modules; that model turned out to be wrong. Media Foundation
        // has to be applied to a WHOLE bottle (DLLs copied into system32/syswow64, mf.reg/wmf.reg imported,
        // overrides written to HKCU\Software\Wine\DllOverrides, three COM modules regsvr32'd) — a
        // per-process override on top of a bottle-wide registry produces an INCOHERENT state, and that
        // state crashed steamwebhelper.exe on-device (2026-07-29: it called into a Wine mfplat stub,
        // `MFCreateVideoSampleAllocatorEx`, and aborted). The flag survives as a per-game switch, but it
        // now selects WHICH BOTTLE the game launches in — see the bottle-selection work, not this file.
        for (key, value) in extra { env[key] = value }
        return env
    }

    // MARK: - Codable (migrates legacy esync/msync bools; tolerates missing perf fields)

    private enum CodingKeys: String, CodingKey {
        case syncMode, advertiseAVX, metalHUD, metalFX, dxr, metalBackend, mediaFoundationNative, depthFix
        case disableHidraw, spiderMan2Fix, unchartedFix, forzaHorizon6Fix, pipelineCache, extra
        case dualSenseBluetoothAsWired, dualSenseRumbleOnActuators, dualSenseAsXInput, dualSenseAsDualShock4, dualSenseLightbar
        case rosettaCPUFixes, noExecFromExeOnly, arm64DXMT, fexX87ReducedPrecision
        case esync, msync   // legacy fields from configs written before the SyncMode enum
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Read as a RAW STRING for the same reason GameConfig does: a strict decode of an unknown case
        // throws, the throw escapes AppState, and ConfigStore hands back a fresh document — wiping every
        // setting. An unrecognised mode degrades to the safe default rather than taking the file with it.
        if let mode = (try c.decodeIfPresent(String.self, forKey: .syncMode)).flatMap(SyncMode.init(rawValue:)) {
            syncMode = mode
        } else {
            let legacyMsync = try c.decodeIfPresent(Bool.self, forKey: .msync) ?? false
            let legacyEsync = try c.decodeIfPresent(Bool.self, forKey: .esync) ?? false
            syncMode = legacyMsync ? .msync : (legacyEsync ? .esync : .msync)
        }
        advertiseAVX = try c.decodeIfPresent(Bool.self, forKey: .advertiseAVX) ?? true
        metalHUD = try c.decodeIfPresent(Bool.self, forKey: .metalHUD) ?? false
        metalFX = try c.decodeIfPresent(Bool.self, forKey: .metalFX) ?? false
        dxr = try c.decodeIfPresent(Bool.self, forKey: .dxr) ?? false
        // Raw string, like the other enums here: a value written by a NEWER Silo degrades to `.auto`
        // instead of throwing and taking the whole document with it.
        metalBackend = (try c.decodeIfPresent(String.self, forKey: .metalBackend))
            .flatMap(MetalBackendChoice.init(rawValue:)) ?? .auto
        mediaFoundationNative = try c.decodeIfPresent(Bool.self, forKey: .mediaFoundationNative) ?? false
        depthFix = try c.decodeIfPresent(Bool.self, forKey: .depthFix) ?? true
        disableHidraw = try c.decodeIfPresent(Bool.self, forKey: .disableHidraw) ?? false
        spiderMan2Fix = try c.decodeIfPresent(Bool.self, forKey: .spiderMan2Fix) ?? true
        unchartedFix = try c.decodeIfPresent(Bool.self, forKey: .unchartedFix) ?? true
        forzaHorizon6Fix = try c.decodeIfPresent(Bool.self, forKey: .forzaHorizon6Fix) ?? true
        pipelineCache = try c.decodeIfPresent(Bool.self, forKey: .pipelineCache) ?? false
        dualSenseBluetoothAsWired = try c.decodeIfPresent(Bool.self, forKey: .dualSenseBluetoothAsWired) ?? true
        dualSenseRumbleOnActuators = try c.decodeIfPresent(Bool.self, forKey: .dualSenseRumbleOnActuators) ?? false
        dualSenseAsXInput = try c.decodeIfPresent(Bool.self, forKey: .dualSenseAsXInput) ?? false
        dualSenseAsDualShock4 = try c.decodeIfPresent(Bool.self, forKey: .dualSenseAsDualShock4) ?? false
        dualSenseLightbar = try c.decodeIfPresent(String.self, forKey: .dualSenseLightbar) ?? ""
        rosettaCPUFixes = try c.decodeIfPresent(Bool.self, forKey: .rosettaCPUFixes) ?? true
        noExecFromExeOnly = try c.decodeIfPresent(Bool.self, forKey: .noExecFromExeOnly)
        arm64DXMT = (try c.decodeIfPresent(String.self, forKey: .arm64DXMT)).flatMap(ARM64DXMTChoice.init(rawValue:)) ?? .silo
        fexX87ReducedPrecision = try c.decodeIfPresent(Bool.self, forKey: .fexX87ReducedPrecision) ?? true
        extra = try c.decodeIfPresent([String: String].self, forKey: .extra) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(syncMode, forKey: .syncMode)
        try c.encode(advertiseAVX, forKey: .advertiseAVX)
        try c.encode(metalHUD, forKey: .metalHUD)
        try c.encode(metalFX, forKey: .metalFX)
        try c.encode(dxr, forKey: .dxr)
        try c.encode(metalBackend, forKey: .metalBackend)
        try c.encode(mediaFoundationNative, forKey: .mediaFoundationNative)
        try c.encode(depthFix, forKey: .depthFix)
        try c.encode(disableHidraw, forKey: .disableHidraw)
        try c.encode(spiderMan2Fix, forKey: .spiderMan2Fix)
        try c.encode(unchartedFix, forKey: .unchartedFix)
        try c.encode(forzaHorizon6Fix, forKey: .forzaHorizon6Fix)
        try c.encode(pipelineCache, forKey: .pipelineCache)
        try c.encode(dualSenseBluetoothAsWired, forKey: .dualSenseBluetoothAsWired)
        try c.encode(dualSenseRumbleOnActuators, forKey: .dualSenseRumbleOnActuators)
        try c.encode(dualSenseAsXInput, forKey: .dualSenseAsXInput)
        try c.encode(dualSenseAsDualShock4, forKey: .dualSenseAsDualShock4)
        try c.encode(dualSenseLightbar, forKey: .dualSenseLightbar)
        try c.encode(rosettaCPUFixes, forKey: .rosettaCPUFixes)
        try c.encodeIfPresent(noExecFromExeOnly, forKey: .noExecFromExeOnly)
        try c.encode(arm64DXMT, forKey: .arm64DXMT)
        try c.encode(fexX87ReducedPrecision, forKey: .fexX87ReducedPrecision)
        try c.encode(extra, forKey: .extra)
    }
}

extension EnvFlags {
    /// The flags for a launch on an imported ARM64 Wine: the per-game graphics proxies off (depth fix, Spider-Man 2,
    /// UNCHARTED, Forza Horizon 6). Each reaches its backend through the renamed copy Silo makes in an Intel runtime
    /// (`d3dm_d3d11.dll`/`d3dm_d3d12.dll`), which an ARM64 Wine doesn't have — its D3DMetal is CrossOver's own, picked
    /// by `CX_GRAPHICS_BACKEND` — so a d3d12 proxy there found no D3D12 and the game could not start, and the d3d11
    /// override fell back to Wine's d3d11. Off, the fixes' sync takes a proxy left in the ARM64 bottle back out.
    /// `ARM64ProxyFixes.apply` turns each back on once it has made that copy from CrossOver's own modules.
    /// The game's own settings keep their values, for its launches on an Intel Wine.
    public var withoutARM64UnsupportedFixes: EnvFlags {
        var flags = self
        flags.depthFix = false
        flags.spiderMan2Fix = false
        flags.unchartedFix = false
        flags.forzaHorizon6Fix = false
        return flags
    }
}
