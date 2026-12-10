#!/usr/bin/env bash
# Captures raw Sheets screens for the App Store screenshots.
# The app is launched with -screenshot, which shows sample data and skips CloudKit.
#
# Usage: scripts/appstore-screenshots/capture.sh [--skip-build] [locale ...]
# Writes out/raw/<locale>/iphone/<screen>.png and out/raw/<locale>/ipad/<screen>.png.
# Defaults to en-US.
#
# iPhone: an iPhone Pro Max already installed on a universal iOS runtime.
# The xcode-27 image also has a device-specific iPhone Duo runtime, which cannot boot a Pro Max.
# iPad: an iPad Pro 13-inch on the universal iOS 27.2 runtime, held in portrait (2064x2752).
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
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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

# iPad Pro 13-inch on the universal iOS 27.2 runtime. Create it only when that
# pair is installed and no matching simulator exists yet.
pick_ipad_udid() {
  python3 - << 'PY'
import json, re, subprocess, sys

def simctl(*args):
    return json.loads(subprocess.check_output(["xcrun", "simctl", *args, "-j"], text=True))

def is_ios_272(runtime):
    return runtime.endswith("SimRuntime.iOS-27-2")

def is_ipad_pro_13(name):
    return "iPad Pro" in name and "13-inch" in name

devices = simctl("list", "devices", "available")
matches = []
for runtime, group in devices["devices"].items():
    if not is_ios_272(runtime):
        continue
    for device in group:
        name = device.get("name", "")
        if not is_ipad_pro_13(name) or not device.get("isAvailable", True):
            continue
        # Prefer the current 13-inch Pro (M5 captures at 2064x2752, same as M4).
        rank = 2 if "M5" in name else 1 if "M4" in name else 0
        matches.append((rank, device["udid"], name, runtime))
if matches:
    matches.sort(reverse=True)
    _, udid, name, runtime = matches[0]
    print(udid)
    print(f"Using {name} ({runtime})", file=sys.stderr)
    sys.exit(0)

runtimes = [item for item in simctl("list", "runtimes")["runtimes"]
            if item.get("isAvailable", True) and is_ios_272(item["identifier"])]
types = [item for item in simctl("list", "devicetypes")["devicetypes"] if is_ipad_pro_13(item["name"])]
types.sort(key=lambda item: (2 if "M5" in item["name"] else 1 if "M4" in item["name"] else 0), reverse=True)
if not runtimes or not types:
    sys.exit("No iPad Pro 13-inch on the iOS 27.2 runtime. Install that simulator and rerun.")

runtime = runtimes[0]
supported = set()
for item in runtime.get("supportedDeviceTypes") or []:
    supported.add(item if isinstance(item, str) else item.get("identifier", ""))

chosen = None
for item in types:
    if not supported or item["identifier"] in supported:
        chosen = item
        break
if chosen is None:
    sys.exit("iOS 27.2 is installed, but it does not support an iPad Pro 13-inch.")

created = subprocess.run(
    ["xcrun", "simctl", "create", "Sheets Screenshots iPad", chosen["identifier"], runtime["identifier"]],
    capture_output=True, text=True)
if created.returncode != 0:
    sys.stderr.write(created.stderr or created.stdout)
    sys.exit(created.returncode or 1)
print(created.stdout.strip())
print(f"Created {chosen['name']} ({runtime['identifier']})", file=sys.stderr)
PY
}

width_of() {
  sips -g pixelWidth "$1" 2>/dev/null | awk '/pixelWidth/ {print $2}'
}

height_of() {
  sips -g pixelHeight "$1" 2>/dev/null | awk '/pixelHeight/ {print $2}'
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

style_status_bar() {
  local udid="$1"
  if ! xcrun simctl status_bar "$udid" override --time 9:41 --batteryState discharging --batteryLevel 100 \
      --wifiBars 3 --cellularBars 4 --dataNetwork wifi; then
    # iPad Pro Wi-Fi has no cellular indicator.
    xcrun simctl status_bar "$udid" override --time 9:41 --batteryState discharging --batteryLevel 100 \
      --wifiBars 3 --dataNetwork wifi
  fi
}

# iPad simulators often boot in landscape. devicectl is what rotates them on Xcode 27.
ensure_ipad_portrait() {
  local udid="$1" probe="$DIR/out/ipad-orientation.png" attempt width height
  xcrun devicectl device orientation set --device "$udid" portrait
  for attempt in 1 2 3 4 5 6 7 8; do
    sleep 2
    xcrun simctl io "$udid" screenshot "$probe" >/dev/null
    width="$(width_of "$probe")"
    height="$(height_of "$probe")"
    echo "iPad framebuffer attempt ${attempt}: ${width}x${height}"
    if [ "$width" = 2064 ] && [ "$height" = 2752 ]; then
      return 0
    fi
  done
  echo "iPad Pro 13-inch stayed ${width}x${height}. Expected portrait 2064x2752." >&2
  exit 1
}

boot_device() {
  local udid="$1"
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b
  xcrun simctl install "$udid" "$APP"
  style_status_bar "$udid"
}

capture_screens() {
  local udid="$1" kind="$2"
  local locale out name appearance width height
  for locale in "${LOCALES[@]}"; do
    out="$DIR/out/raw/$locale/$kind"
    mkdir -p "$out"
    for entry in "${SCREENS[@]}"; do
      IFS='|' read -r name appearance <<< "$entry"
      xcrun simctl ui "$udid" appearance "$appearance"
      xcrun simctl launch --terminate-running-process "$udid" "$BUNDLE_ID" \
        -AppleLanguages "(en)" -AppleLocale "en_US" -screenshot "$name" >/dev/null
      sleep 7
      snap "$udid" "$out/$name.png"
      width="$(width_of "$out/$name.png")"
      height="$(height_of "$out/$name.png")"
      echo "  $locale $kind $name (${width}x${height})"
      if [ "$kind" = "ipad" ] && { [ "$width" != 2064 ] || [ "$height" != 2752 ]; }; then
        echo "iPad capture $name is ${width}x${height}, expected 2064x2752." >&2
        exit 1
      fi
    done
    xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl ui "$udid" appearance light
  done
}

UDID="$(pick_udid)" || exit 1
echo "==> iPhone $UDID"
boot_device "$UDID"
echo "==> Warming up iPhone"
xcrun simctl ui "$UDID" appearance light
xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID" \
  -AppleLanguages "(en)" -AppleLocale "en_US" -screenshot home >/dev/null
sleep 8
xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
capture_screens "$UDID" iphone
xcrun simctl shutdown "$UDID" 2>/dev/null || true

IPAD="$(pick_ipad_udid)" || exit 1
echo "==> iPad $IPAD"
boot_device "$IPAD"
ensure_ipad_portrait "$IPAD"
echo "==> Warming up iPad"
xcrun simctl ui "$IPAD" appearance light
xcrun simctl launch --terminate-running-process "$IPAD" "$BUNDLE_ID" \
  -AppleLanguages "(en)" -AppleLocale "en_US" -screenshot home >/dev/null
sleep 8
xcrun simctl terminate "$IPAD" "$BUNDLE_ID" 2>/dev/null || true
capture_screens "$IPAD" ipad
