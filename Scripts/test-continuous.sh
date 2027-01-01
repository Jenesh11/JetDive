#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(cd "$1";pwd -P)"
say -v Samantha -o "$dir/portal.aiff" "Open Chandigarh University portal"
say -v Samantha -o "$dir/youtube.aiff" "Now open YouTube"
say -v Samantha -o "$dir/search.aiff" "Search for G T S X in it"
say -v Samantha -o "$dir/video.aiff" "Download this video as MP4"
"$dir/JetDiveChecks" "$dir" --speech
