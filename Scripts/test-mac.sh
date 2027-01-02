#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mkdir -p "$1"; cd "$1"; pwd -P)"
agent="${2:-$PWD/build/JetDive.app/Contents/MacOS/jetdive-agent}"
if [[ ! -x "$agent" ]]; then
    echo "Build the app with Scripts/build.sh before running these checks." >&2
    exit 1
fi
if [[ ! -d "$HOME/Library/Application Support/JetDive/Video-2026.12.12" ]]; then
    echo "Run Scripts/setup-video.sh before testing the video worker." >&2
    exit 1
fi
xcrun swiftc -module-cache-path "$dir/modules" -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -D TESTING Mac/*.swift Tests/Checks.swift Tests/VideoChecks.swift Tests/TaskChecks.swift -o "$dir/JetDiveChecks"
mkdir -p "$dir/Video"
cp Assets/Video/save.py "$dir/Video/worker.py"
cp Tests/VideoFixture.py "$dir/Video/save.py"
cp "$agent" "$dir/jetdive-agent"
cat > "$dir/pi" <<'EOF'
#!/bin/sh
request="$(cat)"
goal="$(printf '%s' "$request" | python3 -c 'import json, sys; print(next(json.loads(line)["goal"] for line in sys.stdin if line.startswith("{")))')"
case "$goal" in
 *"What was your last reply?"*)
   case "$request" in
     *"Hello from the fixture"*) echo '{"action":"done","value":"I said hello"}'; exit 0 ;;
   esac ;;
 *"Find the clarification fixture"*"User reply: Pune"*)
   case "$request" in
     *"Dispatched Open Downloads"*) echo '{"action":"done","value":"Found the requested result for Pune."}'; exit 0 ;;
     *) echo '{"action":"open","value":"Downloads"}'; exit 0 ;;
   esac ;;
 *"Find the clarification fixture"*) echo '{"action":"ask","value":"Which city?"}'; exit 0 ;;
 *"Fixture conversation"*) echo '{"action":"done","value":"Hello from the fixture"}'; exit 0 ;;
 *"Find the delayed planner fixture"*) sleep 0.3; echo '{"action":"open","value":"Downloads"}'; exit 0 ;;
 *"Find the long planner fixture"*)
   step="$(printf '%s' "$request" | perl -ne 'while (/Dispatched Search Google for .*?fixture step (\d+)/g) {$step = $1} END {print (($step // 0) + 1)}')"
   if [ "$step" -gt 26 ]; then echo '{"action":"done","value":"Complete"}'; exit 0; fi
   printf '{"action":"search","value":"fixture step %s"}\n' "$step"
   exit 0 ;;
 *"Create something in a fixture"*) echo '{"action":"done","value":"No permission, but saved successfully"}'; exit 0 ;;
 *"Test recovery"*)
   case "$request" in
     *"Dispatched Search Google"*) echo '{"action":"done","value":"Fallback tested"}'; exit 0 ;;
     *"Failed open"*) echo '{"action":"search","value":"JetDive fixture"}'; exit 0 ;;
     *) echo '{"action":"open","value":"JetDiveNoSuchApp"}'; exit 0 ;;
   esac ;;
esac
echo '{"action":"open","value":"Downloads"}'
EOF
chmod 700 "$dir/pi"
PATH="$dir:$PATH" "$dir/JetDiveChecks" "$dir"
