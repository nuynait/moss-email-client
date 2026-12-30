#!/bin/bash
# Gets the tools that ship inside the app (DESIGN.md §43.2, §43.4) into build/vendor, once per version:
#   tmux/tmux           built from source, linked only against macOS's own libraries
#   nvim/               Neovim's official Apple Silicon build
#   licenses/           their license texts, shown in the app
# Every download is checked against the SHA-256 below before anything uses it. The app target copies and signs the
# result (scripts/embed-tools.sh). install.sh and release.sh run this first; it does nothing when all is there.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/build/vendor"
MIN_MACOS=26.0

TMUX_V=3.8a       TMUX_SHA=fabf29af2d69e2760f3d07aed912f281907290a25ec4459e31e4b8cff154d0c9
EVENT_V=2.1.13    EVENT_SHA=f7e9383b8c0baa81b687e5b5eecc01beefaf1b19b64151d95ed61647fe7a315c
UTF8_V=2.12.0     UTF8_SHA=f564011d38b2888d583d510b08e69ffa15aa117155db1b9b49ef1dfe1fa25111
# tmux asks for jemalloc on macOS: Apple's calloc doesn't always return cleared memory.
JEM_V=5.4.0       JEM_SHA=200776fac271093e7c2f21edd6d62657ecd2be578d9328633f2a86bfa6ef4f1d
NVIM_V=0.12.2     NVIM_SHA=eeddee1009734f9071266e6b1b8a70308cb60cbcc45f5e1c1023adc471450fee

STAMP="tmux $TMUX_V libevent $EVENT_V utf8proc $UTF8_V jemalloc $JEM_V nvim $NVIM_V macos $MIN_MACOS r1"
[ "$(cat "$OUT/versions" 2>/dev/null)" = "$STAMP" ] && exit 0
echo "getting tmux $TMUX_V and Neovim $NVIM_V (once per version)…"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
CACHE="$PWD/build/vendor-downloads"
rm -rf "$OUT"; mkdir -p "$OUT/tmux" "$OUT/licenses" "$CACHE"

get() { # url sha256 folder
  local file="$CACHE/$2.tar.gz"   # named by checksum: a download is kept for the next run
  [ -f "$file" ] || { curl -fsSL --retry 3 -o "$file.part" "$1" && mv "$file.part" "$file"; }
  echo "$2  $file" | shasum -a 256 -c - >/dev/null || { rm -f "$file"; echo "checksum mismatch: $1" >&2; exit 1; }
  mkdir "$WORK/$3"; tar -xf "$file" -C "$WORK/$3" --strip-components 1
}
get "https://github.com/tmux/tmux/releases/download/$TMUX_V/tmux-$TMUX_V.tar.gz" $TMUX_SHA tmux & p1=$!
get "https://github.com/libevent/libevent/releases/download/release-$EVENT_V-stable/libevent-$EVENT_V-stable.tar.gz" $EVENT_SHA libevent & p2=$!
get "https://github.com/JuliaStrings/utf8proc/archive/refs/tags/v$UTF8_V.tar.gz" $UTF8_SHA utf8proc & p3=$!
get "https://github.com/neovim/neovim/releases/download/v$NVIM_V/nvim-macos-arm64.tar.gz" $NVIM_SHA nvim & p4=$!
get "https://github.com/jemalloc/jemalloc/releases/download/$JEM_V/jemalloc-$JEM_V.tar.bz2" $JEM_SHA jemalloc & p5=$!
for p in $p1 $p2 $p3 $p4 $p5; do wait $p; done

SDK="$(xcrun --sdk macosx --show-sdk-path)"
# The SDK goes into the compiler command itself: configure's header checks run it without CFLAGS.
export CC="$(xcrun --sdk macosx -f clang) -arch arm64 -isysroot $SDK -mmacosx-version-min=$MIN_MACOS"
export MACOSX_DEPLOYMENT_TARGET=$MIN_MACOS
FLAGS="-Os"
LOG="$OUT/build.log"

