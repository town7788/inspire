#!/bin/bash
# 从 assets/AppIcon-1024.png 生成 assets/AppIcon.icns（改图标后重跑一次）。
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="assets/AppIcon-1024.png"
OUT="assets/AppIcon.icns"
[ -f "$SRC" ] || { echo "error: $SRC 不存在" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/AppIcon.iconset"
for s in 16 32 128 256 512; do
    d=$((s * 2))
    sips -z "$s" "$s" "$SRC" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z "$d" "$d" "$SRC" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/AppIcon.iconset" -o "$OUT"
echo "✔ 生成 $OUT"
