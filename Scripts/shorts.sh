#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/..";pwd)"
mkdir -p "$root/build/shorts-modules"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$root/build/shorts-modules" "$root/Mac/ShotSelection.swift" "$root/Mac/Shorts.swift" "$root/Scripts/ShortsCLI.swift" -o "$root/build/jetdive-shorts"
exec "$root/build/jetdive-shorts" "$@"
