#!/bin/bash
#
# Builds the macOS distribution of SILENT HILL 2 Recomp:
#
#   SH2-Recomp-macOS.dmg
#     Install SILENT HILL 2 Recomp.app   installer wizard (Installer.swift) carrying
#       source/                    this project's source, including the framework submodule - no game files
#       source/prebuilt/metal-shaderconverter   Apple's Metal Shader Converter: the library and headers the build
#                                  links, and the game converts its shaders with on the user's Mac
#       source/prebuilt/dxc        the DirectX Shader Compiler (Microsoft, open source): its library and header, for
#                                  the few shaders that have to be changed before they convert, with its licence
#     License.txt                  (when the project has a LICENSE)
#
# The installer builds the game on the user's Mac from their own copy of SILENT HILL 2 (the Windows release from
# Steam), by running scripts/build.sh.
#
# Requirements: Xcode Command Line Tools (swiftc, git), Metal Shader Converter (installed in /usr/local, or
# MSC=<its prefix>) and the DirectX Shader Compiler (the Vulkan SDK installs it in /usr/local, or DXC=<its prefix>).
# The installer's icon is docs/logo.png when the project has one, else the icon of a local build of the app
# (build/*.app, taken from your copy of the game: it stays in the DMG, never in the repository).
# Usage: setup/macos/build_installer.sh [output dir]

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SETUP="${ROOT}/setup/macos"
OUT="${1:-${ROOT}/build-macos-dist}"
STAGE="${OUT}/stage"
MIN_MACOS="15.0"   # the Makefile's MACOS_MIN

APP_NAME="SILENT HILL 2 Recomp"
INSTALLER="${STAGE}/dmg/Install ${APP_NAME}.app"
DMG="${OUT}/SH2-Recomp-macOS.dmg"

die() { echo "error: $*" >&2; exit 1; }

git -C "${ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "run this from a git checkout"
MSC="${MSC:-/usr/local}"
[[ -f "${MSC}/lib/libmetalirconverter.dylib" && -f "${MSC}/include/metal_irconverter/metal_irconverter.h" ]] \
    || die "Metal Shader Converter was not found in ${MSC}: install it (developer.apple.com/metal/shader-converter) or set MSC=<its prefix>"
DXC="${DXC:-/usr/local}"
[[ -f "${DXC}/lib/libdxcompiler.dylib" && -f "${DXC}/include/dxc/dxcapi.h" ]] \
    || die "the DirectX Shader Compiler was not found in ${DXC}: install the Vulkan SDK or set DXC=<its prefix>"
# The version shown by the installer: VERSION=<x.y> for a release, else the newest tag (or the commit)
VERSION="${VERSION:-$(git -C "${ROOT}" describe --tags --always 2>/dev/null || echo 1.0)}"
VERSION="${VERSION#v}"

rm -rf "${STAGE}"
mkdir -p "${INSTALLER}/Contents/MacOS" "${INSTALLER}/Contents/Resources/source"

# The project's own files: tracked, or new and not ignored (.gitignore is a whitelist that keeps out game code and
# data), here and in the framework submodule.
# The framework's third_party submodules (DXVK, FFmpeg, dxbc-spirv, SPIRV-Cross) are for its 32-bit Windows target
# and not used here; uninitialized, they are listed as bare directories, so only regular files are copied.
# setup/ (this installer's own source) is not needed on the user's Mac.
source_files() {
    git ls-files --cached --others --exclude-standard | grep -v "^framework$"
    git -C framework ls-files --cached --others --exclude-standard | sed "s#^#framework/#"
}
(cd "${ROOT}" && source_files | sort -u | grep -v -E "^(docs|setup)/" \
    | grep -v -E "^framework/third_party/(dxvk|ffmpeg|dxbc-spirv|spirv-cross)(/|$)" | while read -r f; do
    [[ -f "$f" ]] || continue
    mkdir -p "${INSTALLER}/Contents/Resources/source/$(dirname "$f")"
    cp -p "$f" "${INSTALLER}/Contents/Resources/source/$f"
done)
# Metal Shader Converter (Apple): its library, for arm64 only, and the headers the renderer is compiled against, with
# the licence files that come with them. scripts/build.sh links the library from here and the app carries it in
# Contents/Frameworks. Nothing of the game's is carried: its shaders are converted from the user's own copy as the
# game asks for them.
PRE="${INSTALLER}/Contents/Resources/source/prebuilt/metal-shaderconverter"
mkdir -p "${PRE}/lib" "${PRE}/include"
lipo "${MSC}/lib/libmetalirconverter.dylib" -thin arm64 -output "${PRE}/lib/libmetalirconverter.dylib" 2>/dev/null \
    || cp "${MSC}/lib/libmetalirconverter.dylib" "${PRE}/lib/libmetalirconverter.dylib"
