import SwiftUI

/// The per-game performance-flags form section shared by the Steam (`GameSettingsSheet`) and manual
/// (`ManualGameSettingsSheet`) settings sheets — one place for the flag list and its guidance text.
struct PerformanceFlagsSection: View {
    @Binding var flags: EnvFlags
    /// The graphics choice, so the Metal-backend picker can stay out of the way under DXMT — it sets
    /// `D3DM_MTL4`, a D3DMetal option, and does nothing there. `.auto` still shows it: it resolves to GPTK
    /// for most games, and hiding it there would remove a choice that does apply.
    var graphics: GraphicsChoice = .auto
    /// How the Sync choice reaches the game. A Steam game started from Silo's library runs in Silo's Windows Steam
    /// bottle, always on MSync (`Silo.enforceMsync`: the game shares the Steam client's wineserver); only a start
    /// from Steam for macOS honours the choice (user, 2026-12-03/04).
    var sync: SyncChoice = .editable
    private var metalBackendApplies: Bool { graphics != .dxmt }

    enum SyncChoice {
        /// A non-Steam game: its own bottle takes the choice.
        case editable
        /// A Steam game with Steam for macOS off: MSync, shown as a fact rather than a picker.
        case fixedMSync
        /// A Steam game with Steam for macOS on: the picker, saying where it applies.
        case macSteamOnly
    }

