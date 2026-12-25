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
}
