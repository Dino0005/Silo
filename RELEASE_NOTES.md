# Silo 0.8.8

A small fix for updating Silo itself. No Wine or DXMT reinstall: if you reinstalled Wine for 0.8.7, there is nothing
to do.

## Fixed

- **No more crash report after every update.** After an update, Silo's native-Steam guard restarts with the new
  version, and macOS used to kill that restart (“Launch Constraint Violation”, with a crash report and often the
  “can run in the background” notice) before launchd brought the guard back. The guard now registers itself again with
  macOS, which starts the new version cleanly. The fix lives in the guard that is already running, so it takes
  effect from the next update: updating from 0.8.7 to 0.8.8 can still show the crash report one last time.

## Known issues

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
