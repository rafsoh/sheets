#!/usr/bin/env bash
# Archive Sheets and upload directly to App Store Connect / TestFlight.
#
# Usage:
#   scripts/testflight.sh [--bump] [--dry-run]
#
# Reads ASC_KEY_ID and ASC_ISSUER_ID from ~/.appstoreconnect/testflight.env
# and uses ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8.
set -euo pipefail

BUMP=0
DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --bump) BUMP=1 ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PBXPROJ="$ROOT/Sheets.xcodeproj/project.pbxproj"
PROJECT_YML="$ROOT/project.yml"
CONFIG_FILE="$HOME/.appstoreconnect/testflight.env"
TEAM_ID="5UNNTHMF44"
BUNDLE_ID="com.rafaelsoh.sheets"
if [ -z "${DEVELOPER_DIR:-}" ]; then
  if [ -d /Applications/Xcode-27.1.app/Contents/Developer ] && DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer xcodebuild -license check >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer
  else
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  fi
fi

step() { printf '\n==> %s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[ -f "$CONFIG_FILE" ] || die "Missing $CONFIG_FILE"
set -a
# shellcheck source=/dev/null
source "$CONFIG_FILE"
set +a
: "${ASC_KEY_ID:?ASC_KEY_ID not set in $CONFIG_FILE}"
: "${ASC_ISSUER_ID:?ASC_ISSUER_ID not set in $CONFIG_FILE}"
KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8"
[ -f "$KEY_PATH" ] || die "Missing API key at $KEY_PATH"

VERSION="$(grep -oE 'MARKETING_VERSION = [^;]+;' "$PBXPROJ" | head -1 | sed -E 's/MARKETING_VERSION = (.*);/\1/')"
BUILD="$(grep -oE 'CURRENT_PROJECT_VERSION = [^;]+;' "$PBXPROJ" | head -1 | sed -E 's/CURRENT_PROJECT_VERSION = (.*);/\1/')"

if [ "$BUMP" = 1 ]; then
  NEXT_BUILD=$((BUILD + 1))
  if [ "$DRY_RUN" = 1 ]; then
    echo "Dry run: would bump build $VERSION ($BUILD) -> $VERSION ($NEXT_BUILD)"
    BUILD="$NEXT_BUILD"
  else
    step "Bumping build number to $VERSION ($NEXT_BUILD)"
    sed -i '' -e "s/CURRENT_PROJECT_VERSION = $BUILD;/CURRENT_PROJECT_VERSION = $NEXT_BUILD;/g" "$PBXPROJ"
    sed -i '' -e "s/CURRENT_PROJECT_VERSION: \"$BUILD\"/CURRENT_PROJECT_VERSION: \"$NEXT_BUILD\"/" "$PROJECT_YML"
    BUILD="$NEXT_BUILD"
  fi
fi

ARCHIVE="$ROOT/build/Sheets-$VERSION-$BUILD.xcarchive"
EXPORT_DIR="$ROOT/build/export-$VERSION-$BUILD"
LOG_DIR="$ROOT/build/logs"
ARCHIVE_LOG="$LOG_DIR/archive-$VERSION-$BUILD.log"
UPLOAD_LOG="$LOG_DIR/upload-$VERSION-$BUILD.log"

if [ "$DRY_RUN" = 1 ]; then
  echo "Dry run: would archive & upload Sheets $VERSION ($BUILD) [$BUNDLE_ID] via $DEVELOPER_DIR"
  exit 0
fi

mkdir -p "$LOG_DIR"
rm -rf "$ARCHIVE" "$EXPORT_DIR"

step "Archiving Sheets $VERSION ($BUILD) (log: $ARCHIVE_LOG)"
xcodebuild archive \
  -project "$ROOT/Sheets.xcodeproj" \
  -scheme Sheets \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  > "$ARCHIVE_LOG" 2>&1 \
  || { grep -E "error:" "$ARCHIVE_LOG" | head -20 || tail -25 "$ARCHIVE_LOG"; die "Archive failed"; }

EXPORT_OPTIONS="$(mktemp -t ExportOptions).plist"
cat > "$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>destination</key>
    <string>upload</string>
    <key>teamID</key>
    <string>$TEAM_ID</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>manageAppVersionAndBuildNumber</key>
    <false/>
    <key>uploadSymbols</key>
    <true/>
</dict>
</plist>
PLIST

step "Uploading Sheets $VERSION ($BUILD) to App Store Connect (log: $UPLOAD_LOG)"
status=0
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -exportPath "$EXPORT_DIR" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  > "$UPLOAD_LOG" 2>&1 || status=$?
rm -f "$EXPORT_OPTIONS"

if [ "$status" != 0 ]; then
  grep -iE "error" "$UPLOAD_LOG" | tail -20 || tail -25 "$UPLOAD_LOG"
  die "Upload failed"
fi

grep -q "Upload succeeded" "$UPLOAD_LOG" || die "Export finished without upload confirmation — check $UPLOAD_LOG"
step "Done! Sheets $VERSION ($BUILD) uploaded to App Store Connect for TestFlight."
