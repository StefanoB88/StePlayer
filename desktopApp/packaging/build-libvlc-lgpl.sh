#!/bin/bash
# libVLC for Windows x64 built from source WITHOUT GPL code, for the Microsoft Store package (LGPL 2.1 only).
# Runs inside VideoLAN's own Windows cross-compilation image (the one their CI uses for VLC 3.0):
#   docker run --rm -u root -e HOME=/root -v "$PWD:/work" -w /work \
#     registry.videolan.org/vlc-debian-win64-3.0:20260820114402 bash desktopApp/packaging/build-libvlc-lgpl.sh 3.0.24 /work/libvlc-lgpl
#
# - contribs (FFmpeg, GnuTLS, libass, …) are built from source with --disable-gpl --disable-gnuv3: no GPL library
#   (a52, dca, libmpeg2, faad, mad, x264, x265, postproc, dvdread/dvdnav…) and no (L)GPLv3 code, FFmpeg without
#   --enable-gpl. VideoLAN's prebuilt contribs are never used (they are GPL builds).
# - --enable-ad-clauses: FreeType (subtitle text) under its own FreeType License instead of the GPL; it asks for a
#   credit in the documentation, shown in Settings > Licences.
# - libVLC only (-z): no vlc.exe, no Qt/skins interfaces.
# - the contribs are packaged in <contrib-cache> (VLC's own "prebuilt contribs" format) and reused from there next
#   time, also when the VLC build itself failed: the contribs are the long part (about 45 minutes).
# Output: <out>/libvlc.dll, <out>/libvlccore.dll, <out>/plugins/**.dll (stripped) and BUILD-INFO.txt.
set -euo pipefail
VERSION="${1:-3.0.24}"
OUT="${2:?output directory (absolute)}"
CONTRIB_CACHE="${3:-$(pwd)/contrib-cache}"
export CONTRIBFLAGS="${CONTRIBFLAGS:---disable-gpl --disable-gnuv3 --enable-ad-clauses}"
SRC="$(pwd)/vlc-src"
STAGE="$(pwd)/vlc-stage"

rm -rf "$SRC" "$STAGE"
git clone --depth 1 --branch "$VERSION" https://code.videolan.org/videolan/vlc.git "$SRC"
cd "$SRC"
# VideoLAN's scripts ask explicitly for modules whose libraries are GPL or (L)GPLv3 (DVD, faad, live555 RTSP,
# zvbi teletext, goom) or that StePlayer never loads (Lua scripts, shoutcast output, CDDB, caca): without the
# library an explicit --enable stops configure, so they are left to auto-detection (absent = not built).
sed -i -e 's/ --enable-dvdread//' -e 's/ --enable-caca//' extras/package/win32/build.sh
sed -i -E '/--enable-(lua|faad|live555|shout|goom|libcddb|zvbi|mpc)/d' extras/package/win32/configure.sh
sed -i 's/--disable-telx//' extras/package/win32/configure.sh

# Contribs: our own LGPL package from the cache when present (-p), otherwise built and packaged (-c).
PKG="$(ls "$CONTRIB_CACHE"/vlc-contrib-*.tar.* 2>/dev/null | head -n1 || true)"
if [ -n "$PKG" ]; then
  echo "Contrib LGPL dalla cache: $PKG"
  export VLC_PREBUILT_CONTRIBS_URL="file://$PKG"
  MODE=-p
else
  MODE=-c
fi
set +e
extras/package/win32/build.sh -r -z -a x86_64 $MODE -o "$STAGE"
STATUS=$?
set -e
if [ "$MODE" = "-c" ]; then
  NEWPKG="$(ls contrib/vlc-contrib-*.tar.* contrib/contrib-win64/vlc-contrib-*.tar.* 2>/dev/null | head -n1 || true)"
  if [ -n "$NEWPKG" ]; then mkdir -p "$CONTRIB_CACHE"; cp "$NEWPKG" "$CONTRIB_CACHE/"; echo "Contrib LGPL salvati: $NEWPKG"; fi
fi
[ "$STATUS" -eq 0 ] || exit "$STATUS"

# Collect libvlc.dll, libvlccore.dll and the plugins wherever the install step put them.
rm -rf "$OUT"
mkdir -p "$OUT"
LIBVLC="$(find "$STAGE" "$SRC/win64" -name libvlc.dll -print -quit)"
LIBCORE="$(find "$STAGE" "$SRC/win64" -name libvlccore.dll -print -quit)"
PLUGINS="$(find "$STAGE" "$SRC/win64" -type d -name plugins -path '*vlc*' -print -quit 2>/dev/null || true)"
[ -z "$PLUGINS" ] && PLUGINS="$(find "$STAGE" -type d -name plugins -print -quit)"
cp "$LIBVLC" "$LIBCORE" "$OUT/"
(cd "$PLUGINS" && find . -name '*.dll' -exec install -D {} "$OUT/plugins/{}" \;)
find "$OUT" -name '*.dll' -exec x86_64-w64-mingw32-strip --strip-unneeded {} \;
cp COPYING.LIB "$OUT/COPYING.LIB.txt"
cat > "$OUT/BUILD-INFO.txt" <<EOF
libVLC $VERSION for Windows x64, built by StePlayer's CI from https://code.videolan.org/videolan/vlc (tag $VERSION)
with desktopApp/packaging/build-libvlc-lgpl.sh: contribs configured with $CONTRIBFLAGS (no GPL, no (L)GPLv3 code),
libVLC only (no interfaces). License: GNU LGPL 2.1 or later. Source: the tag above and the contrib tarballs it lists.
FreeType under the FreeType License: portions of this software are copyright The FreeType Project (www.freetype.org).
EOF
echo "libVLC LGPL: $(find "$OUT/plugins" -name '*.dll' | wc -l) plugins, $(du -sh "$OUT" | cut -f1)"
