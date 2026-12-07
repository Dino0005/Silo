# Spider-Man 2 fix proxy (`d3d12.dll`)

Silo's own `d3d12.dll` proxy for Marvel's Spider-Man 2, carrying **macprotips' SpiderMan2Fix**
([github.com/macprotips/SpiderMan2Fix](https://github.com/macprotips/SpiderMan2Fix), Unlicense / public domain).
On M1–M4 Macs D3DMetal reads and writes typed buffer views only up to element 2^28; the game's 2 GB character mesh
pool goes past it, hence the T-pose, the missing heads and the broken symbiote. The fix creates those views raw and
swaps the four shaders that use them for raw-access copies.

| File | Whose |
| --- | --- |
| `proxy.c`, `proxy.def`, `thunks.S` | Silo's: the d3d12 proxy (`D3D12CreateDevice` through the hooks, every other export to D3DMetal at its ordinal), vtable hooks, the fog barrier |
| `sm2fix_core.c`, `sm2fix_core.h` | macprotips', unchanged (shader hash, pipeline-stream parsing) |
| `../../Sources/CShaderFix` | macprotips', unchanged (the shader rewrite Silo runs on the user's Mac) |

The device hooks in `proxy.c` (raw views, shader swap, the build/ini checks) are macprotips' `fix.c` as it is.
The fog barrier follows vkd3d-proton's workaround for `Spider-Man2.exe` (shader `324071d329f05ccc`,
`vkd3d_proton_app_workarounds.json`). Nothing comes from MacGameFix (GPL-3), which carries the same fix differently.

**How Silo uses it:** `SpiderMan2Fix.sync`, before every launch of the game (`LaunchOrchestrator.launchInBottle`),
with `EnvFlags.spiderMan2Fix` on (the default) and GPTK: the shaders are rebuilt from the user's own
`Spider-Man2.exe` with Microsoft's DXC (`DXCTools`, release `dxc-<commit>` built by `build-dxc.yml`) into Silo's own
folder (`AppPaths.spiderMan2FixDir`) with `silo-sm2-fix.ini` naming the game build, and this file goes into the
bottle's `system32` as `d3d12.dll`. The launch adds `d3d12=n,b`, `SILO_REAL_D3D12` (D3DMetal's renamed copy in the
runtime) and `SILO_SM2_FIX_DIR`; every other launch in the bottle keeps Wine's builtin. Nothing is put in the game's
folder. Off, or under DXMT, the proxy and Silo's files go. The proxy logs to `silo-sm2-fix.log` in that folder.

**Until 2026-12-07** this file was an `amd_ags_x64.dll` carrier in the game's folder (the original renamed
`amd_ags_x64_real.dll`, a loader notification re-pointing `d3d12.dll`'s `D3D12CreateDevice`); the first launch with
the new Silo puts the game's own DLL back.

**Build:** `Scripts/build-sm2-fix.sh` → the committed resource `Sources/SiloKit/Resources/silo-sm2-fix-d3d12.dll`
(llvm-mingw, like the depth-fix proxy). Re-run it after changing the sources and commit the result.

**Verified on device 2026-11-22** (M3 Pro, GPTK, Metal 3, game build `6a79a155-0d069000`): characters animate,
heads back; log: 1 wide SRV + 1 wide UAV made raw, 4 shaders replaced, ~10 900 fog barriers in one session.
