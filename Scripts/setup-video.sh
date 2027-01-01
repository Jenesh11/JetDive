#!/bin/bash
# Keep optional Python packages outside both the source checkout and the app.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
root="$HOME/Library/Application Support/JetDive"
mkdir -p "$root"
dest="$root/Video-2026.12.12"
python3 -I -c 'import sys; sys.exit("Python 3.10+ required" if sys.version_info < (3,10) else 0)'
check() {
    python3 -I -S -B -c '
import sys
sys.path.insert(0,sys.argv[1])
import yt_dlp, yt_dlp_ejs
from yt_dlp.version import __version__
assert __version__ == "2026.12.12" and yt_dlp_ejs.version == "0.9.0"
' "$1"
}
if [[ -d "$dest" ]]; then
    check "$dest"
else
    stage="$(mktemp -d "$root/install.XXXXXXXX")"
    trap 'rm -rf -- "$stage"' EXIT
    python3 -I -m pip install --disable-pip-version-check --no-compile --require-hashes \
        --only-binary=:all: --no-deps --target "$stage" -r Scripts/requirements.txt
    check "$stage"
    mv "$stage" "$dest"
fi
echo "Video packages ready at $dest"
