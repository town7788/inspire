# 模型许可审计 — M3b T1（下载分发前置门禁）

- 日期：2026-11-29
- 依据：`docs/compose/spec/inspire-v1/m3b-local-models.md` §S2.1
- 范围：本地视觉模型（tagger / CLIP / OCR / font-classify）随 macOS App **打包**或**应用内下载**的权重许可；代码许可与权重许可**分开记录**
- 场景前提：App 本体 Apache-2.0 开源，用户可能商用 → 商用允许性是硬门槛
- 方法：查官方 LICENSE 文件、HuggingFace model card / API `cardData.license`、官方许可文档；**查不到明确许可证的按最严口径（❌）处理**
- 结论图例：✅ 可打包随包（也可下载，商用 OK）｜🟡 仅应用内下载且需展示许可｜❌ 禁用需替换
- 本审计非法律意见；残留风险项建议商用发布前法务复核

## 摘要（≤200 字）

WD14 tagger 三款（Apache-2.0）、LAION CLIP（MIT）、RapidOCR（Apache-2.0）、Storia 权重（MIT）过审入清单；Storia 代码无 LICENSE 禁复用。OpenAI CLIP 权重不明按最严口径禁用，以 LAION 替代。MobileCLIP、InsightFace、AdobeVFR 非商用剔除。训练数据权利未确认，列残留风险。

## 审计表

