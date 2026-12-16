# Silo 0.8.4

Mission Control and Cmd-Tab with full-screen games, smoother 32-bit games under Rosetta, and DXMT v0.81.

**Reinstall Wine and DXMT** (Settings → Wine and Settings → DXMT: Remove, then Install): the Mission Control mouse
fix and the new DEP option live in the new Wine build, and DXMT moves to v0.81.

## Mission Control and Cmd-Tab with full-screen games

- **A full-screen game at another resolution no longer turns Mission Control off.** Wine switched the Mac's display
  mode and captured the screen for it, so Mission Control didn't open and Cmd-Tab hid the game (it vanished from
  Stage Manager). Silo now has Wine emulate the game's resolution instead: the screen keeps its mode and the game's
  picture is scaled to it, for games started from Silo and from Steam for macOS alike. Found on Batman: Arkham Knight.
- **Mission Control frees the mouse from the game (Wine patch 0046).** A game that keeps the mouse inside its window
  (both Batmans) kept it there in Mission Control too, so no other window could be picked; and any game still reacted
  to the mouse passing over its window there (a menu selection could change). Now, while Mission Control is open,
  the mouse is free and the game ignores it; back in the game it works as before.

## DEP from the game's executable (32-bit games, Wine patch 0045)

Wine made all of a game's memory executable as soon as it loaded one DLL marked as not DEP-compatible; under Rosetta
every write to that memory traps, so such games stutter. With the new option on, only the game's `.exe` decides, as
on Windows. Off by default, on by default for Batman: Arkham Origins (its six such DLLs caused 50–80 ms hitches and
freezes of several seconds). Shown only in the settings of 32-bit games, also on Steam's Compatibility page once the
game has been launched.

## Changed

- **DXMT v0.81** (was v0.72), the version the latest CrossOver Preview bundles, with Silo's own DXMT patches on top.
- **Silo's pipeline cache cleans up after a macOS update.** It keeps one folder per macOS version and never reads the
  old one again, which stayed on disk (2 GB for TEKKEN 8). The game's first launch on the new version now removes the
  folders of earlier versions.

## Fixed

- Choosing a file from Settings (e.g. a GPTK `.dmg`) no longer leaves the Settings window behind the library.
- "Imported GPTK-…" is now translated.

## Known issues

- **Batman: Arkham Origins on DXMT:** with Geometry Detail on "DX11 Enhanced" (tessellation) the snow on the ground
  is drawn black. Use "High".
- **The Windows Steam in the bottle still doesn't vibrate with Steam Input on.** Steam for macOS does. For a game in
  Silo's Windows Steam, turn Steam Input off and use the DualSense options in its settings — or turn on
  **Use Steam for macOS in Silo**.
- **UNCHARTED with Steam Input on:** while a button hint is on screen, the DualSense touchpad opens the game's
  settings instead of the journal. Press **J** on the keyboard, or press the touchpad again once the hint is gone.
