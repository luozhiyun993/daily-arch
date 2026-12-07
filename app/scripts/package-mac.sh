#!/bin/bash
# 打一个可以分发的 Mac 包：正式构建、临时签名（不带任何人的开发者证书）、压成 zip，打印校验值。
# 用法：cd app && scripts/package-mac.sh [输出目录]     版本号取 project.yml 里的 MARKETING_VERSION
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:-.build/package}"
VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml | head -1)
[ -n "$VERSION" ] || { echo "读不到 MARKETING_VERSION" >&2; exit 1; }
[ -d KokoroAssets ] || { echo "先运行 scripts/fetch-kokoro.sh" >&2; exit 1; }

mkdir -p "$OUT"
DERIVED="$OUT/derived"
xcodegen >/dev/null
# 用 archive 而不是 build：会去掉调试符号（里面有本机的源码路径），也不带允许调试器附加的权限
xcodebuild -project DailyArch.xcodeproj -scheme DailyArch -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$DERIVED" -archivePath "$OUT/DailyArch.xcarchive" \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= archive \
  | grep -E "error:|ARCHIVE" || true

APP="$OUT/DailyArch.xcarchive/Products/Applications/DailyArch.app"
[ -d "$APP" ] || { echo "构建失败" >&2; exit 1; }
# 包里不能带开发者证书：证书名里有 Apple ID
if codesign -dvv "$APP" 2>&1 | grep -q "^Authority="; then
  echo "这个包是用开发者证书签的，不能分发" >&2; exit 1
fi
if LC_ALL=C grep -rqa "$HOME" "$APP"; then
  echo "包里有本机的路径（$HOME），不能分发" >&2; exit 1
fi
codesign --verify --deep --strict "$APP"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" = "$VERSION" ] \
  || { echo "包里的版本号不是 $VERSION" >&2; exit 1; }

ZIP="$OUT/DailyArch-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "$ZIP"
shasum -a 256 "$ZIP" | cut -d' ' -f1
