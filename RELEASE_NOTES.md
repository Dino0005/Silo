# Silo 0.8.7

Steam keeps working on macOS 27.3, and a few fixes around it.

**Reinstall Wine** (Settings → Wine: Remove, then Install). This release comes with a new Wine build (patch 0055);
without it, the bottle's Windows Steam can stop loading its window on macOS 27.3. DXMT is unchanged: if you
reinstalled it for 0.8.4, there is nothing to do.

## Fixed

- **Steam on macOS 27.3** (Wine patch 0055). On 27.3 a connection can be handed back before macOS has picked its
  local port. Wine read the address once and kept port 0, so the Windows Steam in the bottle saw its own connections
  on port 0 and its window could refuse to load (errors 0x3008, 0x3016, 0x3136 — the same bug hits CrossOver 26.3).
  Wine now reads the port again once the connection is up. Measured on macOS 27.3.1: 8 of 8 connections on the right
  port, 0 of 8 without the patch.
- **DualSense Options glyph under macOS 27.3:** the Save/Settings hint shows the Options button again (27.3 names it
  with a symbol the system doesn't have).
- **No second “Steam” in the Dock after Steam updates itself:** the host Silo had started for it no longer waits
  5 minutes there.

## Changed

- **What's New opens at launch when an update is waiting**, with **Update Now** next to Close, so you read about a
  Wine or DXMT reinstall before updating. This starts with the next update after this one. Update Now shows the
  download percentage, then Installing…, until Silo relaunches; if a game is running, it stays open and tells you why
  it can't update yet.

## Known issues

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
