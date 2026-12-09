#!/usr/bin/env bash
# Install a pinned XcodeGen. The Sheets scheme is not committed; CI generates
# the project from project.yml so the scheme exists and matches the spec.
set -euo pipefail

VERSION=2.49.0
SHA=ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53
PREFIX="${XCODEGEN_PREFIX:-${HOME}/.cache/sheets-xcodegen/${VERSION}}"

if [ ! -x "${PREFIX}/bin/xcodegen" ]; then
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  echo "Downloading XcodeGen ${VERSION}"
  curl -fsSL --retry 3 --retry-delay 2 -o "${tmp}/xcodegen.zip" \
    "https://github.com/yonaskolb/XcodeGen/releases/download/${VERSION}/xcodegen.zip"
  (cd "$tmp" && echo "${SHA}  xcodegen.zip" | shasum -a 256 -c -)
  unzip -q "${tmp}/xcodegen.zip" -d "$tmp"
  mkdir -p "$PREFIX"
  (cd "${tmp}/xcodegen" && bash install.sh "$PREFIX")
  trap - EXIT
  rm -rf "$tmp"
fi

if [ -n "${GITHUB_PATH:-}" ]; then
  echo "${PREFIX}/bin" >> "$GITHUB_PATH"
fi
export PATH="${PREFIX}/bin:${PATH}"
xcodegen --version
