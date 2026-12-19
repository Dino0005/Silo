# Silo 0.8.6

Forza Horizon 6 runs in Silo: it starts, plays smoothly under Rosetta, keeps your Xbox sign-in and speaks your Mac's
language.

**Reinstall Wine** (Settings → Wine: Remove, then Install). This release comes with a new Wine build (patches
0047–0054 and lsteamclient 0005, all for Forza Horizon 6); without it the game closes as soon as its window opens.
DXMT is unchanged: if you reinstalled it for 0.8.4, there is nothing to do.

## Forza Horizon 6

Most of this work comes from others, and Silo brings it together: **Highball** (Gauthier Piarrette),
**MetalHorizon X** and **MacGameFix**.

**In Wine** (new Wine build):

- the game no longer closes as soon as its window opens (FHE21);
- no crash in the first minute (Wine's `concrt140`);
- the Xbox sign-in is kept between launches;
- no false “87 GB of 32 GB used” low-memory warning;
- spatial audio in the right order, and online play;
- **no more regular hitches under Rosetta**: the game's copy protection keeps Rosetta retranslating code, and
  MetalHorizon's pacer and MacGameFix's exception chain smooth that out. Both act only in `forzahorizon6.exe`;
- **the menu follows your Mac's language.** Steam lists only English for the game, so Wine was set to English and the
  game came up in English everywhere; it now picks its language from the system, as on Windows.

**The Forza Horizon 6 fix** (on by default, in the game's settings and on Steam's Compatibility page; GPTK only):
Highball's D3DMetal shim as a small `d3d12.dll` Silo puts in the bottle before each launch, never in the game's
folder.

- no more “graphics card not supported” (FH205/FH206);
- character select no longer freezes;
- liveries and reflections draw right, and objects D3DMetal left out come back;
- **the building walls have their colour again** instead of black and glossy (Metal mishandles tiny compressed sparse
  textures; Silo now creates those as ordinary ones).

## Also

- **Artwork for games installed from Steam for macOS:** Silo now also reads that client's library cache, so newer
  games (Forza Horizon 6) show their logo instead of their name.
- **Dark title logos on the Dashboard** get a light halo instead of the dark shadow, so they no longer vanish into the
  background.

## Known issues

- **Forza Horizon 6** shows “Unable to detect the graphics driver version” (FH302) at start. It is only a warning:
  choose **Don't show again** and play.
- **Batman: Arkham Origins on DXMT:** with Geometry Detail on “DX11 Enhanced” (tessellation) the snow on the ground
  is drawn black. Use “High”.
- **The Windows Steam in the bottle still doesn't vibrate with Steam Input on.** Steam for macOS does. For a game in
  Silo's Windows Steam, turn Steam Input off and use the DualSense options in its settings — or turn on
  **Use Steam for macOS in Silo**.
- **UNCHARTED with Steam Input on:** while a button hint is on screen, the DualSense touchpad opens the game's
  settings instead of the journal. Press **J** on the keyboard, or press the touchpad again once the hint is gone.
