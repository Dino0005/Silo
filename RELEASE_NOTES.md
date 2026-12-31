# Silo 0.8.9

CrossOver Preview's Wine, including its ARM64 Wine (experimental), a Wine per manual game, and new Wine fixes.

**Reinstall Wine** (Settings → Wine: Remove, then Install): this release comes with a new Wine build (patches
0056–0061). **Reinstall DXMT** too (Settings → DXMT: Remove, then Install) if you haven't since 2026-12-25: the
rebuilt `dxmt-v0.81-cx26.3.0` makes God of War faster with upscaling on.

## Added

- **Wine from CrossOver Preview.** Settings → Wine imports the Wine of an installed CrossOver Preview as well as
  CrossOver's, from your own licensed copy; a licence notice comes before every import. Its GStreamer 1.28.4 gets its
  own libav add-on, so game videos play.
- **ARM64 Wine (experimental).** A game can run on CrossOver Preview's ARM64 Wine instead of the Intel one, chosen per
  game (a manual game's settings; for a game from Steam for macOS, its game settings or Steam's compatibility page),
  with its own x86 emulator: FEX, with fast x87 math for 32-bit games, or Apple's CrossArchitecture. Each game runs in
  its own copy of the Wine app, with its name and icon in the Dock. DXMT games use Silo's own DXMT for arm64 (64- and
  32-bit) or the Wine's, with MetalFX and DLSS. Games from Steam for macOS reach Steam through Silo's ARM64 Steam
  bridge, downloaded with the Wine release; games that need Media Foundation get a bottle of their own. Windows Steam
  can run on the ARM64 Wine too, in its own bottle, and its games follow it there.
- **A Wine per manual game.** A manual game can use any installed Wine; its Wine tools and Run Program use that Wine
  and the game's bottle. Removing a game or a Wine also removes the copies and bottles made only for it.

## Fixed

- **DualSense haptics in RE Engine games** (Resident Evil Requiem; by the same lookup PRAGMATA and Monster Hunter
  Wilds) with Steam Input off: they found no DualSense output and played the vibration through the Mac's speakers
  (Wine patch 0061).
- **Fewer random crashes and hangs** (Wine patches 0056–0060, from MetalHorizon X): the wineserver no longer dies on a
  window being destroyed; XAudio2 with no sound output at that moment no longer crashes the game later (Forza Horizon
  6 at the end of a film); msync no longer lets an ending thread close one of the game's files, and wakes only the
  threads that can go on.
- **Settings → Wine and Settings → DXMT download the right package**, never one meant for ARM64 Wines.
- **MetalFX upscaling under DXMT works again for Unreal Engine 3 games** such as Batman: Arkham Knight.
- **Stop All Bottle Processes** also ends processes left behind by a wineserver that died.
- **"Launching…" lasts until the game's window is on screen**, and the toolbar's Steam logo fades with the window when
  Silo is not the active app.

## Changed

- **God of War on DXMT is faster with upscaling on** (about 16.7 → 14.1 ms of GPU time per frame with DLSS
  Performance, picture unchanged), once DXMT is reinstalled.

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
