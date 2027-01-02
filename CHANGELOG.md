# Changelog

This fork's history. It was forked from [mikaelhug/Silo](https://github.com/mikaelhug/Silo) at upstream
**0.4.1** (released 2026-07-14), and it starts at 0.5.0, the fork's first release; anything up to 0.4.1
belongs to upstream. Upstream's later releases (0.4.2 onwards) are not part of this history.

Upstream commits are integrated selectively — each one judged on its own, several deliberately left out
(DXVK is irrelevant to a library with no DirectX 9 titles). Where a port diverges from upstream's version,
the commit message says why.

## Unreleased

### Fixed
- **God of War: the far background was drawn in blocks with the depth fix on.** The sky and distant mountains
  (behind rocks, through arches) showed square blocks. The part of the fix that cleans the rocks now applies only to
  the rocks' own shaders, so the background stays clean and the rocks keep no white specks.
- **Stopping a game from macOS Steam no longer closes another game running in the same bottle.** When a game
  ignores the quit request, Silo force-closes it and used to shut its whole bottle down too, which also closed any
  other Silo game open in that bottle. Now the bottle is shut down only if no other game is running in it; otherwise a
  game that ignores the quit request stays open and is closed from its own menu or with Force Quit.
- **Games that walk a Concurrency::concurrent_queue no longer stop on a missing Wine function.** Wine never implemented
  the queue's iterator, and swapping two queues did nothing; a program that used either crashed or silently kept the
  wrong contents (Forza Horizon 6 showed its FHE21 crash). Both are now in Wine (patch 0063). **Needs the Wine
  reinstalled** once the new Wine build is out.
- **God of War: leaves drawn as solid cards with an ARM64 Wine on DXMT.** An old all-draws depth change in Silo's
  DXMT, replaced long ago by the depth fix, was still switched on for the game when it ran on an ARM64 Wine. Silo now
  switches it off there too, and the next DXMT build no longer carries it at all.
- **Forza Horizon 6 crashes less often while loading on Apple-Silicon Macs with more than 8 cores.** Under Rosetta the
  game now sees 8 processors, as other Mac launchers for the game already do: fewer of its threads compete with the
  stutter fix for Rosetta. The crash on loading an event is rarer, not gone.

## 0.9.0

### Fixed
- **The Steam for macOS guard could stay off after a Silo update.** It restarts itself with the new version, and
  macOS sometimes refused that restart because the old one hadn't been fully removed yet; the guard then stayed off
  until Silo set it up again. It now tries again for a few seconds, and Silo itself checks, when it opens and a minute
  later, that the guard is running, and starts it again if not — so an update from 0.8.9 is covered too.

## 0.8.9

### Added
- **Wine from CrossOver Preview.** *Settings → Wine* imports the Wine of an installed CrossOver Preview as well as
  CrossOver's, from your own licensed copy (a licence notice comes before every import). Its Intel Wine works like
  the CrossOver one; its GStreamer 1.28.4 gets its own libav add-on, so game videos play.
- **ARM64 Wine (experimental), from CrossOver Preview.** A game can run on CrossOver Preview's ARM64 Wine instead of
  the Intel one, chosen per game: in a manual game's settings, and for a game from Steam for macOS in its game
  settings and on Steam's compatibility page. Each game picks its x86 emulator (FEX, with fast x87 math for 32-bit
  games, or Apple's CrossArchitecture) and runs in its own copy of the Wine app, with the game's name and icon and a
  single Dock tile. DXMT games use Silo's own DXMT build for arm64 (64- and 32-bit) or the Wine's, with MetalFX and
  DLSS; games from Steam for macOS reach Steam through Valve's signed `steamclient64.dll` and Silo's ARM64 Steam
  bridge (downloaded with the Wine release), and those that need Media Foundation get a bottle of their own. Windows
  Steam can also run on the ARM64 Wine, in its own bottle cloned from the Intel one, and its games follow it there.
  ARM64 games keep the display awake and get the same display-mode emulation as Intel ones; the DualSense options and
  Silo's pipeline cache, which need Silo's own Wine modules, are greyed out with a note.
- **Manual games: a Wine per game.** A manual game can use any installed Wine, and its Wine tools and *Run Program*
  use that Wine and the game's bottle. Removing a game or a Wine also removes the copies and bottles made only for it.

### Fixed
- **Settings → Wine and Settings → DXMT download the right package again.** The Wine and DXMT releases now also carry
  packages for ARM64 Wines, and Silo took the first archive of a release, which by name could be the ARM64 one. Silo
  now skips those, and the ARM64 packages are published as `.txz` so earlier versions of Silo never pick them either
  (the existing releases were renamed on 2026-12-26).
- **MetalFX upscaling under DXMT works again for Unreal Engine 3 games** such as Batman: Arkham Knight. Silo looks
  for a game's own DLSS to decide between DLSS on MetalFX and MetalFX's spatial upscale; for a game whose exe sits in
  `<game>/Binaries/Win64` it searched the folder *above* the game, so another game's DLSS in the same library folder
  (God of War's) was taken for its own, and the spatial upscale never ran. The search now stays inside the game.
- **Wine: three crash fixes from MetalHorizon X** (Snow Leopard Engine 4.0 Beta 3), in `wine-cx-26.3.0`: the
  wineserver no longer dies when a game looks for the next window of one being destroyed (patch 0056); XAudio2 with
  no sound output at that moment (headphones connecting, a display asleep) answers an error instead of a voice that
  crashed the game later — Forza Horizon 6 at the end of a film (0057); msync's tables no longer move while another
  thread reads them, and freed object numbers are reused in order (0058). Played on device with Forza Horizon 6,
  God of War and TEKKEN 8. Re-download Wine (*Settings → Wine*: remove, then install again) to get them.
- **Wine: two msync fixes from MetalHorizon X** (Snow Leopard Engine 4.0 Beta 2 and Beta 6), in `wine-cx-26.3.0`:
  a thread that ended closed whichever file, pipe or socket of the game had the number of its msync alert — the game
  then read another file's data or none, and failed somewhere unrelated (patch 0060); and setting an event, a
  semaphore or a mutex wakes only the threads that can go on, with waits for several objects no longer going through
  the wineserver (0059). Played on device with Forza Horizon 6. Re-download Wine (*Settings → Wine*: remove, then
  install again) to get them.
- **Wine: the DualSense's haptics in RE Engine games** (Resident Evil Requiem, and by the same lookup PRAGMATA and
  Monster Hunter Wilds) with Steam Input off, in `wine-cx-26.3.0`. These games find the pad's audio output through
  its USB audio function, which Wine did not list, so they played every vibration through the Mac's speakers and
  left the pad still. Wine now lists one for each USB output, the DualSense's included over Bluetooth (patch 0061).
  Re-download Wine (*Settings → Wine*: remove, then install again) to get it.
- **Stop All Bottle Processes** ends each bottle through its own Wine's wineserver, then whatever is left, including
  processes a crashed wineserver left behind.
- **"Launching…" lasts until the game's window is on screen**, and a play date just stamped reads "now".
- **The Steam logo in the toolbar fades with the window** when Silo is not the active app, like the buttons next to
  it; it has a faint ring, and its loading animation keeps the button's width.

### Changed
- **God of War on DXMT is faster with upscaling on.** Its shaders were compiled without fast math to keep the
  picture from going dark with FSR 2 or DLSS; on DXMT v0.81 the out-of-range buffer fix alone keeps it right, so
  that DXMT patch (`d3d11.disableFastMath`) is gone. Measured on device in the same spot with DLSS Performance:
  GPU time per frame drops from about 16.7 ms to about 14.1 ms, with the picture unchanged (Intel and ARM64).
  The rebuilt `dxmt-v0.81-cx26.3.0` is published under the same name: re-download it (*Settings → DXMT*: remove,
  then install again) to get the speed-up.

### Known issues
- ARM64 Wine is experimental: it needs a licensed CrossOver Preview; the DualSense options and the pipeline cache are
  not available on it.

## 0.8.8

### Fixed
- **No more crash report after every update.** Once Silo is updated, its native-Steam guard restarts with the new
  version; macOS killed that restart (“Launch Constraint Violation”, with a crash report and often the “can run in
  the background” notice) before launchd brought the guard back. The guard now takes its login item out of launchd
  and registers it again, which starts the new version cleanly. Measured on macOS 27.3: the old restart crashed on
  every update; the new one started cleanly on every update tried, also after a reboot. The fix lives in the guard
  that is already running, so it takes effect from the next update: updating from 0.8.7 to 0.8.8 can still show the
  crash report one last time.

### Known issues
- macOS can still show “Silo can run in the background” once at login after updates: Silo is signed ad hoc, so each
  version looks like a new item to macOS.

## 0.8.7

### Fixed
- **Steam on macOS 27.3** (Wine patch 0055). On 27.3 a connection can be handed back before macOS has picked its
  local port; Wine read the address once and kept port 0, so the bottle's Windows Steam saw its own connections on
  port 0 and its window could refuse to load (errors 0x3008, 0x3016, 0x3136; the same bug hits CrossOver 26.3, WineHQ
  60704). Wine now reads the port again once the connection is up. Measured on macOS 27.3.1: 8 of 8 connections on
  the right port, 0 of 8 without the patch. Needs the new Wine build (reinstall Wine).
- **DualSense Options glyph under macOS 27.3.** 27.3 names the Options button with a symbol the system doesn't have,
  so the Save/Settings hint showed no glyph; it now gets Silo's drawn one, and any other unknown symbol falls back.
- **A second “Steam” in the Dock after Steam updated itself.** When the Windows Steam client restarted itself before
  opening its window, the host Silo had started for it waited 5 minutes in the Dock; it is now dismissed as soon as
  the new start takes over.

### Changed
- **What's New opens at launch when an update is waiting**, with **Update Now** next to Close, so a Wine or DXMT
  reinstall is read before updating (from the next update on). Update Now shows the download percentage, then
  Installing…, until Silo relaunches; when a game is running it stays open and says why it can't update yet.

### Known issues
- **Forza Horizon 6** can crash at random moments while **Advertise AVX (Rosetta)** is on. If it does, turn it off in
  the game's settings.
- **Forza Horizon 6** can still stutter briefly in races: the game's copy protection keeps Rosetta retranslating code.
  Silo's fixes reduce it, but how much depends on the Mac: they were tested on an M3 Pro and are likely more effective
  on newer chips such as the M5.
- **Forza Horizon 6** shows “Unable to detect the graphics driver version” (FH302) at start. It is only a warning:
  choose “Don't show again”.

## 0.8.6

### Added
- **Forza Horizon 6 fix** (on by default; in the game's settings and on Steam's Compatibility page). Highball's
  D3DMetal shim (Gauthier Piarrette, GPL-3.0), in the form MetalHorizon X ships it for the game, as a small
  `d3d12.dll` Silo puts in the bottle (`system32`) before each launch, never in the game's folder: no more “graphics
  card not supported” (FH205/FH206), character select no longer freezes, liveries and reflections draw right,
  objects D3DMetal left out come back. Silo's own addition: the building walls that came out black and glossy (Metal
  mishandles tiny block-compressed sparse textures, highball-engine PR #35) now have their colour. GPTK only.
