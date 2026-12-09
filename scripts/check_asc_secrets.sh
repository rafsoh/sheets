#!/usr/bin/env bash
# Fail with a specific message when the TestFlight secrets are missing.
# Prints names only. Never prints a secret value.
set -euo pipefail

ASC_KEY_ID="${ASC_KEY_ID:-}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-}"
ASC_KEY_P8="${ASC_KEY_P8:-}"

missing=""
if [ -z "${ASC_KEY_ID//[[:space:]]/}" ]; then
  missing="${missing} ASC_KEY_ID"
fi
if [ -z "${ASC_ISSUER_ID//[[:space:]]/}" ]; then
  missing="${missing} ASC_ISSUER_ID"
fi
if [ -z "${ASC_KEY_P8//[[:space:]]/}" ]; then
  missing="${missing} ASC_KEY_P8"
fi

if [ -n "$missing" ]; then
  echo "::error::Missing GitHub Actions secrets:${missing}"
  cat <<'EOF'
Add them on rafsoh/sheets under Settings → Secrets and variables → Actions.
They are the same files Dime uses. Secrets are not shared between repositories,
so they have to be set on rafsoh/sheets even if Dime already has them.
The values are not printed here. See the TestFlight section of README.md.

  ASC_KEY_ID      Key ID. ASC_KEY_ID in ~/.appstoreconnect/testflight.env
  ASC_ISSUER_ID   Issuer ID from that same file
  ASC_KEY_P8      PEM text of ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8
                  including the -----BEGIN PRIVATE KEY----- line

Optional, and only used together, so CI can reuse the development certificate
instead of creating a new one on team 5UNNTHMF44:

  DEV_CERT_P12_BASE64   base64 of the Apple Development .p12
  DEV_CERT_PASSWORD     password for that .p12
EOF
  exit 1
fi

if ! [[ "$ASC_KEY_ID" =~ ^[A-Za-z0-9]+$ ]]; then
  echo "::error::ASC_KEY_ID should be the alphanumeric App Store Connect key id. The value was not printed. See the TestFlight section of README.md."
  exit 1
fi

if ! [[ "$ASC_ISSUER_ID" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
  echo "::error::ASC_ISSUER_ID should be the issuer UUID from App Store Connect → Users and Access → Integrations. The value was not printed. See the TestFlight section of README.md."
  exit 1
fi

case "$ASC_KEY_P8" in
  *"-----BEGIN PRIVATE KEY-----"*) ;;
  *)
    echo "::error::ASC_KEY_P8 must be the .p8 file's PEM text, including the line -----BEGIN PRIVATE KEY-----. Do not base64-encode it. The value was not printed. See the TestFlight section of README.md."
    exit 1
    ;;
esac

echo "App Store Connect secrets are present (ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8)."
