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
# Output: <out>/libvlc.dll, <out>/libvlccore.dll, <out>/plugins/**.dll (stripped) and BUILD-INFO.txt.
set -euo pipefail
VERSION="${1:-3.0.24}"
OUT="${2:?output directory (absolute)}"
SRC="$(pwd)/vlc-src"
STAGE="$(pwd)/vlc-stage"

rm -rf "$SRC" "$STAGE"
git clone --depth 1 --branch "$VERSION" https://code.videolan.org/videolan/vlc.git "$SRC"
cd "$SRC"
# DVD reading is GPL-only (libdvdread): the script asks for it explicitly, which would fail without the library.
sed -i 's/ --enable-dvdread//' extras/package/win32/build.sh

export CONTRIBFLAGS="--disable-gpl --disable-gnuv3 --enable-ad-clauses"
extras/package/win32/build.sh -r -z -a x86_64 -o "$STAGE"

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
