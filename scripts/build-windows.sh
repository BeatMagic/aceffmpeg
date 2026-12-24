#!/bin/bash
# Build FFmpeg and its codec libraries for Windows x86_64 with MSVC.
#   scripts/build-windows.sh
# Runs in an MSYS2 shell that inherits the MSVC x64 environment (vcvars64), with
# nasm, make, diffutils and pkgconf from MSYS2 and native cmake, meson and ninja.
# Leaves work/stage/windows/{ffmpeg,licenses}. Everything is compiled once,
# optimized and with debug info: `release` holds the DLLs and import libraries,
# `debug` the same files and their PDBs.
set -euo pipefail
source "$(dirname "$0")/common.sh"

JOBS="$(nproc)"
BUILD="$WORK/build/windows"
PREFIX="$BUILD/prefix"
STAGE="$WORK/stage/windows"
rm -rf "$BUILD" "$STAGE"
mkdir -p "$PREFIX"/{bin,lib,include} "$STAGE"

# MSYS2 has a `link` and may have a `cl`-less PATH order; MSVC's must win.
MSVC_BIN="$(dirname "$(command -v cl)")"
export PATH="$MSVC_BIN:$PATH"
[ "$(dirname "$(command -v link)")" = "$MSVC_BIN" ] || { echo "link is not MSVC's" >&2; exit 1; }
native() { cygpath -m "$1"; }
# MSYS2 rewrites arguments that look like paths, which breaks cl's /flags.
msvc() { MSYS2_ARG_CONV_EXCL='*' "$@"; }

# /debug turns off the linker's dead-code removal, so ask for it again.
OPT_LINK="-OPT:REF -OPT:ICF -INCREMENTAL:NO"