- **Wine patches for Forza Horizon 6** (0047–0054, from Highball, MetalHorizon X and MacGameFix): the game no longer
  closes as soon as its window opens (FHE21); no false low-memory warning; the Xbox sign-in is kept between launches;
  spatial audio in the right order; no crash in the first minute (Wine's `concrt140`); online play. Under Rosetta, the
  hitches that came at a regular beat (the copy protection keeps Rosetta retranslating code) are gone: MetalHorizon's pacer and
  MacGameFix's exception chain, both active only in `forzahorizon6.exe`. Needs the new Wine build (reinstall Wine).
- **Forza Horizon 6 follows the Mac's language** (lsteamclient patch 0005). Steam lists only English for it, so Wine
  was set to English and the game came up in English on any Mac; it now keeps the system language and picks its own,
  as on Windows (Proton does the same for Guild Wars 2). Needs the new Wine build (reinstall Wine).

### Fixed
- **Artwork for games installed from Steam for macOS.** Newer games keep their logo only in that client's library
  cache, so Forza Horizon 6 showed its name instead; the Dashboard and the tiles now look there too.
- **Dark title logos on the Dashboard** (Forza Horizon 6's black FORZA) get a light halo instead of the dark shadow,
  so they no longer vanish into the background.

### Known issues
- **Forza Horizon 6** shows “Unable to detect the graphics driver version” (FH302) at start. It is only a warning:
  choose “Don't show again”.

## 0.8.5

### Fixed
- **Steam for macOS's update of 2026-12-14 broke Silo's integration.** The client now keeps its app cache in 256 files
  (`appcache/appinfo/appinfo_00.vdf` … `appinfo_ff.vdf`, a new format) instead of the single `appinfo.vdf`. Silo
  couldn't read it, so the Compatibility page and the Apple / Windows library filters disappeared, and the guard could
  no longer protect Windows games installed or refreshed from then on against deletion. Silo now reads and edits the
  new cache (each file is checked the way Steam checks it) as well as the old one, and the Windows Steam in the bottle
  is read in either layout too. Games protected before the update stayed protected: Steam carried Silo's edits over.
- **macOS 27.3 moved “Steam (Silo)”'s permission and no longer asks for it.** It now lives in Privacy & Security →
  System & App Protection Override, and macOS shows no request, so the DualSense stopped working through Steam Input
  without any sign why. Silo now checks the permission at start (and when Steam for macOS is turned on) and, if it is
  missing, opens a short guide: System Settings at the right list, “Steam (Silo)” offered under + → Recently Requested,
  and the full grant (Override System Protections, 5 confirmations — Choose App isn't enough for the controller). The guide closes by
  itself once the permission is on.

## 0.8.4

### Added
- **DEP from the game's executable** (32-bit games, Wine patch 0045). Wine made all of a game's memory executable as
  soon as it loaded one DLL marked as not DEP-compatible; under Rosetta every write to that memory traps, so such
  games stutter. With the option on, only the game's `.exe` decides, as on Windows. Off by default, on by default for
  Batman: Arkham Origins (its six such DLLs caused 50–80 ms hitches and freezes of several seconds). Shown only in the
  settings of 32-bit games, also on Steam's Compatibility page once the game has been launched. Needs the new Wine
  build (reinstall Wine).

### Changed
- **DXMT v0.81** (was v0.72): Silo's DXMT patches rebased; 0001 and the defuseFma option are upstream now.
- **Silo's pipeline cache cleans up after a macOS update.** It keeps one folder per macOS version and never reads the
  old one again, which stayed on disk (2 GB for TEKKEN 8). The game's first launch on the new version now removes the
  folders of earlier versions; the option's description says so.
- **The release is built with Xcode 27.3 and the macOS 27.3 SDK** (was 27.2), the same SDK as local builds. GitHub's
  `xcode-27` image now carries only 27.3.

### Fixed
- **Mission Control and Cmd-Tab with a full-screen game at another resolution.** Wine switched the Mac's display mode
  and captured the screen for it, which turned Mission Control off and made Cmd-Tab hide the game (it vanished from
  Stage Manager). Silo now has Wine emulate the game's resolution instead (Wine's `EmulateModeset`): the screen keeps
  its mode and the game's picture is scaled to it, for games started from Silo and from Steam for macOS alike. Found
  on Batman: Arkham Knight.
- **Mission Control frees the mouse from the game** (Wine patch 0046). A game that keeps the mouse inside its window
  (both Batmans) kept it there in Mission Control too, so no other window could be picked; and any game still reacted
  to the mouse passing over its window there (a menu selection could change). Now, while Mission Control is open, the
  mouse is free and the game ignores it; back in the game it works as before. Needs the new Wine build (reinstall
  Wine).
- Choosing a file from Settings (e.g. a GPTK `.dmg`) no longer leaves the Settings window behind the library.
- "Imported GPTK-…" is now translated.

## 0.8.3

### Added
- **Controller navigation in a game's details** (opened with Y / △ from the Dashboard): the D-pad or the left stick
  moves between the buttons in order — Play, Settings…, Log, Minimum requirements, Store (Run Program… for a non-Steam
  game), Close — A / ✕ presses the highlighted one, B / ◯ closes. **Uninstall and Remove are deliberately left out:**
  they ask for a confirmation a controller can't answer, and a stray press shouldn't land on a destructive button —
  they stay one click away with the mouse.
- **Copy protection under Rosetta (Wine patches 0038–0041):** Silo's Wine makes Rosetta's CPU look like the one
  copy protection such as Denuvo checks for — the CPUID bits it expects, CLWB/RDPID emulated, execution breakpoints,
  the Windows report of a non-canonical address, the `cpuid` Rosetta skips after self-modifying code — so those
  games can start. Written by Hrava and Mathias Kowoll (MacGameFix). On for every game; a new per-game switch,
  **Copy protection → Rosetta CPU fixes** (also on Steam's Compatibility page), turns them all off for a game that
  misbehaves with them. Needs the new Wine build (reinstall Wine).
- **Wine patch 0042:** a timer set to expire in a practically infinite time no longer fires at once (MacGameFix's
  fix, found on Forza Horizon 6).

### Changed
- The details' **Done** button is now **Close**, the action B / ◯ performs on the controller.
- **The Uncharted fix no longer touches the game's folder:** its `d3d12.dll` now goes in the bottle (`system32`), as the
  depth fix's does, so Steam's file checks and updates never meet a file the game didn't ship. The first launch moves
  the copy an older Silo left in the game folder. Only UNCHARTED's own launch loads it; every other game in the
  bottle keeps Wine's.
- **The Spider-Man 2 fix no longer touches the game's folder either:** it is now a `d3d12.dll` in the bottle, like
  UNCHARTED's, instead of a stand-in for the game's `amd_ags_x64.dll`, and its shaders are rebuilt into Silo's own
  folder (`Fixes/SpiderMan2`). The first launch puts the game's own `amd_ags_x64.dll` back and clears Silo's files
  out of the game folder.

### Fixed
- **The Options button of a PlayStation controller looks like the real one in Silo's button hints:** the pill now
  has its three short lines above it.
- **Less CPU work per frame in games started from macOS Steam.** Silo's fix for Steam's overlay asked macOS which
  library was calling at every render pass the game opened, a slow symbol lookup that took about a fifth of DXMT's
  encoding thread in Batman: Arkham Origins. It now records where the overlay sits once, when it loads; the overlay
  looks the same (checked on TEKKEN 8 and Arkham Origins).
- **A full-screen game no longer stays on top after switching to another app (Wine patch 0044).** Wine kept a
  game window marked "always on top" above the Dock even when the game wasn't the active app, so after Cmd-Tab the
  other app was active but hidden behind the game (Batman: Arkham Origins and Arkham Knight). It now drops behind the other app and comes
  back to full screen when you return to it. Needs the new Wine build (reinstall Wine).
- **32-bit DirectX 11 games on DXMT are no longer stuck at a few frames per second (DXMT patch 0007).** A 32-bit game
  can't reach Metal's own memory, so DXMT hands Metal memory of its own, and the first touch of each page after that
  stalled for tens of milliseconds. Batman: Arkham Origins went from about 4 to about 120 fps in DirectX 11 on an M3
  Pro. Needs the new DXMT build (reinstall DXMT); then the game's `-d3d9` launch option can go.
- **DualSense HD haptics in Marvel's Spider-Man 2 with Steam Input off (Wine patch 0043).** Sony's pad library under
  Wine read the container of the wrong device — a Steam virtual pad or an earlier cable connection still in the bottle's
  registry — so the game never found the pad's audio output and didn't vibrate at all. Wine's device list now holds only
  present devices, as on Windows; the game plays its haptics on the pad, over Bluetooth too. Likely helps other games
  built on Sony's PC SDK. Needs the new Wine build (reinstall Wine).
- **UNCHARTED: The Lost Legacy** (reached from the collection's menu, or when it was the last one played) now runs as
  the game too: its name and icon in the Dock and Stage Manager, and it comes to the front instead of staying behind
  Steam. Before, only Uncharted 4 did; The Lost Legacy showed as "wine" with a blank icon.
- **No black start for the first video after a Wine install.** GStreamer catalogues its plugins the first time a game
  plays a video through Wine, and with a newly installed Wine that happened in the middle of the video: FATAL FURY's
  intro stayed black for several seconds behind its sound, then ran late. Silo now builds that catalogue in the
  background right after installing Wine (and at startup when it's missing), before any game needs it — for DXMT
  games too: the copy of Wine they run on is made right away instead of at the first DXMT launch, and gets a catalogue
  of its own instead of the copy of the original's, which listed the original's files and was scanned again anyway.
- **A game's details no longer flicker under the pointer, and show a scroll bar only when there is something to
  scroll.** When the page was right at the height of the sheet (Batman: Arkham Origins), the scroll bar appeared and
  disappeared in a loop (it narrowed the header image, which made the page short enough to drop the bar), and a page
  longer only by its bottom margin kept a bar that scrolled nothing but empty space. The header now has a fixed height,
  and the bar shows only when real content is out of sight.
- **Recently Played now lists every game.** A game you just added (or never started) was missing from it; it now sits
  at the end of the list, marked "Never played".
- **God of War: no more white specks on the brambles that block chests** (Depth fix). They are drawn like the foliage,
  which the fix has to leave alone, so they are now told apart by their shader; grass and leaves stay as they were.

## 0.8.2

### Added
- **Dashboard layout** (Filter menu → Tile Style → Dashboard): the library as a console-style home screen. A row of
  portrait covers across the top, the selected game's Steam hero art filling the window, its logo, tags, Play, and the
  store description beside them; "Last played" under Play. The window turns dark while it's on.
- **Controller navigation in the Dashboard**: D-pad or left stick to browse, A (✕) to play, Y (△) for details,
  Menu (Options) for the game's settings, B (◯) to close them. The controller's battery and its own button hints are
  shown at the foot. Inside a game's settings the D-pad moves between switches and pickers, A or left/right change
  them, Options saves. Silo only reads the controller while it's the frontmost app, so a running game never drives it.
- **"Use Steam for macOS in Silo"** (Settings → Steam for macOS, once Steam for macOS is on): Play, the Steam button and
  Uninstall in Silo's library go through Steam for macOS instead of Silo's Windows Steam — the two share one library.
  With Steam closed, Silo opens "Steam (Silo)", waits until Steam has finished starting (a link sent earlier is
  refused by Steam), then starts the game; the game's own settings still apply.
- **Recently Played filter**, for every layout: only games played at least once, the most recent first — from Silo's
  own record or Steam's, whichever is later. Back in Silo after playing from Steam for macOS, it's already up to date.

### Changed
- **The Media Foundation tab shows both bottles** — Steam for Windows's and, once created, Steam for macOS's — as Ready
  or Needs repair, with **Repair** when one needs it. The "Rebuild it" notice is gone: rebuilding lost the bottle's
  Steam sign-in and the saves not on Steam Cloud, and Silo now repairs the bottle in place.
- **A Steam game's Sync setting says where it applies.** From Silo's library, a Steam game runs in Silo's Windows
  Steam, which always uses MSync: with Steam for macOS off, the settings now show "MSync" instead of a picker that did
  nothing; with it on, the picker stays — it applies when the game starts from Steam for macOS — and says so. Non-Steam
  games are unchanged.

### Fixed
- **Media Foundation videos black again after reinstalling Wine** (as Silo 0.8.0 asked). Wine updates each bottle at
  its next start and puts its own MP4 reader back in place of Microsoft's: SoulCalibur VI's menu videos were gone.
  Before a game starts in a Media Foundation bottle, Silo now notices — another Wine, a Wine reinstalled under the
  same name, or the MP4 reader already replaced — and applies the recipe again first, keeping the bottle. The first
  start after a Wine change takes about a minute longer.
- **"OS Error 260" on a game moved from NotProton to Silo in Steam for macOS.** NotProton keeps its settings in the
  game's launch options (`NAME=value %command%`), which only its own library inside Steam understands; macOS Steam took
  the first word as the program to start. For the games on Silo's tool, everything before `%command%` is now removed
  (the game's own arguments after it stay), and the guard's log shows each game's options before and after.

## 0.8.1

### Added
- **Rumble with Steam Input on, in Steam for macOS.** Steam's virtual controller dropped the game's rumble since the
  mid-November Steam update; Silo's library inside Steam now passes it to the physical controller, as NotProton 1.2.9
  does (its Steam Input haptics code, by NotProtonNot, ported into Silo). Verified with a DualSense on TEKKEN 8 and
  UNCHARTED. The Windows Steam in the bottle still doesn't vibrate with Steam Input on.
- **DualSense as a DualShock 4 and the light bar colour on the Compatibility page** in Steam for macOS, as in the
  game's settings in Silo (they were only there).

### Fixed
- **After a Wine reinstall, only the first game's first video waits for GStreamer**, not every game's: GStreamer's
  plugin catalogue is now kept once per Wine runtime instead of once per bottle. FATAL FURY's intro used to stay black
  for a few seconds behind its sound on the first launch after the reinstall.
- **Silo no longer shows a crash report after an update.** Since 2026-12-02 macOS stops an app started within moments
  of being copied, and the background helper that watches Steam for macOS restarted itself right then; it now waits
  until the new copy has been on disk for 15 seconds.
- A title with a hyphen no longer wraps in the middle of a word when there is room: in the Icons view, "Marvel's
  Spider-Man Remastered" showed "Marvel's Spider-" over "Man Remastered".

## 0.8.0

### Added
- **DualSense support in Silo's Wine** (needs the Wine reinstall): MacGameFix's DualSense modules (Mathias Kowoll,
  LGPL) are now part of Silo's Wine runtime — a DualSense over Bluetooth shown to games as if on a cable, its rumble
  played on the HD actuators, trigger effects, the pad as an XInput controller, and HD haptics on a cable. With Steam
  Input off for a game, UNCHARTED now reads the DualSense over Bluetooth (before, it saw it but got no input), with
  its trigger effects. Nothing changes for a game until its options say so.
- **DualSense options per game**, in its settings (Controllers) and on the Compatibility page in Steam for macOS:
  *Bluetooth DualSense as wired* (on by default), *Rumble on the HD actuators*, *DualSense as an XInput controller*.
  Verified with Steam Input off: UNCHARTED and The Last of Us Part II read the DualSense over Bluetooth with trigger
  effects and rumble; TEKKEN 8 works as an XInput pad (Xbox prompts; with Steam Input on it keeps PlayStation ones).
- **"Disable hidraw" for non-Steam games** too (settings → Controllers), applied to the game's own bottle at launch.
  God of War now gets PlayStation prompts and rumble over Bluetooth with it off.
- **TEKKEN 8: PlayStation prompts**, with Steam Input off as well as on, and after Steam's overlay too, with
  *DualSense as an XInput controller* on. With Steam Input off the DualSense's own lights (blue, player 1) replace
  Steam's colour.
- **DualSense options for non-Steam games with a Steam app id**, and *DualSense as a DualShock 4* for games whose Sony
  library predates the DualSense: Batman: Arkham Knight (GOG) now reads the DualSense, with PlayStation prompts and
  rumble.
- **The DualSense's light bar** while a game has it (Steam Input off, or a non-Steam game): the game's own colour, or
  blue when it sets none (a game's black counts as none, so the bar no longer goes dark), or a colour chosen per game
  in its settings (DualSense → Light bar colour).

### Fixed
- Before a launch, the registry update for Steam Input's controllers no longer opens the controllers for a few
  seconds (it briefly took a Bluetooth DualSense away from Steam), and the game always starts its own Wine server.
- **God of War: grass, leaves and branches drawn right with the depth fix.** The fix now changes the depth test only
  for the characters and small objects (stencil references 0x01 and 0x03, as measured by MacGameFix), and for
  reference 0x05 only while the game culls faces: solid objects such as rocks, which kept white specks otherwise, but
  not the two-sided grass and leaf cards, which it used to draw as solid shapes near the camera. It now works the same
  way on DXMT as on D3DMetal, and switching it off on DXMT really switches it off.
- When a game's own app (the one carrying its icon) fails to start, Silo tries once more before launching without it,
  and the game's log says why. The first launch after a Wine reinstall could otherwise hang with no window.
- A game's open log window now follows its next launch instead of staying on the previous one, and *Wine Config…* in a
  game's menu stays disabled until Wine is set up. Both are Mikael Hug's fixes in upstream Silo (3a94abf, efa6813).

### Known issues
- **No rumble with Steam Input on.** Since the Steam client update of mid-November (1794536281), no game vibrates
  while Steam Input drives the controller — UNCHARTED and TEKKEN 8, over Bluetooth and over the cable alike, from
  Steam for macOS and from the Windows Steam in the bottle. Wine does send the rumble to Steam's virtual controller
  (checked, and unchanged with October's input modules); Steam doesn't pass it on to the pad, which matches Valve's
  own open report that Steam never dispatches DualSense rumble. Until Steam fixes it: turn Steam Input off for the
  game, and the DualSense options above give rumble, trigger effects and the light bar.

## 0.7.9

### Added
- **Each game's shader cache, and a way to clear it.** At the end of a game's settings, *Shader cache* shows the space
  the shaders Metal compiled for it take — one row for launches from Steam for macOS, one for launches from Silo — and
  warns when a cache is full: Metal stops at about 1.1 GB and keeps what it holds, so a full cache makes the game compile
  some of its shaders again at every launch (UNCHARTED's was). Each row has its own *Clear…*, and *Clear All…* empties
  both; the next launch from there compiles the shaders again, so it loads slower and stutters for a while. Refused
  while the game runs.
  It also shows D3DMetal's own cache of the shaders it translated from DirectX (UNCHARTED's took about 10 GB), kept
  by executable name and, like the others, left behind when a game is uninstalled.
- **Manage Caches…** (Settings → General → Storage): every game's caches in one list — Metal's, Silo's pipeline cache
  and D3DMetal's — with the space each takes and a Clear, filtered by All / Installed / Not installed. Games no longer
  installed are found by the caches they left and named from the app Silo made for them, or from Steam's app cache;
  D3DMetal folders of no game are listed by executable name, and the Windows Steam client is one entry.
- **Silo's pipeline cache (being tested, off by default).** A per-game switch in *Shader cache* keeps the pipelines
  Metal had to compile — the ones its own cache didn't have, or no longer has room for once full — in a cache of
  Silo's own, in small groups, and uses them at the next launch. It complements Metal's cache instead of copying it:
  on TEKKEN 8 it kept 560 pipelines (42 MB) and fights ran as smoothly as without it. Render pipelines are kept one to
  an archive and compute ones in groups (several render pipelines in one archive drew wrong colours in TEKKEN 8). Launches from Steam for macOS under GPTK only. It is MacGameFix's pipeline cache (Mathias
  Kowoll, GPL-3.0); its archives are listed in *Shader cache* with their own *Clear…*.

### Changed
- **Silo is now licensed under the GPL-3.0-or-later**, instead of the LGPL-2.1-or-later. The code that comes from
  upstream is carried under the GPL as the LGPL allows; [NOTICE](NOTICE) has the details. Wine keeps its own license.
- **The library's icon tiles look like Apple's Games app.** Every row is as tall as its icon, with the *Play* button
  level with the icon's foot whatever the title's length; a two-line title used to push it down for the whole row.
  The ⋯ menu moved onto the *Play* button's row, so the title gets the full width above (long titles are no longer
  cut short), and every icon fills the same, slightly larger box — the artwork of a game never launched included.

### Fixed
- **A game only ever started from Steam for macOS shows its own icon in the library.** With the icon tiles, Marvel's
  Spider-Man 2 showed Steam's artwork cropped to a square instead of the icon taken from its exe: the library looked
  for it only in the app Silo makes when it starts a game itself. It now also uses the game's app that Steam for macOS
  starts it through, which carries the same icon.

## 0.7.8

### Added
- **Marvel's Spider-Man 2: no more T-pose on M1–M4 Macs.** Characters stuck in a T-pose, missing heads and a broken
  symbiote all came from one D3DMetal limit (typed buffer views stop at 2^28 elements). Silo now applies
  [macprotips' SpiderMan2Fix](https://github.com/macprotips/SpiderMan2Fix) by itself, on its own carrier DLL, so it
  works from Silo's library and from Steam for macOS alike, plus the volumetric-fog barrier vkd3d-proton adds for this
  game. Before each launch Silo puts it in the game's folder, rebuilding its four shaders from your own copy of the
  game (no game data ships with Silo); the first time it downloads Microsoft's shader tools (6 MB) from this repo's
  releases. After a game update it rebuilds them by itself. On by default, as *Spider-Man 2 fix* in the game's
  settings and on its *Compatibility* page in Steam; turned off, the folder goes back to how the game shipped it.

### Changed
- **The depth fix is God of War's own now.** It removes the white specks on God of War's characters, but on another
  game the same change could draw things through walls, so it is no longer offered for every game: it shows only in
  God of War's settings — the Steam release and the GOG one alike (Silo recognises `GoW.exe`) — and on its
  *Compatibility* page in Steam, and it is on by default there. A game that had it switched on simply runs without it.

### Fixed
- **DXMT games that reset their frame latency no longer run CPU and GPU in lockstep** (needs the DXMT reinstall).
  A Direct3D 11 game may call `SetMaximumFrameLatency(0)`, which means "back to the default of 3"; DXMT took the 0
  literally, so every frame waited for the GPU to finish the one just submitted before the next could start.
  Mavrik measured Civilization VI's benchmark at 38–39 fps without the fix and 95–98 fps with it. Games that never
  make the call, or pass another value, behave exactly as before (checked: God of War doesn't make it). The fix is
  Cam Steinberg's, from [mavrik-engine](https://github.com/camsteinberg/mavrik-engine) (LGPL-2.1), carried unchanged
  as DXMT patch 0006; it also adds DXVK's `dxgi.maxFrameLatency` option to cap the latency.
  **`dxmt-v0.72-cx26.3.0` has to be re-downloaded** (*Settings → DXMT*: remove, then install again); the rebuilt
  runtime is published under the same name.
- **A game's sound follows the Mac's output** (needs the Wine reinstall). Sound stayed on the device that was the
  default when the game started: taking the AirPods out left it on the speakers, and putting them back in the case
  left the game silent until it was restarted. Wine now lists *System Default Output* first, as the default device,
  and a game on it moves with macOS to each new output; a game set to a named device stays there, as on Windows.
  A second fix sizes the Mac's audio buffer in the output's own sample rate, so a game whose rate differs from the
  output's (48 kHz on a 44.1 kHz device) no longer gets buffers longer than it refills. Both are Cam Steinberg's, from
  [mavrik-engine](https://github.com/camsteinberg/mavrik-engine) (LGPL-2.1), carried as Wine patches 0017 and 0018,
  on top of Silo's surround mixer from 0.7.2. Checked on UNCHARTED: Legacy of Thieves Collection: the sound followed
  the AirPods out of the case and back, and its default *Automatic (Traditional)* output mode, which still crackled
  in 0.7.2, played clean on the speakers.
- **UNCHARTED: Legacy of Thieves Collection no longer crashes when you quit from its menu**, and no longer asks to
  start in safe mode the next time. The game releases some of its textures one time too many: its cleanup loop then
  touched a texture that was already gone, and the same happened, silently, about once a second while playing.
  Silo now puts a small `d3d12.dll` of its own in the game's folder before each launch, which keeps each texture
  alive for two seconds after the game lets go of it, so the extra release does no harm; everything else goes
  straight to D3DMetal. On by default, as *Uncharted fix* in the game's settings and on its *Compatibility* page in
  Steam; turned off, Silo takes the file away again. GPTK only. Checked over a 50-minute session from Steam for macOS.
- **After a Silo update, Steam for macOS gets the new version right away.** The helper that protects Windows games
  and draws Silo's pages inside Steam kept running the old version until you logged out, so a new setting could be
  missing from a game's *Compatibility* page. It now restarts by itself a few seconds after Silo is updated.

## 0.7.7

### Added
- **Set up a game from Steam, without opening Silo.** With Silo as a game's compatibility tool, its *Compatibility*
  page in Steam for macOS gets a *Silo* section with the game's own Silo settings, worded as in Silo: graphics backend,
  performance (sync, AVX, performance HUD, MetalFX, DirectX raytracing, Metal backend), depth fix, *Disable hidraw*, and
  the Media Foundation bottle when it exists. They are the same settings as in Silo — a change on either side shows on
  the other, and the game starts with them. Launch options stay where Steam has them, in the game's *General* page;
  the folders shared with the Media Foundation bottle are still chosen in Silo.

### Changed
- **Installing a Windows game from Steam for macOS no longer restarts Steam.** Steam for Mac greys out *Install* for
  a Windows-only game until it has a compatibility tool, and installs it by itself — its own dialog, your choice of
  library — once it has one. Silo now gives its tool to every Windows-only game in the library that has none, including
  one bought while Steam is open, so *Install* simply works; a tool you picked yourself is left alone. This replaces
  *Install with Silo*, which asked to restart Steam and readied the game itself.

### Fixed
- **A game bought while Steam is open is recognized right away.** Silo's *Mac* / *Windows* library filters and the
  *Compatibility* page knew a game's platforms only from Steam's cache as it was when Steam started, so a newly bought
  Windows game (Spider-Man 2) was missing from the Windows filter and its page said it had no Windows version, until
  Steam was restarted. For a game they don't know, they now ask Steam directly.
- **Steam for macOS says when Wine has to be reinstalled.** A game started from Steam needs the bridge built into the
  Wine runtime since 0.7.5; with an older copy the game simply didn't open, and only Silo's log said why. *Settings →
  Steam for macOS* now shows *Wine for Steam games: Reinstall Wine*, with what to do, until it is.
- **Uninstalling a game from Steam for macOS removes what Silo made for it.** The game's app (its name and icon in the
  Dock and the Games app) and its `compatdata` folder — which holds only Silo's links to the bottle's saves — stayed
  behind after Steam had uninstalled the game. The guard now removes them within a minute. The saves stay in the
  bottle and in Steam Cloud, a `compatdata` with anything else in it is left alone, and nothing is removed while a
  Steam library's disk is unplugged. The game also leaves macOS's list of apps, so the Games app stops showing it.
- **Marvel's Spider-Man 2 no longer stays on a black window** (needs the Wine reinstall). Wine asked the game for its
  Dock icon again on each thread's first use of the desktop; on the game's render thread that request came from inside
  D3DMetal and Wine looped on an error there forever. Wine patch 0016 sets the icon once per game instead, as CrossOver
  already does for Helldivers 2 alone. Under Metal 4 the game then flashes white: set its *Metal backend* to Metal 3.
- **A game started from Steam for macOS honors its Sync setting.** Silo always used msync there, as in Silo's own
  Windows Steam bottle; no Windows Steam client runs in the Steam for macOS bottle, so the game's choice now applies.

## 0.7.6

### Added
- **A Compatibility page in Steam for macOS.** Each game's Properties get the *Compatibility* page the Linux client
  has and the Mac one hides, with Steam's own wording: choose *Silo* (or another installed compatibility tool) or
  *Default*. For a game that has both a Mac and a Windows version, choosing Silo makes Steam install and run the
  Windows version, the way CrossOver documents it for its own tool; *Default* goes back to the Mac version. Windows-only
  games keep Silo, Mac-only games show the page with the choice disabled.

### Fixed
- **The old guard is always stopped.** After the identifier change, Silo stops the Steam for macOS guard still
  running under the old name even when its file is already gone; on one Mac both guards were running side by side.
- **Games keep their compiled shaders after the identifier change.** macOS keeps each game's shader cache under the
  game's identifier, so after 0.7.5 every game compiled its shaders again from scratch — stutters and long loads
  the first time through. Silo now carries each game's old cache over to the new name, taking no extra disk space,
  and removes the old folders. A game that is running at the time is handled at the next start.
- **Online play with IPv6 game sockets** (needs the Wine reinstall). Some games open one network socket for both
  IPv4 and IPv6 and set options on it that macOS refuses there, then give up — Forza Horizon 6 never finds a
  session that way. Silo's Wine now applies the matching IPv6 option instead, as Windows effectively does.

## 0.7.5

### Added
- **Steam for macOS.** Your Windows games can now be played from Valve's Steam for Mac, with Silo as the
  compatibility layer — the way Proton works on Linux. Turn it on in *Settings → Steam for macOS* (Steam for Mac
  must be installed and signed in once). Silo then:
  - installs **Steam (Silo)** in your Applications folder: open Steam from there (keep it in the Dock instead of
    Steam's own icon). It starts Steam with Silo inside and asks macOS for its *Accessibility* permission, which Steam
    Input needs for the DualSense and other pads;
  - becomes Steam's compatibility tool **Silo** for every Windows game, so *Play* and *Install* simply work, Windows
    games included; each game runs in its own app with its name and icon, in Game Mode;
  - protects every installed Windows game: Steam for Mac would otherwise treat it as broken and delete it. A small
    background guard re-applies the protection each time Steam quits;
  - adds *Mac* and *Windows* filters to Steam's library;
  - keeps Steam Cloud, the Steam overlay (Metal 3 and Metal 4 games), Steam Input with its Xbox virtual pad, Steam's *Stop*
    button, and the Games app and Steam's desktop shortcuts, which get the game's icon and open Steam (Silo) when
    Steam is closed;
  - never starts the Windows Steam client while Steam for Mac is running.
  It needs the Wine runtime published with this release: reinstall Wine once (see below).
- **Release notes inside Silo.** Settings → General → Updates has a *What's New…* button: with an update waiting it
  opens the new version's notes before you update, otherwise those of the version you have. They come from the
  GitHub release Silo already checks, shown with their headings and lists, with *Open on GitHub* and, for a new
  version, *Update & Relaunch*. The update notice in the Library made it easy to update without ever reading them.

### Changed
- **Silo has its own identifier.** The app and everything it writes (game apps, shortcuts, *Steam (Silo)*, the guard)
  move from upstream's `com.mikael.silo` to this fork's `io.github.dino0005.silo`. At the first start Silo carries
  over its preferences and replaces what an earlier version left under the old name; game apps and hosts are rewritten
  at their next launch. macOS sees a new app, so it asks again for any permission Silo had, and *Steam (Silo)* asks
  for its Accessibility grant once more.
- **Wine: the Steam for macOS bridge.** The `wine-cx-26.3.0` runtime now carries `lsteamclient` and a stand-in
  `steam.exe`, built from Valve's Proton sources (BSD), which connect a Windows game to the running Steam for Mac.
  Republished under the same name: remove Wine in *Settings → Wine* and install it again.

### Notes
- **Steam's overlay on Metal 4 games.** Games that D3DMetal renders through Metal 4 (Marvel's Spider-Man
  Remastered, Resident Evil Requiem, The Last of Us Part II) present their frames in a way Steam's overlay never sees.
  Silo hands each of those frames to a Metal 3 present right after the game's own work, which is where the overlay
  draws; Metal 3 games are untouched. `SILO_OVERLAY_BRIDGE=0` in a game's environment turns it off.

### Known issues
- **DualSense lights with Steam for macOS.** A DualSense switched on while Steam is already open can lose its lights:
  macOS's own controller service sets them at the same moment as Steam, and macOS often wins. Switch the pad on
  before opening Steam (Silo), or click Steam in the Dock first, and Steam's lights stay.

## 0.7.4

### Changed
- **Game Mode is declared outright.** A game's host app now carries `LSSupportsGameMode` next to the games
  category. Apple's documentation warns that without the key Game Mode "might not turn on"; on this Mac it already
  did through the category alone, so nothing changes in practice, but it no longer rests on that. The Steam
  client's host still declares neither, so Steam itself never enters Game Mode. Existing games pick it up at their
  next launch, since the host's `Info.plist` is rewritten every time.
- **Settings → General reads like System Settings.** Every row of the Steam bottle section has a title and a short
  description on the left and a short button on the right (Configure, Start, Reset, Open, Show in Finder);
  Retina / HiDPI mode and the shortcuts folder have a description too. The bottles' location row explains what it
  holds (the Steam and Media Foundation bottles and those of non-Steam games) and that it can move to a *Silo
  Bottles* folder, external disks included (APFS or Mac OS Extended), with games and Steam closed first; Move… and
  Restore Default sit on the right under the path.
- **Control Panel buttons line up.** In General and in Media Foundation they sit in a grid: aligned columns, and the
  buttons of a column share one width.

### Fixed
- **Windows Steam no longer comes back to a black window after updating itself.** Steam installs a client
  update at its start and then restarts on its own, outside Silo; its new `steamwebhelper.exe` had replaced Silo's
  wrapper, so the restarted client showed only a black window until it was quit and reopened from Silo. While a
  Steam that Silo started is running, Silo now notices that restart (the update's markers in Steam's
  `bootstrap_log.txt`, and the wrapper gone), stops the bottle and starts Steam again through Silo, which wraps
  the new web helper. Measured on the 1792618285 → 1794536281 update (2026-11-16).
- **An unreadable Steam web helper is left alone.** Before wrapping Steam's `steamwebhelper.exe`, Silo checks
  whether the file is its own wrapper or Steam's binary; a file it couldn't read was taken for Steam's, which would
  have replaced the real web helper kept as `steamwebhelper_orig.exe` and left Steam with a black window. Silo now
  skips that folder. Ported from upstream 4b59324; the rest of upstream's #10 fix was already here (12626b5).
- **FATAL FURY City of the Wolves plays its movies without Microsoft's Media Foundation.** Wine's own H.264
  decoder now offers NV12 on the Mac too and turns down a Direct3D 11 device that can't hold NV12 frames, so
  Unreal Engine 5's video player falls back to its software path instead of skipping every movie. Built on a fix
  from Obelisk's Wine (voile-wine, by Zagrios). Needs the Wine runtime reinstalled. SOULCALIBUR
  VI still needs the Media Foundation bottle.
- **Controllers: two fixes taken from Proton's Wine** (through Obelisk's Wine). Pads already plugged in when a game
  starts reach games that use Windows.Gaming.Input, with the axes in Windows' order; and XInput keeps a controller
  working when it is unplugged and plugged back in, and reports the same capabilities as on Windows. Needs the Wine
  runtime reinstalled.
- **Three small Wine fixes** (through Obelisk's Wine, two of them from Proton): a program that waits on its own process
  gets the answer Windows gives, `GetAsyncKeyState()` no longer asks the Wine server for every polled key, and the heap
  reuses its block groups instead of mapping new ones. Needs the Wine runtime reinstalled.
- **The Library screenshot shows again in the README and on the site.** Its alternative text, written for 0.7.3,
  contained straight double quotes that ended the `alt` attribute early, so GitHub dropped the image.

## 0.7.3

### Added
- **The Library can be filtered by kind of game.** A filter button in the toolbar, next to the Steam / Add /
  Refresh group, shows *All*, *Steam* or *Non-Steam* games. Its icon fills in while a filter other than *All* is
  on, so a shorter list doesn't look like games went missing, and the game count under the title counts only what
  is shown. Silo remembers the choice across launches.
- **Three Library layouts.** The same filter menu picks how games are shown, also remembered across launches:
  - *Classic*, the default: the card as before, but with the game's whole cover. The old card cut Steam's
    460×215 header to a thin band, losing its top and bottom; UNCHARTED's title was cut off.
  - *Icons*: one row per game like Apple's Games app — the game's own app icon, its title and a Play capsule.
    The icon is the one of the app Silo makes for the game at its first launch; a game never launched shows its
    cover in the icon's place until then.
  - *Portrait*: Steam's 2:3 library cover filling the card, with the title, tags and Play on a Liquid Glass
    panel at its foot (a blurred material on macOS 15). The cover shows at once from what the bottle's Steam has
    already downloaded, and is replaced by Steam's sharper 600×900 one from its CDN, fetched once and kept on disk. Non-Steam
    games use it too when they are tied to a Steam app ID.
- **A long title shows in full in the card's tooltip.**

### Changed
- **The status line floats on Liquid Glass.** Messages like "Starting Steam…" used to sit in a strip of their own
  under the Library; they now float over the foot of the grid, which scrolls under them, so the covers show
  through while the text stays readable (a blurred material on macOS 15).
- **Games are listed in one alphabetical order.** Steam games came first, in alphabetical order, and non-Steam
  games after them; now both kinds share one list sorted by name, ignoring case.
- **Builds with Xcode / Command Line Tools 27.2.** From the 27.2 SDK, SwiftUI's `@State` is a macro whose plugin
  ships only with Xcode, so Silo no longer built with the Command Line Tools alone. Ported from upstream
  (mikaelhug/Silo 86719cf). No visible change in the app.

## 0.7.2

### Fixed
- **Surround games no longer crackle on a stereo Mac.** UNCHARTED: Legacy of Thieves Collection, in its default
  audio output mode ("Automatic (Traditional)"), renders a 7.1 stream; folded to the Mac's two channels, it
  crackled through the speakers and AirPods alike. The data reaching Wine was clean (no underruns, nothing beyond
  full scale over two minutes, measured), so the fold was at fault. Silo patch 0007 carries upstream Wine's recent
  work on the macOS audio driver: the device buffer now matches Wine's period, and a stream with more channels than
  the device is mixed down by Apple's AUSpatialMixer. Nine upstream commits (eight by Zhiyi Zhang, one by Giovanni
  Mascellani, February–October 2026), applied to CrossOver 26.3's driver (Highball carries the same two fixes). Checked on
  Uncharted by ear with the output mode set to *Traditional* or *Spatial*. The default, *Automatic (Traditional)*,
  still crackles, so pick one of the two explicitly. In the rebuilt `wine-cx-26.3.0` (remove Wine in *Settings → Wine* and
  install it again).
- **The AVX2 setting now reaches games that run in their own app.** A game's *AVX2* option sets
  `ROSETTA_ADVERTISE_AVX`, which Rosetta reads only when a process starts. Since games run inside their own app
  (for the Dock icon), that app was started without it: the variable reached the game only later, too late, so
  games saw a processor with no AVX or AVX2 at all. Measured with a test app: AVX/FMA/AVX2/BMI2 all off when
  started the way Silo did, all on with the variable passed at start. Games that need AVX2 refused to run or took
  a slower path; UNCHARTED's `u4.exe` fell back to its build for older processors. Silo now starts the game's app
  with the variable when the option is on.
- **Steam games in a second library launch the executable Steam would.** Silo reads Steam's own launch entry
  (the exe and its arguments) from `appinfo.vdf`, but looked for it in the game's library folder, where it never
  is: it lives only in the Steam install's `appcache`. A game on another drive (`Y:\SteamLibrary`) fell back to the
  biggest exe in its folder. For UNCHARTED that was `tll-l.exe` instead of Steam's `u4.exe` (the `-l` builds are the
  ones for processors without AVX2). Silo now asks the Steam install first. Games that need launch arguments from
  Steam (Source mods) get them on any library, too.
- **A game started by its own launcher is no longer closed a few seconds in.** After the game Silo starts quits,
  Silo closes what that launch left behind in the bottle. It recognised a game by its macOS path, but a program
  that Wine starts itself shows its Windows path (`Y:\SteamLibrary\…\u4-l.exe`), so it was taken for a leftover.
  UNCHARTED's collection hands Uncharted 4 from `tll-l.exe` to `u4-l.exe` this way, and Uncharted 4 was stopped
  about 4 seconds after every launch. The game's folder now counts in its Windows form too, and a game's crash
  handler (`crs-handler.exe` and the like) is still closed, so it can't keep the Dock icon alive.
  Started this way, the game still shows a second, generic icon in the Dock and Stage Manager, because only the
  executable Silo starts gets the game's own app. Setting *Executable* to the real game avoids that. When such a
  game quits, Silo now also closes what it left behind (the bottle's desktop process), which kept its Dock icon
  up: until now that happened only when the executable Silo started was the one that quit.
- **Games no longer hang when Silo was started from a developer shell.** Xcode's shell exports two Core Animation
  debug switches (`CA_ASSERT_MAIN_THREAD_TRANSACTIONS`, `CA_DEBUG_TRANSACTIONS`). Inherited by a game, they made
  Core Animation abort while D3DMetal set up its layer, and the game was left as a transparent window. Silo now
  drops them from what it passes on; a value set on purpose in a game's extra variables still applies. A Silo
  opened from the Finder or the Dock never had them.

### Changed
- **Wine: a small GStreamer correction.** In `winegstreamer`, each stream's decoder chain passed the wrong object
  to a callback that expects the parser. On CrossOver's code it has no known visible effect. Found by Nectarine
  (Reedo22) on Proton's Wine; the same bug is still in upstream Wine. Carried as Silo patch 0006, in the rebuilt
  `wine-cx-26.3.0`. Checked on DMC5's movies, and on SoulCalibur VI and FATAL FURY in the Media Foundation bottle.

### Known issues
- **UNCHARTED crashes when you quit from its menu**, and when you switch between the two games there. The game's
  crash reporter appears, and the next start offers safe mode (answer *No*). Saves are not affected. The crash is
  in the game's shutdown: D3DMetal (Apple's Game Porting Toolkit) has already destroyed a Direct3D 12 object the
  game still releases, the same on GPTK 4 beta 2 and beta 3 and on CrossOver. Silo can't fix it on its side.
  Quitting from Steam avoids it. To pick a game directly, set *Executable* in the game's settings (`u4.exe` or
  `tll.exe`).
- The per-game *Sync* setting has no effect on Steam games: the shared Steam bottle always uses MSync, so a game
  stays in step with the Steam client.

## 0.7.1

### Fixed
- **God of War's controller no longer dies when the DLSS profile is changed on DXMT.** Changing the profile in
  the game's menu made the selector run through the profiles by itself, and the DualSense stopped responding (the
  mouse and keyboard kept working). The game reads the pad on one thread that sleeps until a report arrives; with
  msync that thread sometimes missed its wake-up, so the game kept the last d-pad state forever. In CrossOver's
  msync, an auto-reset event signalled twice before the woken thread ran lost the second signal — Windows gives
  the woken thread priority, msync didn't. With Sync off it never happened. Patch by Gauthier Piarrette
  (Highball), carried as Silo patch 0005: after such an event is set, the setter yields so the waiter runs first.
  Checked on God of War (DXMT, DLSS, msync): three launches, 10–15 profile changes each, no loop. In the rebuilt
  `wine-cx-26.3.0` (remove Wine in *Settings → Wine* and install it again).
- **Silo's Wine no longer leaks memory in the wineserver when a game waits on several things at once.** In
  CrossOver's msync, a wait that ended early never took its registration back, so the wineserver grew without
  bound in games that wait in a tight loop — 23 to 60 MB in 30 seconds in our test, then on and on. Patch by
  Gauthier Piarrette (Highball, highball#224), carried as Silo patch 0004; in the rebuilt `wine-cx-26.3.0`.
- **A non-Steam game set to Sync *Off* or *ESync* starts again.** Before the game, Silo imports a small registry
  key for the game's host (its icon in the Dock) — and that import always ran with msync, which left the bottle's
  wineserver running in msync mode for a few seconds; the game, started right after in another mode, was turned
  away ("Server is running with WINEMSYNC but this process is not") and never appeared. The import now uses the
  game's own Sync setting. Steam games are unaffected: their shared bottle is always msync.

### Changed
- **Starting a Steam game says when Steam is coming up first.** With Steam closed, the status bar now reads
  *Starting Steam for <game>…* while Silo waits for Steam to sign in, then *<game> launched* as before. Until now
  the only sign of that wait — often tens of seconds — was the Steam button's animation.

## 0.7.0

### Added
- **No screen saver while a game runs.** Playing only with a controller, macOS saw no activity (it counts the
  keyboard, mouse and trackpad) and started the screen saver or turned the display off during long sessions. The
  game's host now keeps the display awake (`caffeinate -d -i`, tied to the game's process) for as long as the game
  runs, and lets go the moment it ends — even with Silo closed, and for games started from the Games app. Not for
  the Steam client. The same fix NotProton adopted upstream (PR #166).
- **DLSS under DXMT.** With *MetalFX upscaling* on, a DXMT game that ships DLSS (`nvngx_dlss.dll` in its folder,
  also inside Unreal's plugin folders) now offers DLSS, and runs it on MetalFX's temporal upscaler — the same
  thing D3DMetal does under GPTK. It uses DXMT's own NVIDIA modules (`nvapi64`, `nvngx`), which the DXMT runtime
  now ships (64-bit only); the GPU is shown to the game as an NVIDIA one only for these games. A DXMT game without
  DLSS keeps what *MetalFX upscaling* did on DXMT before: MetalFX's spatial upscale of the final image (checked on
  FATAL FURY: City of the Wolves). Checked on God of War: image comparable to D3DMetal's DLSS Quality, smooth once
  shaders are built. Needs the rebuilt
  `dxmt-v0.72-cx26.3.0` (re-download it in *Settings → DXMT*); with an older one nothing changes.

### Fixed
- **God of War is no longer dark on DXMT with AMD FSR 2.** With FSR on, the picture was far darker than with FSR
  off or on GPTK, and darker at every lower FSR mode. The game measures the scene's brightness on the GPU and
  reads the result back to set its exposure; with FSR on it sizes one of the buffers for that measurement too
  small and writes past its end — harmless on Windows, where those writes are dropped and the reads give 0, but
  on DXMT the measurement picked up unrelated data and the exposure came out about 100 times too low. Two DXMT
  patches fix it: out-of-range buffer reads and writes now behave as on Windows (for every game), and God of War's
  shaders are compiled without fast math (`d3d11.disableFastMath`, on by default for God of War only). Checked
  on device with FSR Ultra Performance and Quality, and without FSR at 80 % render scale.
  **`dxmt-v0.72-cx26.3.0` has to be re-downloaded** (*Settings → DXMT*: remove, then install again); the
  rebuilt runtime is published under the same name.
  Not ours: on the main menu, before a game is started, Kratos's shoulder armour flashes white for an instant
  when opening the settings — it does the same on GPTK.

## 0.6.9

### Added
- **Depth fix ("Correzione profondità"), a per-game option** in a new *Rendering* section of the game's settings,
  for Steam and non-Steam games, **DirectX 11 games only**. It removes the white specks God of War (2018) shows on characters: the game
  draws its scene a second time with an exact (`EQUAL`) depth test against a depth prepass, and on Metal a few
  pixels round differently between the two passes and fail it. With the option on, that one test is run as
  `GREATER_EQUAL`. Off by default and meant only for games that need it — on others it can draw things through
  walls.
  - **GPTK:** Silo puts its own small `d3d11.dll` in front of D3DMetal's (source in `Proxy/d3d11-depth-fix`,
    built by `Scripts/build-depth-proxy.sh`). It goes in the bottle's `system32` for that launch only, never in
    the game's folder, and reaches D3DMetal through a copy Silo keeps beside it in the runtime and refreshes
    whenever GPTK is installed. Other games in the same bottle keep D3DMetal's own `d3d11`. Turning the option
    off puts back what was there before.
  - **DXMT:** the same switch turns on DXMT's own equivalent (`d3d11.depthEqualAsGreaterEqual`, see below).
  - Silo also keeps a copy of the proxy at `Runtimes/depth-fix/d3d11.dll`, refreshed at every startup, for
    tools that run Silo's Wine outside Silo (the NotProton fork's matching checkbox reads it there).
  - Verified on God of War with GPTK (no specks with the option on, specks back with it off), with FSR and DLSS.
    Also checked against a Wine imported from CrossOver with a test program.
- **Play in the Games app starts the game through Silo.** macOS's Games app lists every game Silo has run,
  through its host bundle, but its Play button opened that bundle with nothing to adopt, so nothing happened.
  The host now opens the game's `silo://play/…` link when it starts that way, and Silo launches the game like
  its own Play button does (backend, bottle and, for Steam games, the Steam client resolved at that moment).
  A game's bundle gets the link the next time the game is launched from Silo. That first launch after updating
  Silo may leave the game's window in Stage Manager instead of full screen: macOS checks the updated host (an
  Intel binary, run by Rosetta) once and shows a system notice that takes the focus. From the next launch on it
  comes to the front as usual. Verified on God of War (launch from Silo, then Play in the Games app).

### Fixed
- **Steam stuck at startup after a Steam update** (no window, never logs in; Silo's status bar says Steam is open).
  Silo runs Steam's interface through a small wrapper and keeps Steam's own webhelper as `steamwebhelper_orig.exe`.
  When a Steam update installed a NEW webhelper, Silo took it for an old wrapper of its own, deleted it and kept
  the previous one — an old interface next to an updated client, which never connects. Silo now recognises its
  wrapper by its content, so a webhelper a Steam update brings always becomes the kept original. A bottle already
  hit by this is fixed by Steam reinstalling its client once (measured 2026-10-14; the client from 2026-10-13
  shipped a new webhelper).
- **A GPTK that adds a module Wine also ships could break DXMT games.** Silo keeps Wine's own copy of every
  module GPTK replaces, so the DXMT runtime can put Wine's back — but it kept them only on the first GPTK install.
  GPTK 4.0 beta 3 adds `d3d12core.dll`, which Wine has too: installing it would have replaced Wine's copy unsaved,
  and DXMT games that probe DirectX 12 (Fatal Fury) would have found D3DMetal's instead — the crash fixed in
  0.6.5. Silo now also keeps Wine's copy of any module a later GPTK brings for the first time.
- **God of War's white specks under DXMT**, with two patches on top of DXMT v0.72: `0002` backports upstream's
  `d3d11.defuseFma` option, and `0003` adds `d3d11.depthEqualAsGreaterEqual`; both are on by default for
  `GoW.exe`. `dxmt-v0.72-cx26.3.0` was rebuilt on CI with them and republished under the same tag: remove it in
  *Settings → DXMT* and install it again once. Under DXMT the game's lighting is still darker than under GPTK;
  that's a separate, open issue.
- **A non-Steam game's Dock tile stayed after quitting the game.** No Wine process was left; what kept the tile
  were Apple's own per-app services macOS had started for the game (`MTLCompilerService`, ColorSync, Safari's
  AutoFill helper, `SetStoreUpdateService`). After a non-Steam game ends, Silo now also stops those — only the
  ones in that game's group, only `/System` XPC services started by launchd, never Wine, Steam or a running
  game. Steam games weren't affected: there those services join the Steam client's group instead.

### Changed
- **GPTK 4.0 beta 3 tested.** It installs and runs (TEKKEN 8 with DLSS and HDR; SoulCalibur VI). With it the Steam
  overlay and Steam Input work without Silo's `dxgi.dll` fix from 0.6.8 — Apple fixed the cause — so that fix,
  byte-exact for beta 2, simply doesn't apply to beta 3. The first launch after switching can still freeze once
  while D3DMetal rebuilds its shaders; launch again.
- **A `WINEDLLOVERRIDES` written by hand in a game's `extra` settings (config.json) now comes after Silo's own
  overrides**, so it really takes effect: Wine keeps the last entry for each DLL, so before this it was always
  overridden by the graphics backend's.
- **`wine-cx-26.3.0` was republished (2026-10-10) with Wine patch `0003`**, which lets `steamclient` load as
  `lsteamclient` (for running games from the macOS Steam client). It only acts with `SILO_LSTEAMCLIENT=1`, which
  Silo never sets, so Silo's own launches are unchanged and reinstalling is optional.

## 0.6.8

### Fixed
- **Steam Input and the Steam overlay under GPTK 4.0 beta 2.** With GPTK 4 neither worked in any game: Steam
  never applied a game's controller configuration (a DualSense in SoulCalibur VI got scrambled buttons) and
  Shift+Tab did nothing. GPTK 4's `dxgi.dll` routes its DXGI calls through jump thunks into D3DMetal's
  macOS-side code; the overlay followed them into memory Wine doesn't know, failed to hook, and never attached
  — and Steam Input waits for the overlay. Silo now patches its own copy of that `dxgi.dll` when it installs
  GPTK into a runtime, so the thunks jump the same way in a form the overlay hooks in place. The fix is
  [WineForge](https://github.com/Alien4042x/WineForge)'s, by Radim Veselý (Alien4042x on GitHub, LGPL-2.1),
  which applies it in memory from Wine's ntdll; Silo's version needs no Wine rebuild, so it covers a Wine
  imported from CrossOver too.
  Byte-exact: only GPTK 4.0 beta 2's `dxgi.dll` is touched, GPTK's own file never is, and existing runtimes
  are fixed at the next launch. Verified with Silo's own Wine and with a Wine imported from CrossOver
  (SoulCalibur VI with Steam Input; TEKKEN 8, Spider-Man and RESIDENT EVIL requiem with DLSS).

## 0.6.7

### Fixed
- **DLSS in games that request it through NVIDIA Streamline** (RESIDENT EVIL requiem, Marvel's Spider-Man
  Remastered…), which offered FSR only. Silo copied GPTK's real `nvapi64.dll` into the bottle's `system32`, over
  the placeholder Wine had made; with it there, Streamline's NVAPI initialisation failed and it dropped DLSS.
  `system32` now gets a Wine placeholder for `nvapi64` — like CrossOver's bottles — and keeps the real NGX shim
  for `nvngx`, which NGX reads itself. Games that call NGX directly (TEKKEN 8, God of War) keep DLSS. Existing
  bottles are repaired at their next launch with GPTK. Verified with Silo's own Wine and with a Wine imported
  from CrossOver.

## 0.6.6

### Added
- **Steam has its own name and icon in the Dock, Mission Control and Stage Manager.** Its window used to belong
  to a bare Wine process: a "wine" Dock tile, and on macOS 27 a blank or missing icon in Stage Manager. Silo
  now hands Steam's window-owning `steamwebhelper` to a host bundle named "Steam" with `steam.exe`'s icon, the
  same alt-loader route games use (no games category, so no Game Mode). Behind Silo's webhelper wrapper the
  real helper now starts as `steamwebhelper_orig.exe`, so the wrapper — which owns no window — can't take the
  host. If anything in the hand-over fails, Steam starts as before.
- **Steam stays behind the game it was started for.** When a game brings Steam up, Steam opens in the
  background and the game comes to the front; started from the toolbar's Steam button, it comes to the front.

### Fixed
- **Silo's own Wine shipped unsigned from CI**, so macOS ignored the Info.plist inside its loader and Stage
  Manager showed Steam's window with no icon at all. The Wine tree is now signed (ad-hoc) in CI as it already
  was in local builds, by one shared script. `wine-cx-26.3.0` was rebuilt and republished under the same tag
  (signed, with the new webhelper wrapper): remove it in *Settings → Wine* and install it again once.

### Changed
- **Steam is launched without `STEAM_CEF_COMMAND_LINE` and `STEAM_DISABLE_GPU_PROCESS`.** Both came from
  upstream's Vineport recipe and current Steam ignores them: measured on Silo's own Wine and on an imported
  CrossOver Wine, with them unset Steam paints exactly as before and no flag of theirs reached any
  steamwebhelper. The flag that matters, `--in-process-gpu`, is delivered by the webhelper wrapper. A deliberate
  divergence from upstream.
- New app icon in Liquid Glass: stacked cards — the two behind in translucent glass — with the play symbol in
  the blue of the Play button, on a diagonal background (graphite in dark mode). Its source is now
  `Resources/AppIcon.icon` (Icon Composer); `build-app.sh` compiles it with `actool` into `Assets.car`, and
  without `actool` (Command Line Tools only) falls back to `Resources/AppIcon.icns`, which `make-icon.sh`
  regenerates from the `.icon` with `ictool`. The old `make-icon.swift` renderer is gone.
- While Steam starts, the toolbar's Steam button plays Steam's own loading animation instead of a spinner.
  It's read from the client in the bottle (`clientui/images`, found by content, not by its hashed name) and
  never bundled, since it's Valve's artwork; white parts follow the toolbar colour so it reads in light mode,
  the blue arcs keep theirs. No Steam installed, or the file gone → the spinner as before.
  The static Steam logo grows from 16 to 19 pt, the size of the logo inside the animation, so only the arcs
  appear around it while Steam starts.

## 0.6.5

### Added
- **Silo's own Wine, built from CrossOver's source, is now what Silo downloads.** `wine-cx-26.3.0` comes from
  this fork's releases and carries what used to make the imported CrossOver Wine the better choice:
  CrossOver's own GStreamer 1.24.4 in its `lib64` layout, plus the libav and matroska plugins (FFmpeg decoders,
  LGPL) that play VC-1/WMV movies — Devil May Cry 5's story videos. Every library it ships is built from source
  with the versions CrossOver uses; the build needs no x86_64 Homebrew any more (its installer refuses Intel
  installs). DXMT v0.72 (`dxmt-v0.72-cx26.3.0`) is built the same way, against it. `SILO_GITHUB_REPO` now points
  at this fork, so the Wine and DXMT tabs list these.
- **Importing Wine from CrossOver adds libav and matroska by itself.** CrossOver ships GStreamer without them;
  the import now downloads the matching `gst-libav-<version>` package from this fork's releases (SHA-256
  checked) and adds it, never overwriting a file that differs. If it can't, the import still succeeds and
  says the video decoders are missing.
- **The Steam button shows that it's working.** The icon turns into a spinner and the button disables itself
  until Steam is ready, the status bar says *Starting Steam…* and then *Steam is open.* or why it failed, and a
  click with Steam already open brings its window forward.

### Fixed
- **DXMT games that probe Direct3D 12 crashed** (Fatal Fury, Devil May Cry 5 switched to DXMT). The runtime
  copy DXMT runs in inherited D3DMetal's `d3d12.dll` when it was made after the GPTK overlay, and Unreal Engine
  probes D3D12 even under `-d3d11`. The copy now gets Wine's own modules back; GPTK's overlay keeps them for it.
  A runtime that already had GPTK overlaid before 0.6.5 has no copy of them — remove and reinstall it once.
- **TEKKEN 8 and SoulCalibur VI crashed on every exit** on Silo's own Wine: a Wine patch
  (`0002-cfgmgr32-deviceinstance-notification`) answers the notification Steam's client asks for instead of
  leaving it unset.
- **D3D12 games crashed at start on Silo's own Wine** (TEKKEN 8): the CrossOver hook that routes D3DMetal's calls
  into Wine is now armed from the GPTK overlay too (`CX_APPLEGPTK_LIBD3DSHARED_PATH`).
- **A game started right after Steam could miss it.** Silo waited for Steam's process, not for the sign-in; it
  now waits until Steam has signed in.
- **Steam's interface reloaded after closing a game.** Silo's cleanup of a finished game's leftovers counted
  Steam's renamed web helper (`steamwebhelper_orig.exe`) as one of them.
- **On an imported CrossOver Wine, Steam ran on Silo's web-helper wrapper** left behind by a built Wine. A
  runtime that doesn't ship the wrapper now gets Steam's original back.

## 0.6.4

### Added
- **Silo installs Rosetta itself.** When it's missing, the library and onboarding offer to install it with
  Apple's own `softwareupdate`, and *Set up* installs it first — instead of a notice sending the user to
  Terminal. A launch the kernel refuses for its CPU type now says Rosetta is missing rather than
  "Bad CPU type in executable". Ported from upstream (`83bc83b`, `55978c8`); the detection stays the fork's
  own, the running `oahd` daemon, measured across a macOS upgrade.

### Fixed
- **Desktop shortcuts carry the game's icon again, shaped like the host's.** Since the alt-loader launch the
  log records `start /wait /unix <exe>`, and the shortcut read the wrapper as part of the path, so every game
  fell back to its Steam cover. The icon also goes into the bundle now (`AppIcon.icns`), where macOS gives it
  the system's rounded shape; a Finder custom icon was drawn square.

### Changed
- **The release is built with Xcode 27 and the macOS 27 SDK**, the same SDK as local builds — it was still
  compiled on the macOS 26 image. GitHub's `xcode-27` image is still in preview; the SDK is pinned in
  `versions.env`.

## 0.6.3

### Added
- **Games show their own icon in Mission Control and Stage Manager.** On macOS 27 those two read the icon
  from the *bundle* of the process that owns a window, and a Wine process has none — so every game came up
  as a blank sheet, even though the Dock tile was right. Silo now builds a small `.app` per game carrying
  the game's name and the icon extracted from its executable, and hands the game's process to it through
  the alt-loader socket Wine's own `ntdll` already speaks (`CX_ALT_LOADER_SOCKET`). The host is ours, written
  from the protocol in Wine's source; no CodeWeavers binary is shipped or copied. A kill switch exists:
  `SILO_DISABLE_ALTLOADER=1`.
- **One Dock tile per game, and it closes when the game does.** A game's leftover Wine processes (the
  default desktop's `explorer.exe`, a crash handler) kept its tile — and a "running in the background"
  notice — alive long after it quit. Silo now closes them a few seconds after a game ends, leaving Steam and
  Wine's own services untouched and never acting while another game runs in the same bottle. *Close
  Leftover Game Processes* in the app menu does the same by hand.
- **The last five launches of each game keep their log** (`<game>.log`, `<game>.1.log` … `<game>.4.log`).
  Only the latest one used to survive, so a launch that worked couldn't be compared with one that didn't.

### Fixed
- **Every Steam game's detail sheet was empty.** Steam's store API now answers under a different id than the
  one asked for — for every game in the library — so the parser found nothing: no description, no requirements,
  no seasonal header. The entry is now matched on the `steam_appid` inside it.
- **Unreal Engine launchers took the game's place.** TEKKEN 8 and FATAL FURY start a small launcher that
  starts the real game (`…/Binaries/Win64/*-Win64-Shipping.exe`); the launcher was the one handed the
  identity, so the game ran anonymously beside a second, windowless tile. The real executable is now the
  one that gets it.
- **The alt-loader whitelist grew launch after launch.** A registry import merges, so every exe ever
  launched stayed listed — which is how TEKKEN 8's launcher kept taking the host after the fix above. The
  key is now deleted and rewritten on each launch.
- **Resident Evil Requiem had no icon.** Its executable is protected and its section names are scrambled; the
  icon resources sit in a section called `.rdata`, and the extractor looked for `.rsrc` by name. It now
  follows the executable's resource directory, as Windows does.
- **After a force-quit, a game could start before Steam.** A killed Steam leaves its `ActiveProcess` pid in
  the bottle's registry, and the readiness check read that stale pid as "Steam is up". It is cleared before
  Steam starts on a bottle that isn't running.
- **Silo could freeze while a game was logging heavily.** The graphics-fallback watcher re-scanned the game's
  log on the main thread for every single write; a game logging continuously queued scans faster than they
  ran. The scan now runs off the main thread, at most every 250 ms, and still catches a line written last.

### Changed
- **The app build fails if the alt-loader host is missing or wrong** (not x86_64, or without the reserved
  memory segment Wine needs) instead of warning and shipping without it — a feature that switches itself off
  silently is worse than a build that stops.

### Known issues
- **Some GPTK games can hang at their first dialog or window change** (seen with Marvel's Spider-Man
  Remastered, TEKKEN 8 and Resident Evil Requiem on macOS 27): the game's own thread holds Core Animation's
  transaction lock while waiting on Wine, and the main thread waits on that lock. It is intermittent, and it
  has hung a game process that was not the icon host, so the host is not the cause. If it happens, force-quit the game;
  if the next launch hangs as well, restart the Mac.

## 0.6.2

### Fixed
- **The window was drawn as an old app.** Silo's toolbar came up as loose icons with no shared glass
  background, next to a bordered search field — the appearance macOS gives an app built before Liquid
  Glass. Nothing in the toolbar code was wrong: it was never consulted. The binary's `LC_BUILD_VERSION`
  read `sdk 15.0`, because SwiftPM writes the deployment target into *both* of its fields, and that `sdk`
  field is what AppKit reads to decide between the current design and the compatibility appearance. So an
  app compiled against the macOS 27 SDK declared itself built against the 15. macOS 26 restyled old-SDK
  apps regardless; 27 doesn't, which is why the look changed with no code change behind it. The link step
  now records the real SDK, and the build **fails** if that field ever comes out wrong again — the symptom
  is invisible in a diff.
- **A shortcut could take the wrong game's icon.** The executable that actually ran is read from the launch
  log's header, but the whole file was read as strict UTF-8 — and a game writes its own messages in a
  Windows codepage, so a byte that isn't valid UTF-8 turns up in the output sooner or later. One of them
  made the entire read return nothing, header included, and the icon fell back to guessing: the first
  executable in the game's folder carrying one, which for Resident Evil is `CrashReport.exe`. Only the
  header is read now, and a byte that isn't UTF-8 costs that byte.
- **A game's cover was re-read from disk on every redraw.** It was loaded inside the view body, so the
  grid re-read and re-decoded every visible cover on the main thread for anything the library published —
  a keystroke in the search field included. The `.exe` icon had been cached for exactly this reason; the
  cover, the larger file of the two, hadn't. Both are now loaded off the main thread and cached, keyed so
  that replacing a cover still reloads it.

## 0.6.1

### Added
- **A choice of where shortcuts are created** — Desktop as before, or `~/Applications/Silo/`, where macOS
  files them as games and lists them with native ones. *Settings → General → Shortcuts*; the folder is
  created on demand, and the menu item drops "Desktop" from its name since it no longer names the only
  destination.
- **A missing Rosetta is reported at startup.** Silo's Wine is Intel software, so without translation
  nothing launches — and the failure surfaced as "requires Steam… Bad CPU type in executable", which
  blames the wrong thing and suggests no remedy. The check is Rosetta's `oahd` daemon running; the files
  under `/usr/libexec/rosetta/` are all present even when Rosetta isn't, so they prove nothing. Skipped on
  Intel Macs. macOS's own install prompt can't be raised from an app — Apple's developer support says
  there's no API — because it fires on a LaunchServices open, not on spawning a process.

## 0.6.0

### Added
- **A shortcut icon of your own.** A PNG at `Covers/<Steam app ID>_icon.png` — or, for a non-Steam game,
  named after its cover file the same way — is used ahead of everything else, verbatim: no crop, no mask,
  transparency intact. Leave the margin yourself (artwork over ~82% of the canvas). In `Covers/` rather
  than `Artwork/`, which is a cache Silo may empty.

### Changed
- **Shortcut icons take macOS's rounded-square shape** instead of filling their tile, which read as
  foreign next to the system's own. Rectangular sources are cropped to their centre rather than squashed —
  header art is 460×215, and stretching it distorted the artwork. Applied in the one place every icon
  passes through, so none escapes it.

## 0.5.9

### Fixed
- **`PEIcon` never extracted an icon.** A PE's resource tree is three directories deep (type → name →
  language) and the parser walked four, asking for a sub-directory of entries that address data — nil for
  every executable. Manual games without cover art showed the generic controller instead of their own
  icon. The tests missed it because their synthetic executable carried the same extra level; a new test
  runs against a real game `.exe` (`SILO_TEST_EXE`, skipped when unset).