| # | 模型 | 来源 URL | 权重许可 | 代码许可 | 随 App 再分发（打包/下载） | 商用 | 结论 | 备注 |
|---|------|----------|----------|----------|---------------------------|------|------|------|
| 1a | SmilingWolf **wd-swinv2-tagger-v3** | https://huggingface.co/SmilingWolf/wd-swinv2-tagger-v3 | **Apache-2.0**（HF `cardData.license`，card frontmatter 同） | 训练代码 SmilingWolf/JAX-CV **无 LICENSE**（不使用即无碍）；推理生态 timm Apache-2.0 | ✅ 打包与下载均允许 | ✅ | ✅ | 须随包/下载附 Apache-2.0 文本；钉 revision `627aef95638667ddcaa3ac8ae625e88ea5b02f51`；训练数据风险见 §残留 R1 |
| 1b | SmilingWolf **wd-convnext-tagger-v3** | https://huggingface.co/SmilingWolf/wd-convnext-tagger-v3 | **Apache-2.0**（HF API 确认） | 同 1a | ✅ | ✅ | ✅ | ONNX 395 MB（三款最小）；revision `d39e46de298d27340111b64965e20b8185c407e6` |
| 1c | SmilingWolf **wd-eva02-large-tagger-v3** | https://huggingface.co/SmilingWolf/wd-eva02-large-tagger-v3 | **Apache-2.0**（HF API 确认） | 同 1a | ✅ | ✅ | ✅ | ONNX 1.26 GB，不宜默认随包；revision `b25b82a03f7282e41aa2f257a52c7583b710bd1c` |
| 2a | **OpenAI CLIP** ViT-B/32（及社区 ONNX 导出，如 Xenova/clip-vit-base-patch32） | https://github.com/openai/CLIP ｜ https://huggingface.co/openai/clip-vit-base-patch32 ｜ 导出例 https://huggingface.co/xenova/clip-vit-base-patch32 | **不明确**：仓库 LICENSE=MIT 但明文覆盖对象为 "the Software"；权重从外部 CDN 下载，model-card.md 与 HF 卡**均无权重许可声明**（HF `cardData` 无 license 字段）；GitHub issue #203、HF discussion #72 追问「权重是否 MIT」**官方未答复** | MIT（仓库 LICENSE） | 权重许可不明确 → 按最严口径 | 不明确 → 按最严口径 | ❌ | 按门禁规则（查不到明确许可证→❌）。生态普遍按 MIT 使用；若法务认可「仓库 MIT 覆盖随附权重」的通行解读，可降为 🟡（仅下载+展示许可）。**替代方案 = 2b LAION CLIP**。另：ONNX Model Zoo（onnx/models）已弃用（2025-07-01 停止 LFS 下载），无权威 CLIP 条目可引用 |
| 2b | **LAION CLIP** ViT-B/32 laion2B-s34B-b79K（open_clip） | https://huggingface.co/laion/CLIP-ViT-B-32-laion2B-s34B-b79K ｜ 代码 https://github.com/mlfoundations/open_clip | **MIT**（HF `cardData.license: mit`） | MIT（open_clip LICENSE） | ✅ | ✅ | ✅ | card 中 "Out-of-Scope Use" 为**建议非许可限制**——维护者在 issue #503 明确 "No restrictive licensing has been added to the model weights"（https://github.com/mlfoundations/open_clip/issues/503）。**需自行导出 ONNX 后钉版**再入清单。训练数据 LAION-5B 残留风险见 R3。open_clip 家族注意：MetaCLIP、nllb-clip-siglip = **CC-BY-NC ❌**；SigLIP = Apache-2.0（可作备选）；EVA-CLIP = MIT；CLIPA = Apache-2.0 |
| 2c | **Apple MobileCLIP**（S0/S1/S2、MobileCLIP2-*） | https://github.com/apple/ml-mobileclip ｜ https://huggingface.co/apple/MobileCLIP-S1 | **Apple ML Research Model License**（LICENSE_MODELS / HF `license: apple-amlr`）：仅限 "Research Purposes"，**明确排除任何商业产品/服务**，许可可撤销；再分发须附协议全文与指定署名 | MIT | 仅研究场景可再分发；产品分发 ❌ | ❌ | ❌ | 训练数据另标 CC-BY-NC-ND。HF discussion 中已有开发者就商店分发询可，未获商用授权 |
| 3 | **RapidOCR / PP-OCRv6** det+rec ONNX（RapidAI） | 官方许可文档 https://rapidai.github.io/RapidOCRDocs/main/en/model_licenses/ ｜ 代码 https://github.com/RapidAI/RapidOCR ｜ 官方 HF https://huggingface.co/PaddlePaddle/PP-OCRv6_small_det_onnx 、 https://huggingface.co/PaddlePaddle/PP-OCRv6_small_rec_onnx | **Apache-2.0**（官方 Model License 文档：`default_models.yaml` 注册的**全部**模型无例外；PaddlePaddle HF 卡 `license: apache-2.0`；上游 PaddleOCR 同为 Apache-2.0） | Apache-2.0（RapidOCR 与 PaddleOCR 均是） | ✅ | ✅ | ✅ | 再分发义务：附 Apache-2.0 文本、保留 Baidu/PaddleOCR/RapidAI 署名、转换件加修改声明（官方给了模板）；**不得暗示背书**。⚠️ 识别字典与字体**不在** RapidOCR 的 Apache-2.0 声明范围——字典建议取自 PaddleOCR 仓库（Apache-2.0 覆盖）或单独确认，见 R4 |
| 4 | **Storia font-classify ONNX** | https://huggingface.co/storia/font-classify-onnx ｜ 源码 https://github.com/Storia-AI/font-classify | **MIT**（HF `cardData.license: mit`、README frontmatter `license: mit`；仓库内无独立 LICENSE 文件） | **无 LICENSE**（GitHub API `license: null`）→ 代码保留所有权利 | 权重 ✅（打包/下载）；**代码 ❌ 不得复用** | ✅（仅指权重） | ✅（权重）；代码 ❌ | 预处理/推理封装必须**自研**，禁止搬运其 `infer*.py`；随包附 MIT 文本与 "Storia AI" 署名。训练数据 = 合成 Google Fonts（OFL 字体渲染）+ COCO 背景图，风险低。字体维属 M3b S3 后续批次，入清单前随字体维一并实装 |
| 5a | **InsightFace ArcFace**（buffalo_l / w600k_r50 等，对照组） | https://github.com/deepinsight/insightface ｜ https://www.insightface.ai/solutions/face-recognition-licensing | **仅非商用研究**（README License 节："training data … (and the models trained with these data) are available for non-commercial research purposes only"；model_zoo README："ALL models are available for non-commercial research purposes only"；商用须另购许可） | MIT（代码可商用） | ❌（产品内分发需商业许可） | ❌ | ❌ | **预期剔除，已确认**。2025-11 起开源识别模型商用须邮件联系 licensing |
| 5b | **AdobeVFR 衍生**（DeepFont / Dexterp37/fontina，对照组） | https://github.com/Dexterp37/fontina ｜ AdobeVFR 数据集条款（见 fontina README 引文） | **仅非商用研究**（AdobeVFR 数据集 "non-commercial research purposes only"；fontina README 明示其预训练权重 "can only be used for non-commercial purposes"） | fontina 代码 MIT | ❌ | ❌ | ❌ | **预期剔除，已确认**。另注：fontina 权重实测 VFR_real_test top-1 ≈ 0.05，即使许可放开也不建议用；DeepFont/Adobe 官方无公开商用权重许可 |

