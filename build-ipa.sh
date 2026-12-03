#!/usr/bin/env bash
# 在本机 macOS 上一键生成未签名 IPA。用法: bash build-ipa.sh
set -euo pipefail
cd "$(dirname "$0")/MuseRegisterIOS"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "缺少 xcodegen，请先执行: brew install xcodegen" >&2
  exit 1
fi

xcodegen generate --use-cache

xcodebuild \
  -project MuseRegisterIOS.xcodeproj \
  -scheme MuseRegisterIOS \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build

rm -rf Payload
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/MuseRegisterIOS.app Payload/
rm -f MuseRegisterIOS.ipa
zip -qr MuseRegisterIOS.ipa Payload

echo "已生成: $(pwd)/MuseRegisterIOS.ipa"
