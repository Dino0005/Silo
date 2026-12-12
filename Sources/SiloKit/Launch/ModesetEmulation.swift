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
/// Set for every game launched through Silo's host, in the same `regedit` import as the alt-loader whitelist.
public enum ModesetEmulation: Sendable {
    static let keyPath = #"HKEY_CURRENT_USER\Software\Wine\X11 Driver"#

    /// Registry lines (no `REGEDIT4` header) that turn the emulation on for the whole prefix.
    public static let regLines = "\r\n[\(keyPath)]\r\n\"EmulateModeset\"=\"y\"\r\n"
}
