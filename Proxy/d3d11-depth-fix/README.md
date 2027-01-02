# d3d11 depth-fix proxy ("Correzione profondità")

Silo's own `d3d11.dll`, placed in front of D3DMetal's or DXMT's `d3d11`. God of War (2018, reverse-Z) draws the
G-buffer with an EQUAL test against the depth prepass; on Metal a few pixels round differently between the two
passes and fail it — white specks. Every depth-stencil state with `DepthFunc = EQUAL` and depth writes off is
created as asked plus a `GREATER_EQUAL` twin, and `OMSetDepthStencilState` binds the twin only for the stencil
references in `SILO_DEPTH_FIX_REFS` (default `0x01,0x03`: small objects and characters). Reference `0x05` holds both
the grass and leaves — alpha-tested cards that the twin draws solid — and the rocks, which kept their specks with
EQUAL. It gets the twin only while the bound rasterizer state culls faces (`SILO_DEPTH_FIX_CULLED_REFS`, default
`0x05`): foliage cards are drawn two-sided (`CullMode NONE`), rocks are not, so `RSSetState` is hooked too and either
call re-decides. The references were measured by MacGameFix (`legacy/wiki/God-of-War.md`, 2026-11-16); the
culling split is Silo's; the code is ours. Everything else is passed through.

**How Silo uses it** (per game, `EnvFlags.depthFix`, the "Depth fix" toggle in the game's settings):
- `GraphicsLinker.overlayGPTK` and `overlayDXMT` keep `d3dm_d3d11.dll` — a copy of the runtime's own `d3d11.dll`
  (D3DMetal's, or DXMT's in the DXMT clone) — beside it (`syncDepthFixRealModule`), refreshed on every overlay, so
  an update never leaves it stale. The
  proxy can't load a second module named `d3d11.dll` (Wine returns the loaded one by base name).
- Before every launch `syncDepthFixProxy` puts this file in the bottle's `system32\d3d11.dll` for a launch
  with the option on, and takes it back out otherwise (Wine's placeholder, or a foreign native file it
  had moved aside). Other games in the same bottle keep `d3d11=b` and load the builtin — measured.
- `LaunchOrchestrator.makePlan` adds `d3d11=n,b` after the backend's overrides and sets `SILO_REAL_D3D11` to
  the copy's `Z:` path (a bottle not booted by that runtime has no placeholder for the name → load by name
  fails with 126). Under DXMT, on every Wine (ARM64 too), God of War also gets
  `DXMT_CONFIG=d3d11.depthEqualAsGreaterEqual=False`: Silo's former DXMT patch 0003 (dropped 2027-01-02) changes the
  test for every draw (grass and leaves solid) and its profile turns it on for `GoW.exe`, so a DXMT built with it
  must have it switched off.

Environment the proxy reads: `SILO_REAL_D3D11`, `SILO_DEPTH_EQUAL_FIX=0` (disable, for A/B),
`SILO_DEPTH_FIX_REFS` (`all`, `none` or a list), `SILO_DEPTH_FIX_CULLED_REFS` (`none` or a list), `SILO_DEPTH_FIX_LOG=<DOS path>` (log file; off when unset — it
also counts the binds every 200,000).

**Build:** `Scripts/build-depth-proxy.sh` → the committed resource `Sources/SiloKit/Resources/silo-depth-fix-d3d11.dll`
(a Windows PE needs llvm-mingw, which the SwiftPM build doesn't have — same scheme as the committed app icon).
Re-run it after changing `proxy.c` and commit the result.

**Verified on device 2026-10-12** (hand setup: proxy next to the exe, copy in the runtime): God of War on GPTK,
correct lighting, no specks, FSR Quality and DLSS Quality; 88 `EQUAL / write 0 / stencil 1` states swapped.
The `system32` placement and `d3d11=b` co-residency were measured 2026-10-13 with a test program.
**Stencil filter verified 2026-11-30** on God of War (GOG) on DXMT: no specks on Kratos, grass, leaves and branches
drawn right; the proxy loaded DXMT's own d3d11 and made one twin per device.
**Culling split verified 2026-11-30** on God of War (GOG) on D3DMetal: rocks clean (they kept specks with 0x05 left
EQUAL), leaves and plants drawn right; of the 0x05 binds about 60% had faces culled, 40% were two-sided.

Our own code, loading the user's own D3DMetal at run time — not an Apple or CodeWeavers binary.
