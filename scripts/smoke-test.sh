#!/bin/bash
# Compile tests/smoke.c against a macOS build and run it.
#   scripts/smoke-test.sh <stage> <lib dir> <arch>
set -euo pipefail
source "$(dirname "$0")/common.sh"
out="$WORK/smoke-$3"
clang -arch "$3" -Wall -I"$1/ffmpeg/include" "$ROOT/tests/smoke.c" -o "$out" \
    -L"$2" -lavformat -lavcodec -lavutil -Wl,-rpath,"$2"
"$out" "$FFMPEG_VERSION"
