# Silo 0.8.0

The DualSense, properly: over Bluetooth as if on a cable, rumble on its HD actuators, trigger effects, the light bar,
and PlayStation prompts in more games. Also: God of War's grass drawn right with the depth fix.

## Reinstall Wine first

The DualSense support is in Silo's Wine, which was rebuilt under the same name. In **Settings → Wine**, click
**Remove** on `wine-cx-26.3.0`, then **Install** — without removing it first, Silo sees it as already installed.
Then check that `wine-cx-26.3.0` is the Wine selected there: while it was removed, Silo may have switched to another
one you have, such as one imported from CrossOver. DXMT and GPTK don't change.

The first launch of each game after the reinstall can be slower: Wine updates the game's bottle, and the first video
can stay black for a few seconds behind its sound while GStreamer catalogues its plugins again. From the second launch
on, it's as before.

## DualSense

[MacGameFix](https://github.com/MathiasKowoll/MacGameFix)'s DualSense modules, by Mathias Kowoll, are now part of
Silo's Wine. They work when Wine reads the pad itself: a Steam game with **Steam Input off** (from Steam for macOS or
Silo's Steam), or a non-Steam game. Nothing changes for a game until its options say so.

A game's settings have a new **DualSense** section, also on the Compatibility page in Steam for macOS:
- **Bluetooth DualSense as wired** (on by default): the game reads a DualSense on Bluetooth as if it were on a cable,
  so Sony's code in games such as UNCHARTED reads it, with its trigger effects. Before, UNCHARTED saw the pad over
  Bluetooth but got no input from it.
- **Rumble on the HD actuators**: over Bluetooth, the game's rumble is played on the DualSense's HD actuators instead
  of an emulation of its motors: stronger.
- **DualSense as a DualShock 4**: for games whose Sony library knows only the PS4's pad. Batman: Arkham Knight (GOG)
  now reads the DualSense, with PlayStation prompts and rumble.
- **Light bar colour**: the light bar while the game has the pad. A colour the game sets itself wins; otherwise it's
  blue, or the colour you choose here. A game that writes black no longer turns the bar off.
- **DualSense as an XInput controller**: for games that read only Xbox controllers, such as TEKKEN 8. The DualSense is
  offered to them as one, and reported to Steam Input as a DualSense, so TEKKEN 8 shows PlayStation prompts — with
  Steam Input off as well as on, and after Steam's overlay too.

Verified with Steam Input off: UNCHARTED and The Last of Us Part II read the DualSense over Bluetooth with trigger
effects and rumble.

Non-Steam games get these options too when they have a Steam app id (set for their artwork), and **Disable hidraw**
(settings → Controllers), applied to the game's own bottle at launch. With it off, God of War (GOG) gets PlayStation
prompts and rumble over Bluetooth.

## Fixed

- **God of War: grass, leaves and branches drawn right with the depth fix.** The fix that removes the white specks on
  Kratos and the rocks now changes the depth test only where it is needed: the characters and small objects (stencil
  references 0x01 and 0x03, as measured by MacGameFix) and solid objects such as rocks, not the two-sided grass and
  leaf cards, which it used to draw as solid shapes near the camera. It works the same way on DXMT as on D3DMetal, and
  switching it off on DXMT really switches it off.
- **A first launch that couldn't start the game's own app no longer hangs.** When the app that carries a game's icon
  fails to start, Silo tries once more before launching without it, and the game's log says why.
- Before a launch, updating Steam Input's controllers no longer takes a Bluetooth DualSense away from Steam for a few
  seconds.
- A game's open log window follows its next launch instead of staying on the previous one, and *Wine Config…* in a
  game's menu stays disabled until Wine is set up. Both are Mikael Hug's fixes in upstream Silo.

## Known issues

- **No rumble with Steam Input on.** Since Steam's mid-November update, no game vibrates while Steam Input drives the
  controller, over Bluetooth or the cable, from Steam for macOS or the Windows Steam in the bottle. Wine sends the
  rumble to Steam's virtual controller, but Steam doesn't pass it on to the pad, as in Valve's own open report about
  DualSense rumble. Until Steam fixes it, turn Steam Input off for the game and use the DualSense options above.
- **UNCHARTED with Steam Input on:** while a button hint is on screen, the DualSense touchpad opens the game's
  settings instead of the journal. Press **J** on the keyboard, or press the touchpad again once the hint is gone.
