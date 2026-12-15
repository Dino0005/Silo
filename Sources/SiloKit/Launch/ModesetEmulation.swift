import Foundation

/// Makes Wine **pretend** a game's display-mode changes instead of switching the Mac's display.
///
/// A full-screen game that asks for a resolution other than the desktop's made winemac.drv switch the real
/// display mode, and to do that it captures every display (`CGCaptureAllDisplays`, `cocoa_app.m` `setMode:`).
/// While displays are captured macOS turns off Mission Control and its own Cmd-Tab; Wine then handles Cmd-Tab
/// itself by hiding the game (`handleCommandTab` → `[NSApp hide:]`), and a hidden app drops out of Stage Manager
/// and Mission Control. Measured on Batman: Arkham Knight, 2026-12-12: exclusive full screen at a non-desktop
/// resolution → F3 did nothing, Cmd-Tab showed the desktop and the game vanished from Stage Manager.
///
/// Wine 11's win32u already has the cure: `EmulateModeset` (`dlls/win32u/sysparams.c`) reports the requested
/// mode to the game without ever setting it, so nothing is captured and the game's swap chain is scaled to the
/// screen. Same game with it on (user, 2026-12-12): exclusive full screen at another resolution, F3 and Cmd-Tab
/// work and the picture fills the screen. win32u reads it from `HKCU\Software\Wine\X11 Driver` for every
/// driver, the Mac one included — the key name is historical.
///
/// Set for every game launched through Silo's host, in the same `regedit` import as the alt-loader whitelist; a
/// launch from Steam for macOS through the game's own app (`GameAppLoader`) has no host, so it calls `ensure`.
public enum ModesetEmulation: Sendable {
    static let keyPath = #"HKEY_CURRENT_USER\Software\Wine\X11 Driver"#

    /// Registry lines (no `REGEDIT4` header) that turn the emulation on for the whole prefix.
    public static let regLines = "\r\n[\(keyPath)]\r\n\"EmulateModeset\"=\"y\"\r\n"

    /// Whether a prefix's `user.reg` already has the emulation on. Wine writes HKCU's keys relative to the user
    /// and with doubled backslashes: `[Software\\Wine\\X11 Driver] <timestamp>`, then `"EmulateModeset"="y"`.
    public static func isSet(userReg: String) -> Bool {
        var inKey = false
        for raw in userReg.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inKey = line.lowercased().hasPrefix(#"[software\\wine\\x11 driver]"#)
            } else if inKey, line.lowercased() == #""emulatemodeset"="y""# {
                return true
            }
        }
        return false
    }

    /// Turns the emulation on in `prefix` unless it already is: one `regedit` import, skipped (no Wine process
    /// at all) when `user.reg` already has it. Returns a line for the launch log.
    public static func ensure(prefix: URL, wine: URL, syncMode: SyncMode, runner: ProcessRunning,
                              fileManager: FileManager = .default) async -> String {
        let userReg = (try? String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)) ?? ""
        if isSet(userReg: userReg) { return "display modes: emulated (already set)" }
        let name = "silo-modeset.reg"
        let file = prefix.appendingPathComponent("drive_c/\(name)")
        guard (try? ("REGEDIT4\r\n" + regLines).write(to: file, atomically: true, encoding: .utf8)) != nil else {
            return "display modes: could not write the registry file"
        }
        let result = try? await runner.run(
            executable: wine, arguments: ["regedit", "/S", "C:\\\(name)"],
            environment: Silo.syncWineEnvironment(prefix: prefix, wine: wine, syncMode: syncMode),
            currentDirectory: prefix)
        try? fileManager.removeItem(at: file)
        return result?.succeeded == true ? "display modes: emulated (set now)" : "display modes: registry import failed"
    }
}
