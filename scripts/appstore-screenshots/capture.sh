#!/usr/bin/env bash
# Captures raw Sheets screens for the App Store screenshots on the largest
# available iPhone simulator (an iPhone Pro Max when the runner has one).
# The app is launched with -screenshot, which shows sample data and skips CloudKit.
#
# Usage: scripts/appstore-screenshots/capture.sh [--skip-build] [locale ...]
# Writes out/raw/<locale>/iphone/<screen>.png. Defaults to en-US.
#
# The simulator is named "Sheets Screenshots iPhone" and created on first run.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"

BUNDLE_ID="com.rafaelsoh.sheets"
DERIVED="$DIR/out/derived"
SIM_NAME="Sheets Screenshots iPhone"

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

pick_device() {
  python3 - << 'PY'
import json, re, subprocess, sys

def simctl(*args):
    return json.loads(subprocess.check_output(["xcrun", "simctl", "list", *args, "-j"], text=True))

types = simctl("devicetypes")["devicetypes"]
runtimes = simctl("runtimes")["runtimes"]

phones = []
for item in types:
    name = item["name"]
    if "iPhone" not in name:
        continue
    score = 0
    if "Pro Max" in name:
        score += 100
    elif "Pro" in name:
        score += 40
    match = re.search(r"(\d+)", name)
    if match:
        score += int(match.group(1))
    phones.append((score, name, item["identifier"]))
phones.sort(reverse=True)
if not phones:
    sys.exit("No iPhone simulator device type is installed.")

ios = []
for item in runtimes:
    if not item.get("isAvailable", True):
        continue
    identifier = item["identifier"]
    label = item.get("name", "")
    if "iOS" not in identifier and "iOS" not in label:
        continue
    match = re.search(r"(\d+)[.-](\d+)", identifier)
    version = (int(match.group(1)), int(match.group(2))) if match else (0, 0)
    ios.append((version, identifier, label))
ios.sort(reverse=True)
if not ios:
    sys.exit("No iOS simulator runtime is installed.")

print(phones[0][2])
print(ios[0][1])
print(f"Using {phones[0][1]} on {ios[0][2]}", file=sys.stderr)
PY
}

simulator() {
  local udid
  udid="$(xcrun simctl list devices -j | python3 -c "
import json, sys
name = sys.argv[1]
for devices in json.load(sys.stdin)['devices'].values():
    for device in devices:
        if device['name'] == name and device.get('isAvailable', True):
            print(device['udid'])
            sys.exit()
" "$SIM_NAME")"
  if [ -z "$udid" ]; then
    local picked type runtime
    picked="$(pick_device)"
    type="$(printf '%s\n' "$picked" | sed -n '1p')"
    runtime="$(printf '%s\n' "$picked" | sed -n '2p')"
    udid="$(xcrun simctl create "$SIM_NAME" "$type" "$runtime")"
  fi
  printf '%s' "$udid"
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

UDID="$(simulator)"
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
