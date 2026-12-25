#!/usr/bin/env bash
# Valve's Proton lsteamclient + steam.exe helper, built inside Silo's Wine (native-macOS-Steam bridge).
#
# lsteamclient is the bridge from a Windows game's steam_api to the macOS Steam client (steamclient.dylib);
# steam.exe (Proton's steam_helper) is the stand-in Steam process the game is started under. Wine patch 0003
# routes steamclient64.dll / steamclient.dll to lsteamclient (only with SILO_LSTEAMCLIENT=1), patch 0008 lets
# makedep build its C++ unix half. Sources: Proton at PROTON_COMMIT (versions.env), verified by digest, plus
# Silo's own patches in Scripts/lsteamclient-patches — each carries its rationale. Nothing from NotProton.
# Licences: steam_helper is BSD-3 (Valve); lsteamclient/ is under the Steamworks SDK licence (its LICENSE,
# installed next to the binaries); cxx.h is LGPL-2.1 (Wine).
#
# Usage:
#   Scripts/add-lsteamclient.sh source  <wine_src> [cache_dir]
#       before configure: puts dlls/lsteamclient + programs/steam_helper into the Wine source and registers
#       both in its configure script.
#   Scripts/add-lsteamclient.sh install <wine_src> <install_dir>
#       after `make install`: moves steam.exe out of lib/wine (else wineboot would put a placeholder
#       C:\windows\system32\steam.exe into every new prefix) to share/silo/native-steam/, with the licences.
#   Scripts/add-lsteamclient.sh arm64 <wine_build_dir> <out.so>
#       after `make`: the unix half again, for arm64 (an ARM64 Wine's bridge).
#   Scripts/add-lsteamclient.sh bridge <install_dir> <arm64.so> <out_dir>
#       after signing the tree: the ARM64 bridge package, steam-bridge-arm64.txz (+ .sha256).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
set -a; . "$ROOT/versions.env"; set +a

# The digest of versions.env: sha256 over the "shasum -a 256" lines of every file, sorted by path.
tree_digest() {
  ( cd "$1" && find lsteamclient steam_helper -type f | LC_ALL=C sort | while IFS= read -r f; do
      shasum -a 256 "$f"; done | shasum -a 256 | cut -d' ' -f1 )
}

