#!/usr/bin/env bash
# Record the build number App Store Connect accepted.
# Dime commits this back to main. Sheets does not: the next run asks App
# Store Connect for the newest build, so a push is unnecessary and cannot
# start another upload.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
env_file="${ROOT}/build/testflight-upload.env"

if [ ! -f "$env_file" ]; then
  echo "::warning::Upload finished without ${env_file}, so the build number was not recorded in the job summary."
  exit 0
fi

version=$(awk -F= '/^MARKETING_VERSION=/{print $2}' "$env_file")
build=$(awk -F= '/^BUILD_NUMBER=/{print $2}' "$env_file")

if ! [[ "$version" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  echo "::warning::Refusing to record marketing version '${version}'."
  exit 0
fi
if ! [[ "$build" =~ ^[1-9][0-9]*$ ]]; then
  echo "::warning::Refusing to record build number '${build}'."
  exit 0
fi

summary="${GITHUB_STEP_SUMMARY:-}"
if [ -n "$summary" ]; then
  {
    echo "### TestFlight"
    echo "Uploaded **${version} (${build})**."
    echo "The build number was read from App Store Connect. It was not committed, so this run does not push to \`main\`."
  } >> "$summary"
fi

echo "Recorded ${version} (${build}). The project files were left unchanged."
