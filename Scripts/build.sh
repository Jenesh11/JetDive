#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-$PWD/build}"
mkdir -p "$out" build/swift-modules
out="$(cd "$out";pwd)"
stage="$(mktemp -d "$out/.pack.XXXXXXXX")"
cleanup() {
    if [[ -e "$stage/replaced" && ! -e "$out/JetDive.app" ]]; then
        mv "$stage/replaced" "$out/JetDive.app" || return 1
    fi
    rm -rf -- "$stage"
}
trap cleanup EXIT
bundle="$stage/JetDive.app"
app="$bundle/Contents"
mkdir -p "$app/MacOS" "$app/Resources/Video"
compile=(xcrun swiftc -swift-version 5 -module-cache-path "$PWD/build/swift-modules" -O
    -whole-module-optimization -target "$(uname -m)-apple-macosx14.0")
"${compile[@]}" Agent/*.swift -o "$app/MacOS/jetdive-agent"
cp Mac/Info.plist "$app/Info.plist"
cp Assets/Video/save.py "$app/Resources/Video/"
cp LICENSE "$app/Resources/LICENSE.txt"
"${compile[@]}" Mac/*.swift -o "$app/MacOS/JetDive"
icons="$stage/JetDive.iconset"
mkdir "$icons"
for n in 16 32 128 256 512; do
    sips -z "$n" "$n" Assets/JetDive.png --out "$icons/icon_${n}x${n}.png" >/dev/null
    sips -z "$((2*n))" "$((2*n))" Assets/JetDive.png --out "$icons/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Resources/JetDive.icns"
identity="${SIGN_IDENTITY:--}"
sign=(--force --sign "$identity" --options runtime)
if [[ "$identity" != "-" ]]; then sign+=(--timestamp); fi
codesign "${sign[@]}" "$app/MacOS/jetdive-agent"
codesign "${sign[@]}" --entitlements Mac/JetDive.entitlements "$bundle"
codesign --verify --deep --strict --verbose=2 "$bundle"
if [[ -e "$out/JetDive.app" ]]; then
   mv "$out/JetDive.app" "$stage/replaced"
fi
mv "$bundle" "$out/JetDive.app"
echo "Built $out/JetDive.app"
