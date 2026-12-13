# Freeze record — held-out v1

- Frozen at: 2026-12-13 21:54 (UTC+8), BEFORE any extractor was run on this set.
- MANIFEST.sha256 (1298 files: generator, gold, text-layer PDFs, image manifest) sha256 = 480776cdbe5a6bab631b3813a0959f2ab4c21f8aeaf4416227e6ccc16733b844
- Generator seed: OIOI-HELDOUT-2026-12-13-v1. Pinned: pymupdf 1.26.6, reportlab 4.4.4, numpy 2.3.5, pillow 12.0.0, fonttools 4.60.1 (Linux aarch64, Python 3.12).
- Fonts: NotoSansSC-VF.ttf a3041811…f0da, ZCOOLXiaoWei-Regular.ttf a42b6201…7ff1 (gen/fonts/SHA256SUMS).
- One design change before the freeze (no extractor had been run): detection limits for censored values raised (PCT <0.05, CEA <1.0, D-D <0.22, CA19-9 <2.0) because the first draft had only 1 censored value.
- Extractor under test: see work/eval/heldout-report.md (commit recorded at run time).
