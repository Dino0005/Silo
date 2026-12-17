# Silo 0.8.5

Two fixes for changes outside Silo: Steam for macOS's update of December 14 changed its app cache, and macOS 27.3
moved the permission "Steam (Silo)" needs for the DualSense.

**Coming from 0.8.3 or earlier? Reinstall Wine and DXMT** (Settings → Wine and Settings → DXMT: Remove, then
Install). Silo 0.8.4 came with a new Wine build (Mission Control mouse fix, DEP option for 32-bit games) and DXMT
v0.81; 0.8.5 adds nothing new to either. If you already reinstalled them for 0.8.4, there is nothing to do.

## Steam for macOS changed its app cache

Steam's update of December 14 keeps the information about your apps in 256 files
(`appcache/appinfo/appinfo_00.vdf` … `appinfo_ff.vdf`, a new format) instead of the single `appinfo.vdf`. Silo
couldn't read it, so:

- the **Compatibility page** and the **Apple / Windows library filters** disappeared from Steam for macOS;
- the guard could no longer protect Windows games installed or updated from then on, so Steam for macOS could treat
  them as missing and delete them.

Silo now reads and edits the new cache (each file checked the way Steam checks it) as well as the old one, and reads
the Windows Steam in the bottle in either layout too. Games protected before the update stayed protected: Steam
carried Silo's changes over. Checked on device: Steam accepts the files Silo writes and keeps them after it quits.

## macOS 27.3 moved the permission of "Steam (Silo)"

Steam gets the permission it needs to create the controller your games use from "Steam (Silo)". macOS 27.3 moved it
to **Privacy & Security → System & App Protection Override** and no longer asks for it, so after updating macOS the
DualSense could stop working through Steam Input without any sign why (Steam still saw the controller: the PS button
opened its overlay, but the game got nothing).

Silo now checks the permission when it starts, and when you turn on Steam for macOS. If it is missing, a window
explains how to add it:

1. **Open System Settings** opens "System & App Protection Override".
2. Click **+** under the list and choose "Steam (Silo)" under "Recently Requested".
3. Choose **Override System Protections**, confirm macOS's 5 requests, then **Allow System & App Protection
   Override**. "Choose App" is not enough: macOS then counts the app as allowed, but the controller still doesn't
   work.

The window closes by itself once the permission is on. Then quit Steam and open it again from Silo or from
"Steam (Silo)".

## Known issues

- **Batman: Arkham Origins on DXMT:** with Geometry Detail on "DX11 Enhanced" (tessellation) the snow on the ground
  is drawn black. Use "High".
- **The Windows Steam in the bottle still doesn't vibrate with Steam Input on.** Steam for macOS does. For a game in
  Silo's Windows Steam, turn Steam Input off and use the DualSense options in its settings — or turn on
  **Use Steam for macOS in Silo**.
- **UNCHARTED with Steam Input on:** while a button hint is on screen, the DualSense touchpad opens the game's
  settings instead of the journal. Press **J** on the keyboard, or press the touchpad again once the hint is gone.