## 分项证据要点

### 1. SmilingWolf WD14 系（tagger）
- 三款 HF 仓库 API `cardData.license` 均为 `apache-2.0`（分别核验，非仅 README 文本）；仓库内无独立 LICENSE 文件，HF 元数据即其许可声明（与 openmodelweights 记录一致："Repository license files: None observed"，declared license = apache-2.0）。
- 训练数据：Danbooru 图像（image id ≤ 7,220,105，modulo 切分）。**Danbooru 图像版权归画师/上传方，站点未向下游授权图像**；发布者未就「Apache-2.0 是否覆盖训练数据来源风险」作出说明——HF discussion #7（2026-08-11 提问）**无发布者答复**：https://huggingface.co/SmilingWolf/wd-swinv2-tagger-v3/discussions/7
- 判定：权重许可明示 Apache-2.0 → 分发与商用均允许（✅）；训练数据权利缺口记为残留风险 R1，不改变权重许可结论（业界通行做法：权重许可以发布者声明为准）。
- 训练代码 JAX-CV 无 LICENSE → 不得复用其代码；本项目只消费 ONNX 权重与 `selected_tags.csv`，不涉及。

### 2. CLIP 系
- **OpenAI CLIP**：代码 MIT 明确；**权重无明确许可文本**——仓库 LICENSE 覆盖 "the Software"，但权重经外部 CDN 分发、model-card.md 无许可节、HF 卡无 license 字段；两处官方追问（GH #203、HF discussion #72）长期未答复。按门禁最严口径 **❌**。生态（Xenova 导出标 `license: mit`、各镜像）普遍按 MIT 处理，记录在案供法务升级判定。
- **LAION CLIP**：HF `cardData.license: mit` 明示；维护者确认无附加限制；训练数据为 URL 索引（CC-BY-4.0 发布的是链接与元数据，图像本身不在分发范围）。✅。注意：无官方 ONNX 产物，需自导出（T3/T5）后将 sha256/size 钉入清单。
- **MobileCLIP**：权重许可为 Apple 研究许可，**逐字排除商用**，且可撤销、再分发须附协议——对商用产品分发是硬性 ❌（代码 MIT 不改变权重结论）。

### 3. RapidOCR / PP-OCR
- RapidAI 官方《Model License and Attribution Statement》明确：registry 内全部模型（PP-OCRv3/v4/v5/v6、det/rec/cls、ONNX/MNN/Paddle/Torch 各格式）**Apache-2.0、无例外、不限非商用**；转换件同许可；给出再分发七条义务与转换声明模板。
- PaddlePaddle 官方 HF 仓（PP-OCRv6_small_det_onnx / rec_onnx）`license: apache-2.0` 交叉印证。
- 缺口：字典（`dict_url`）与字体被该文档明确**排除**在 Apache-2.0 声明之外 → 见 R4。

### 4. Storia font-classify
- 权重：HF `cardData.license: mit`（初始 commit 即写入 frontmatter）。✅（与 WD14 同标准：接受 HF 元数据为许可声明）。
- 代码：Storia-AI/font-classify 无 LICENSE 文件（GitHub API `license: null`）→ **保留所有权利，禁止复用**；这正是已知风险点，处理方式 = 自研预处理，只取 `model.onnx` + `fonts_mapping.yaml`。
- 基座 timm EfficientNet-B3、合成 Google Fonts（OFL）+ COCO（CC-BY-4.0 注释）训练 → 训练数据风险低。

### 5. 对照组（确认剔除）
- InsightFace：代码 MIT / 权重非商用研究限定，官方商用许可页明文「公开权重不可直接用于商业产品」。❌。
- AdobeVFR/fontina：数据集条款非商用 + 权重继承非商用（作者自述）。❌。

## 一页结论：推荐 models.json 条目

**schema**（沿用 M3 骨架 `ModelBundleManager.swift`：`{id, repo, revision, files[{path,sha256,size}], license, task}`；`license` 非空即过校验，本审计要求填 SPDX ID）。

### 第一批（M3b 实装用，均已过审 ✅）

