#!/usr/bin/env bash
# Import the development certificate for one job, or delete it afterward.
#
# install: when DEV_CERT_P12_BASE64 and DEV_CERT_PASSWORD are both set, import
# that .p12 into a temporary keychain so Xcode automatic signing reuses it.
# Without them, signing is unchanged and Xcode may create "Apple Development:
# Created via API" for team 5UNNTHMF44.
# cleanup: delete the keychain, the decoded .p12, and the API key file.
# The .p12, its base64, and the password are never printed.
set -euo pipefail

keychain="${RUNNER_TEMP:?RUNNER_TEMP is not set}/sheets-dev.keychain-db"
p12="${RUNNER_TEMP}/sheets-dev-cert.p12"
previous_list="${RUNNER_TEMP}/sheets-dev-keychain-search-list"

install() {
  DEV_CERT_P12_BASE64="${DEV_CERT_P12_BASE64:-}"
  DEV_CERT_PASSWORD="${DEV_CERT_PASSWORD:-}"
  if [ -z "${DEV_CERT_P12_BASE64//[[:space:]]/}" ] || [ -z "${DEV_CERT_PASSWORD//[[:space:]]/}" ]; then
    unset DEV_CERT_P12_BASE64 DEV_CERT_PASSWORD
    echo "::warning::DEV_CERT_P12_BASE64 and DEV_CERT_PASSWORD are not both set. Automatic signing will keep the current behavior, and Xcode may create a new Apple Development certificate (Created via API) for team 5UNNTHMF44. Export the existing certificate in Keychain Access > My Certificates > Apple Development: Rafael Soh > Export, base64-encode the .p12, and add both secrets. See the TestFlight section of README.md."
    exit 0
  fi

  umask 077
  security list-keychains -d user > "$previous_list"

  keychain_password=$(openssl rand -base64 32 | tr -d '\n')
  rm -f "$keychain"
  security create-keychain -p "$keychain_password" "$keychain"
  security unlock-keychain -p "$keychain_password" "$keychain"
  # The archive can run longer than the default keychain lock timeout.
  security set-keychain-settings -lut 21600 "$keychain"

  login_keychain="${HOME}/Library/Keychains/login.keychain-db"
  if [ ! -e "$login_keychain" ]; then
    login_keychain="${HOME}/Library/Keychains/login.keychain"
  fi
  if [ ! -e "$login_keychain" ]; then
    unset keychain_password DEV_CERT_P12_BASE64 DEV_CERT_PASSWORD
    echo "::error::Login keychain not found, so the development certificate was not installed. See the TestFlight section of README.md."
    exit 1
  fi

  search_list=("$keychain" "$login_keychain")
  while IFS= read -r line; do
    path="${line#"${line%%[![:space:]]*}"}"
    path="${path%"${path##*[![:space:]]}"}"
    path="${path#\"}"
    path="${path%\"}"
    [ -n "$path" ] || continue
    if [ "$path" = "$keychain" ] || [ "$path" = "$login_keychain" ]; then
      continue
    fi
    search_list+=("$path")
  done < "$previous_list"
  security list-keychains -d user -s "${search_list[@]}"
  security default-keychain -s "$keychain"

  if ! printf '%s' "$DEV_CERT_P12_BASE64" | tr -d '[:space:]' | base64 -D > "$p12"; then
    rm -f "$p12"
    unset keychain_password DEV_CERT_P12_BASE64 DEV_CERT_PASSWORD
    echo "::error::DEV_CERT_P12_BASE64 is not valid base64. See the TestFlight section of README.md."
    exit 1
  fi
  if [ ! -s "$p12" ]; then
    rm -f "$p12"
    unset keychain_password DEV_CERT_P12_BASE64 DEV_CERT_PASSWORD
    echo "::error::DEV_CERT_P12_BASE64 decoded to an empty file. See the TestFlight section of README.md."
    exit 1
  fi
  chmod 600 "$p12" "$keychain"
  if security import "$p12" -k "$keychain" -f pkcs12 -P "$DEV_CERT_PASSWORD" -T /usr/bin/codesign; then
    imported=1
  else
    imported=0
  fi
  rm -f "$p12"
  unset DEV_CERT_P12_BASE64 DEV_CERT_PASSWORD
  if [ "$imported" -ne 1 ]; then
    unset keychain_password
    echo "::error::Could not import the development certificate into the temporary keychain. Check DEV_CERT_PASSWORD, and export from Keychain Access > My Certificates so the .p12 includes the private key. The .p12 and the password were not printed."
    exit 1
  fi
  if ! security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain"; then
    unset keychain_password
    echo "::error::Could not allow codesign to use the imported development key. See the TestFlight section of README.md."
    exit 1
  fi
  unset keychain_password

  identities=$(security find-identity -v -p codesigning "$keychain" || true)
  case "$identities" in
    *"Apple Development"*) ;;
    *)
      echo "::error::The temporary keychain has no Apple Development identity. Export from Keychain Access > My Certificates so the .p12 includes the private key. See the TestFlight section of README.md."
      exit 1
      ;;
  esac
  echo "Imported an Apple Development identity into the temporary keychain. Xcode automatic signing can reuse it."
  printf '%s\n' "$identities" | grep -F "Apple Development" || true
}

cleanup() {
  set +e
  if [ -f "$keychain" ]; then
    security delete-keychain "$keychain" || rm -f "$keychain"
  fi
  rm -f "$p12"
  rm -rf "${RUNNER_TEMP}/asc-private-keys"
  if [ -f "$previous_list" ]; then
    search_list=()
    while IFS= read -r line; do
      path="${line#"${line%%[![:space:]]*}"}"
      path="${path%"${path##*[![:space:]]}"}"
      path="${path#\"}"
      path="${path%\"}"
      [ -n "$path" ] || continue
      search_list+=("$path")
    done < "$previous_list"
    if [ "${#search_list[@]}" -gt 0 ]; then
      security list-keychains -d user -s "${search_list[@]}"
      security default-keychain -s "${search_list[0]}"
    fi
    rm -f "$previous_list"
  fi
  # Daemons xcodebuild leaves behind keep the job in "Complete job" until the
  # workflow timeout. This runner is dedicated to the job.
  killall xcodebuild altool iTMSTransporter Simulator 2>/dev/null
  xcrun simctl shutdown all >/dev/null 2>&1
  exit 0
}

case "${1:-}" in
  install) install ;;
  cleanup) cleanup ;;
  *)
    echo "Usage: $0 install|cleanup" >&2
    exit 2
    ;;
esac
