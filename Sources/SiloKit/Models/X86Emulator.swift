import Foundation

/// Which x86 emulator an imported ARM64 Wine runs a game's x86_64 code with (`ManualGame.x86Emulator`).
///
/// CrossOver Preview 27's ARM64 Wine ships two: CodeWeavers' FEX build (`xtajit64.dll`, its default) and Apple's
/// CrossArchitecture (`lib/apple_crossarchitecture`), picked per process by `CX_X86_EMULATOR` (`cxcompatdb`'s
/// `set_x86_emulator`). CrossArchitecture on macOS 27 needs the process started with 4 KB pages
/// (`posix_spawnattr_set_4k_page_size_np`): with the default 16 KB it hangs, "CrossArchitecture error: ulock_wait
/// failure: 105" (measured 2026-12-20; with 4 KB an x86_64 `cmd.exe` and a child it started both ran, with
/// `CrossArchitecture.framework` loaded and no FEX). NotProton does the same.
public enum X86Emulator: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case fex
    case crossArch

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fex: "FEX"
        case .crossArch: "CrossArchitecture (Apple)"
        }
    }

    /// The `CX_X86_EMULATOR` value, or nil to leave the Wine's default (FEX).
    public var cxValue: String? {
        switch self {
        case .fex: nil
        case .crossArch: "crossarch"
        }
    }

    /// Whether the game has to be started with 4 KB pages.
    public var needs4KPages: Bool { self == .crossArch }

    /// The `WINEDLLOVERRIDES` entry a game launch on this emulator adds: none on FEX; on CrossArchitecture Wine's
    /// crash debugger is turned off. Measured 2026-12-25 on UNCHARTED (its known crash at quit): on FEX
    /// `winedbg --auto` wrote its report into the game log and ended by itself; on CrossArchitecture it hung with its
    /// console window open, the game never ended, and only `kill -9` cleared the bottle. Without a debugger to start,
    /// Wine ends the crashed process. FEX keeps winedbg — its report in the log is wanted (user, 2026-12-21/25).
    public var crashDebuggerOverride: String? { self == .crossArch ? "winedbg.exe=d" : nil }
}

extension EnvFlags {
    /// Appends `entry` to the user's own `WINEDLLOVERRIDES` (`extra`), which the launch places after the backend's set.
    mutating func appendDLLOverride(_ entry: String?) {
        guard let entry, !entry.isEmpty else { return }
        let existing = extra["WINEDLLOVERRIDES"] ?? ""
        extra["WINEDLLOVERRIDES"] = existing.isEmpty ? entry : existing + ";" + entry
    }
}
