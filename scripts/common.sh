# Shared by the build scripts; sourced, not run.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/versions.env"
WORK="${WORK:-$ROOT/work}"
SOURCES="$WORK/sources"

sha256_of() {
    if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1
    else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# fetch <NAME>: download the pinned source archive once and verify it.
fetch() {
    local url_var="$1_URL" sha_var="$1_SHA256"
    local url="${!url_var}" sha="${!sha_var}"
    local file="$SOURCES/${url##*/}"
    mkdir -p "$SOURCES"
    if [ ! -f "$file" ] || [ "$(sha256_of "$file")" != "$sha" ]; then
        curl -fsSL --retry 5 --retry-all-errors -o "$file.part.$$" "$url"
        [ "$(sha256_of "$file.part.$$")" = "$sha" ] || { echo "SHA-256 mismatch: $url" >&2; exit 1; }
        mv "$file.part.$$" "$file"
    fi
}

# unpack <NAME> <dir>: a fresh copy of the pinned source at <dir>.
unpack() {
    local url_var="$1_URL"
    local url="${!url_var}"
    rm -rf "$2" && mkdir -p "$2"
    tar xf "$SOURCES/${url##*/}" -C "$2" --strip-components=1
}

# copy_licenses <build dir> <stage>: each component's license texts.
copy_licenses() {
    mkdir -p "$2/licenses"
    cp "$1/ffmpeg/COPYING.LGPLv3" "$2/licenses/ffmpeg-COPYING.LGPLv3"
    cp "$1/ffmpeg/LICENSE.md" "$2/licenses/ffmpeg-LICENSE.md"
    cp "$1/dav1d/COPYING" "$2/licenses/dav1d-COPYING"
    cp "$1/lame/COPYING" "$2/licenses/lame-COPYING"
    cp "$1/opus/COPYING" "$2/licenses/opus-COPYING"
}
