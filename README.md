# aceffmpeg

The build recipe for the FFmpeg libraries ACE Studio ships: pinned sources, the
patches MSVC needs, and the scripts that turn them into one archive per platform.
The binaries are not in this repository; commits before the recipe hold the old
ones in Git LFS.

**License:** the libraries are LGPL v3 or later, with no GPL components. dav1d and Opus are BSD,
LAME is LGPL. Each archive carries the license texts in `licenses/`.

## What is built

`versions.env` pins every source by version and SHA-256.

| Component | Why it is there |
|-----------|-----------------|
| FFmpeg | shared libraries only, no programs |
| dav1d | fast AV1 decoding; FFmpeg's native AV1 decoder is slow. libvpx is left out on purpose: native VP8/VP9 decoding is on par |
| LAME | MP3 encoding |
| Opus | Opus encoding. FFmpeg's native encoder silently drops frames on long files; `libopus` does not |

| Platform | Architecture | Built with |
|----------|--------------|------------|
| macOS 13 or later | arm64, x86_64 | Apple clang |
| Windows | x86_64 | MSVC 2022, dynamic CRT |

Each platform is compiled once, optimized and with debug info. `release` is what ships;
`debug` is the same code with its symbols: dSYMs beside the dylibs on macOS, PDBs beside the DLLs on Windows.
So `debug` also resolves a crash in a shipped library.

## Building

The **Build** workflow builds and tests every pull request. To release:

1. Change `versions.env`, and raise `REVISION` when the FFmpeg version stays the same
   (set it back to 1 when it changes). Keep the version in `CMakeLists.txt` in step.
2. Merge, then run the workflow on `main` with **publish** on. It uploads
   `aceffmpeg-<version>-<revision>-<platform>.tar.xz` and prints the SHA-256s. It refuses to replace an archive that exists.
3. Tag the commit `<version>-<revision>`, and pin the hashes in ACE Studio.

Locally, on macOS (needs nasm, meson, ninja and pkg-config):

```bash
scripts/build-macos.sh arm64
scripts/build-macos.sh x86_64
scripts/package.sh macos
```

On Windows, run `scripts/build-windows.sh` from an MSYS2 shell that inherits the MSVC x64
environment; the workflow shows the packages it needs.

Every build ends by checking that the libraries depend only on each other and the
system, then runs `tests/smoke.c` against them.

## Patches

From [vcpkg](https://github.com/microsoft/vcpkg/tree/master/ports/ffmpeg), applied on Windows only:

| Patch | Reason |
|-------|--------|
| `0002-fix-msvc-link` | debug info for the NASM objects |
| `0005-fix-nasm` | no empty NASM objects, which MSVC's linker rejects |
| `0007-fix-lib-naming` | `-lmp3lame` finds `libmp3lame.lib` |
| `0013-define-WINVER` | Media Foundation declarations |
| `0046-fix-msvc-detection` | finds MSVC whatever the case of its banner |

## Using an archive

An archive is a CMake project: `add_subdirectory()` it and link `FFmpeg::FFmpeg`, or one of
`FFmpeg::avcodec`, `avdevice`, `avfilter`, `avformat`, `avutil`, `swresample`, `swscale`.

## Migration from FFmpeg 4.4

Key API changes:
- `AVCodecContext::channels` / `channel_layout` -> `ch_layout` (AVChannelLayout struct)
- `av_get_default_channel_layout()` -> `av_channel_layout_default()`
- `swr_alloc_set_opts()` -> `swr_alloc_set_opts2()`
- `AV_CH_LAYOUT_MONO` -> `AV_CHANNEL_LAYOUT_MONO` (struct macro)
- `frame->channels` / `frame->channel_layout` -> `av_channel_layout_copy(&frame->ch_layout, ...)`
