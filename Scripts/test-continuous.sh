#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(cd "$1";pwd -P)"
say -v Samantha -o "$dir/portal.aiff" "Open Chandigarh University portal"
say -v Samantha -o "$dir/youtube.aiff" "Now open YouTube"
say -v Samantha -o "$dir/search.aiff" "Search for northern lights on it"
say -v Samantha -o "$dir/video.aiff" "Download this video as MP4"
"$dir/JetDiveChecks" "$dir" --speech
say -v Samantha -o "$dir/instagram.aiff" "Open Instagram"
say -v Samantha -o "$dir/inbox.aiff" "Now open messages"
say -v Samantha -o "$dir/greeting.aiff" "Send a message saying hello"
say -v Samantha -o "$dir/discord.aiff" "Open Discord"
say -v Samantha -o "$dir/reply.aiff" "Reply with hello"
"$dir/JetDiveChecks" "$dir" --speech --chat --short
