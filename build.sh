#!/bin/bash
# Builds wiipair. Needs only the Xcode command line tools (xcode-select --install).
#   ./build.sh            -> build/wiipair (next to this script)
#   ./build.sh OUTDIR     -> OUTDIR/wiipair
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:-$here/build}"
mkdir -p "$out"
clang -fobjc-arc -O2 -Wall -mmacosx-version-min=11.0 \
    -framework Foundation -framework IOBluetooth \
    -sectcreate __TEXT __info_plist "$here/Info.plist" \
    -o "$out/wiipair" "$here/WiiPair.m" "$here/main.m"
# Ad-hoc sign so macOS associates the embedded Info.plist (Bluetooth permission text) with the binary.
codesign --force --sign - "$out/wiipair" 2>/dev/null || true
echo "Built $out/wiipair"
