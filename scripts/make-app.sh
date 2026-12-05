#!/bin/bash
# 拼装 build/Inspire.app（未签名，M1 骨架）。
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.2.0}"
BUILD_NUMBER="${BUILD_NUMBER:-2}"

# 只构建 App target：TestMain 用 @testable import，release 下不可构建。
# INSPIRE_ONNX=1 必须带：产出包漏掉它会让本地模型永远抛 runtimeUnavailable
# （模型文件在、运行时是 stub），这就是 0.1.0「装了也不能用」的根因。
if ! INSPIRE_ONNX=1 swift build -c release --target InspireApp; then
    echo "error: ONNX 运行时构建失败——本地模型将不可用。请检查网络/依赖后重试。" >&2
    exit 1
fi

# 架构闸门：本项目只支持 Apple Silicon（M 系列）。产出若含 x86_64 切片
# （例如误用了旧的多架构构建或改了 target），直接拒绝出包，免得把 Intel 包发出去。
archs="$(lipo -archs .build/release/InspireApp 2>/dev/null || echo unknown)"
if [ "$archs" != "arm64" ]; then
    echo "error: 构建产物架构为 '$archs'，本项目仅支持 Apple Silicon（arm64）。" >&2
    exit 1
fi

# 静态链接校验：二进制里没有 ORT 符号说明又降级了，直接拒绝出包。
# 用 grep -c 而非 grep -q：后者命中即退出会让 nm 吃 SIGPIPE，pipefail 下误判失败。
onnx_symbols="$(nm -gU .build/release/InspireApp 2>/dev/null | grep -c "ORT" || true)"
if [ "${onnx_symbols:-0}" -eq 0 ]; then
    echo "error: 构建产物不含 ONNX Runtime 符号（本地推理不可用），已中止打包。" >&2
    exit 1
fi

APP="build/Inspire.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp ".build/release/InspireApp" "$APP/Contents/MacOS/Inspire"
# 本地模型清单随包分发（S2.5 设置面板读取；条目 = 审计通过集）。
cp models.json "$APP/Contents/Resources/models.json"
# 界面文案本地化：.lproj 必须落在 Contents/Resources 下，Bundle.main 才能按语言找到。
for lproj in Sources/InspireApp/Resources/*.lproj; do
    [ -d "$lproj" ] || continue
    cp -R "$lproj" "$APP/Contents/Resources/"
done

# 应用图标（assets/AppIcon.icns 由 scripts/make-icon.sh 生成）。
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
    <string>org.inspire.app</string>
    <key>CFBundleName</key>
    <string>Inspire</string>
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
    <string>14.0</string>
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

# 开发签名：未签名包每次重建都会被 macOS 当成新 App，反复询问文件夹访问权。
# 有受信任的本地自签证书就签上，让 TCC 授权跨重建保留。
SIGN_ID="Inspire Dev"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$SIGN_ID"; then
    codesign --force --deep --sign "$SIGN_ID" --identifier org.inspire.app "$APP"
    echo "Signed with $SIGN_ID"
else
    echo "warning: 未找到受信任签名身份 '$SIGN_ID'；产物未签名，" >&2
    echo "         每次启动会重新询问文件夹权限。运行 bash scripts/setup-dev-signing.sh 可一次性解决。" >&2
fi
