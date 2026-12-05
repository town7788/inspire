#!/bin/bash
# 拼装 build/Inspire-Legacy.app：macOS 10.15（Intel）+ 11.0（Apple Silicon）通用二进制。
#
# 为什么不走 SwiftPM：本机工具链（SDK 27）把 x86_64 的最低部署目标锁在 12.0，
# `--arch x86_64` / MACOSX_DEPLOYMENT_TARGET / --triple 都压不下去，而直连 swiftc
# 能正常产出 minos 10.15 的产物。代价是这里的文件清单用 glob 维护：
# 新增源文件必须落在 Sources/InspireCore 或 Sources/InspireApp 下，否则不会进包。
#
# ONNX 运行时本体 minos 是 14.0，进不了这个包：legacy 版以 INSPIRE_ONNX_DISABLED
# 编译，不附带 models.json，本地模型推理在此版本不可用（云端打标另有 12.0 门槛）。
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.3.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
# CLT 的 Swift 兼容库只有 arm64 切片，交叉编译 x86_64 必须借 Xcode 工具链。
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [ ! -d "$DEVELOPER_DIR" ]; then
    echo "error: 找不到 Xcode 工具链（$DEVELOPER_DIR）。Intel 切片需要它。" >&2
    exit 1
fi

OUT="build/legacy"
APP="build/Inspire-Legacy.app"
COMMON_FLAGS=(-O -wmo -swift-version 6 -D INSPIRE_ONNX_DISABLED -D INSPIRE_LEGACY)
CORE_SOURCES=(Sources/InspireCore/*.swift)
APP_SOURCES=(Sources/InspireApp/*.swift)

rm -rf "$OUT" "$APP"
mkdir -p "$OUT"

build_slice() {
    local arch="$1" target="$2"
    local dir="$OUT/$arch"
    mkdir -p "$dir"
    echo "==> $arch ($target)"
    xcrun swiftc "${COMMON_FLAGS[@]}" -target "$target" \
        -module-name InspireCore \
        -emit-module -emit-module-path "$dir/InspireCore.swiftmodule" \
        -c -o "$dir/InspireCore.o" \
        "${CORE_SOURCES[@]}"
    xcrun swiftc "${COMMON_FLAGS[@]}" -target "$target" \
        -I "$dir" -module-name InspireApp \
        -o "$dir/Inspire" \
        "${APP_SOURCES[@]}" "$dir/InspireCore.o" -lsqlite3
}

# Catalina 只存在于 Intel；Apple Silicon 起步就是 11.0。
build_slice x86_64 x86_64-apple-macosx10.15
build_slice arm64 arm64-apple-macosx11.0

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$OUT/x86_64/Inspire" "$OUT/arm64/Inspire" -output "$APP/Contents/MacOS/Inspire"

for lproj in Sources/InspireApp/Resources/*.lproj; do
    [ -d "$lproj" ] || continue
    cp -R "$lproj" "$APP/Contents/Resources/"
done

if [ -f assets/AppIcon.icns ]; then
    cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
else
    echo "warning: assets/AppIcon.icns 缺失，App 将使用默认图标" >&2
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>org.inspire.app.legacy</string>
    <key>CFBundleName</key>
    <string>Inspire Legacy</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleExecutable</key>
    <string>Inspire</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>10.15</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh-Hans</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
        <string>zh-Hant</string>
        <string>en</string>
        <string>ja</string>
        <string>ko</string>
    </array>
</dict>
</plist>
PLIST

echo "Built $APP ($VERSION/$BUILD_NUMBER)"
lipo -info "$APP/Contents/MacOS/Inspire"
lipo -archs "$APP/Contents/MacOS/Inspire" | tr ' ' '\n' | while read -r arch; do
    [ -z "$arch" ] && continue
    minos="$(otool -arch "$arch" -l "$APP/Contents/MacOS/Inspire" \
        | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{print $2; exit}')"
    echo "  $arch minos = $minos"
done

SIGN_ID="Inspire Dev"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$SIGN_ID"; then
    codesign --force --deep --sign "$SIGN_ID" --identifier org.inspire.app.legacy "$APP"
    echo "Signed with $SIGN_ID"
else
    echo "warning: 未签名产物，首次启动需右键打开。" >&2
fi