- **A controller was drawn under the game's icon.** `GameArtworkPlaceholder` draws that glyph itself, so
  the tile showed both at once — invisible while icons never appeared.
- **The biggest icon was chosen by byte size.** A PNG-stored 256×256 is lighter than an uncompressed
  128×128 (25,714 vs 67,646 bytes on one game), so the heaviest entry was the smaller image. Now chosen by
  pixels, with bytes breaking ties.
- **The test suite broke CrossOver.** It created `.wine-<uid>` in the real `TMPDIR` with default
  permissions; Wine requires 0700, and CrossOver — sharing that directory — then failed to lock and
  aborted at launch.

### Changed
- **A Steam game's shortcut carries the game's icon** rather than the header art squashed into a square.
  The executable comes from the launch log (which names the one that ran), then from the game folder, then
  falls back to the cover — read from the `Artwork/` cache before the network, since the cover URL is
  guessed from the app ID and 404s for some titles.

## 0.5.8

### Fixed
- **A game could start before Steam was ready.** The readiness failsafe counted elapsed time, so an update
  in progress ran past it and the launch went ahead against a client that wasn't there — measured at
  exactly 25 s from the click. It now counts *idle* time: the countdown restarts whenever Steam touches
  its own files, and only a genuinely quiet client expires it. Activity is read from `package/` (created
  files, as a self-update produces) and from the log files (rewrites, as a slow sign-in produces) — the
  first pass used directory timestamps alone and missed the second case entirely.
