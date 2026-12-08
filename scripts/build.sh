#!/bin/bash
#
# Builds the port from YOUR copy of SILENT HILL 2 (2024, the Windows release from Steam). Nothing from the game is
# stored in this repository: everything is generated locally from your install, and the app reads the game data from
# your install at run time.
#
# Usage: scripts/build.sh [path/to/SILENT HILL 2]   (the folder with SHProto.exe)
#
# Progress lines start with "==> [n/6]" so an installer can follow along.

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
die() { echo "error: $*" >&2; exit 1; }
step() { echo "==> [$1/6] $2"; }

EXE_REL="SHProto/Binaries/Win64/SHProto-Win64-Shipping.exe"
TBB_REL="SHProto/Binaries/Win64/tbb.dll"
find_game() {
    local c b
    c="$HOME/Library/Application Support/Steam/steamapps/common/SILENT HILL 2"
    [[ -f "$c/$EXE_REL" ]] && { echo "$c"; return; }
    for b in "$HOME/Library/Application Support/CrossOver/Bottles/"*/drive_c \
             "$HOME/Library/Containers/com.isaacmarovitz.Whisky/Bottles/"*/drive_c; do
        c="$b/Program Files (x86)/Steam/steamapps/common/SILENT HILL 2"
        [[ -f "$c/$EXE_REL" ]] && { echo "$c"; return; }
    done
}
GAME="${1:-$(find_game)}"
[[ -n "$GAME" ]] || die "the game was not found. Pass the folder that contains SHProto.exe"

# The release this project is written against (the Makefile checks the exe's hash again before translating).
SHA_EXE=c21ae87cdd186ca22760ad7aa66973eaac2a4d9a4e437a3b42daaab08eb729bc
SHA_TBB=6fbb72516c91fd1085e0e9df6988c53b3e75cff5e42214920493356d8ba8745f

step 1 "Checking requirements"
for t in clang make python3 codesign ar; do
    command -v "$t" >/dev/null 2>&1 || die "'$t' was not found. Install Apple's Command Line Tools: xcode-select --install"
done
[[ "$(uname -m)" == "arm64" ]] || die "this build targets Apple Silicon Macs"

step 2 "Verifying your copy of the game"
sha_of() { shasum -a 256 "$GAME/$1" | awk '{print $1}'; }
for pair in "$EXE_REL:$SHA_EXE" "$TBB_REL:$SHA_TBB"; do
    f="${pair%%:*}"; want="${pair##*:}"
    [[ -f "$GAME/$f" ]] || die "$f was not found in: $GAME"
    sha="$(sha_of "$f")"
    [[ "$sha" == "$want" ]] || die "$f is not from the supported Steam release (SHA-256 $sha). Make sure the game is fully updated and not modified."
done

step 3 "Preparing the translator"
[[ -x "$ROOT/.venv/bin/python" ]] || python3 -m venv "$ROOT/.venv"
"$ROOT/.venv/bin/python" -m pip install --quiet --disable-pip-version-check "capstone==5.0.6" "lief==0.16.6"

cd "$ROOT"
ln -sf "$GAME/$EXE_REL" orig.exe
ln -sf "$GAME/$TBB_REL" orig_tbb.dll
for f in "$GAME"/SHProto/Plugins/Wwise/ThirdParty/x64_vc170/Release/bin/*.dll; do ln -sf "$f" "orig_wwise_$(basename "$f")"; done

step 4 "Translating the game's code to C (about 3 minutes, 2.4 GB)"
make -s gen
make -s gen-dll

step 5 "Compiling (about 15 minutes on a 10-core Mac)"
make -s -j"$(sysctl -n hw.ncpu)" boot
mkdir -p "$HOME/Library/Application Support/sh2-recomp"
printf '%s\n' "$GAME" > "$HOME/Library/Application Support/sh2-recomp/game-dir.txt"

step 6 "Packaging the app"
make -s app
echo "Built: $ROOT/build/SILENT HILL 2.app"
