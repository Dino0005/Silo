# Silo 0.8.3

Copy protection under Rosetta, 32-bit DirectX 11 games at full speed on DXMT, DualSense haptics in Marvel's
Spider-Man 2, and controller navigation in a game's details.

**Reinstall Wine and DXMT** (Settings → Wine and Settings → DXMT: Remove, then Install): most of this release lives
in the new builds of both.

## Copy protection under Rosetta (Wine patches 0038–0041)

Silo's Wine makes Rosetta's CPU look like the one copy protection such as Denuvo checks for — the CPUID bits it
expects, CLWB/RDPID emulated, execution breakpoints, the Windows report of a non-canonical address, the `cpuid`
Rosetta skips after self-modifying code — so those games can start. Written by Hrava and Mathias Kowoll (MacGameFix).
On for every game; a new per-game switch, **Copy protection → Rosetta CPU fixes** (also on Steam's Compatibility
page), turns them all off for a game that misbehaves with them. Wine patch 0042 adds MacGameFix's fix for a timer set
to a practically infinite time, which used to fire at once (found on Forza Horizon 6).

## 32-bit DirectX 11 games on DXMT (DXMT patch 0007)

A 32-bit game can't reach Metal's own memory, so DXMT hands Metal memory of its own, and the first touch of each
page after that stalled for tens of milliseconds. Batman: Arkham Origins went from about 4 to about 120 fps in
DirectX 11 on an M3 Pro. If you had set `-d3d9` as a workaround, it can go.

## DualSense

- **HD haptics in Marvel's Spider-Man 2 with Steam Input off (Wine patch 0043).** Sony's pad library read the
  container of the wrong device — a Steam virtual pad or an earlier cable connection still in the bottle — so the
  game never found the pad's audio output and didn't vibrate. Wine now lists only present devices, as on Windows;
  the haptics play over Bluetooth too. Likely helps other games built on Sony's PC SDK.
- **Controller navigation in a game's details** (Y / △ from the Dashboard): the D-pad or the left stick moves between
  the buttons, A / ✕ presses the highlighted one, B / ◯ closes. Uninstall and Remove are left out on purpose: they
  ask for a confirmation a controller can't answer. The details' **Done** button is now **Close**.
- The **Options** button of a PlayStation controller in the button hints now has its three short lines above the pill,
  as on the pad.

## Fixed

- **A full-screen game no longer stays on top after Cmd-Tab (Wine patch 0044).** The other app was active but hidden
  behind the game (Batman: Arkham Origins and Arkham Knight); the game now drops behind it and comes back to full
  screen when you return.
- **No black start for the first video after a Wine install.** GStreamer catalogued its plugins in the middle of the
  first video a game played (FATAL FURY's intro stayed black behind its sound, then ran late). Silo now builds that
  catalogue in the background right after installing Wine, for DXMT games' copy of Wine too.
- **Less CPU work per frame in games started from Steam for macOS:** Silo's fix for Steam's overlay no longer looks up
  the caller of every render pass.
- **UNCHARTED: The Lost Legacy** now runs as the game too: its name and icon in the Dock and Stage Manager, and it
  comes to the front instead of staying behind Steam.
- **God of War:** no more white specks on the brambles that block chests (Depth fix).
- **The UNCHARTED and Spider-Man 2 fixes no longer touch the game's folder:** their `d3d12.dll` now goes in the
  bottle, so Steam's file checks and updates never meet a file the game didn't ship. The first launch tidies up what
  an older Silo left there.
- **A game's details** no longer flicker under the pointer, and show a scroll bar only when there is something to
  scroll.
- **Recently Played** lists every game: one never started sits at the end, marked "Never played".

## Known issues

- **Batman: Arkham Origins on DXMT:** with Geometry Detail on "DX11 Enhanced" (tessellation) the snow on the ground
  is drawn black. Use "High".
- **The Windows Steam in the bottle still doesn't vibrate with Steam Input on.** Steam for macOS does. For a game in
  Silo's Windows Steam, turn Steam Input off and use the DualSense options in its settings — or turn on
  **Use Steam for macOS in Silo**.
- **UNCHARTED with Steam Input on:** while a button hint is on screen, the DualSense touchpad opens the game's
  settings instead of the journal. Press **J** on the keyboard, or press the touchpad again once the hint is gone.