- **The watch on `user.reg` never fired.** Wine replaces the registry file rather than rewriting it, so a
  kqueue watch held a vnode the name no longer pointed at. Readiness was only ever ended by the failsafe —
  measured: pid present at 00:06:35, launch at 00:07:10. Readiness is now also checked in the polling
  loop, and the gap is down to a second or two.

### Added
- **An available update is announced at startup** — in the library's status line, plus a mark on the
  Settings button that stays until you update. The check already ran; its result was only visible in
  Settings.

## 0.5.7

### Added
- **Run Program…** on a non-Steam game's card, in the toolbar slot the Steam card uses for *Store*. It was
  already in the settings sheet and the tile menu; the card is what a click on the tile opens.

### Fixed
- **`DYLD_LIBRARY_PATH` is stripped from the environment wine processes get.** Silo deliberately keeps
  `/usr/local/lib` out of `DYLD_FALLBACK_LIBRARY_PATH` — Homebrew's gtk3 and gtk4 both loading once killed
  `winegstreamer` with "Class … is implemented in both" — but dyld reads `DYLD_LIBRARY_PATH` ahead of the
  system paths, so an inherited one overrode that protection entirely. Silo never sets it, so removing it
  costs nothing. Unlikely from a Finder launch, possible from a terminal.

## 0.5.6

