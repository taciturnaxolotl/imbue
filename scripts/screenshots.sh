#!/usr/bin/env bash
# App Store screenshots: runs the screenshot UI test on a device or simulator and copies the images out.
#   scripts/screenshots.sh <destination-id> <output-dir>
set -euo pipefail
id=$1; out=$2
cd "$(dirname "$0")/.."
result=$(mktemp -d)/shots.xcresult
# A simulator gets Apple's marketing status bar.
if xcrun simctl list devices | grep -q "$id"; then
  xcrun simctl boot "$id" 2>/dev/null || true
  xcrun simctl bootstatus "$id" >/dev/null
  xcrun simctl status_bar "$id" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4
fi
# The nix shell's macOS libiconv breaks linking for Apple platforms.
env -u LIBRARY_PATH xcodebuild test -project Imbue.xcodeproj -scheme Imbue -destination "id=$id" \
  -allowProvisioningUpdates -resultBundlePath "$result" -only-testing:ImbueUITests/ScreenshotTests > "$result.log" 2>&1 \
  || grep -E "error:|\*\* TEST" "$result.log" | head -5
# Whatever screens were reached before a failure are still worth keeping.
export=$(mktemp -d)
xcrun xcresulttool export attachments --path "$result" --output-path "$export" >/dev/null
mkdir -p "$out"
python3 - "$export" "$out" <<'PY'
import json, shutil, sys, pathlib
src, dst = map(pathlib.Path, sys.argv[1:])
for test in json.loads((src / "manifest.json").read_text()):
    for a in test["attachments"]:
        name = a.get("suggestedHumanReadableName", "")
        if name[:2].rstrip("-").isdigit() and name.endswith(".png"):
            shutil.copy(src / a["exportedFileName"], dst / (name.split("_")[0] + ".png"))
            print(dst / (name.split("_")[0] + ".png"))
PY