for name in FFMPEG DAV1D LAME OPUS; do fetch $name; done
unpack FFMPEG "$BUILD/ffmpeg"
unpack DAV1D "$BUILD/dav1d"
unpack LAME "$BUILD/lame"
unpack OPUS "$BUILD/opus"
for patch in "$ROOT"/patches/ffmpeg/*.patch; do
    patch -d "$BUILD/ffmpeg" -p1 --forward --binary < "$patch"
done

build_dav1d() {
    CC=cl meson setup "$(native "$BUILD/dav1d-build")" "$(native "$BUILD/dav1d")" \
        --prefix="$(native "$PREFIX")" --libdir=lib --default-library=shared \
        -Doptimization=3 -Ddebug=true -Db_ndebug=true -Db_vscrt=md \
        "-Dc_link_args=['-OPT:REF','-OPT:ICF','-INCREMENTAL:NO']" \
        -Denable_tools=false -Denable_tests=false
    meson install -C "$(native "$BUILD/dav1d-build")"
    cp "$(find "$BUILD/dav1d-build" -name '*dav1d*.pdb' ! -name '*.c.pdb' | head -1)" "$PREFIX/bin/dav1d.pdb"
}

build_opus() {
    cmake -S "$(native "$BUILD/opus")" -B "$(native "$BUILD/opus-build")" -G Ninja \
        -DCMAKE_C_COMPILER=cl -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$(native "$PREFIX")" \
        "-DCMAKE_C_FLAGS_RELEASE=-MD -O2 -Ob2 -DNDEBUG -Z7" \
        "-DCMAKE_SHARED_LINKER_FLAGS_RELEASE=-debug $OPT_LINK" \
        -DBUILD_SHARED_LIBS=ON -DOPUS_BUILD_TESTING=OFF -DOPUS_BUILD_PROGRAMS=OFF
    cmake --build "$(native "$BUILD/opus-build")"
    cmake --install "$(native "$BUILD/opus-build")"
    cp "$BUILD/opus-build/opus.pdb" "$PREFIX/bin/"
}

# LAME's own makefile links the static CRT and has no DLL build with symbols, so
# compile the library's sources directly, with the makefile's defines.
build_lame() {
    cd "$BUILD/lame"
    cp configMS.h config.h
    mkdir -p obj
    msvc cl -nologo -MP -c -MD -O2 -Ob2 -GS -guard:cf -Z7 -W0 \
        -DNDEBUG -DWin64 -DHAVE_CONFIG_H -DHAVE_MPGLIB -DTAKEHIRO_IEEE754_HACK \
        -I. -Iinclude -Ilibmp3lame -Impglib \
        -Foobj/ libmp3lame/*.c libmp3lame/vector/*.c mpglib/*.c
    # shellcheck disable=SC2086
    msvc link -nologo -DLL -MACHINE:X64 -DEBUG $OPT_LINK \
        -guard:cf -DYNAMICBASE -NXCOMPAT -HIGHENTROPYVA -CETCOMPAT \
        -DEF:include/lame.def -OUT:libmp3lame.dll -IMPLIB:libmp3lame.lib -PDB:libmp3lame.pdb obj/*.obj
    cp libmp3lame.dll libmp3lame.pdb "$PREFIX/bin/"
    cp libmp3lame.lib "$PREFIX/lib/"
    mkdir -p "$PREFIX/include/lame" && cp include/lame.h "$PREFIX/include/lame/"
}

build_dav1d > "$BUILD/dav1d.log" 2>&1 & dav1d=$!
build_opus > "$BUILD/opus.log" 2>&1 & opus=$!
build_lame > "$BUILD/lame.log" 2>&1 & lame=$!
for lib in dav1d opus lame; do
    wait "${!lib}" || { cat "$BUILD/$lib.log"; echo "$lib failed" >&2; exit 1; }
done

cd "$BUILD/ffmpeg"
# -O2 stays on with debug info: FFmpeg relies on dead-code elimination to link.
PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig" ./configure \
    --prefix="$(native "$PREFIX")" --arch=x86_64 --target-os=win32 --toolchain=msvc \
    --enable-shared --disable-static --enable-version3 --disable-gpl \
    --disable-programs --disable-doc --enable-debug --disable-stripping \
    --enable-w32threads --enable-network --enable-dxva2 --enable-d3d11va --enable-mediafoundation \
    --enable-libmp3lame --enable-libopus --enable-libdav1d \
    --disable-bzlib --disable-zlib --disable-lzma --disable-iconv --disable-vulkan --disable-sdl2 \
    --extra-cflags="-MD -O2 -DHAVE_UNISTD_H=0 -I$(native "$PREFIX/include")" \
    --extra-ldflags="-LIBPATH:$(native "$PREFIX/lib") $OPT_LINK" \
    || { tail -80 ffbuild/config.log; exit 1; }
make -j"$JOBS" > "$BUILD/ffmpeg.log" 2>&1 || { grep -iE 'error|fatal' "$BUILD/ffmpeg.log" | head -40; tail -40 "$BUILD/ffmpeg.log"; exit 1; }
make install >> "$BUILD/ffmpeg.log" 2>&1

# Not LIB: MSVC reads that one from the environment.
DEST="$STAGE/ffmpeg/lib/win"
mkdir -p "$DEST/release" "$DEST/debug" "$STAGE/ffmpeg/include"
for lib in avcodec avdevice avfilter avformat avutil swresample swscale; do
    cp -R "$PREFIX/include/lib$lib" "$STAGE/ffmpeg/include/"
    cp "$PREFIX/bin/$lib"-*.dll "$DEST/release/"
    cp "$(find "$PREFIX/bin" "$PREFIX/lib" -name "$lib.lib" | head -1)" "$DEST/release/"
    cp "$BUILD/ffmpeg/lib$lib/$lib"-*.pdb "$DEST/debug/"
done
for lib in dav1d opus libmp3lame; do
    cp "$PREFIX/bin/$lib.dll" "$PREFIX/lib/$lib.lib" "$DEST/release/"
    cp "$PREFIX/bin/$lib.pdb" "$DEST/debug/"
done
cp "$DEST"/release/* "$DEST/debug/"
copy_licenses "$BUILD" "$STAGE"

# Only each other, the MSVC runtime and Windows itself.
allowed='^(av(codec|device|filter|format|util)-[0-9]+|sw(resample|scale)-[0-9]+|dav1d|opus|libmp3lame|vcruntime140(_1)?|api-ms-win-crt-.*|kernel32|user32|gdi32|ole32|oleaut32|shlwapi|avicap32|secur32|ncrypt|crypt32|bcrypt|ws2_32|mfplat|psapi|advapi32|shell32|strmiids|uuid)\.dll$'
for dll in "$DEST"/release/*.dll; do
    deps="$(msvc dumpbin -nologo -dependents "$(native "$dll")" | tr -d '\r' | sed -nE 's/^    ([^ ]+\.(dll|DLL))$/\1/p')"
    echo "$(basename "$dll"): $(echo $deps)"
    if echo "$deps" | tr 'A-Z' 'a-z' | grep -vE "$allowed"; then
        echo "$(basename "$dll") depends on something that is not on every machine" >&2; exit 1
    fi
done

cd "$BUILD"
msvc cl -nologo -W3 -MD -D_USE_MATH_DEFINES -D_CRT_SECURE_NO_WARNINGS "-I$(native "$STAGE/ffmpeg/include")" \
    "$(native "$ROOT/tests/smoke.c")" -Fe:smoke.exe -link "-LIBPATH:$(native "$DEST/release")" \
    avformat.lib avcodec.lib avutil.lib
PATH="$DEST/release:$PATH" ./smoke.exe "$FFMPEG_VERSION"
