# OiOi Cohort Atlas · 独立留出合成测试集 held-out v1（HO-001–HO-030）

> **全部为合成数据（SYNTHETIC）**，不含任何真实病历或常熟数据；页脚均印“合成测试数据（SYNTHETIC · held-out · 非真实病历）”。
> 用途：对 App 离线抽取（规则引擎 / Apple Vision OCR / MedGemma 2）做**盲评**。冻结于 2026-12-13 21:54 (UTC+8)，见 FREEZE.md。

## 与调参集（work/synth-reports，SYN-xxx）的独立性
- 生成代码全新编写（gen/），未复用 work/synth-tools 的任何代码；随机种子 `OIOI-HELDOUT-2026-12-13-v1`。
- 渲染：reportlab（调参集为 PyMuPDF）；字体 Noto Sans SC 可变字体 TTF + 站酷小薇体（调参集为 Noto Sans/Serif SC OTF 去重子集）。
- 化验单 6 种新版式 L1–L6（见 gen/labs.py 文件头）：有框网格 / 左右双栏无框 / 单位写在项目名里 / 横向三栏 / 血气分析仪小票（只印 pH、pCO2、pO2、sO2、cHCO3-、BE(B)、cLac 代码）/ 三线表（偏高/偏低）。参考范围 7 种写法（3.50-9.50、3.5~9.5、<5.0、(3.5-9.5)、3.5--9.5、≤5.0、[7.350 - 7.450]、3.50～9.50、男:57～111）。异常标记 ↑↓ / H L / 偏高偏低，有的独立成列，有的贴在数值后（12.35↑、12.35 H）。
- LIS 代码含易混字符：LYMPH%、MONO%、NEUT%、SaO2/sO2、PaO2/pO2、HCO3-、Cl、CYFRA21-1、CA19-9、D-D、NT-proBNP；胸水报告里同样印“淋巴细胞百分比 LYMPH%”（考察胸水/血孪生项）。
- 病历类：入院记录、病程记录、麻醉记录单（含术中用药商品名/通用名）、ICU 转入记录、出院小结；含缩写（ivgtt/po/ih、qd/bid/q8h/q12h、NS/GS、Tmax、胸穿、N%、Hb）、商品名（舒普深、特治星、易瑞沙、泰瑞沙、得普利麻、爱可松、布瑞亭、诺欣妥…）、过敏史（含否定句“否认药物过敏史”）。
- 三种模态（同一内容）：文字层 PDF（pdf/）、扫描图（img/scan：灰度 150–200 dpi、倾斜 0.4–2.5°、光照不均、噪声、灰尘、模糊、JPEG q35–65）、手机拍照（img/photo：彩色、透视 2–7%、阴影带、暗角、暖色偏、虚焦、长边 1500–2000 px、JPEG q60–82）。

## 规模
30 例（胸腔积液：肺腺癌 8、结核 7、脓胸 5、心衰 4、间皮瘤 2、乳腺癌转移 2、鳞癌 1、小细胞癌 1；8 例转 ICU）；5 家虚构医院；
256 份文档 / 265 页：化验单 146（L1 40、L2 31、L4 29、L3 24、L6 14、L5 8），入院记录 30、病程 25、麻醉记录 17、ICU 转入 8、出院小结 30。
图像 530 张（扫描 265 + 拍照 265）。金标准：化验表格行 985 条（数值 937、定性 42、删失 6；另 8 条“--/未做”不计分），
叙述中引用的化验值 271，生命体征/引流 366，事件 850（诊断 253、用药 392、操作 161、过敏 26、病理/细胞学 18）。

## 目录
- gen/：生成器（hogen.py 文字层 PDF + 金标准；degrade.py 扫描/拍照图；export_app_gold.py；text_frags.py）。requirements.txt 固定版本；字体见 gen/fonts/SOURCES.md（不入库，CI 按 SHA-256 下载）。
- gold/documents/HO-xxx-Dnn.json：每文档金标准（schema oioi-heldout-gold/1：labs[ concept, app_item_id, printed_name, printed_code, value_raw, value_num, comparator, value_kind, unit, flag, flag_printed, ref_low, ref_high, ref_printed, specimen, sample_at, page, context ], observations[], events[ kind, name(规范名), printed(原文), dose/route/freq ]）。
- gold/app_gold/{text,scan,photo}/：转换成 App 的 cohort-atlas-gold/1 格式（仅用于与调参集报告同口径对比）。
- gold/patients.csv、gold/documents.csv；img_manifest.json（每张图 SHA-256 与退化参数）；MANIFEST.sha256（冻结清单）。

## 规则
冻结后不得据此集调整规则/词典；任何规则修改后的再评测须另建新留出集（v2）。
