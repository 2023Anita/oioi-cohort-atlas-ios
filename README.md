# OiOi Cohort Atlas · 队列图谱 · 隊列圖譜 · コホートアトラス

On-device research data curation for clinical cohorts (iOS / iPadOS 18+, iPhone + iPad, Mac via “Designed for iPad”).
PDF / photo / scan → offline text (PDFKit + Apple Vision) → rule extraction (and, optionally, Google MedGemma 2 E4B
via LiteRT-LM) → review beside the original page → derived variables → QC → frozen version → export with codebook.
Research tool only — not for diagnosis or treatment.

Bundle `com.oioiacademy.cohortatlas` · Swift 6 · SwiftUI · SQLite (GRDB 7) · Privacy: Data Not Collected.

Code: MIT (LICENSE). App icon, OiOi brand marks and the OiOi capybara: all rights reserved (ART_LICENSE.md).
All data in this repository (demo cohort, demo PDFs, test fixtures, the supplement template) is synthetic — no real
patients, no real institution's records.

## Layout

```
app/
  project.yml                 XcodeGen (xcodegen generate → CohortAtlas.xcodeproj, not committed)
  Config/                     Info.plist, entitlements (data protection Complete, increased memory), PrivacyInfo, App.xcconfig
  Packages/CohortCore/        local Swift package — builds and tests on Linux
    Sources/CohortCore/       model, field dictionary, CSV/XLSX(zip+inflate), lab parser, units, derivation, missing, QC,
                              exporters (wide/long/REDCap/codebook/R/Python), versioning, de-identification, demo data
    Sources/CohortStore/      GRDB schema + migrations, repository with audit log, storage hardening
    Tests/                    68 tests (CohortCoreTests + CohortStoreTests) incl. a synthetic 补录模板 .xlsx
  CohortAtlas/                SwiftUI app (App, Design, Features/*, Services/*, Resources/*)
  CohortAtlasTests/           hosted tests (string bundles, demo PDF → PDFKit → rule engine, backup exclusion)
  tools/                      strings_table.py (zh-Hans/en/ja/de) → fill_zh_hant.py → build_strings.py (→ .xcstrings)
  fastlane/                   beta lane → TestFlight internal (same certificate flow as the other OiOi apps)
  .github/workflows/          ci.yml, ios-testflight.yml (tags ios-v*, macos-26-intel), testflight-status.yml
  docs/                       App Review notes, store metadata (5 languages), privacy / support pages
```

## Commands

```bash
# Core tests (Linux or macOS)
cd Packages/CohortCore && swift test          # Linux needs libsqlite3-dev for GRDB

# Strings: edit tools/strings_table.py, then
pip install opencc-python-reimplemented && python3 tools/fill_zh_hant.py
python3 tools/build_strings.py && python3 tools/build_strings.py --check

# App (macOS with Xcode 26)
brew install xcodegen && xcodegen generate && open CohortAtlas.xcodeproj
```

## Enabling MedGemma 2 (optional)

1. In `project.yml` uncomment the `LiteRTLM` package (github.com/google-ai-edge/LiteRT-LM, exactVersion 0.20.1) and its dependency.
2. Set `COHORT_MEDGEMMA = YES` in `Config/App.xcconfig`.
3. On a ≥12 GB device: Settings → On-device AI model → accept the terms on Hugging Face, paste a read token → Download
   (≈4.69 GB), or import the `.litertlm` from Files. See `CohortAtlas/Services/MedGemmaEngine.swift` TODOs.

See `STATUS.md` for what is done, stubbed and needed before TestFlight.