### Changed
- **"Run Installer in this bottle…" is now "Run a Program in this bottle…"**, and appears in the tile's
  ••• menu as well. It always ran anything in the game's existing bottle — verified with a GOG language
  selector: same prefix, same executable, nothing new created — but its name and the picker's wording
  both suggested installers only. The completion status now reads "Run finished". The add-game screen's
  *Run Installer* keeps its name; there it really does install.
- **The Metal backend picker is hidden when the graphics choice is DXMT.** It sets `D3DM_MTL4`, a
  D3DMetal option that does nothing there. Automatic still shows it, since it resolves to GPTK for most
  games.

### Fixed
- **The DXMT/D3D12 warning no longer appears when `-d3d11` is already among the launch options** — it was
  recommending a remedy the user had already applied.
- **File-picker messages and the Choose button weren't translated.** `chooseExecutable` and
  `chooseDirectory` take them as plain `String`s, which never reach the strings table. All five messages
  and the button are localised; a search for every visible text passed that way confirms none is left.

## 0.5.5

### Fixed
- **The startup sweep removed CrossOver's leftover directories too.** `server-*` directories belong to
  whichever prefix made them, and 0.5.4's sweep judged them only by whether their lock was free. Measured
  with both apps installed: seven in `/tmp`, six of them CrossOver's, all gone after opening Silo. Silo
  now computes the names its own bottles would produce — from each prefix's device and inode — and
  ignores everything else. The leftover of a deleted bottle now stays, since without the prefix its name
  can't be derived.
