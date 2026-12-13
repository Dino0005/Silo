import Foundation

/// "DEP from the game's executable" (`EnvFlags.noExecFromExeOnly`, Silo Wine patch 0045): which games have it on.
///
/// Wine makes ALL of a process's memory executable as soon as it loads one DLL without the NX_COMPAT flag; Windows
/// takes a 32-bit process's DEP from the .exe alone. Under Rosetta every write to executable memory traps, so a game
/// shipping such DLLs stutters. Off by default — a DLL that really runs code out of data would crash with it — and on
/// by default only for the games where it was measured to help. A 64-bit process can't turn DEP off in Wine anyway,
/// so the option is offered for 32-bit games only.
public enum NoExecFromExe {
    /// Steam app ids it is on by default for: Batman: Arkham Origins (2026-12-12: six such DLLs; hitches and
    /// multi-second freezes gone with their flag set by hand).
    public static let defaultOnAppIDs: Set<Int> = [209_000]

    /// Whether it is on for a game: the game's own choice, else Silo's default for it.
    public static func isOn(_ flags: EnvFlags, steamAppID: Int?) -> Bool {
        flags.noExecFromExeOnly ?? steamAppID.map(defaultOnAppIDs.contains) ?? false
    }

    /// `flags` with the default resolved, so `EnvFlags.environment` and the host's environment emit it.
    public static func resolved(_ flags: EnvFlags, steamAppID: Int?) -> EnvFlags {
        var flags = flags
        flags.noExecFromExeOnly = isOn(flags, steamAppID: steamAppID)
        return flags
    }
}