codesign --force --sign - "${PRE}/lib/libmetalirconverter.dylib" 2>/dev/null || true
cp -R "${MSC}/include/metal_irconverter" "${MSC}/include/metal_irconverter_runtime" "${PRE}/include/"
printf 'libmetalirconverter.dylib and the headers in include/: Metal Shader Converter by Apple Inc.\nhttps://developer.apple.com/metal/shader-converter/\nIts licence files are in include/metal_irconverter and include/metal_irconverter_runtime.\n' > "${PRE}/THIRD_PARTY.txt"
# The DirectX Shader Compiler (Microsoft; University of Illinois/NCSA licence): the same way, with its licence and
# third-party notices next to it.
PRE="${INSTALLER}/Contents/Resources/source/prebuilt/dxc"
mkdir -p "${PRE}/lib" "${PRE}/include"
lipo "${DXC}/lib/libdxcompiler.dylib" -thin arm64 -output "${PRE}/lib/libdxcompiler.dylib" 2>/dev/null \
    || cp "${DXC}/lib/libdxcompiler.dylib" "${PRE}/lib/libdxcompiler.dylib"
codesign --force --sign - "${PRE}/lib/libdxcompiler.dylib" 2>/dev/null || true
cp -R "${DXC}/include/dxc" "${PRE}/include/"
cp "${SETUP}/licenses/DirectXShaderCompiler/LICENSE.TXT" "${SETUP}/licenses/DirectXShaderCompiler/ThirdPartyNotices.txt" "${PRE}/"
printf 'libdxcompiler.dylib and the headers in include/dxc: the DirectX Shader Compiler by Microsoft Corporation.\nhttps://github.com/microsoft/DirectXShaderCompiler\nIts licence is LICENSE.TXT, its third-party notices ThirdPartyNotices.txt, both in this folder.\n' > "${PRE}/THIRD_PARTY.txt"

sed -e "s/@VERSION@/${VERSION}/g" -e "s/@MIN_MACOS@/${MIN_MACOS}/g" "${SETUP}/InstallerInfo.plist" > "${INSTALLER}/Contents/Info.plist"
xcrun swiftc -O -swift-version 5 -target "arm64-apple-macos${MIN_MACOS}" "${SETUP}/Installer.swift" -o "${INSTALLER}/Contents/MacOS/installer"
[[ -f "${SETUP}/WelcomeImage.png" ]] && cp "${SETUP}/WelcomeImage.png" "${INSTALLER}/Contents/Resources/"
# The installer's icon: docs/logo.png, else the local app build's icon; without either, the default app icon
ICON_SRC=""
[[ -f "${ROOT}/docs/logo.png" ]] && ICON_SRC="${ROOT}/docs/logo.png"
[[ -z "${ICON_SRC}" ]] && ICON_SRC="$(ls "${ROOT}"/build/*.app/Contents/Resources/*.icns 2>/dev/null | head -1)"
if [[ "${ICON_SRC}" == *.icns ]]; then
    cp "${ICON_SRC}" "${INSTALLER}/Contents/Resources/AppIcon.icns"
elif [[ -n "${ICON_SRC}" ]]; then
    ICONSET="${STAGE}/AppIcon.iconset"
    rm -rf "${ICONSET}" && mkdir -p "${ICONSET}"
    for size in 16 32 128 256; do
        sips -z "${size}" "${size}" "${ICON_SRC}" --out "${ICONSET}/icon_${size}x${size}.png" >/dev/null
        if [[ ${size} -le 128 ]]; then
            sips -z $((size * 2)) $((size * 2)) "${ICON_SRC}" --out "${ICONSET}/icon_${size}x${size}@2x.png" >/dev/null
        fi
    done
    iconutil -c icns "${ICONSET}" -o "${INSTALLER}/Contents/Resources/AppIcon.icns"
fi

# Ad hoc signature: Apple Silicon only runs signed code. Distribution outside this Mac
# needs a Developer ID signature and notarization; set SIGN_ID to use one.
SIGN_ID="${SIGN_ID:--}"
SIGN_OPTS=()
[[ "${SIGN_ID}" != "-" ]] && SIGN_OPTS=(--options runtime --timestamp)
codesign --force --sign "${SIGN_ID}" "${SIGN_OPTS[@]+"${SIGN_OPTS[@]}"}" "${INSTALLER}"

[[ -f "${ROOT}/LICENSE" ]] && cp "${ROOT}/LICENSE" "${STAGE}/dmg/License.txt"
rm -f "${DMG}"
hdiutil create -volname "${APP_NAME}" -srcfolder "${STAGE}/dmg" -ov -format UDZO "${DMG}" >/dev/null
echo "Created ${DMG}"
