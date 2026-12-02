#!/bin/bash
# T5 真实下载冒烟入口：下载 pp-ocrv6-det-small → SHA-256 verify → ONNX 前向。
# 网络/超时类失败打印 BLOCKED 并照常绿（spec S2.6），确定性缺陷才非零退出。
#
#   bash scripts/smoke-local-model.sh              # det 冒烟（需网络）
#   INSPIRE_SMOKE_TAGGER=1 bash scripts/smoke-local-model.sh   # 另加试 395MB tagger
#
# 默认以 INSPIRE_ONNX=1 构建（真实运行时）；设 INSPIRE_ONNX=0 则降级模式，
# 前向段会打印 BLOCKED（运行时未接入）。
set -euo pipefail
cd "$(dirname "$0")/.."

export INSPIRE_SMOKE=1
if [[ "${INSPIRE_ONNX:-1}" == "0" ]]; then
  unset INSPIRE_ONNX || true
else
  export INSPIRE_ONNX=1
fi

echo "== smoke-local-model: INSPIRE_ONNX=${INSPIRE_ONNX:-<unset>} INSPIRE_SMOKE_TAGGER=${INSPIRE_SMOKE_TAGGER:-0} =="
swift run TestMain