cmd_source() {
  local wine_src cache base tarball
  wine_src="$(cd "$1" && pwd)"
  cache="${2:-$ROOT/.wine-build}/proton-$PROTON_COMMIT"
  base="$cache/src"
  tarball="$cache/proton.tar.gz"

  if [ ! -d "$base" ]; then
    mkdir -p "$cache"
    if [ ! -f "$tarball" ]; then
      echo "==> Fetch Proton $PROTON_COMMIT"
      curl -fsSL -o "$tarball.part" "https://codeload.github.com/ValveSoftware/Proton/tar.gz/$PROTON_COMMIT"
      mv "$tarball.part" "$tarball"
    fi
    rm -rf "$base.part" && mkdir -p "$base.part"
    tar -xzf "$tarball" -C "$base.part" --strip-components=1 '*/lsteamclient/' '*/steam_helper/' '*/LICENSE.proton'
    mv "$base.part" "$base"
  fi

  local got; got="$(tree_digest "$base")"
  if [ "$got" != "$PROTON_LSC_DIGEST" ]; then
    echo "ERROR: Proton sources at $base don't match PROTON_LSC_DIGEST" >&2
    echo "       expected $PROTON_LSC_DIGEST" >&2
    echo "       got      $got   (delete $cache to refetch)" >&2
    exit 1
  fi
  echo "==> Proton $PROTON_COMMIT verified"

  # Patch a scratch copy (the patches use Proton's own paths), then move it into the Wine tree.
  local stage="$cache/stage"
  rm -rf "$stage" && mkdir -p "$stage"
  cp -R "$base/lsteamclient" "$base/steam_helper" "$stage/"
  cp "$base/LICENSE.proton" "$stage/steam_helper/LICENSE.proton"
  for p in "$ROOT"/Scripts/lsteamclient-patches/*.patch; do
    [ -e "$p" ] || break
    echo "==> Apply lsteamclient $(basename "$p")"
    ( cd "$stage" && patch -p1 --forward --quiet < "$p" ) \
      || { echo "ERROR: $(basename "$p") did not apply to Proton $PROTON_COMMIT — rebase it" >&2; exit 1; }
  done
  rm -rf "$wine_src/dlls/lsteamclient" "$wine_src/programs/steam_helper"
  mv "$stage/lsteamclient" "$wine_src/dlls/lsteamclient"
  mv "$stage/steam_helper" "$wine_src/programs/steam_helper"

  # Register both modules: configure is what writes the top Makefile's SUBDIRS (config.status rewrites any
  # hand edit). An unset enable_* variable means "build it", like every stock module.
  python3 -I - "$wine_src/configure" <<'EOF'
import sys
path = sys.argv[1]
text = open(path).read()
for anchor, line in (
    ("wine_fn_config_makefile dlls/winebus.sys enable_winebus_sys\n",
     "wine_fn_config_makefile dlls/lsteamclient enable_lsteamclient\n"),
    ("wine_fn_config_makefile programs/start enable_start\n",
     "wine_fn_config_makefile programs/steam_helper enable_steam_helper\n"),
):
    if line in text:
        continue
    if anchor not in text:
        sys.exit("ERROR: configure has no line %r to register %r after" % (anchor.strip(), line.strip()))
    text = text.replace(anchor, anchor + line, 1)
open(path, "w").write(text)
EOF
  echo "==> lsteamclient + steam_helper registered in $wine_src/configure"
}

cmd_install() {
  local wine_src install out
  wine_src="$(cd "$1" && pwd)"
  install="$(cd "$2" && pwd)"
  out="$install/share/silo/native-steam"
  mkdir -p "$out"
  for f in lib/wine/x86_64-windows/lsteamclient.dll lib/wine/i386-windows/lsteamclient.dll \
           lib/wine/x86_64-unix/lsteamclient.so lib/wine/x86_64-windows/steam.exe; do
    [ -f "$install/$f" ] || { echo "ERROR: $f missing from $install — was configure run after 'source'?" >&2; exit 1; }
  done
  mv "$install/lib/wine/x86_64-windows/steam.exe" "$out/steam.exe"
  rm -f "$install/lib/wine/i386-windows/steam.exe"   # the bridge only uses the 64-bit helper
  cp "$wine_src/dlls/lsteamclient/LICENSE" "$out/LICENSE.lsteamclient"
  cp "$wine_src/programs/steam_helper/LICENSE.proton" "$out/LICENSE.steam_helper"
  echo "==> native-steam bridge: lsteamclient in lib/wine, steam.exe in share/silo/native-steam"
}

# The unix half again, for arm64: the bridge on an ARM64 Wine (an imported CrossOver one) needs an
# aarch64-unix/lsteamclient.so next to the same x86_64 lsteamclient.dll. Our Wine is built x86_64 only, so the
# 219 unix compile commands configure wrote into compile_commands.json are replayed with `-arch arm64`.
# The link needs an arm64 ntdll.so for the 11 symbols lsteamclient imports; ours is a stub built here with
# install name @rpath/ntdll.so, so at run time the ARM64 Wine's own ntdll.so (which exports all 11) is bound —
# nothing from any other Wine is linked in or shipped.
cmd_arm64() {
  local build out work
  build="$(cd "$1" && pwd)"
  out="$2"
  [ -f "$build/compile_commands.json" ] || { echo "ERROR: no compile_commands.json in $build — run configure first" >&2; exit 1; }
  work="$(mktemp -d "${TMPDIR:-/tmp}/lsc-arm64.XXXXXX")"
  # The path is expanded now: the trap runs at exit, after this function's locals are gone (with `set -u` a
  # deferred "$work" is an unbound variable there, and the script then exits 1 although the build succeeded).
  trap "rm -rf '$work'" EXIT
  mkdir -p "$work/obj"

  cat > "$work/ntdll_stub.c" <<'EOF'
/* Link-time stand-in for an arm64 ntdll.so: only the names lsteamclient imports. Never loaded. */
#define STUB(name) void name(void) {}
STUB(NtClose) STUB(NtCreateKey) STUB(NtQueryInformationToken) STUB(NtSetValueKey)
STUB(__wine_dbg_header) STUB(__wine_dbg_output) STUB(__wine_dbg_strdup)
STUB(ntdll_get_dos_file_name) STUB(ntdll_get_unix_file_name) STUB(ntdll_umbstowcs) STUB(ntdll_wcstoumbs)
EOF
  clang -arch arm64 -dynamiclib -install_name @rpath/ntdll.so -o "$work/ntdll.so" "$work/ntdll_stub.c"

  echo "==> Compile lsteamclient's unix half for arm64"
  python3 -I - "$build/compile_commands.json" "$work/obj" "$work/objs.txt" <<'EOF'
import json, os, shlex, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
db, objdir, listing = sys.argv[1:4]
jobs = []
for e in json.load(open(db)):
    args = shlex.split(e["command"]) if "command" in e else e["arguments"]
    if "/dlls/lsteamclient/" not in e["file"] or "-arch" not in args:
        continue                                   # the PE halves are built by mingw, without -arch
    i = args.index("-arch")
    if args[i + 1] != "x86_64":
        sys.exit("ERROR: unexpected -arch %s in %s" % (args[i + 1], e["file"]))
    args[i + 1] = "arm64"
    o = args.index("-o")
    args[o + 1] = os.path.join(objdir, os.path.basename(args[o + 1]))
    jobs.append((args, e["directory"], e["file"]))
if not jobs:
    sys.exit("ERROR: no lsteamclient unix compile commands found")
def run(job):
    args, cwd, src = job
    r = subprocess.run(args, cwd=cwd, capture_output=True, text=True)
    return src, r.returncode, r.stderr
failed = [(s, err) for s, rc, err in ThreadPoolExecutor(os.cpu_count() or 4).map(run, jobs) if rc]
for s, err in failed:
    print("FAILED %s\n%s" % (s, err[-2000:]), file=sys.stderr)
if failed:
    sys.exit("ERROR: %d of %d arm64 compiles failed" % (len(failed), len(jobs)))
names = [os.path.join(objdir, os.path.basename(a[a.index("-o") + 1])) for a, _, _ in jobs]
if len(set(names)) != len(names):
    sys.exit("ERROR: two objects share a name")
open(listing, "w").write("\n".join(names) + "\n")
print("==> %d objects" % len(jobs))
EOF

  mkdir -p "$(dirname "$out")"
  # shellcheck disable=SC2046
  clang -arch arm64 -o "$out" -dynamiclib -install_name @rpath/lsteamclient.so -Wl,-rpath,@loader_path/ \
    $(cat "$work/objs.txt") "$work/ntdll.so" -lc++
  lipo -archs "$out" | grep -qx arm64 || { echo "ERROR: $out is not arm64-only" >&2; exit 1; }
  otool -L "$out" | grep -q "@rpath/ntdll.so" || { echo "ERROR: $out does not bind @rpath/ntdll.so" >&2; exit 1; }
  echo "==> arm64 lsteamclient.so: $out"
}

