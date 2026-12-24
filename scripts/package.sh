#!/bin/bash
# Pack finished stages into the archive ACE Studio downloads.
#   scripts/package.sh macos|windows
# Reads work/stage/macos-arm64 and macos-x86_64, or work/stage/windows, and
# writes dist/aceffmpeg-<version>-<revision>-<platform>.tar.xz. The archive holds
# one directory with this repository's CMake files beside ffmpeg/ and licenses/.
set -euo pipefail
source "$(dirname "$0")/common.sh"
name="aceffmpeg-$FFMPEG_VERSION-$REVISION-$1"
tree="$WORK/package/$name"
rm -rf "$tree" && mkdir -p "$tree" "$ROOT/dist"
case "$1" in
    macos)
        diff -r "$WORK/stage/macos-arm64/ffmpeg/include" "$WORK/stage/macos-x86_64/ffmpeg/include"
        cp -a "$WORK/stage/macos-arm64/." "$tree/"
        cp -a "$WORK/stage/macos-x86_64/ffmpeg/lib/macos/x86_64" "$tree/ffmpeg/lib/macos/" ;;
    windows) cp -a "$WORK/stage/windows/." "$tree/" ;;
    *) echo "macos or windows" >&2; exit 2 ;;
esac
cp "$ROOT/CMakeLists.txt" "$ROOT/versions.env" "$tree/"
cp -R "$ROOT/cmake" "$tree/"
XZ_OPT="-9 -T0" tar cJf "$ROOT/dist/$name.tar.xz" -C "$WORK/package" "$name"
echo "$(sha256_of "$ROOT/dist/$name.tar.xz")  $name.tar.xz" | tee "$ROOT/dist/$name.tar.xz.sha256"
