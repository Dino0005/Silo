#!/usr/bin/env bash
# Build 3Shain's DXMT for an ARM64 Wine: ARM64X PE dlls (aarch64-windows — they serve both arm64 and the
# arm64ec/x86_64 games an ARM64 Wine emulates), i386 PE dlls (i386-windows, for 32-bit games) and an arm64 winemetal.so
# (aarch64-unix) — the unix side of both: a 32-bit PE reaches the host's unix library through Wine's WoW64 thunks,
# exactly as the Intel build's i386 dlls share its x86_64-unix/winemetal.so. Same DXMT tag and the
# same Silo patches (Scripts/dxmt-patches) as the x86_64 build in Scripts/build-dxmt.sh; shared by
# .github/workflows/build-dxmt.yml (job build-arm64), so the two can't drift.
#
# Why: the ARM64 Wines Silo runs (imported from CrossOver Preview) bring CrossOver's own DXMT, which lacks Silo's
# patches (God of War's picture goes dark with any upscaler without 0004). Measured on device 2026-12-25: this
# build fixes it, and DLSS works through its nvapi64/nvngx. Published as its own release asset (dxmt-arm64.txz),
# beside the x86_64 dxmt.tar.xz: with macOS 28 dropping most of Rosetta, only this one will remain.
#
# What it links against: DXMT's winemetal.so needs an aarch64 Wine's winebuild, ntdll.so and the import libs
# libwinecrt0.a / libntdll.a / libdbghelp.a, and the i386 dlls need the i386 import libs. No ARM64 Wine of ours exists
# yet, so those few pieces are built here from the CrossOver FOSS source tarball (the same CROSSOVER_VERSION the x86_64
# Wine uses), configured natively for arm64 with --enable-archs=arm64ec,aarch64,i386. winemac.so does NOT build for arm64 from CrossOver 26 sources
# (d3dmetal_objc.h is x86_64-only); winemetal.so reaches winemac only through dlsym, so an empty stub with the
# install name @rpath/winemac.so is enough to link — at run time the Wine's own winemac.so is beside it.
#
# PREREQUISITES: an Apple Silicon Mac (the build machine must be arm64), full Xcode with the Metal toolchain, and
# the native Homebrew for host tools (Scripts/host-tools.sh: bison for Wine's configure, cmake for LLVM).
#
# Output: dist/dxmt-arm64.txz (+ .sha256) holding {aarch64-windows, i386-windows, aarch64-unix}.
#
# Usage: Scripts/build-dxmt-arm64.sh [dxmt_version]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
set -a
# shellcheck disable=SC1091  # versions.env is resolved at runtime, not available to the linter
. "$ROOT/versions.env"
set +a
VER="${1:-$DXMT_VERSION}"
MINGW_DIR="llvm-mingw-${LLVM_MINGW_ARM64_VERSION}-ucrt-macos-universal"
WORK="$ROOT/.dxmt-build-arm64"
SRC="$WORK/dxmt"
WINE_SRC="$WORK/crossover/sources/wine"
WINE_BUILD="$WORK/wine-build"
WINST="$WORK/wine-install"     # just the pieces DXMT's meson.build reads (-Dwine_install_path)
SDK="$(xcrun --show-sdk-path)"

echo "==> Preflight"
[ "$(uname -m)" = "arm64" ] || { echo "ERROR: needs an Apple Silicon Mac (the Wine pieces are configured natively)"; exit 1; }
xcodebuild -downloadComponent MetalToolchain 2>/dev/null || true
_probe="$(mktemp -d)"; printf 'kernel void _p() {}' > "$_probe/p.metal"
xcrun -sdk macosx metal -c "$_probe/p.metal" -o "$_probe/p.air" >/dev/null 2>&1 \
  || { echo "ERROR: the Metal shader compiler can't run — see Scripts/build-dxmt.sh for the Xcode setup"; exit 1; }
rm -rf "${_probe:?}"

echo "==> Build tools: host tools (native Homebrew: bison, cmake) + meson/ninja venv"
HOST_PATH="$("$ROOT/Scripts/host-tools.sh" | tail -1)"
VENV="$ROOT/.dxmt-llvm/venv"
[ -x "$VENV/bin/meson" ] || { /usr/bin/python3 -m venv "$VENV" && "$VENV/bin/pip" install -q meson ninja; }
export PATH="$HOST_PATH:$VENV/bin:$PATH"

echo "==> LLVM $DXMT_LLVM_VERSION for arm64 (Scripts/build-llvm15.sh, LLVM_ARCH=arm64)"
LLVM15="$(LLVM_ARCH=arm64 "$ROOT/Scripts/build-llvm15.sh" | tail -1)"

