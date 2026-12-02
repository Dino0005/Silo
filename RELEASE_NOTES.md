# Silo 0.8.1

Rumble with Steam Input on, in Steam for macOS, and the DualSense options that 0.8.0 left out of Steam's Compatibility
page. No Wine, DXMT or GPTK change: nothing to reinstall.

## Rumble with Steam Input on

Since Steam's mid-November update, no game vibrated while Steam Input drove the controller: Steam's virtual controller
dropped the game's rumble. In Steam for macOS, Silo's library inside Steam now passes it on to the physical controller,
as [NotProton](https://github.com/NotProtonNot/NotProton) 1.2.9 does — its Steam Input haptics code, by NotProtonNot,
ported into Silo. Verified with a DualSense on TEKKEN 8 and UNCHARTED.

It works when Steam for macOS is started by Silo or by **Steam (Silo)**: quit Steam once after updating and open it
again from there.

## Compatibility page

**DualSense as a DualShock 4** and the **light bar colour** are now on the Compatibility page in Steam for macOS too,
as in the game's settings in Silo. 0.8.0 had them only in Silo.

## Fixed

- **No more crash report after an update.** The background helper that watches Steam for macOS restarted itself the
  moment Silo was replaced, and since 2026-12-02 macOS stops an app started that soon after being copied, which showed
  a crash report (the helper came back by itself 10 seconds later). It now waits until the new copy has settled.
- **After a Wine reinstall, only the first video of the first game waits for GStreamer**, not every game's: its plugin
  catalogue is kept once per Wine instead of once per bottle.
- A title with a hyphen no longer wraps in the middle of a word when there is room ("Marvel's Spider-" over "Man
  Remastered" in the Icons view).

## Known issues

- **The Windows Steam in the bottle still doesn't vibrate with Steam Input on.** The fix above works inside Steam for
  macOS only. For a game in Silo's Windows Steam, turn Steam Input off and use the DualSense options in its settings.
- **UNCHARTED with Steam Input on:** while a button hint is on screen, the DualSense touchpad opens the game's
  settings instead of the journal. Press **J** on the keyboard, or press the touchpad again once the hint is gone.