```json
{
  "models": [
    {
      "id": "wd-swinv2-tagger-v3",
      "repo": "SmilingWolf/wd-swinv2-tagger-v3",
      "revision": "627aef95638667ddcaa3ac8ae625e88ea5b02f51",
      "license": "Apache-2.0",
      "task": "tagging",
      "files": [
        { "path": "model.onnx",
          "sha256": "e6774bff34d43bd49f75a47db4ef217dce701c9847b546523eb85ff6dbba1db1",
          "size": 467460978 },
        { "path": "selected_tags.csv",
          "sha256": "<T2 首次下载时计算钉版>",
          "size": 308468 }
      ]
    }
  ]
}
```

- **主推 tagger = wd-swinv2-tagger-v3**（下载量最大、社区验证最充分，ONNX 467 MB）。备选（同为 ✅，按需替换）：
  - `wd-convnext-tagger-v3`：revision `d39e46de298d27340111b64965e20b8185c407e6`，model.onnx sha256 `1b8a7abf13d9b8368267df47501d523789c4aeae66b2296ad98483239dfa32eb`，size 394990732（最小）
  - `wd-eva02-large-tagger-v3`：revision `b25b82a03f7282e41aa2f257a52c7583b710bd1c`，model.onnx sha256 `9e768793060c7939b277ccb382783e8670e8a042d29d77aa736be0c8cc898bfc`，size 1260435999（精度优先，1.26 GB 不宜默认）
- 三款 `selected_tags.csv` 内容相同（git blob oid `a2a653a5…`，308468 B），sha256 由 T2 下载时计算回填。

### 第二批（已过审，待前置工序后入清单）

| id | repo | revision | license | task | files / 钉版状态 |
|----|------|----------|---------|------|------------------|
| `laion-clip-vit-b32` | `laion/CLIP-ViT-B-32-laion2B-s34B-b79K` | `1a25a446712ba5ee05982a381eed697ef9b435cf` | `MIT` | `embedding` | 上游仅 PyTorch 权重；**自导出 ONNX 后**将导出件 sha256/size 钉入（导出产物本身不改变上游 MIT 结论） |
| `pp-ocrv6-det-small` | `RapidAI/RapidOCR`（ModelScope 镜像同源） | tag `v3.9.2` | `Apache-2.0` | `ocr-det` | `onnx/PP-OCRv6/det/PP-OCRv6_det_small.onnx` sha256 `090f04abcd9d9a7498bc4ebf677e4cb9bdce1fe4197ddb7e529f1ef44e1ff94f` size 9929594（官方文档已载明） |
| `pp-ocrv6-rec-small` | `RapidAI/RapidOCR` | tag `v3.9.2` | `Apache-2.0` | `ocr-rec` | `onnx/PP-OCRv6/rec/PP-OCRv6_rec_small.onnx` sha256 `6f327246b50388f3c176ae304bd95767ea6dc0c9ae92153ef8cbe210b3c14884` size 21234383；字典 `ppocrv6_dict.txt` sha256 `b5f2bfe2bdd9448429e3e82b51c789775d9b42f2403d082b00662eb77e401c5d` size 74947——**字典改从 PaddlePaddle/PaddleOCR 仓库取（Apache-2.0 覆盖），或对 RapidOCR 字典单独确认后入列**（R4） |
| `storia-font-classify` | `storia/font-classify-onnx` | `86a4e773157cfc4db41844742851385bd5e5d1ca` | `MIT` | `font-classification` | `model.onnx` sha256 `44aa3d46804aa55b7841a0eb6dcc9bb72badd6d01645e5c7448a70525655b7b6` size 64057660；`fonts_mapping.yaml`/`model_config.yaml` sha256 T2 钉版。字体维属 S3 后续批次 |

> 替代官方源（若不用 RapidOCR 镜像）：`PaddlePaddle/PP-OCRv6_small_det_onnx`（revision `28fe5895c24fd108c19eb3e8479f4ab385fbfc62`）、`PaddlePaddle/PP-OCRv6_small_rec_onnx`（revision `b8f84f0b80c529de40b4fbb3544b84fa7233a513`），均 `Apache-2.0`，`inference.onnx` 的 sha256/size 由 T2 下载钉版。

### 排除清单（未过审，**不得进入** models.json）

| id / 模型 | 原因 | 结论 |
|-----------|------|------|
| OpenAI CLIP ViT-B/32（含各类社区 ONNX 导出） | 权重无明确许可，官方未答复 | ❌（法务确认后可复审） |
| Apple MobileCLIP / MobileCLIP2 | Apple 研究许可，非商用、可撤销 | ❌ |
| InsightFace ArcFace（buffalo_l 等） | 权重仅非商用研究 | ❌（预期剔除，确认） |
| AdobeVFR / fontina / DeepFont 衍生 | 数据集与权重非商用 | ❌（预期剔除，确认） |
| open_clip 家族 MetaCLIP、nllb-clip-siglip | CC-BY-NC | ❌ |

