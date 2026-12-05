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

# Quick Look 预览扩展：访达里按空格直接看原图，不启动主 App。
# 不进 Package.swift 的 target——进去会拖累 swift build / TestMain；
# 这里单独 xcrun swiftc 编进 Contents/PlugIns，签名由下面的主包签名担保。
APPEX_NAME="InspireQL"
APPEX_ID="org.inspire.app.quicklook"
APPEX="$APP/Contents/PlugIns/$APPEX_NAME.appex"
mkdir -p "$APPEX/Contents/MacOS"
if ! xcrun swiftc -O -target arm64-apple-macos14.0 -module-name "$APPEX_NAME" \
        -swift-version 6 -application-extension \
        -framework Cocoa -framework QuickLookUI -framework UniformTypeIdentifiers \
        -Xlinker -e -Xlinker _NSExtensionMain \
        -o "$APPEX/Contents/MacOS/$APPEX_NAME" \
        Sources/InspireQL/*.swift; then
    echo "error: Quick Look 预览扩展编译失败。" >&2
    exit 1
fi

# 扩展与主二进制同一个架构闸门：混进 x86_64 切片同样拒绝出包。
appex_archs="$(lipo -archs "$APPEX/Contents/MacOS/$APPEX_NAME" 2>/dev/null || echo unknown)"
if [ "$appex_archs" != "arm64" ]; then
    echo "error: 预览扩展架构为 '$appex_archs'，本项目仅支持 Apple Silicon（arm64）。" >&2
    exit 1
fi

cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>${APPEX_ID}</string>
    <key>CFBundleName</key>
    <string>${APPEX_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>Inspire 预览</string>
    <key>CFBundleExecutable</key>
    <string>${APPEX_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLSupportedContentTypes</key>
            <array>
                <string>public.image</string>
            </array>
            <key>QLSupportsSearchableItems</key>
            <false/>
        </dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.quicklook.preview</string>
        <key>NSExtensionPrincipalClass</key>
        <string>${APPEX_NAME}.InspireQLPreviewController</string>
    </dict>
</dict>
</plist>
PLIST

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
    # 先 --deep 罩住内嵌 appex，再单独补签 appex。
    # 顺序不能反：--deep 会用同一身份把内嵌代码重签一遍，且**丢掉**它们自己的
    # entitlements / identifier，所以 appex 的沙箱 entitlement 必须在 --deep 之后补。
    # appex 不是主包的资源封条内容，补签后 --deep 校验仍然通过。
    codesign --force --deep --sign "$SIGN_ID" "$APP"
    codesign --force --sign "$SIGN_ID" \
        --identifier "$APPEX_ID" --entitlements Sources/InspireQL/InspireQL.entitlements "$APPEX"
    echo "Signed with $SIGN_ID"
else
    echo "warning: 未找到受信任签名身份 '$SIGN_ID'；产物未签名，" >&2
    echo "         每次启动会重新询问文件夹权限。运行 bash scripts/setup-dev-signing.sh 可一次性解决。" >&2
    echo "         未签名的预览扩展不会被 Quick Look 加载（空格预览不生效）。" >&2
fi

# 重新签名后的包，LaunchServices 不会自动重扫：扩展得靠这次扫描才被 pkd 收进
# Quick Look 插件表（pluginkit -m 才看得到）。改 LS 库算动用户环境，脚本不代劳。
echo "提示：让访达认出预览扩展，跑一次："
echo "  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f \"$PWD/$APP\""
