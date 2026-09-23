#!/bin/bash
# 打包可分发的 Pixora.dmg。
#
# 默认 ad-hoc 签名：能装能跑，但别人下载后会被 Gatekeeper 拦（见 README）。
# 要发布给别人，先在环境里给出 Developer ID：
#
#   XPIX_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#   XPIX_NOTARY_PROFILE=xpix-notary ./scripts/package-dmg.sh
#
# notarytool 的 keychain profile 一次性创建：
#   xcrun notarytool store-credentials xpix-notary \
#     --apple-id you@example.com --team-id TEAMID --password <app-specific-password>
set -euo pipefail
cd "$(dirname "$0")/.."

SIGN_IDENTITY="${XPIX_SIGN_IDENTITY:-}"
NOTARY_PROFILE="${XPIX_NOTARY_PROFILE:-}"
APP=artifacts/native-build/Build/Products/Release/Pixora.app

if [ "${XPIX_SKIP_BUILD:-0}" != "1" ]; then
  ./scripts/build-native.sh
fi
[ -d "$APP" ] || { echo "缺少 $APP，先跑 ./scripts/build-native.sh" >&2; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
DMG="artifacts/Pixora-$VERSION.dmg"
STAGE=artifacts/dmg-stage

if [ -n "$SIGN_IDENTITY" ]; then
  echo "==> codesign (hardened runtime): $SIGN_IDENTITY"
  codesign --force --deep --options runtime --timestamp \
    --entitlements Native/Xpix.entitlements \
    --sign "$SIGN_IDENTITY" "$APP"
  codesign --verify --strict --verbose=2 "$APP"
else
  echo "==> 未设置 XPIX_SIGN_IDENTITY，保留 ad-hoc 签名（仅供本机/自用分发）"
fi

echo "==> 组装磁盘映像内容"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

echo "==> hdiutil create $DMG"
hdiutil create -volname "Pixora $VERSION" -srcfolder "$STAGE" \
  -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov -quiet "$DMG"
rm -rf "$STAGE"

if [ -n "$SIGN_IDENTITY" ]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
fi

if [ -n "$NOTARY_PROFILE" ]; then
  [ -n "$SIGN_IDENTITY" ] || { echo "公证要求 Developer ID 签名，请设置 XPIX_SIGN_IDENTITY" >&2; exit 1; }
  echo "==> 提交公证（等待 Apple 返回，通常几分钟）"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl -a -t open --context context:primary-signature -v "$DMG"
else
  echo "==> 未设置 XPIX_NOTARY_PROFILE，跳过公证"
fi

printf '\nDMG: %s/%s\n' "$PWD" "$DMG"
