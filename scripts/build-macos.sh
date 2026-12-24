#!/bin/bash
# Build FFmpeg and its codec libraries for one macOS architecture.
#   scripts/build-macos.sh arm64|x86_64
# Leaves work/stage/macos-<arch>/{ffmpeg,licenses}. Everything is compiled once,
# optimized and with debug info: `debug` holds that build and its dSYMs, `release` the same
# files after `strip -S`.
set -euo pipefail
source "$(dirname "$0")/common.sh"

ARCH="${1:?arm64 or x86_64}"
case "$ARCH" in
    arm64) HOST=aarch64-apple-darwin ;;
    x86_64) HOST=x86_64-apple-darwin ;;
    *) echo "unknown architecture: $ARCH" >&2; exit 2 ;;
esac
JOBS="$(sysctl -n hw.ncpu)"
BUILD="$WORK/build/macos-$ARCH"
PREFIX="$BUILD/prefix"
STAGE="$WORK/stage/macos-$ARCH"
TARGET_FLAGS="-arch $ARCH -mmacosx-version-min=$MACOS_MIN_VERSION"
rm -rf "$BUILD" "$STAGE"
mkdir -p "$PREFIX" "$STAGE"

for name in FFMPEG DAV1D LAME OPUS; do fetch $name; done
unpack FFMPEG "$BUILD/ffmpeg"
unpack DAV1D "$BUILD/dav1d"
unpack LAME "$BUILD/lame"
# LAME exports a function it no longer defines, which Apple's linker rejects.
sed -i.orig '/lame_init_old/d' "$BUILD/lame/include/libmp3lame.sym"
unpack OPUS "$BUILD/opus"

build_dav1d() {
    cat > "$BUILD/dav1d-cross.txt" <<EOF
[binaries]
c = ['clang', '-arch', '$ARCH']
objc = ['clang', '-arch', '$ARCH']
ar = 'ar'
strip = 'strip'
nasm = 'nasm'
[built-in options]
c_args = ['-mmacosx-version-min=$MACOS_MIN_VERSION']
c_link_args = ['-mmacosx-version-min=$MACOS_MIN_VERSION']
[host_machine]
system = 'darwin'
cpu_family = '$([ "$ARCH" = arm64 ] && echo aarch64 || echo x86_64)'
cpu = '$ARCH'
endian = 'little'
EOF
    # The debug option turns off dav1d's `b_ndebug=if-release`, so say it.
    meson setup "$BUILD/dav1d-build" "$BUILD/dav1d" --cross-file "$BUILD/dav1d-cross.txt" \
        --prefix="$PREFIX" --libdir=lib --default-library=shared \
        -Doptimization=3 -Ddebug=true -Db_ndebug=true \
        -Denable_tools=false -Denable_tests=false
    meson install -C "$BUILD/dav1d-build"
}

build_autotools() { # <dir> <configure flags...>
    cd "$BUILD/$1"; shift
    ./configure --prefix="$PREFIX" --host="$HOST" --enable-shared --disable-static "$@" \
        CC=clang CFLAGS="$TARGET_FLAGS -O2 -g" LDFLAGS="$TARGET_FLAGS"
    make -j"$JOBS"
    make install
}

# The three do not depend on each other.
build_dav1d > "$BUILD/dav1d.log" 2>&1 & dav1d=$!
build_autotools lame --disable-frontend > "$BUILD/lame.log" 2>&1 & lame=$!
build_autotools opus --disable-doc --disable-extra-programs > "$BUILD/opus.log" 2>&1 & opus=$!
for lib in dav1d lame opus; do
    wait "${!lib}" || { cat "$BUILD/$lib.log"; echo "$lib failed" >&2; exit 1; }
done

# FFmpeg records the install names it links against, so fix them first.
for lib in libdav1d.7 libmp3lame.0 libopus.0; do
    install_name_tool -id "@rpath/$lib.dylib" "$PREFIX/lib/$lib.dylib"
done

cd "$BUILD/ffmpeg"
arch_flags=(--enable-neon)
if [ "$ARCH" = x86_64 ]; then arch_flags=(--enable-cross-compile --enable-x86asm); fi
PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" ./configure \
    --prefix="$PREFIX" --arch="$ARCH" --target-os=darwin --cc="clang -arch $ARCH" \
    --pkg-config=pkg-config --install-name-dir=@rpath \
    --enable-shared --disable-static --enable-version3 --disable-gpl \
    --disable-programs --disable-doc --enable-debug --disable-stripping \
    --enable-videotoolbox --enable-audiotoolbox \
    --enable-libmp3lame --enable-libopus --enable-libdav1d \
    --disable-lzma --disable-vulkan --disable-xlib --disable-libxcb --disable-libxcb-shm \
    --disable-libxcb-xfixes --disable-libxcb-shape --disable-sdl2 \
    --extra-cflags="-mmacosx-version-min=$MACOS_MIN_VERSION -I$PREFIX/include" \
    --extra-ldflags="-mmacosx-version-min=$MACOS_MIN_VERSION -L$PREFIX/lib" \
    "${arch_flags[@]}" || { tail -50 ffbuild/config.log; exit 1; }
make -j"$JOBS" > "$BUILD/ffmpeg.log" 2>&1 || { tail -80 "$BUILD/ffmpeg.log"; exit 1; }
make install >> "$BUILD/ffmpeg.log" 2>&1

LIB="$STAGE/ffmpeg/lib/macos/$ARCH"
mkdir -p "$LIB/debug" "$STAGE/ffmpeg/include"
for lib in avcodec avdevice avfilter avformat avutil swresample swscale; do
    cp -R "$PREFIX/include/lib$lib" "$STAGE/ffmpeg/include/"
    cp -a "$PREFIX/lib/lib$lib".* "$LIB/debug/"
done
for lib in dav1d.7 mp3lame.0 opus.0; do
    cp -a "$PREFIX/lib/lib$lib.dylib" "$LIB/debug/"
    ln -s "lib$lib.dylib" "$LIB/debug/lib${lib%.*}.dylib"
done
cp -a "$LIB/debug" "$LIB/release"
find "$LIB/release" -type f -exec strip -S {} +
# A dylib only points at the debug info in its object files; collect it while they
# exist. The UUIDs match the stripped files too.
find "$LIB/debug" -type f -name '*.dylib' -print0 | xargs -0 -n1 -P"$JOBS" dsymutil
# Editing a Mach-O file breaks the linker's ad-hoc signature, and arm64 refuses
# to load the file without one.
find "$LIB" -type f -name '*.dylib' ! -path '*.dSYM/*' -exec codesign --force --sign - {} +
copy_licenses "$BUILD" "$STAGE"

# Nothing may come from the build machine: only @rpath and the system.
if find "$LIB/release" -type f -exec otool -L {} + | grep '^	' | grep -vE '^	(@rpath/|/usr/lib/|/System/Library/)'; then
    echo "a library links to something outside the system" >&2; exit 1
fi
find "$LIB/release" -type f | while read -r f; do
    base="$(basename "$f")"
    [ "$(dwarfdump --uuid "$f" | cut -d' ' -f2)" = "$(dwarfdump --uuid "$LIB/debug/$base.dSYM" | cut -d' ' -f2)" ] \
        || { echo "the dSYM of $base does not match it" >&2; exit 1; }
    minos="$(otool -l "$f" | awk '/minos/{print $2; exit}')"
    [ "$minos" = "$MACOS_MIN_VERSION" ] || { echo "$f targets macOS $minos" >&2; exit 1; }
done
"$ROOT/scripts/smoke-test.sh" "$STAGE" "$LIB/release" "$ARCH"