    var body: some View {
        Section {
            if sync == .fixedMSync {
                LabeledContent("Sync") { Text(verbatim: "MSync") }
            } else {
                Picker("Sync", selection: $flags.syncMode) {
                    ForEach(SyncMode.allCases) { Text(LocalizedStringKey($0.displayName)).tag($0) }
                }
                .gamepadOption("Sync", selection: $flags.syncMode, choices: SyncMode.allCases)
                if sync == .macSteamOnly {
                    Text("Applies when the game starts from Steam for macOS. From Silo's library (Steam for Windows) it always uses MSync.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("Advertise AVX (Rosetta)", isOn: $flags.advertiseAVX)
                .gamepadOption("Advertise AVX (Rosetta)", isOn: $flags.advertiseAVX)
            Toggle("Performance HUD (FPS / frame time)", isOn: $flags.metalHUD)
                .gamepadOption("Performance HUD (FPS / frame time)", isOn: $flags.metalHUD)
            Toggle("MetalFX upscaling", isOn: $flags.metalFX)
                .gamepadOption("MetalFX upscaling", isOn: $flags.metalFX)
            Toggle("DirectX Raytracing (M3+)", isOn: $flags.dxr)
                .gamepadOption("DirectX Raytracing (M3+)", isOn: $flags.dxr)
            if metalBackendApplies {
                Picker("Metal backend", selection: $flags.metalBackend) {
                    // LocalizedStringKey, like every other picker here: `Text(someString)` takes the
                    // verbatim initialiser and never consults the strings table, so the labels stayed in
                    // English.
                    ForEach(MetalBackendChoice.allCases) { Text(LocalizedStringKey($0.displayName)).tag($0) }
                }
                .gamepadOption("Metal backend", selection: $flags.metalBackend, choices: MetalBackendChoice.allCases)
            }
            // The "Media Foundation" toggle lived here and has been removed for now: it no longer does
            // anything on its own (see EnvFlags.mediaFoundationNative). It comes back once the MF bottle
            // can actually be created and selected — a toggle that silently does nothing is worse than
            // no toggle. The `EnvFlags` field itself stays, so existing config.json values survive.
        } header: {
            Text("Performance")
        } footer: {
            // Two versions: the picker's explanation has no business here when the picker isn't.
            VStack(alignment: .leading, spacing: 4) {
                if sync != .editable {
                    Text("Silo's Windows Steam always uses MSync.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(metalBackendApplies
                     ? "MSync + advertise-AVX is the recommended Apple-Silicon baseline. The Performance HUD overlays live FPS/frame time on the game. MetalFX upscales for more FPS; Raytracing needs an M3 or newer. Metal backend picks the renderer GPTK's DirectX 12 path translates through: Automatic follows Apple's default — Metal 3 on macOS 26, Metal 4 on macOS 27 and later. If a game regressed after a GPTK update, try Metal 3 first. GPTK only."
                     : "MSync + advertise-AVX is the recommended Apple-Silicon baseline. The Performance HUD overlays live FPS/frame time on the game. MetalFX upscales for more FPS; Raytracing needs an M3 or newer.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The Rosetta CPU fixes' switch (`EnvFlags.rosettaCPUFixes`), shared by both settings sheets and offered for every
/// game: the fixes are on in Silo's Wine for all of them, and this turns them off for one.
struct CopyProtectionSection: View {
    @Binding var flags: EnvFlags

    var body: some View {
        Section {
            Toggle("Rosetta CPU fixes", isOn: $flags.rosettaCPUFixes)
                .gamepadOption("Rosetta CPU fixes", isOn: $flags.rosettaCPUFixes)
        } header: {
            Text("Copy protection")
        } footer: {
            Text("Make Rosetta's CPU look like the one copy protection such as Denuvo checks for, so those games can start. On for every game: turn them off for a game that misbehaves with them. Silo's Wine only, not a Wine imported from CrossOver. Takes effect next launch.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Which DXMT a DXMT game uses on an ARM64 Wine (`EnvFlags.arm64DXMT`, `ARM64OwnDXMT`), shared by both settings sheets
/// and shown only when the game runs on an ARM64 Wine with DXMT chosen. Says so when Silo's build isn't installed.
struct ARM64DXMTSection: View {
    @Binding var flags: EnvFlags
    let siloBuildInstalled: Bool

    var body: some View {
        Section {
            Picker("DXMT", selection: $flags.arm64DXMT) {
                ForEach(ARM64DXMTChoice.allCases) { Text(LocalizedStringKey($0.displayName)).tag($0) }
            }
            .gamepadOption("DXMT", selection: $flags.arm64DXMT, choices: ARM64DXMTChoice.allCases)
            if flags.arm64DXMT == .silo, !siloBuildInstalled {
                Text("Silo's DXMT for ARM64 isn't installed, so the game uses this Wine's for now.")
                    .font(.caption).foregroundStyle(.orange)
            }
        } header: {
            Text("DXMT on ARM64")
        } footer: {
            Text("Silo's DXMT for ARM64 carries the same fixes as Silo's Intel DXMT (God of War's picture with FSR 2, Batman: Arkham Origins' speed, among others). This Wine's is the one CrossOver ships with it. Takes effect next launch.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// "DEP from the game's executable" (`EnvFlags.noExecFromExeOnly`, `NoExecFromExe`), shared by both settings sheets
/// and offered for 32-bit games only. Shows Silo's default for the game until the user picks a side.
struct NoExecFromExeSection: View {
    @Binding var flags: EnvFlags
    let steamAppID: Int?

    var body: some View {
        let isOn = Binding(get: { NoExecFromExe.isOn(flags, steamAppID: steamAppID) },
                           set: { flags.noExecFromExeOnly = $0 })
        Section {
            Toggle("DEP from the game's executable", isOn: isOn)
                .gamepadOption("DEP from the game's executable", isOn: isOn)
        } header: {
            Text("32-bit game")
        } footer: {
            Text("DEP (Data Execution Prevention) is Windows' protection that keeps a program's data from being run as code. Some old games ship DLLs marked as not compatible with it, and Wine then makes all of the game's memory executable — under Rosetta that makes it stutter and freeze. On, only the game's .exe decides, as on Windows. Turn it off if the game crashes. On by default for Batman: Arkham Origins. Silo's Wine only. Takes effect next launch.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// "Fast x87 math (FEX)" (`EnvFlags.fexX87ReducedPrecision`), shared by both settings sheets and offered only for a
/// 32-bit game that runs on an ARM64 Wine, where FEX translates it.
struct FEXx87Section: View {
    @Binding var flags: EnvFlags

    var body: some View {
        Section {
            Toggle("Fast x87 math (FEX)", isOn: $flags.fexX87ReducedPrecision)
                .gamepadOption("Fast x87 math (FEX)", isOn: $flags.fexX87ReducedPrecision)
        } header: {
            Text("32-bit game on ARM64")
        } footer: {
            Text("On an ARM64 Wine a 32-bit game runs under FEX, which computes the old x87 unit's 80-bit numbers in software. On, it uses 64-bit numbers instead: much faster in old games that do their math there. Turn it off if the game shows physics or graphics errors. Takes effect next launch.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The depth-fix toggle (`EnvFlags.depthFix`), shared by both settings sheets and offered for God of War only
/// (`DepthFix.offered`). Its own section, because it is a per-game workaround rather than a performance flag.
struct DepthFixSection: View {
    @Binding var flags: EnvFlags

    var body: some View {
        Section {
            Toggle("Depth fix", isOn: $flags.depthFix)
                .gamepadOption("Depth fix", isOn: $flags.depthFix)
        } header: {
            Text("Rendering")
        } footer: {
            Text("Fixes white specks on characters in God of War: the game redraws the scene with an exact depth test, which a few pixels fail on Metal. God of War only, from Steam or GOG. Works with GPTK and DXMT.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The Spider-Man 2 fix's toggle (`EnvFlags.spiderMan2Fix`), offered only for that game (`SpiderMan2Fix.appID`).
struct SpiderMan2FixSection: View {
    @Binding var flags: EnvFlags

    var body: some View {
        Section {
            Toggle("Spider-Man 2 fix", isOn: $flags.spiderMan2Fix)
                .gamepadOption("Spider-Man 2 fix", isOn: $flags.spiderMan2Fix)
        } header: {
            Text("Rendering")
        } footer: {
            Text("Fixes characters stuck in a T-pose, missing heads and the symbiote on M1–M4 Macs (macprotips' fix). Silo puts it in the bottle before each launch, never in the game's folder, and rebuilds its shaders from your copy of the game into its own folder; the first time, it downloads Microsoft's shader tools (6 MB). Turned off, it takes it all away. GPTK only.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The Uncharted fix's toggle (`EnvFlags.unchartedFix`), offered only for that game (`UnchartedFix.appID`).
struct UnchartedFixSection: View {
    @Binding var flags: EnvFlags

    var body: some View {
        Section {
            Toggle("Uncharted fix", isOn: $flags.unchartedFix)
                .gamepadOption("Uncharted fix", isOn: $flags.unchartedFix)
        } header: {
            Text("Rendering")
        } footer: {
            Text("Fixes the crash when you quit from the game's menu, and the safe-mode prompt it left for the next start: the game releases some textures one time too many, and Silo keeps them alive a moment longer so the extra release does no harm. Silo puts a small d3d12.dll of its own in the bottle before each launch, never in the game's folder, so Steam's file checks and updates don't see it; turned off, it takes it away. GPTK only.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The Forza Horizon 6 fix's toggle (`EnvFlags.forzaHorizon6Fix`), offered only for that game (`ForzaHorizon6Fix.appID`).
struct ForzaHorizon6FixSection: View {
    @Binding var flags: EnvFlags

    var body: some View {
        Section {
            Toggle("Forza Horizon 6 fix", isOn: $flags.forzaHorizon6Fix)
                .gamepadOption("Forza Horizon 6 fix", isOn: $flags.forzaHorizon6Fix)
        } header: {
            Text("Rendering")
        } footer: {
            Text("Highball's D3DMetal fixes for Forza Horizon 6 (via MetalHorizon X): no more \"graphics card not supported\" (FH205/FH206), character select no longer freezes, liveries and reflections draw right, objects D3DMetal left out come back. Silo puts a small d3d12.dll of its own in the bottle before each launch, never in the game's folder; turned off, it takes it away. GPTK only.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Controller handling for a game started from macOS Steam (`EnvFlags.disableHidraw`,
/// applied by `SteamInputControllers`). Steam games only: a manual game never runs next to macOS Steam.
struct ControllersSection: View {
    @Binding var flags: EnvFlags
    /// No launch of the game uses Silo's Wine: the DualSense options are greyed out (see `DualSenseSection`).
    var dualSenseUnavailableOnARM64 = false

    var body: some View {
        Section {
            Toggle("Disable hidraw", isOn: $flags.disableHidraw)
                .gamepadOption("Disable hidraw", isOn: $flags.disableHidraw)
        } header: {
            Text("Controllers (macOS Steam)")
        } footer: {
            Text("For games started from macOS Steam. While Steam Input handles a controller, Silo hides it from the game so the two don't drive it together, and the game gets Steam's virtual controller instead, as an Xbox controller (games that ask Steam for the controller type still show PlayStation glyphs). \"Disable hidraw\" reads every controller through SDL (Xbox glyphs), for a pad that misbehaves — use it with Steam Input off.")
                .font(.caption).foregroundStyle(.secondary)
        }
        DualSenseSection(flags: $flags, unavailableOnARM64: dualSenseUnavailableOnARM64)
    }
}

/// The DualSense options of Silo's Wine (`DualSenseOptions`), for a Steam game or a manual one with a Steam app id.
struct DualSenseSection: View {
    @Binding var flags: EnvFlags
    /// The game runs only on an ARM64 Wine (CrossOver's), whose winebus/winecoreaudio don't read Silo's pad options
    /// (Wine patches 0019–0035): the switches are greyed out with a note, and their values kept for Silo's Wine.
    var unavailableOnARM64 = false

    /// On when a colour is chosen (`EnvFlags.dualSenseLightbar`); turning it on starts from the DualSense blue.
    private var lightbarChosen: Binding<Bool> {
        Binding(get: { DualSenseOptions.lightbarHex(flags.dualSenseLightbar) != nil },
                set: { flags.dualSenseLightbar = $0 ? "000080" : "" })
    }

    /// The chosen colour, as `RRGGBB` in sRGB.
    private var lightbarColor: Binding<Color> {
        Binding(get: {
            let value = Int(DualSenseOptions.lightbarHex(flags.dualSenseLightbar) ?? "000080", radix: 16) ?? 0x80
            return Color(.sRGB, red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
                         blue: Double(value & 0xff) / 255)
        }, set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            let parts = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Int(($0 * 255).rounded()) }
            flags.dualSenseLightbar = parts.map { String(format: "%02x", min(max($0, 0), 255)) }.joined()
        })
    }

    var body: some View {
        Section {
            if unavailableOnARM64 {
                Text("Not available on ARM64 yet: the game's ARM64 Wine doesn't read these. The settings are kept for Silo's Wine.")
                    .font(.caption).foregroundStyle(.orange)
            }
            Toggle(isOn: $flags.dualSenseBluetoothAsWired) {
                Text("Bluetooth DualSense as wired")
                Text("The game reads a DualSense on Bluetooth as if it were on a cable: Sony's code in games such as UNCHARTED then reads it, with its trigger effects.")
            }
            .gamepadOption("Bluetooth DualSense as wired", isOn: $flags.dualSenseBluetoothAsWired)
            .greyedOut(unavailableOnARM64)
            Toggle(isOn: $flags.dualSenseRumbleOnActuators) {
                Text("Rumble on the HD actuators")
                Text("Over Bluetooth, the game's rumble played on the DualSense's HD actuators instead of its motors' emulation: stronger. A game's own haptics come first.")
            }
            .gamepadOption("Rumble on the HD actuators", isOn: $flags.dualSenseRumbleOnActuators)
            .greyedOut(unavailableOnARM64)
            Toggle(isOn: $flags.dualSenseAsDualShock4) {
                Text("DualSense as a DualShock 4")
                Text("For games whose Sony library knows only the PS4's pad, such as Batman: Arkham Knight: the DualSense is shown to them as a DualShock 4, with PlayStation prompts and rumble.")
            }
            .gamepadOption("DualSense as a DualShock 4", isOn: $flags.dualSenseAsDualShock4)
            .greyedOut(unavailableOnARM64)
            Toggle(isOn: lightbarChosen) {
                Text("Light bar colour")
                Text("The DualSense's light bar while the game has it: blue unless you choose a colour here. A colour the game sets itself still wins.")
            }
            .gamepadOption("Light bar colour", isOn: lightbarChosen)
            .greyedOut(unavailableOnARM64)
            if lightbarChosen.wrappedValue {
                ColorPicker("Colour", selection: lightbarColor, supportsOpacity: false)
                    .greyedOut(unavailableOnARM64)
            }
            Toggle(isOn: $flags.dualSenseAsXInput) {
                Text("DualSense as an XInput controller")
                Text("For games that read only Xbox controllers, such as TEKKEN 8: the DualSense is offered to them as one, and reported to Steam Input as a DualSense, so games that ask Steam show PlayStation prompts. The game isn't told when Steam's overlay opens (TEKKEN 8 dropped those prompts on it), so it may not pause then.")
            }
            .gamepadOption("DualSense as an XInput controller", isOn: $flags.dualSenseAsXInput)
            .greyedOut(unavailableOnARM64)
        } header: {
            Text("DualSense")
        } footer: {
            Text("For a Steam game with Steam Input off (from Steam for macOS or Silo's Steam), or a non-Steam game with a Steam app id and \"Disable hidraw\" off: then Wine reads the DualSense itself. With Steam Input on, the game gets Steam's controller and these don't apply. From MacGameFix, by Mathias Kowoll.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Controller handling for a manual game: only "Disable hidraw" (`EnvFlags.disableHidraw`), applied to the game's
/// own bottle before each launch (`SteamInputControllers.apply`, `hideSteamInputPads: false`).
struct ManualControllersSection: View {
    @Binding var flags: EnvFlags

    var body: some View {
        Section {
            Toggle("Disable hidraw", isOn: $flags.disableHidraw)
                .gamepadOption("Disable hidraw", isOn: $flags.disableHidraw)
        } header: {
            Text("Controllers")
        } footer: {
            Text("Wine reads every controller through SDL instead of reading PlayStation and Switch pads directly: Xbox button prompts, but a steadier pad for games such as God of War and Batman: Arkham Knight. Takes effect next launch.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The launch-options form section shared by both settings sheets.
struct LaunchOptionsSection: View {
    @Binding var text: String

    var body: some View {
        Section {
            TextField("Launch options", text: $text, axis: .vertical)
                .labelsHidden()
                .lineLimit(1...3)
                .multilineTextAlignment(.leading)
                .autocorrectionDisabled()
        } header: {
            Text("Launch options")
        } footer: {
            Text("Extra arguments passed to the game executable (space-separated).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A game's compiled shaders (`ShaderCache`): one row per place it was started from, with the space it takes, a
/// warning when Metal's cache is full, and a button to clear it — plus one for both. Clearing is the user's choice,
/// since the next launch from there compiles the shaders again. Placed last in both settings sheets.
struct ShaderCacheSection: View {
    /// A Steam app id, or a manual game's UUID.
    let gameID: String
    /// The game's `EnvFlags.pipelineCache` — Steam games only (the cache runs in macOS Steam launches).
    var pipelineCache: Binding<Bool>?
    /// The game starts on an ARM64 Wine, where the cache can't run yet (its loader drops `DYLD_INSERT_LIBRARIES`): the
    /// toggle is greyed out, its value kept for the Intel Wine.
    var pipelineCacheUnavailableOnARM64 = false
    /// The game's executable file names, for D3DMetal's cache (`ShaderCache.Kind.translation`).
    var executables: [String] = []
    @ViewState private var status = ShaderCache.Status.empty
    /// The caches the user asked to clear, waiting for the confirmation.
    @ViewState private var pending: Set<ShaderCache.Kind> = []
    @ViewState private var message: String?

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    private func title(_ kind: ShaderCache.Kind) -> LocalizedStringKey {
        switch kind {
        case .steam: "Launched from Steam for macOS"
        case .silo: "Launched from Silo"
        case .pipelines: "Silo's pipeline cache"
        case .translation: "D3DMetal (translated shaders)"
        }
    }

    var body: some View {
        Section {
            if let pipelineCache {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Silo's pipeline cache", isOn: pipelineCache)
                        .gamepadOption("Silo's pipeline cache", isOn: pipelineCache)
                        .greyedOut(pipelineCacheUnavailableOnARM64)
                    if pipelineCacheUnavailableOnARM64 {
                        Text("Not available on ARM64 yet: the game's ARM64 Wine starts without it. The setting is kept for Silo's Wine.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Text("Keeps the pipelines Metal had to compile — the ones its own cache didn't have, or no longer has room for — in a cache of Silo's own, and uses them at the next launch. After a macOS update it starts again, and the old one is removed by itself at the game's next launch. Launches from Steam for macOS only, GPTK only. Being tested.")
                        .font(.caption).foregroundStyle(.secondary)
                        .opacity(pipelineCacheUnavailableOnARM64 ? 0.45 : 1)
                }
            }
            if status.present.isEmpty {
                LabeledContent("Space used") { Text(size(0)) }
            }
            ForEach(status.present, id: \.self) { kind in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(title(kind))
                        Spacer()
                        Text(size(status[kind].bytes)).foregroundStyle(.secondary)
                        Button("Clear…") { pending = [kind] }
                    }
                    if status[kind].isFull {
                        Label("Full: Metal no longer keeps new shaders, so the game compiles some of them again at every launch.",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            if status.present.count > 1 || message != nil {
                HStack {
                    if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if status.present.count > 1 {
                        Button("Clear All…") { pending = Set(ShaderCache.Kind.allCases) }
                    }
                }
            }
        } header: {
            Text("Shader cache")
        } footer: {
            Text("The game's shaders as Metal compiled them, so it doesn't compile them again. Clearing frees the space; the next launch compiles them again, so it loads slower and stutters for a while. Two caches made from the same one can share part of their space on disk, so the space freed can be less than their sum. D3DMetal keeps its translation of the game's shaders by executable name, so a game with the same executable name shares it; none of these caches is removed when a game is uninstalled.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: gameID + "|" + executables.joined(separator: "|")) {
            status = ShaderCache.status(forID: gameID, executables: executables)
        }
        .confirmationDialog("Clear the shader cache?",
                            isPresented: Binding(get: { !pending.isEmpty }, set: { if !$0 { pending = [] } }),
                            titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                switch ShaderCache.clear(pending, forID: gameID, executables: executables) {
                case .cleared(let freed): message = String(localized: "Freed \(size(freed)).")
                case .nothingToClear: message = nil
                case .inUse: message = String(localized: "The game is running: quit it first.")
                case .failed(let reason): message = reason
                }
                pending = []
                status = ShaderCache.status(forID: gameID, executables: executables)
            }
        } message: {
            Text("The next launch compiles the game's shaders again: it loads slower and stutters for a while.")
        }
    }
}

extension View {
    /// An option that doesn't apply here: disabled, and visibly faded — a grouped Form on macOS barely dims a
    /// disabled switch's label (seen on device 2026-12-27).
    func greyedOut(_ off: Bool) -> some View {
        disabled(off).opacity(off ? 0.45 : 1)
    }
}