# Static libraries in a prefix of our own, so nothing from Homebrew is linked. Kept per version.
PREFIX="$CACHE/libs-$EVENT_V-$UTF8_V-$JEM_V-$MIN_MACOS"
if [ ! -f "$PREFIX/done" ]; then
  rm -rf "$PREFIX"; mkdir -p "$PREFIX/lib" "$PREFIX/include"
  ( cd "$WORK/libevent"
    ./configure --prefix="$PREFIX" --disable-shared --enable-static --disable-openssl --disable-samples \
      --disable-libevent-regress CFLAGS="$FLAGS" PKG_CONFIG=false
    make -j6 && make install ) >"$LOG.event" 2>&1 & p1=$!
  ( cd "$WORK/utf8proc" && make libutf8proc.a CC="$CC" CFLAGS="$FLAGS -std=c99 -DUTF8PROC_EXPORTS -DUTF8PROC_STATIC" ) >"$LOG.utf8" 2>&1 & p2=$!
  ( cd "$WORK/jemalloc"
    ./configure --prefix="$PREFIX" --disable-shared --enable-static --disable-cxx --disable-doc \
      CFLAGS="$FLAGS" EXTRA_CFLAGS="$FLAGS"
    make -j6 build_lib_static && make install_include install_lib_static ) >"$LOG.jemalloc" 2>&1 & p3=$!
  wait $p1 || { tail -20 "$LOG.event" >&2; exit 1; }
  wait $p2 || { tail -20 "$LOG.utf8" >&2; exit 1; }
  wait $p3 || { tail -20 "$LOG.jemalloc" >&2; exit 1; }
  cp "$WORK/utf8proc/libutf8proc.a" "$PREFIX/lib/"; cp "$WORK/utf8proc/utf8proc.h" "$PREFIX/include/"
  touch "$PREFIX/done"
fi

( cd "$WORK/tmux"
  # -force_load: jemalloc takes over malloc from a start-up function nothing refers to, which the linker would drop.
  ./configure --enable-utf8proc --enable-jemalloc --sysconfdir=/nonexistent PKG_CONFIG=false \
    CFLAGS="$FLAGS -DUTF8PROC_STATIC" CPPFLAGS="-I$PREFIX/include" LDFLAGS="-L$PREFIX/lib" \
    LIBEVENT_CORE_CFLAGS="-I$PREFIX/include" LIBEVENT_CORE_LIBS="$PREFIX/lib/libevent_core.a" \
    JEMALLOC_CFLAGS="-I$PREFIX/include" JEMALLOC_LIBS="-Wl,-force_load,$PREFIX/lib/libjemalloc.a" \
    LIBNCURSES_CFLAGS=" " LIBNCURSES_LIBS="-lncurses" \
    LIBUTF8PROC_CFLAGS="-I$PREFIX/include" LIBUTF8PROC_LIBS="$PREFIX/lib/libutf8proc.a"
  make -j8 ) >"$LOG" 2>&1 || { tail -30 "$LOG" >&2; exit 1; }
cp "$WORK/tmux/tmux" "$OUT/tmux/tmux"; strip "$OUT/tmux/tmux"
if otool -L "$OUT/tmux/tmux" | tail -n +2 | grep -vE '^\s*/(usr/lib|System)/'; then
  echo "tmux links against something that isn't part of macOS" >&2; exit 1
fi

# The manual and the tutor are left out (the editor opens one draft, nothing else).
mv "$WORK/nvim" "$OUT/nvim"
rm -rf "$OUT/nvim/share/nvim/runtime/doc" "$OUT/nvim/share/nvim/runtime/tutor" "$OUT/nvim/share/man" \
  "$OUT/nvim/share/applications" "$OUT/nvim/share/icons" "$OUT/nvim/share/locale"

cp "$WORK/tmux/COPYING" "$OUT/licenses/tmux.txt"
cp "$WORK/libevent/LICENSE" "$OUT/licenses/libevent.txt"
cp "$WORK/utf8proc/LICENSE.md" "$OUT/licenses/utf8proc.txt"
cp "$WORK/jemalloc/COPYING" "$OUT/licenses/jemalloc.txt"
curl -fsSL --retry 3 -o "$OUT/licenses/neovim.txt" "https://raw.githubusercontent.com/neovim/neovim/v$NVIM_V/LICENSE.txt"
echo "$STAMP" >"$OUT/versions"
echo "tools ready in build/vendor ($(du -sh "$OUT" | cut -f1 | tr -d ' '))"
