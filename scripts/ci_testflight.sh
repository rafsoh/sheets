#!/usr/bin/env bash
# Archive Sheets and upload it to TestFlight.
#
# The build number is one higher than the newest TestFlight build for the
# marketing version, and one higher than CURRENT_PROJECT_VERSION when that
# version is unchanged. 1.0 with TestFlight build 6 uploads as 1.0 (7).
# Nothing is committed. A closed marketing version moves to the next patch
# for this upload only, up to three archives.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

: "${ASC_KEY_ID:?ASC_KEY_ID is not set}"
: "${ASC_ISSUER_ID:?ASC_ISSUER_ID is not set}"
: "${ASC_KEY_PATH:?ASC_KEY_PATH is not set}"

# shellcheck source=scripts/eval_assignments.sh
source "${ROOT}/scripts/eval_assignments.sh"

LOG_DIR="${ROOT}/build/logs"
ARCHIVE="${ROOT}/build/Sheets.xcarchive"
EXPORT_DIR="${ROOT}/build/export"
PLIST="${ROOT}/build/ExportOptions.plist"
PBXPROJ="${ROOT}/Sheets.xcodeproj/project.pbxproj"
mkdir -p "$LOG_DIR"

python3 "${ROOT}/scripts/testflight_ci.py" export-plist --output "$PLIST"

FORCE_VERSION=""
AT_LEAST_BUILD=""
attempt=1

redact_logs() {
  for log in "$archive_log" "$upload_log"; do
    if [ -f "$log" ]; then
      python3 "${ROOT}/scripts/testflight_ci.py" redact-log --log "$log" || true
    fi
  done
}

while [ "$attempt" -le 3 ]; do
  plan_args=(--pbxproj "$PBXPROJ" --key "$ASC_KEY_PATH")
  if [ -n "$FORCE_VERSION" ]; then
    plan_args+=(--force-version "$FORCE_VERSION")
  fi
  if [ -n "$AT_LEAST_BUILD" ]; then
    plan_args+=(--at-least-build "$AT_LEAST_BUILD")
  fi

  if ! plan_out=$(python3 "${ROOT}/scripts/testflight_ci.py" plan "${plan_args[@]}"); then
    echo "::error::Could not choose a build number from App Store Connect. See the TestFlight section of README.md."
    exit 1
  fi
  eval_assignments "$plan_out"

  echo "Uploading ${MARKETING_VERSION} (${BUILD_NUMBER}). The project file is ${COMMITTED_VERSION} (${COMMITTED_BUILD}). Attempt ${attempt} of 3."

  archive_log="${LOG_DIR}/archive-${attempt}.log"
  upload_log="${LOG_DIR}/upload-${attempt}.log"
  rm -rf "$ARCHIVE" "$EXPORT_DIR"

  set +e
  python3 "${ROOT}/scripts/run_bounded.py" \
    --log "$archive_log" \
    --timeout 1200 \
    --grace 20 \
    --success-marker "** ARCHIVE SUCCEEDED **" \
    --require-marker \
    --label "archive ${MARKETING_VERSION} (${BUILD_NUMBER})" \
    -- \
    xcodebuild archive \
      -project "${ROOT}/Sheets.xcodeproj" \
      -scheme Sheets \
      -configuration Release \
      -destination "generic/platform=iOS" \
      -archivePath "$ARCHIVE" \
      -derivedDataPath "${ROOT}/build/derived" \
      -allowProvisioningUpdates \
      -authenticationKeyPath "$ASC_KEY_PATH" \
      -authenticationKeyID "$ASC_KEY_ID" \
      -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
      "DEVELOPMENT_TEAM=5UNNTHMF44" \
      "CODE_SIGN_STYLE=Automatic" \
      "CURRENT_PROJECT_VERSION=${BUILD_NUMBER}" \
      "MARKETING_VERSION=${MARKETING_VERSION}"
  archive_status=$?
  set -e

  failed_log=""
  if [ "$archive_status" -ne 0 ] || [ ! -d "$ARCHIVE" ]; then
    if [ "$archive_status" -eq 0 ]; then
      echo "Archive command finished without creating ${ARCHIVE}" >> "$archive_log"
    fi
    failed_log="$archive_log"
  else
    echo "Archive succeeded."
    set +e
    python3 "${ROOT}/scripts/run_bounded.py" \
      --log "$upload_log" \
      --timeout 900 \
      --grace 15 \
      --success-marker "Upload succeeded" \
      --require-marker \
      --reap altool \
      --reap iTMSTransporter \
      --label "upload ${MARKETING_VERSION} (${BUILD_NUMBER})" \
      -- \
      xcodebuild -exportArchive \
        -archivePath "$ARCHIVE" \
        -exportOptionsPlist "$PLIST" \
        -exportPath "$EXPORT_DIR" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$ASC_KEY_PATH" \
        -authenticationKeyID "$ASC_KEY_ID" \
        -authenticationKeyIssuerID "$ASC_ISSUER_ID"
    upload_status=$?
    set -e
    if [ "$upload_status" -ne 0 ]; then
      failed_log="$upload_log"
    fi
  fi

  redact_logs

  if [ -z "$failed_log" ]; then
    umask 022
    printf 'MARKETING_VERSION=%s\nBUILD_NUMBER=%s\n' "$MARKETING_VERSION" "$BUILD_NUMBER" > "${ROOT}/build/testflight-upload.env"
    echo "Uploaded ${MARKETING_VERSION} (${BUILD_NUMBER}) to TestFlight."
    exit 0
  fi

  KIND=other
  RETRY=false
  if ! class_out=$(python3 "${ROOT}/scripts/testflight_ci.py" classify --log "$failed_log"); then
    echo "::error::Upload failed and the log could not be classified. Full log: ${failed_log}"
    exit 1
  fi
  eval_assignments "$class_out"
  echo "Attempt ${attempt} failed (${KIND}). Full log: ${failed_log}"

  if [ "$RETRY" != "true" ] || [ "$attempt" -ge 3 ]; then
    if [ "$KIND" = "version_closed" ]; then
      echo "::error::${MARKETING_VERSION} is closed for new builds. Raise MARKETING_VERSION in project.yml and run the TestFlight workflow again."
    elif [ "$KIND" = "build_taken" ]; then
      echo "::error::Build ${BUILD_NUMBER} of ${MARKETING_VERSION} is already on TestFlight. Run the workflow again so it can read the latest build."
    else
      echo "::error::Could not upload ${MARKETING_VERSION} (${BUILD_NUMBER})."
    fi
    exit 1
  fi

  if [ "$KIND" = "version_closed" ]; then
    if ! patch_out=$(python3 "${ROOT}/scripts/testflight_ci.py" next-patch --version "$MARKETING_VERSION"); then
      echo "::error::Could not choose the next marketing version."
      exit 1
    fi
    eval_assignments "$patch_out"
    FORCE_VERSION="$MARKETING_VERSION"
    AT_LEAST_BUILD=""
    echo "App Store Connect closed that version. Retrying as ${FORCE_VERSION}."
  else
    FORCE_VERSION="$MARKETING_VERSION"
    AT_LEAST_BUILD=$((BUILD_NUMBER + 1))
    echo "That build number is already on TestFlight. Retrying with a higher build."
  fi
  attempt=$((attempt + 1))
done

echo "::error::TestFlight upload failed after 3 attempts."
exit 1