### 随附合规义务（打包与下载两条路径都要做）

1. **Apache-2.0 模型**（WD14、RapidOCR/PP-OCR）：分发时附 Apache-2.0 全文；保留上游署名（SmilingWolf / Baidu·PaddleOCR·PaddlePaddle·RapidAI）；转换/修改件带修改声明（RapidOCR 官方模板见其 Model License 文档 §7）；不暗示背书。
2. **MIT 模型**（LAION CLIP、Storia 权重）：分发时附 MIT 版权与许可全文（OpenAI/CLIP 或 LAION/Storia 版权行）。
3. **UI**：S2.5 本地模型区展示每项 `license`；应用「开源许可」页列出模型权重许可与署名。
4. **红线**：排除清单中的模型不得出现在清单、安装包或下载逻辑中；Storia 的**代码**不得进入仓库（自研预处理）。

## 残留风险与后续动作

| # | 风险 | 状态 | 动作 |
|---|------|------|------|
| R1 | WD14 训练数据（Danbooru 图像）权利未获发布者确认；HF discussion #7 无答复 | 记录在案，不阻塞（权重许可明示 Apache-2.0） | 商用发布前法务复核；跟踪 discussion #7 |
| R2 | OpenAI CLIP 权重许可不明 | ❌ 挂起 | 跟踪 GH openai/CLIP#203、HF discussion #72；获官方 MIT 确认后复审可降 🟡/✅ |
| R3 | LAION-5B 网络抓取图像的训练数据残留风险（与一切 web-scale 预训练同级；原 LAION-5B 曾撤回、ReLAION 重发，模型本身持续以 MIT 托管） | 记录在案，不阻塞 | 与 R1 一并法务复核 |
| R4 | RapidOCR 明确将**字典/字体**排除在其 Apache-2.0 声明外 | 待处理 | OCR 入清单前：字典改用 PaddlePaddle/PaddleOCR 仓库副本（Apache-2.0），或向 RapidAI 确认字典条款 |
| R5 | Storia 代码无 LICENSE | 已处置（只用权重、代码自研） | 代码评审红线：禁止复制 Storia-AI/font-classify 源码 |
| R6 | 未过审模型误入清单 | 门禁约束 | models.json 实条目 = 本审计 ✅ 集合；T2/T5 复核 license 字段 |

## 信息来源

- Spec：`docs/compose/spec/inspire-v1/m3b-local-models.md` §S2.1
- HF API（cardData.license / tree lfs sha256，2026-11-29 核验）：
  - https://huggingface.co/api/models/SmilingWolf/wd-swinv2-tagger-v3
  - https://huggingface.co/api/models/SmilingWolf/wd-convnext-tagger-v3
  - https://huggingface.co/api/models/SmilingWolf/wd-eva02-large-tagger-v3
  - https://huggingface.co/api/models/laion/CLIP-ViT-B-32-laion2B-s34B-b79K
  - https://huggingface.co/api/models/openai/clip-vit-base-patch32（无 license 字段）
  - https://huggingface.co/api/models/xenova/clip-vit-base-patch32（license: mit，导出声明）
  - https://huggingface.co/api/models/storia/font-classify-onnx
  - https://huggingface.co/api/models/PaddlePaddle/PP-OCRv6_small_det_onnx 、 …/PP-OCRv6_small_rec_onnx
  - https://huggingface.co/api/models/apple/MobileCLIP-S1（license: apple-amlr）
- 官方 LICENSE / 文档：
  - https://github.com/openai/CLIP/blob/main/LICENSE （MIT，代码）；model-card.md 无许可节；issue #203 未答复
  - https://github.com/mlfoundations/open_clip/blob/main/LICENSE ；docs/PRETRAINED.md（分家族许可）；issue #503（权重无附加限制）
  - https://github.com/apple/ml-mobileclip/blob/main/LICENSE_MODELS （研究限定）
  - https://rapidai.github.io/RapidOCRDocs/main/en/model_licenses/ （模型 Apache-2.0 官方声明）
  - https://github.com/RapidAI/RapidOCR/blob/main/MODEL_LICENSES.md ；https://github.com/PaddlePaddle/PaddleOCR/blob/main/LICENSE
  - https://github.com/deepinsight/insightface/ （License 节 + model_zoo/README.md）；https://www.insightface.ai/solutions/face-recognition-licensing
  - https://github.com/Dexterp37/fontina （AdobeVFR 非商用条款引文）；https://github.com/Storia-AI/font-classify（无 LICENSE，GitHub API `license: null`）
  - https://github.com/onnx/models （Apache-2.0，已弃用声明）
