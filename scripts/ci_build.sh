#!/usr/bin/env bash
# Compile Sheets before the archive. Run tests when the project has any.
# There is no test target today. A future unit-test or UI-test target is picked
# up from the generated project, on an iPhone simulator, without signing.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
PBXPROJ="${ROOT}/Sheets.xcodeproj/project.pbxproj"
LOG_DIR="${ROOT}/build/logs"
mkdir -p "$LOG_DIR"

line=$(python3 "${ROOT}/scripts/testflight_ci.py" has-tests --pbxproj "$PBXPROJ")
case "$line" in
  HAS_TESTS=false)
    echo "No test targets in Sheets.xcodeproj. Compiling for the iOS Simulator. The Release archive is the build that is uploaded."
    log="${LOG_DIR}/simulator-build.log"
    set +e
    python3 "${ROOT}/scripts/run_bounded.py" \
      --log "$log" \
      --timeout 1200 \
      --label "simulator build" \
      -- \
      xcodebuild build \
        -project "${ROOT}/Sheets.xcodeproj" \
        -scheme Sheets \
        -configuration Debug \
        -destination "generic/platform=iOS Simulator" \
        -derivedDataPath "${ROOT}/build/derived-sim" \
        CODE_SIGNING_ALLOWED=NO
    status=$?
    set -e
    if [ "$status" -ne 0 ]; then
      grep -E "error:" "$log" | head -40 || true
      echo "Simulator build failed (exit ${status}). Full log: ${log}"
      exit "$status"
    fi
    echo "Simulator build succeeded."
    ;;
  HAS_TESTS=true)
    echo "Running tests."
    udid=$(xcrun simctl list devices available --json | python3 -c '
import json, re, sys
data = json.load(sys.stdin)["devices"]
def version(key):
    match = re.search(r"\.iOS-(\d+)-(\d+)", key)
    return (int(match.group(1)), int(match.group(2))) if match else None
ios = sorted((key for key in data if version(key)), key=version)
for runtime in reversed(ios):
    phones = [device for device in data[runtime] if device["name"].startswith("iPhone")]
    if phones:
        print(phones[0]["udid"])
        break
')
    if [ -z "$udid" ]; then
      echo "::error::No iPhone simulator found."
      exit 1
    fi
    xcrun simctl list devices | grep "$udid" || true
    xcrun simctl boot "$udid" || true
    log="${LOG_DIR}/test.log"
    set +e
    python3 "${ROOT}/scripts/run_bounded.py" \
      --log "$log" \
      --timeout 1500 \
      --label "tests" \
      -- \
      xcodebuild test \
        -project "${ROOT}/Sheets.xcodeproj" \
        -scheme Sheets \
        -destination "id=${udid}" \
        -derivedDataPath "${ROOT}/build/derived-sim" \
        -resultBundlePath "${ROOT}/build/TestResults.xcresult" \
        CODE_SIGNING_ALLOWED=NO
    status=$?
    set -e
    xcrun simctl shutdown "$udid" || true
    if [ "$status" -ne 0 ]; then
      grep -E "error:|Test Case .*failed|TEST FAILED" "$log" | head -40 || true
      echo "Tests failed (exit ${status}). Full log: ${log}"
      exit "$status"
    fi
    echo "Tests passed."
    ;;
  *)
    echo "::error::Could not tell whether Sheets has tests (${line})."
    exit 1
    ;;
esac
