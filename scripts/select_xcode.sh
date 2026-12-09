#!/usr/bin/env bash
# Use the newest stable Xcode on the runner. Same selection as Dime.
# Sheets compiles iOS 27.1 APIs (verticalBarEdge) when the compiler is new
# enough, so an Xcode 26 SDK would ship a build with that code left out.
set -euo pipefail

# shellcheck disable=SC2010
XCODE=$(ls -d /Applications/Xcode_*.app 2>/dev/null | grep -v -i beta | sort -V | tail -1 || true)
if [ -z "${XCODE}" ] || [ ! -d "${XCODE}" ]; then
  echo "::error::No stable Xcode under /Applications. This job needs the xcode-27 runner Dime uses."
  ls -d /Applications/Xcode*.app >&2 || true
  exit 1
fi

echo "Using $XCODE"
sudo xcode-select -s "$XCODE/Contents/Developer"
xcodebuild -version

sdk=$(xcrun --sdk iphoneos --show-sdk-version)
echo "iOS SDK $sdk"
python3 - "$sdk" <<'PY'
import sys
text = sys.argv[1]
parts = []
for piece in text.split("."):
    if not piece.isdigit():
        raise SystemExit("Could not read the iOS SDK version %r." % text)
    parts.append(int(piece))
need = [27, 1]
width = max(len(parts), len(need))
parts += [0] * (width - len(parts))
need += [0] * (width - len(need))
if parts < need:
    raise SystemExit(
        "Sheets needs the iOS 27.1 SDK (verticalBarEdge and the vertical-bar traits). "
        "This Xcode has iOS SDK %s. Use the xcode-27 runner." % text
    )
print("iOS SDK %s is new enough for Sheets." % text)
PY
