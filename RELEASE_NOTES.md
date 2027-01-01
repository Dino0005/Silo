# Silo 0.9.0

A fix for the Steam for macOS guard. No new Wine or DXMT this time: nothing to reinstall.

## Fixed

- **The Steam for macOS guard could stay off after a Silo update.** The guard keeps stock Steam for macOS from
  deleting your Windows games. It restarts itself with each new version of Silo, and macOS sometimes refused that
  restart because the old one hadn't been fully removed yet: the guard then stayed off until Silo set it up again.
  Now the restart tries again for a few seconds, and Silo checks, when it opens and a minute later, that the guard is
  running, and starts it again if not. The update to this version is covered too: Silo opens after it and brings the
  guard back if its restart failed.

## Known issues

- **ARM64 Wine is experimental.** It needs a licensed CrossOver Preview installed. On it the DualSense options and
  Silo's pipeline cache are not available (greyed out with a note).
- macOS can still show **“Silo can run in the background”** once at login after updates: Silo is signed ad hoc,
  so each version looks like a new item to macOS.
- **Forza Horizon 6 can crash at random moments** while **Advertise AVX (Rosetta)** is on. If it does, turn it off in
  the game's settings (Performance).
- **Forza Horizon 6 can still stutter briefly in races.** The game's copy protection keeps Rosetta retranslating code;
  Silo's fixes reduce it, but how much depends on the Mac. They were tested on an M3 Pro and are likely more effective
  on newer chips such as the M5.
- **Forza Horizon 6** shows “Unable to detect the graphics driver version” (FH302) at start. It is only a warning:
  choose **Don't show again** and play.
- **Batman: Arkham Origins on DXMT:** with Geometry Detail on “DX11 Enhanced” (tessellation) the snow on the ground
  is drawn black. Use “Normal”.
- **The Windows Steam in the bottle still doesn't vibrate with Steam Input on.** Steam for macOS does. For a game in
  Silo's Windows Steam, turn Steam Input off and use the DualSense options in its settings — or turn on
  **Use Steam for macOS in Silo**.
- **UNCHARTED with Steam Input on:** while a button hint is on screen, the DualSense touchpad opens the game's
  settings instead of the journal. Press **J** on the keyboard, or press the touchpad again once the hint is gone.
