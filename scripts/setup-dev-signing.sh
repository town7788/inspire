#!/bin/bash
# 一次性开发签名准备：创建本地自签代码签名证书并标记为受信任。
# 目的：未签名 App 每次重建都会让 macOS 认为「换了一个 App」，重新询问文件夹访问权；
# 用固定证书签名后 designated requirement 稳定，TCC 授权可跨重建保留。
# 运行时会弹系统对话框，需要点「允许 / 始终允许」。
#
# 证书必须带 keyUsage=digitalSignature 与 codeSigning EKU，否则 codesign 报
# 「Invalid Key Usage for policy」而拒绝使用。
set -euo pipefail

CERT_NAME="Inspire Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

# find-identity -v 会把无效身份也列出来（标注 Invalid Key Usage for policy），
# 只按名字 grep 会误判为可用，必须排除带 Invalid 的条目。
IDENTITY_LINE="$(security find-identity -v -p codesigning 2>/dev/null | grep "$CERT_NAME" || true)"
if [ -n "$IDENTITY_LINE" ] && ! printf '%s' "$IDENTITY_LINE" | grep -q "Invalid"; then
    echo "✔ 已存在可用的 '$CERT_NAME' 证书，无需重复创建"
    exit 0
fi

# 之前可能生成过缺 keyUsage 的无效证书：先清掉同名身份与证书再重建。
security delete-identity -c "$CERT_NAME" "$KEYCHAIN" >/dev/null 2>&1 || true
security delete-certificate -c "$CERT_NAME" "$KEYCHAIN" >/dev/null 2>&1 || true

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "▸ 生成自签代码签名证书…"
openssl req -x509 -newkey rsa:2048 \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
    -days 3650 -nodes -subj "/CN=$CERT_NAME" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -addext "basicConstraints=critical,CA:false" 2>/dev/null

openssl pkcs12 -export -out "$TMP/cert.p12" \
    -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -passout pass:inspire 2>/dev/null

echo "▸ 导入登录钥匙串…"
security import "$TMP/cert.p12" -k "$KEYCHAIN" -P inspire -T /usr/bin/codesign >/dev/null

echo "▸ 标记为受信任（会弹系统对话框，请点「允许」）…"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem"

echo
echo "✔ 完成。可用身份："
security find-identity -v -p codesigning | grep "$CERT_NAME" || {
    echo "✘ 仍无效：请在「钥匙串访问」里找到 '$CERT_NAME'，双击 → 信任 → 代码签名选「始终信任」" >&2
    exit 1
}
echo
echo "以后直接跑 bash scripts/make-app.sh，会自动签名。"
echo "首次启动仍会问一次文件夹权限；点「允许」后，后续重新打包不再重复询问。"