- 讨论/问答：
  - https://huggingface.co/SmilingWolf/wd-swinv2-tagger-v3/discussions/7 （训练数据权利，无发布者答复）
  - https://huggingface.co/openai/clip-vit-base-patch32/discussions/72 （权重许可，无答复）
  - https://github.com/openai/CLIP/issues/203 （权重是否 MIT，无官方答复）
  - https://huggingface.co/apple/MobileCLIP-S0/discussions/4 （Apple 确认正确许可 = Apple-AMLR）

## T5 真实下载 + 推理冒烟记录（2026-11-30，feature/inspire-v1-m3b）

入口：`bash scripts/smoke-local-model.sh`（= `INSPIRE_SMOKE=1 INSPIRE_ONNX=1 swift run TestMain`）；
测试 `Tests/InspireCoreTests/LocalModelSmokeTests.swift`（默认 SKIP，`INSPIRE_SMOKE=1` 才真跑；
`INSPIRE_SMOKE_TAGGER=1` 加试大件；`INSPIRE_SMOKE_INSTALL=1` 装进真实安装目录并复用）。
网络/超时/运行时降级 → 打印 BLOCKED 并照常绿（spec S2.6，禁止假绿）；哈希不符、前向报错 → 真失败。

| 项 | 结果 |
|---|---|
| resolve 主源 | 默认 `https://hf-mirror.com`（本机直连 huggingface.co 不通，curl HTTP 000）；`INSPIRE_HF_BASE` 可覆盖；主源失败后重试自动切到另一源 |
| `pp-ocrv6-det-small`（9.9 MB） | ✅ 下载 4.7–5.3 s（≈2 MB/s）→ SHA-256 verify ok → `OnnxSession`（EP=CoreML）→ 前向 `[1,3,320,320]` → 102400 值 / 0.69–0.84 s |
| `wd-convnext-tagger-v3`（395.3 MB，加试） | ✅ 下载 195.8 s（2.0 MB/s）→ verify ok → labels **10861**（= config.json `num_classes`，CSV 行数一致）→ EP=CoreML → **NHWC** 前向 `[1,448,448,3]` → **10861** 值 / 4.0 s（输出维 = 标签数，链路闭合） |
| EP 使用 | 两次均成功注册 CoreML；ORT 打出「部分节点回落 CPU」Warning（shape 类算子，属正常） |
| analyze 全链路（T5 合同，2026-11-30 复跑） | ✅ `INSPIRE_SMOKE_TAGGER=1 INSPIRE_SMOKE_INSTALL=1` 复用已装 tagger → verify ok 后 `installedBackend.analyze(合成 PNG 448×448)` → **status=done、objects=10**（阈值 0.35）、**labels 10861 非空**；loadRGBA→预处理→NHWC→后处理全链路走通（EP=CoreML），同轮 `193 passed, 0 failed` |

**冒烟发现（均已修）**：

1. **原 OCR 条目是死链**：`RapidAI/RapidOCR` 在 HF 上不存在（API 返回 `Repository not found`），resolve 404。
   已改用本审计列出的官方替代源 `PaddlePaddle/PP-OCRv6_{det,rec}_onnx`（钉 revision，
   `inference.onnx` 的 sha256/size 实测回填）：det `d73e0058…` 9 880 512 B；rec `5435fd74…` 21 159 378 B。
2. **JAX 系输入是 NHWC**：SmilingWolf 三款 tagger 由 JAX 导出，ORT 要求 `[1,448,448,3]`；
   喂 NCHW 报 `Got invalid dimensions for input: index 1 Got: 3 Expected: 448`。
   新增 `OnnxInputLayout`（nchw/nhwc + 转置纯函数），`installedBackend` 对该系走 nhwc（有测试钉住）。
3. **一次限流阻塞（如实记录，不算失败）**：tagger 下载遇 hf-mirror `-1004 connection refused`
   （连下两个大件后疑似限流），按 S2.6 打印 BLOCKED；改 curl 重试成功，哈希与清单一致。
