#!/bin/bash
# GitHub-hosted macOS runners only. Keep credentials out of the login keychain.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${RUNNER_TEMP:?Missing runner temporary directory}"
: "${MACOS_CERTIFICATE_BASE64:?Missing Developer ID Application certificate}"
: "${MACOS_CERTIFICATE_PASSWORD:?Missing certificate password}"
: "${APPLE_ID:?Missing Apple ID}"
: "${APPLE_TEAM_ID:?Missing Apple team ID}"
: "${APPLE_APP_PASSWORD:?Missing Apple app-specific password}"

umask 077
work=$(mktemp -d "$RUNNER_TEMP/pixora-sign.XXXXXX")
keychain="$work/signing.keychain-db"
cleanup() {
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
printf '%s' "$MACOS_CERTIFICATE_BASE64" | base64 -D > "$work/certificate.p12"
security import "$work/certificate.p12" -k "$keychain" -P "$MACOS_CERTIFICATE_PASSWORD" \
  -f pkcs12 -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -k "$password" "$keychain" >/dev/null
unset MACOS_CERTIFICATE_BASE64 MACOS_CERTIFICATE_PASSWORD password

identity=$(security find-identity -v -p codesigning "$keychain" |
  awk -v team="$APPLE_TEAM_ID" '/"Developer ID Application: / && index($0, "(" team ")\"") {print $2}')
if ! [[ "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
  echo "Expected one valid Developer ID Application identity for APPLE_TEAM_ID" >&2
  exit 1
fi
profile=pixora-release
xcrun notarytool store-credentials "$profile" --keychain "$keychain" \
  --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD"
unset APPLE_ID APPLE_TEAM_ID APPLE_APP_PASSWORD

umask 022
XPIX_SKIP_BUILD=1 XPIX_SIGN_IDENTITY="$identity" XPIX_SIGN_KEYCHAIN="$keychain" \
  XPIX_NOTARY_PROFILE="$profile" ./scripts/package-dmg.sh
