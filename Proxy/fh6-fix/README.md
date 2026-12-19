# Forza Horizon 6 fix proxy (`d3d12.dll`)

Highball's D3DMetal shim ("tsshim", by Gauthier Piarrette, **GPL-3.0**,
[github.com/gauthierpiarrette/highball](https://github.com/gauthierpiarrette/highball) `spike/tsshim`) in the extended
form MetalHorizon X ships for Forza Horizon 6
([github.com/alexandreunitypro/MetalHorizon-FH6-Mac-Launcher](https://github.com/alexandreunitypro/MetalHorizon-FH6-Mac-Launcher)
`tools/tsshim`, commit `44af5d0`, GPL-3.0). Silo is GPL-3.0-or-later, so the files are taken as they are, with their
licence. `d3d12.c`'s header lists every hook and the measurements behind it.

| File | Whose |
| --- | --- |
| `d3d12.c`, `d3d12.def` | Highball's shim as MetalHorizon X carries it, plus the Silo changes below |
| `dxil_shadingrate.c/.h`, `inspect.c/.h` | MetalHorizon X's, unchanged |
| `smallbc.c/.h` | Silo's: tiny block-compressed reserved textures made committed (below) |
| `excwatch.c/.h` | Silo's: exception recorder for crash hunting, off by default (below) |
| `silo_d3d12_compat.h` | Silo's: `ID3D12DeviceFactory` for the pinned llvm-mingw (`LLVM_MINGW_VERSION`), from Microsoft's d3d12.idl |

**Silo's changes to `d3d12.c`** (each marked `Silo:`):
- `load_real` reads `SILO_REAL_D3D12` (D3DMetal's renamed copy in the runtime, `d3dm_d3d12.dll`) before Highball's
  `HB_D3D12_REAL`, as Silo's other d3d12 proxies do; `silo_marker` lets Silo recognise the file in system32.
- Timestamps are served by the shim only when D3DMetal's don't work: GPTK 4 beta 4 has real ones (1 GHz, measured
  2026-12-19), and CPU stamps would hide GPU time from a game's dynamic resolution. `SILO_TSSHIM_TIMESTAMPS=1|0`
  forces it.
- `smallbc.c` (Silo's): the **black, glossy building walls**. Metal mishandles a placement-sparse texture in a BC
  format whose top level is a single 4x4 block and that has more than one level: after level 0 is written, the smaller
  levels read back wrong (Inesh Dey, highball-engine PR #35, fixed there in KosmicKrisp). D3DMetal builds reserved
  resources on the same Metal sparse textures: `~/Silo-eval/smallbc-probe` (upload a different block per level, read
  back) measured 6 of 9 blocks wrong for BC1/BC3/BC7 4x4 with 3 levels, 0 for 8x8 and for committed textures
  (2026-12-19, GPTK 4 beta 4). So `CreateReservedResource/1/2` of that shape makes a committed texture instead;
  `GetResourceTiling` answers what D3DMetal answers for it (all levels packed, one tile per slice), and
  `UpdateTileMappings`/`CopyTileMappings`/`CopyTiles` on it do nothing. 0 wrong blocks with it.
  `SILO_TSSHIM_SMALL_BC=0` turns it off. `HB_TSSHIM_DEBUG` now also creates `C:\highball\logs` itself.
- `excwatch.c` (Silo's, `SILO_TSSHIM_EXCEPTIONS=1`): FH6 sometimes dies with "Unhandled Exception" and an all-zero
  stack in its CrashReport.xml, then hangs while terminating. A first vectored handler writes each exception to
  `C:\highball\logs\exceptions-<pid>.log`: code, address, module + offset, registers and the unwound stack. Each
  (code, place) pair is written once and then at 10, 100, 1000... (the copy protection's #UD waves), raised exceptions
  are told apart by their caller, the file stops at 64 MB. It never handles anything, takes no loader or CRT lock
  (module names from the PE export directory via VirtualQuery). Checked in a test bottle with a small program
  (access violation, 1000 #UD, C++ throws from two places) on 2026-12-19.

**Measured on this Mac (M3 Pro, macOS 27.3, GPTK 4 beta 4, 2026-12-19)**, with a small D3D12 probe, no game:
the shim loads, reaches D3DMetal and patches the device. Beta 4 already answers a shader model 6.10 question
(0x6a → 0x68), so the FH205/FH206 hook does nothing there; it stays for older D3DMetal. The other hooks
(depth resolve, appended offsets, SV_ShadingRate, unused blend) are untested here until the game is.

**Switches** (the game's extra environment): `HB_D3D12_TSSHIM=0` makes the whole shim a pass-through;
`HB_TSSHIM_APPEND_OFFSETS=0`, `HB_TSSHIM_SHADINGRATE=0`, `HB_TSSHIM_UNUSED_BLEND=0`, `HB_TSSHIM_DEPTHRESOLVE=1`,
`SILO_TSSHIM_SMALL_BC=0` undo one hook each; `HB_TSSHIM_DEPTH_EQUAL=1` turns on their experimental fix for FH6's black near foliage (EQUAL depth test
after a pre-pass); `HB_TSSHIM_DEBUG=1` logs to `C:\highball\logs\tsshim-<pid>.log` in the bottle.

**How Silo uses it:** `ForzaHorizon6Fix.sync` before every launch of `forzahorizon6.exe` (Steam app 2483190) with
`EnvFlags.forzaHorizon6Fix` on (the default) and GPTK: the file goes into the bottle's system32 as `d3d12.dll`
(`SiloD3D12Proxy`, the slot Silo's d3d12 proxies share), the launch adds `d3d12=n,b` + `SILO_REAL_D3D12`. Nothing in
the game's folder.

**Build:** `Scripts/build-fh6-fix.sh` → the committed resource `Sources/SiloKit/Resources/silo-fh6-fix-d3d12.dll`.