# The ARM64 Wine's bridge as its own release asset, so a Mac that only runs an ARM64 Wine never has to download
# the x86_64 one for it: the Windows halves of the same build (lsteamclient.dll x86_64 + i386, steam.exe — read
# from the SIGNED install tree) + the arm64 unix half from `arm64`, in the layout Silo's `RuntimesARM64/.bridge`
# uses. Writes <out_dir>/steam-bridge-arm64.txz + .sha256 (Silo verifies it before extracting).
# .txz, not .tar.xz: Silo up to 0.8.8 installs the FIRST .tar.xz of a release, and GitHub lists assets by name —
# "steam-bridge-arm64.tar.xz" came before "wine.tar.xz", so Settings → Wine downloaded the bridge (2026-12-26).
cmd_bridge() {
  local install so outdir stage name=steam-bridge-arm64
  install="$(cd "$1" && pwd)"
  so="$2"
  mkdir -p "$3"; outdir="$(cd "$3" && pwd)"
  stage="$(mktemp -d "${TMPDIR:-/tmp}/lsc-bridge.XXXXXX")"
  trap "rm -rf '$stage'" EXIT   # expanded now, as in cmd_arm64
  mkdir -p "$stage/x86_64-windows" "$stage/i386-windows" "$stage/aarch64-unix"
  cp "$install/share/silo/native-steam/steam.exe" "$stage/steam.exe"
  cp "$install/lib/wine/x86_64-windows/lsteamclient.dll" "$stage/x86_64-windows/"
  cp "$install/lib/wine/i386-windows/lsteamclient.dll" "$stage/i386-windows/"
  cp "$so" "$stage/aarch64-unix/lsteamclient.so"
  cp "$install/share/silo/native-steam/LICENSE.lsteamclient" "$install/share/silo/native-steam/LICENSE.steam_helper" "$stage/"
  codesign --force --sign "${SILO_SIGN_IDENTITY:--}" "$stage/aarch64-unix/lsteamclient.so"
  grep -q SILO_SC64_HOOK "$stage/x86_64-windows/lsteamclient.dll" \
    || { echo "ERROR: lsteamclient.dll lacks patch 0006 (no SILO_SC64_HOOK)" >&2; exit 1; }
  ( cd "$stage" && tar -cJf "$outdir/$name.txz" . )
  ( cd "$outdir" && shasum -a 256 "$name.txz" > "$name.txz.sha256" )
  echo "==> $outdir/$name.txz (+ .sha256)"
}

case "${1:-}" in
  source)  [ $# -ge 2 ] || { echo "usage: $0 source <wine_src> [cache_dir]" >&2; exit 2; }; cmd_source "$2" "${3:-}" ;;
  bridge)  [ $# -eq 4 ] || { echo "usage: $0 bridge <install_dir> <arm64.so> <out_dir>" >&2; exit 2; }; cmd_bridge "$2" "$3" "$4" ;;
  install) [ $# -eq 3 ] || { echo "usage: $0 install <wine_src> <install_dir>" >&2; exit 2; }; cmd_install "$2" "$3" ;;
  arm64)   [ $# -eq 3 ] || { echo "usage: $0 arm64 <wine_build_dir> <out.so>" >&2; exit 2; }; cmd_arm64 "$2" "$3" ;;
  *) echo "usage: $0 source|install|arm64|bridge ..." >&2; exit 2 ;;
esac
