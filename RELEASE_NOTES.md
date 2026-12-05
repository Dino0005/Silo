# Silo 0.8.2

A console-style **Dashboard** for the library, played with a controller; a **Recently Played** filter; and an option to
send the library's Steam games to **Steam for macOS**. No Wine, DXMT or GPTK change: nothing to reinstall.

## Dashboard

A fourth layout (Filter menu → Tile Style → **Dashboard**): the library as a console home screen. A row of portrait
covers across the top; the selected game's Steam artwork fills the window, with its logo, tags, Play, the store
description beside them and "Last played" under Play. Silo remembers the selected game. The window turns dark while
the Dashboard is on; the other layouts keep the system's appearance.

## Controller

In the Dashboard, a controller drives the library:

- **D-pad or left stick** to browse (held, it keeps going), **A / ✕** to play, **Y / △** for the game's details,
  **Menu / Options** for its settings, **B / ◯** to close them.
- **In a game's settings**, the D-pad moves between switches and pickers, A or left/right change them, Options saves.
  Text fields, the light bar colour and the buttons that open panels still need the keyboard or the mouse.
- The controller's **battery** and its own button hints (PlayStation or Xbox) are shown at the foot.

Silo only reads the controller while it's the frontmost app, so a running game never moves the library behind it.

## Recently Played

A new filter for every layout (Filter menu → **Recently Played**): only the games played at least once, the most
recent first — from Silo's own record or Steam's, whichever is later. Back in Silo after playing from Steam for macOS,
the list is already up to date.

## Use Steam for macOS in Silo

Settings → Steam for macOS → **Use Steam for macOS in Silo**, once Steam for macOS is on. Silo's Windows Steam and
Steam for macOS share one library, so with this on **Play**, the **Steam** button and **Uninstall** in Silo's library
all go through Steam for macOS — Cloud saves, playtime, the overlay and Steam Input included — and the game's own
settings in Silo still apply. With Steam closed, Silo opens **Steam (Silo)**, waits until Steam has finished signing
in (Steam refuses a game sent any earlier), then starts the game.

## Changed

- **The Media Foundation tab shows both bottles** — Steam for Windows's and, once created, Steam for macOS's — as
  Ready or Needs repair, with **Repair** when one needs it. Rebuilding is gone: it lost the bottle's Steam sign-in and
  the saves not on Steam Cloud.
- **A Steam game's Sync setting says where it applies.** With Steam for macOS off it shows "MSync", the only mode
  Silo's Windows Steam uses; with it on, the picker stays and says it applies when the game starts from Steam for macOS.

## Fixed

- **Media Foundation videos black again after reinstalling Wine** (as 0.8.0 asked): Wine had put its own MP4 reader
  back. Before a game starts in a Media Foundation bottle, Silo now notices and repairs the bottle first, keeping it.
  The first start after a Wine change takes about a minute longer.
- **"OS Error 260" on a game moved from NotProton to Silo** in Steam for macOS: NotProton's settings left in the game's
  launch options (`NAME=value %command%`) are now removed for the games on Silo's tool; the game's own arguments stay.

## Known issues

- **The Windows Steam in the bottle still doesn't vibrate with Steam Input on.** Steam for macOS does (0.8.1). For a
  game in Silo's Windows Steam, turn Steam Input off and use the DualSense options in its settings — or turn on
  **Use Steam for macOS in Silo**.
- **UNCHARTED with Steam Input on:** while a button hint is on screen, the DualSense touchpad opens the game's
  settings instead of the journal. Press **J** on the keyboard, or press the touchpad again once the hint is gone.
