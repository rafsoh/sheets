#!/usr/bin/env bash
# Captures raw Sheets screens for the App Store screenshots on the largest
# available iPhone simulator (an iPhone Pro Max when the runner has one).
# The app is launched with -screenshot, which shows sample data and skips CloudKit.
#
# Usage: scripts/appstore-screenshots/capture.sh [--skip-build] [locale ...]
# Writes out/raw/<locale>/iphone/<screen>.png. Defaults to en-US.
#
# Uses an iPhone Pro Max that is already installed on a universal iOS runtime.
# The xcode-27 image also has a device-specific iPhone Duo runtime, which cannot boot a Pro Max.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"

BUNDLE_ID="com.rafaelsoh.sheets"
DERIVED="$DIR/out/derived"

BUILD=1
LOCALES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-build) BUILD=0 ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) LOCALES+=("$1") ;;
  esac
  shift
done
[ ${#LOCALES[@]} -gt 0 ] || LOCALES=(en-US)

# name|appearance  (launch argument is -screenshot <name>)
SCREENS=(
  "home|light"
  "grid|light"
  "together|light"
  "prompt|light"
  "share|light"
  "dark|dark"
)

# The newest runtime on the xcode-27 image is sometimes a device-specific one
# (the iPhone Duo). Pairing that runtime with an iPhone Pro Max fails to create.
# Use an iPhone Pro Max that is already installed on a universal iOS runtime.
pick_udid() {
  python3 - << 'PY'
import json, re, subprocess, sys

data = json.loads(subprocess.check_output(
    ["xcrun", "simctl", "list", "devices", "available", "-j"], text=True))

def version(runtime):
    match = re.search(r"SimRuntime\.iOS-(\d+)-(\d+)$", runtime)
    if not match:
        return None
    return (int(match.group(1)), int(match.group(2)))

best = None
for runtime, devices in data["devices"].items():
    ver = version(runtime)
    if ver is None:
        continue
    for device in devices:
        name = device.get("name", "")
        if "iPhone" not in name or "Pro Max" not in name:
            continue
        if not device.get("isAvailable", True):
            continue
        model = re.search(r"(\d+)", name)
        model_n = int(model.group(1)) if model else 0
        score = (ver[0], ver[1], model_n)
        if best is None or score > best[0]:
            best = (score, device["udid"], name, runtime)

if best is None:
    sys.exit("No available iPhone Pro Max on a universal iOS runtime.")
print(best[1])
print(f"Using {best[2]} ({best[3]})", file=sys.stderr)
PY
}

width_of() {
  sips -g pixelWidth "$1" 2>/dev/null | awk '/pixelWidth/ {print $2}'
}

snap() {
  local udid="$1" out="$2"
  xcrun simctl io "$udid" screenshot "$out" >/dev/null
  local width
  width="$(width_of "$out")"
  if [ -n "$width" ] && [ "$width" -ge 1200 ]; then
    return 0
  fi
  xcrun simctl io "$udid" screenshot --display=1 "$out" >/dev/null
  width="$(width_of "$out")"
  if [ -n "$width" ] && [ "$width" -ge 1200 ]; then
    return 0
  fi
  echo "Screenshot is ${width:-missing}px wide, expected at least 1200 ($out)" >&2
  return 1
}

if [ "$BUILD" = 1 ]; then
  echo "==> Building Debug for the simulator"
  mkdir -p "$DIR/out"
  log="$DIR/out/build.log"
  set +e
  xcodebuild -project "$REPO/Sheets.xcodeproj" -scheme Sheets -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED" \
    CODE_SIGNING_ALLOWED=NO build >"$log" 2>&1
  status=$?
  set -e
  if [ "$status" -ne 0 ]; then
    grep -E "error:" "$log" | head -40 || true
    echo "Simulator build failed (exit ${status}). Full log: ${log}" >&2
    exit "$status"
  fi
  echo "Simulator build succeeded."
fi

APP="$(find "$DERIVED/Build/Products/Debug-iphonesimulator" -maxdepth 1 -name '*.app' -print -quit)"
[ -d "$APP" ] || { echo "No simulator build in $DERIVED. Run without --skip-build." >&2; exit 1; }

UDID="$(pick_udid)" || exit 1
echo "==> Simulator $UDID"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"
xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState discharging --batteryLevel 100 \
  --wifiBars 3 --cellularBars 4 --dataNetwork wifi

echo "==> Warming up"
xcrun simctl ui "$UDID" appearance light
xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID" \
  -AppleLanguages "(en)" -AppleLocale "en_US" -screenshot home >/dev/null
sleep 8
xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true

for locale in "${LOCALES[@]}"; do
  out="$DIR/out/raw/$locale/iphone"
  mkdir -p "$out"
  for entry in "${SCREENS[@]}"; do
    IFS='|' read -r name appearance <<< "$entry"
    xcrun simctl ui "$UDID" appearance "$appearance"
    xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID" \
      -AppleLanguages "(en)" -AppleLocale "en_US" -screenshot "$name" >/dev/null
    sleep 7
    snap "$UDID" "$out/$name.png"
    echo "  $locale $name ($(width_of "$out/$name.png"))"
  done
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl ui "$UDID" appearance light
done
