#!/bin/bash
# 生成未签名（本地自签）分发 DMG：标准布局 = Inspire.app + Applications 快捷方式。
# 用法：bash scripts/make-dmg.sh [版本号]
# 前置：先跑 scripts/make-app.sh 产出 build/Inspire.app。
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Inspire.app"
[ -d "$APP" ] || { echo "error: 缺少 $APP，先运行 bash scripts/make-app.sh" >&2; exit 1; }

VERSION="${1:-$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist" 2>/dev/null || echo 0.0.0)}"
VOLNAME="Inspire"
DMG="build/Inspire-${VERSION}-unsigned.dmg"

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

echo "▸ 准备 DMG 内容（${VERSION}）…"
cp -R "$APP" "$STAGING/Inspire.app"
ln -s /Applications "$STAGING/Applications"

echo "▸ 生成 $DMG …"
rm -f "$DMG"
hdiutil create \
    -volname "$VOLNAME" \
    -srcfolder "$STAGING" \
    -fs HFS+ \
    -format UDZO \
    -ov \
    "$DMG" >/dev/null

echo "▸ 校验…"
hdiutil verify "$DMG" >/dev/null
SIZE="$(du -h "$DMG" | cut -f1)"
echo "✔ 完成：${DMG}（${SIZE}）"
echo
echo "未做 Apple 开发者签名与公证，首次打开需要在「访达」里右键 → 打开；"
echo "或在终端执行：xattr -dr com.apple.quarantine /Applications/Inspire.app"