- **The Media Foundation bottle wasn't in the list of bottles.** A game running there was invisible to
  both *Stop All Bottle Processes* and the quit prompt.

## 0.5.4

### Added
- **Silo → Stop All Bottle Processes**, for when a crash or a force-quit leaves something running and the
  only remedy was a terminal. Acts immediately — it's explicit, and chosen on purpose.
- **Quitting with something still running asks what to do**, defaulting to leaving it running: a game
  outliving Silo is deliberate, and the case it protects (quitting to free memory mid-game) is real. The
  prompt only appears when something is actually running.
- Both stop bottles with `wineserver -k` rather than killing processes, so the session ends the way it
  would on a normal shutdown instead of being cut off mid-write.

### Fixed
- **Leftover `server-*` directories are cleared at startup.** A wineserver that dies badly leaves one in
  `/tmp` and nothing removes it; they no longer block launches but they accumulate and make it impossible
  to tell, by looking, what's really running. A directory whose lock nobody holds is removed; one whose
  lock is held is left alone, whoever owns it. Startup only — sweeping at quit would pull the socket from
  under a game Silo deliberately let outlive it.
- The sweep waits a minute before touching anything, closing a race the tests surfaced: between creating
  its directory and taking its lock, a starting server's lock reads as free.

## 0.5.3

