#!/bin/bash
# 本地默认使用 ad-hoc 签名。正式签名与公证的准备步骤见 docs/RELEASE.md。
set -euo pipefail
cd "$(dirname "$0")/.."

SIGN_IDENTITY="${XPIX_SIGN_IDENTITY:-}"
NOTARY_PROFILE="${XPIX_NOTARY_PROFILE:-}"
APP=artifacts/native-build/Build/Products/Release/Pixora.app
sign_options=(--sign "$SIGN_IDENTITY" --timestamp)
notary_options=(--keychain-profile "$NOTARY_PROFILE" --wait)
if [ -n "${XPIX_SIGN_KEYCHAIN:-}" ]; then
  sign_options+=(--keychain "$XPIX_SIGN_KEYCHAIN")
  notary_options+=(--keychain "$XPIX_SIGN_KEYCHAIN")
fi

if [ -n "$NOTARY_PROFILE" ] && [ -z "$SIGN_IDENTITY" ]; then
  echo "公证要求 Developer ID 签名，请设置 XPIX_SIGN_IDENTITY" >&2
  exit 1
fi
if [ "${XPIX_SKIP_BUILD:-0}" != "1" ]; then
  ./scripts/build-native.sh
fi
[ -d "$APP" ] || { echo "缺少 $APP，请先运行 make native" >&2; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")
if [ "$VERSION" != "$(awk '$1 == "MARKETING_VERSION:" {print $2}' Native/project.yml)" ] ||
   [ "$BUILD" != "$(awk '$1 == "CURRENT_PROJECT_VERSION:" {print $2}' Native/project.yml)" ]; then
  echo "构建版本 $VERSION ($BUILD) 与 Native/project.yml 不符，请重新生成 Xcode 工程并构建" >&2
  exit 1
fi
for arch in arm64 x86_64; do
  if ! lipo "$APP/Contents/MacOS/Pixora" -verify_arch "$arch"; then
    echo "安装包缺少 $arch 架构，请先运行 make native" >&2
    exit 1
  fi
done

# 在临时目录中签名和公证，保留原始构建及上一次成功的安装包。
WORK=$(mktemp -d "artifacts/.pixora-dmg.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/stage"
NAME="Pixora-$VERSION.dmg"
DMG="$WORK/$NAME"
mkdir "$STAGE"
ditto "$APP" "$STAGE/Pixora.app"
ln -s /Applications "$STAGE/Applications"

if [ -n "$SIGN_IDENTITY" ]; then
  echo "==> Developer ID 签名"
  codesign --force --options runtime --entitlements Native/Xpix.entitlements \
    "${sign_options[@]}" "$STAGE/Pixora.app"
else
  echo "==> 保留 ad-hoc 签名，仅供本地测试"
fi
codesign --verify --deep --strict "$STAGE/Pixora.app"

echo "==> 创建 $NAME ($BUILD)"
hdiutil create -volname "Pixora $VERSION" -srcfolder "$STAGE" \
  -fs HFS+ -format UDZO -imagekey zlib-level=9 -quiet "$DMG"
if [ -n "$SIGN_IDENTITY" ]; then
  codesign --force "${sign_options[@]}" "$DMG"
  codesign --verify --strict "$DMG"
fi
if [ -n "$NOTARY_PROFILE" ]; then
  echo "==> 提交 Apple 公证并等待结果"
  xcrun notarytool submit "$DMG" "${notary_options[@]}"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl -a -t open --context context:primary-signature -v "$DMG"
else
  echo "==> 未设置 XPIX_NOTARY_PROFILE，跳过公证"
fi

hdiutil verify -quiet "$DMG"
(cd "$WORK" && shasum -a 256 "$NAME" > "$NAME.sha256")
mv -f "$DMG" "$DMG.sha256" artifacts/
printf '\nDMG: %s/artifacts/%s\nSHA-256: ' "$PWD" "$NAME"
cat "artifacts/$NAME.sha256"