rm -rf "${WORK:?}"; mkdir -p "$WORK/toolchains"

echo "==> Cross toolchain: mstorsjo/llvm-mingw $LLVM_MINGW_ARM64_VERSION (ARM64X support)"
curl -fsSL "https://github.com/mstorsjo/llvm-mingw/releases/download/${LLVM_MINGW_ARM64_VERSION}/${MINGW_DIR}.tar.xz" \
  -o "$WORK/llvm-mingw.tar.xz"
echo "$LLVM_MINGW_ARM64_SHA256  $WORK/llvm-mingw.tar.xz" | shasum -a 256 -c --status \
  || { echo "ERROR: llvm-mingw tarball sha256 mismatch"; exit 1; }
tar -xf "$WORK/llvm-mingw.tar.xz" -C "$WORK/toolchains" && rm "$WORK/llvm-mingw.tar.xz"
MINGW="$WORK/toolchains/$MINGW_DIR"
[ -x "$MINGW/bin/arm64ec-w64-mingw32-gcc" ] || { echo "ERROR: unexpected llvm-mingw layout (no arm64ec-w64-mingw32-gcc)"; exit 1; }

echo "==> Wine pieces for aarch64 from crossover-sources-$CROSSOVER_VERSION (FOSS tarball)"
mkdir -p "$WORK/crossover" "$WINE_BUILD"
curl -fsSL "https://media.codeweavers.com/pub/crossover/source/crossover-sources-${CROSSOVER_VERSION}.tar.gz" \
  | tar -xzf - -C "$WORK/crossover" sources/wine
[ -x "$WINE_SRC/configure" ] || { echo "ERROR: no sources/wine/configure in the CrossOver tarball"; exit 1; }
# A clean environment, like the local trial: only the system, bison, the cross toolchain and Homebrew's bin.
# Everything optional is off — only winebuild, ntdll.so and three import libs are built.
WINE_PATH="$HOST_PATH:$MINGW/bin:/usr/bin:/bin:/usr/sbin:/sbin"
( cd "$WINE_BUILD" && env -i HOME="$HOME" PATH="$WINE_PATH" "$WINE_SRC/configure" \
    --enable-archs=arm64ec,aarch64,i386 --without-x --without-freetype --without-gnutls --without-sdl \
    --without-gstreamer --without-vulkan --without-opencl --without-cups --without-sane --without-krb5 \
    --without-netapi --without-pcap --without-usb --without-v4l2 --without-pulse --without-alsa --without-oss \
    --without-dbus --without-inotify --without-unwind --without-capi --without-gphoto --without-ffmpeg \
    > configure.log 2>&1 ) || { tail -30 "$WINE_BUILD/configure.log"; echo "ERROR: Wine configure failed"; exit 1; }
( cd "$WINE_BUILD" && env -i HOME="$HOME" PATH="$WINE_PATH" make -j"$(sysctl -n hw.ncpu)" \
    tools/winebuild/winebuild dlls/winecrt0/aarch64-windows/libwinecrt0.a dlls/ntdll/aarch64-windows/libntdll.a \
    dlls/dbghelp/aarch64-windows/libdbghelp.a dlls/ntdll/ntdll.so \
    dlls/winecrt0/i386-windows/libwinecrt0.a dlls/ntdll/i386-windows/libntdll.a \
    dlls/dbghelp/i386-windows/libdbghelp.a > make.log 2>&1 ) \
  || { grep -m20 -i 'error' "$WINE_BUILD/make.log"; echo "ERROR: building the Wine pieces failed"; exit 1; }
mkdir -p "$WINST/bin" "$WINST/lib/wine/aarch64-windows" "$WINST/lib/wine/i386-windows" "$WINST/lib/wine/aarch64-unix"
cp "$WINE_BUILD/tools/winebuild/winebuild" "$WINST/bin/"
for arch in aarch64-windows i386-windows; do
  cp "$WINE_BUILD"/dlls/{winecrt0,ntdll,dbghelp}/$arch/lib*.a "$WINST/lib/wine/$arch/"
done
cp "$WINE_BUILD/dlls/ntdll/ntdll.so" "$WINST/lib/wine/aarch64-unix/"
echo 'void silo_winemac_link_stub(void) {}' > "$WORK/winemac-stub.c"
/usr/bin/clang -arch arm64 -isysroot "$SDK" -dynamiclib -install_name @rpath/winemac.so \
  -o "$WINST/lib/wine/aarch64-unix/winemac.so" "$WORK/winemac-stub.c"