### Fixed
- **Tile artwork is cached on disk**, in `Artwork/` by app ID. The tile used to guess its image URL from
  the app ID and fetch it every time, so the library came up blank with no network — images are evicted
  from URLSession's cache long before JSON is. The stored file draws first and is refreshed behind it, at
  most once a day, and a failed refresh leaves the existing image alone.
- **Games whose `header.jpg` doesn't exist now get artwork.** The guessed address 404s for some apps
  (seen on 3764200) while their store page has an image; when it fails, Silo asks the API for the real
  `header_image` — one request, only for those games, and the result is stored.
- The Steam card falls back to the cached file when the network is gone. Its description and metadata
  still require a connection.
- **Settings-pane status messages were never translated.** Wine, GPTK, DXMT, Media Foundation and Backend
  answered in English whenever the message carried a name — "Removed wine cx 26.3.0.", "Installed …" —
  because an interpolated string can't match a fixed catalogue key. Twenty-two now resolve. Four were
  written across two lines and escaped the first pass, which searched for a single spelling.
- Corrected the 0.5.2 notes: the subtitle read "the games Steam doesn't know about", which is the reverse
  of how the game card works — it exists precisely because Steam does know them.

## 0.5.2

### Added
- **A game card for non-Steam games.** Point a manual game at the matching Steam app ID (Settings → Game
  card) and its tile opens a card with hero art, description, developer, genres and release date instead
  of the settings sheet. No Store button — the copy in play wasn't bought there — and the destructive
  action is Remove rather than Uninstall, which is what it actually does. With no association the tile
  behaves exactly as before, and removing one restores that.
