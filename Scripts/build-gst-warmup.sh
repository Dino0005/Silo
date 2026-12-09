#!/usr/bin/env bash
# Build Silo's GStreamer registry warm-up (Proxy/gst-warmup) into the committed resource
# Sources/SiloKit/Resources/silo-gst-warmup.exe.
#
# Same scheme as Scripts/build-sm2-fix.sh: a Windows PE needs a mingw cross-compiler, which the normal
# SwiftPM build (constraint #1) doesn't have, so the built file is COMMITTED and this script only regenerates
# it after the source changes. Toolchain: mstorsjo/llvm-mingw at LLVM_MINGW_VERSION (versions.env), fetched
# once into .toolchains/ (git-ignored). No Homebrew.
#
# Usage: Scripts/build-gst-warmup.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091
. "$ROOT/versions.env"

MINGW_DIR="llvm-mingw-${LLVM_MINGW_VERSION}-ucrt-macos-universal"
TOOLCHAINS="$ROOT/.toolchains"
CC="$TOOLCHAINS/$MINGW_DIR/bin/x86_64-w64-mingw32-gcc"
SRC="$ROOT/Proxy/gst-warmup"
OUT="$ROOT/Sources/SiloKit/Resources/silo-gst-warmup.exe"

if [ ! -x "$CC" ]; then
  echo "==> Fetch llvm-mingw $LLVM_MINGW_VERSION"
  mkdir -p "$TOOLCHAINS"
  curl -fL "https://github.com/mstorsjo/llvm-mingw/releases/download/${LLVM_MINGW_VERSION}/${MINGW_DIR}.tar.xz" \
    -o "$TOOLCHAINS/llvm-mingw.tar.xz"
  tar -xf "$TOOLCHAINS/llvm-mingw.tar.xz" -C "$TOOLCHAINS"
  rm "$TOOLCHAINS/llvm-mingw.tar.xz"
fi

echo "==> Build $(basename "$OUT")"
# A console program with no window: Silo runs it in the background and reads only its exit code.
"$CC" -O2 -s -std=c11 -Wall -Wextra -mconsole -o "$OUT" "$SRC/warmup.c" -lole32 -luuid
grep -q "Silo GStreamer registry warm-up" "$OUT" || { echo "ERROR: marker missing from $OUT"; exit 1; }
echo "==> Built $OUT"