echo "==> Fetch DXMT $VER ($DXMT_REPO) + submodules, apply Silo's patches"
git clone --depth 1 --branch "$VER" --recurse-submodules --shallow-submodules \
  "https://github.com/${DXMT_REPO}.git" "$SRC"
for p in "$ROOT"/Scripts/dxmt-patches/*.patch; do
  [ -e "$p" ] || break
  echo "==> Apply $(basename "$p")"
  ( cd "$SRC" && patch -p1 --forward < "$p" ) \
    || { echo "ERROR: $(basename "$p") did not apply to DXMT $VER — rebase or drop it"; exit 1; }
done

echo "==> Configure + build (ARM64X + arm64 winemetal.so, then i386 — release)"
cd "$SRC"
# Native toolchain pinned to the system clang by absolute path (llvm-mingw's bare `clang` can't link macOS
# binaries — see Scripts/build-dxmt.sh); the cross compilers are found by their arm64ec-w64-mingw32-* names.
cat > silo-osx-arm64.txt <<EOF
[binaries]
c = ['/usr/bin/clang', '-arch', 'arm64', '-isysroot', '$SDK']
cpp = ['/usr/bin/clang++', '-arch', 'arm64', '-isysroot', '$SDK']
EOF
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$VENV/bin:$MINGW/bin"
build_abi() {  # $1 = meson cross-file, $2 = build dir, then extra meson options
  local cross="$1" dir="$2"; shift 2
  meson setup --cross-file "$cross" --native-file silo-osx-arm64.txt \
    -Dnative_llvm_path="$LLVM15" -Dwine_install_path="$WINST" -Dwine_builtin_dll=true \
    "$@" "$dir" --buildtype release --prefix "$SRC/install" --strip
  meson compile -C "$dir"
  meson install -C "$dir"
}
build_abi build-arm64ec.txt build-arm64 -Denable_nvapi=true -Denable_nvngx=true   # aarch64-windows + aarch64-unix
# 32-bit: PE dlls only (DXMT builds winemetal.so for x86_64/aarch64 alone), into i386-windows. No NVIDIA extensions,
# as in the Intel build (nvapi64 doesn't build for i386). Patch 0007 (pre-fault placed memory) is the one that matters
# here: Batman: Arkham Origins went from 4 to 120 fps with it on Intel.
build_abi build-win32.txt build32

echo "==> Verify"
missing=""
for win in aarch64-windows i386-windows; do
  for f in d3d11.dll dxgi.dll d3d10core.dll winemetal.dll; do
    [ -e "install/$win/$f" ] || missing="$missing $win/$f"
  done
done
[ -e install/aarch64-unix/winemetal.so ] || missing="$missing aarch64-unix/winemetal.so"
[ -z "$missing" ] || { echo "ERROR: build did not produce:$missing"; exit 1; }
"$ROOT/Scripts/check-dxmt-nvext.sh" install "$WINST/bin/winebuild" aarch64-windows
[ "$(lipo -archs install/aarch64-unix/winemetal.so)" = "arm64" ] || { echo "ERROR: winemetal.so is not arm64"; exit 1; }
# ARM64X: the PE machine is ARM64 (0xaa64) and the dll carries the arm64ec half too — `file` says "Aarch64".
file install/aarch64-windows/d3d11.dll | grep -qi "aarch64" || { echo "ERROR: d3d11.dll is not an ARM64(X) PE"; exit 1; }
file install/i386-windows/d3d11.dll | grep -q "Intel 80386" || { echo "ERROR: i386-windows/d3d11.dll is not an i386 PE"; exit 1; }
[ ! -d install/x86-unix ] || { echo "ERROR: the i386 build produced a unix library of its own (x86-unix)"; exit 1; }
"$ROOT/Scripts/fix-winemetal-rpath.sh" install/aarch64-unix/winemetal.so

echo "==> Package"
# .txz, not .tar.xz: Silo up to 0.8.8 installs the FIRST .tar.xz of a release, and GitHub lists assets by name, so a
# "dxmt-arm64.tar.xz" came before "dxmt.tar.xz" and an Intel Mac downloaded the ARM64 build (2026-12-26).
mkdir -p "$ROOT/dist"
( cd install && tar -cJf "$ROOT/dist/dxmt-arm64.txz" --exclude='*.a' aarch64-windows i386-windows aarch64-unix )
( cd "$ROOT/dist" && shasum -a 256 dxmt-arm64.txz > dxmt-arm64.txz.sha256 )
echo "Built: $ROOT/dist/dxmt-arm64.txz (+ .sha256)"