- When a manual game has no cover, the association downloads Steam's artwork into `Covers/`, so the tile
  draws without a network. A chosen cover is never replaced, and removing the card keeps it.

### Fixed
- **Status messages carrying a game's name were never translated.** "Launched God of War.", "Added …",
  "Removed …" and twenty-two others interpolate a name, so the runtime string could never match a fixed
  catalogue key — the same defect fixed for error messages earlier. One of them was also split across a
  `+`, which would have put half the sentence in the key.
- Reworded the bottle-switch message: it told you to close the game running in the other bottle, when
  what's usually running there is Steam alone.

## 0.5.1

### Fixed
- **Silo installed one GPTK and ran another.** On a CrossOver-derived runtime the overlay wrote to `lib/`,
  but CrossOver's wine loads D3DMetal from `lib64/apple_gptk` — left untouched, so the runtime kept
  executing the GPTK CrossOver shipped. Measured: GPTK 4.0 beta 2 selected, Tekken 8's HUD reporting
  "Game Porting Toolkit 3.0", `lib/external/D3DMetal` at 7,578,032 bytes against 5,263,744 in
  `lib64/apple_gptk/external`. This is what made the "AMD graphics driver" warning appear, the Metal 3 /
  Metal 4 selector inert, and the GPTK choice in Settings ineffective. The overlay now covers that tree
  too, with its own idempotency check, running before the `lib/` early-return so an already-overlaid
  runtime is repaired instead of skipped.
- **DXMT no longer leaves GPTK's NVIDIA shims resolvable.** `nvapi64`/`nvngx` stay in the runtime tree
  after a GPTK overlay, so under DXMT — which has no D3DMetal behind them — a game could half-bind an
  NVIDIA adapter that isn't there. They're now explicitly disabled for that backend.

### Added
- GPTK's NVIDIA shims are seeded into the game prefix, so they resolve by name on a runtime that doesn't
  ship them (a wine built from source). A no-op on a CrossOver-derived runtime, which carries them already.

The last two are ports of upstream's `aec535a`, itself credited to this fork for the three controls it
re-implements.

### Note
With GPTK 4 genuinely in play, DLSS is unavailable — a GPTK 4 limitation, not a regression here. It had
been working only because GPTK 3 was still the one running. Selecting GPTK 3 restores it.

## 0.5.0

Media Foundation video playback in a second bottle, saves shared between the two, and a setup that tells
the truth about what it did.

### Added
- **Media Foundation support.** Windows' real MF DLLs (user-supplied, from a licensed install) applied to
  a separate `SteamBottleMF` bottle cloned from the Steam one — separate because the configuration that
  fixes Soulcalibur VI stops DMC5 and Mortal Kombat 1 from starting. Per-game toggle, with the Steam
  client switched to match.
- **Shared save folders** between the two bottles: a picker at toggle time, symlinks into the canonical
  bottle, and removal when a folder is unticked. Identical copies are linked silently; divergent ones are
  flagged and never merged.
- **Cover art for non-Steam games**, copied into `Covers/` so an image from an external drive survives
  that drive being unplugged.
- **Metal 3 / Metal 4 selector** for GPTK's D3D12 path (ported from upstream).
- Backend badge on Steam games' tiles, and a direct shortcut to Wine's Game Controllers panel.
- Italian + English localization across the whole UI, error messages included.
- **Import Wine and DXMT from an installed CrossOver**, from the app: offered during onboarding, and
  available afterwards from Settings → Wine and → DXMT (e.g. after a CrossOver update). DXMT is installed
  as a runtime of its own, since the copy inside CrossOver's Wine tree isn't where detection looks.

### Fixed
- **Fullscreen on GPTK.** Steam's Wine virtual desktop was hardcoded to 1440×900, capping every game
  regardless of the resolution it asked for. It's now sized to the screen's native resolution.
- **GPU vendor identity** for DLSS→MetalFX: `nvngx-on-metalfx` renamed to `nvngx`, plus the builtin
  override.
- **`d3dcompiler_47` was never installed** — the extraction command exited 0 without writing a file.
  Replaced with a native CAB reader (ported from upstream).
- **Half-provisioned bottles reported as success.** Failed components are now named; Core Fonts counts as
  satisfied only when all eleven land, not when the second one does.
- **An interrupted `wineboot` looked like a booted prefix**, making every later setup build on a half-
  booted bottle. Recorded only once it completes.
- **A deleted runtime left the readiness gates green**, because the persisted path was never cleared.
- **Crash-leftover extraction directories** were listed and selectable as installed runtimes.
- **Release search didn't paginate**, so a runtime tag would eventually sink under the app's own releases
  and onboarding would report nothing published.
- **A missing `.sha256` sidecar threw away a completed download** on the first transient failure; it now
  gets one retry, while a 404 stays conclusive.
- **Wrong-`.dmg` GPTK imports** were published and reported as successful while `installed()` found
  nothing.
- The default DLL override set is versioned by content, so a change reaches bottles already set up.
- Guided setup adopts an installed runtime instead of downloading a second one.
- "Open Steam" no longer starts a second client when one is already running in the other bottle.
- A manual game on an unplugged drive is hidden rather than offering a Play button that can only fail.
- MSync isolation for non-Steam bottles; external-drive Steam library discovery; `CX_ROOT`,
  `CX_APPLEGPTK_LIBD3DSHARED_PATH` and GStreamer environment for CrossOver-derived runtimes (which
  unblocked Tekken 8 launching at all); two DXMT detection bugs.
- **The app crashed on opening the library on any Mac but the one that built it.** SwiftPM's generated
  `Bundle.module` accessor resolves the resource bundle beside the .app and then at the absolute build
  path of whoever compiled — neither exists in a shipped app, and it traps rather than returning nil. The
  Steam toolbar icon is loaded by path now, and `build-app.sh` also copies SiloKit's resources flat into
  `Contents/Resources` where `Bundle.main` finds them.
- **A crashed bottle stayed "busy" forever.** Liveness was `fileExists` on the wineserver socket, but the
  files in `/tmp` outlive the process — so after a `kill -9`, a crash or an incomplete shutdown every
  launch was silently refused. It's now `fcntl(F_GETLK)` on the server's lock: who holds it, asked without
  taking it.
- **Setup left a Steam client running.** The shutdown terminated only the tracked pid, but the updater
  re-execs a client Silo didn't spawn; two `steam.exe` and a `wineserver` survived a clean onboarding.
- Developer ID signing.

### Changed
- Error types conform to `LocalizedError`, so a first run's failures read as sentences rather than
  `The operation couldn't be completed. (SiloKit.… error 4.)`.
- Steam readiness failsafe tuned to 25 s against a measured cold start.
- `updateRepo` points at this fork; `wineRepo` stays upstream.
