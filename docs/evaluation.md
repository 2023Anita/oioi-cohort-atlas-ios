# Extraction evaluation (b3)

The **Evaluation** section (评测) measures how well extraction (OCR + rules, optionally MedGemma 2 E4B) reads a
project's documents. It is meant for the method paper: per-field accuracy and per-document latency, exportable as CSV.

## What is compared

Every extraction run stores an `ExtractionRun` row (`extractionRun` table, migration `v4_evaluation`):
document, engine (`rule-1.1` or `rule-1.1+medgemma2-e4b-it/litertlm-0.20.1`), pages, text source (pdfText / ocr /
mixed), characters, timings (read = PDF text layer + Vision OCR, rules, model, total) and the engine output **frozen
before review** (`items`, one `EvalItem` per fact). The latest run of each document is evaluated.

Comparison unit: (document, field key, value). Field keys:

| key | meaning |
|---|---|
| `lab:<itemId>` | lab result of a dictionary item (value = result + unit), `lab:?<raw name>` when unmapped |
| `obs:<itemId>` | observation (vitals, measurements, scores, drainage) |
| `event:<kind>` | diagnosis / procedure / medication / allergy / pathology / followUp (value = term) |
| `field:<key>` | research field filled by the model |

Values are normalised before comparison (numbers by value: `12.30` = `12.3`; units by spelling; text by width/case).
Several values under one key (two diagnoses) are matched as multisets: equal values first, then pairs.

| outcome | confirmed reference | gold reference |
|---|---|---|
| exact | accepted unchanged | same value |
| corrected | edited by the reviewer | value differs |
| missed | added by hand in review (“补录漏提取”) | in gold, not extracted |
| added | rejected | extracted, not in gold |

Precision = exact / (exact + corrected + added); recall = exact / (exact + corrected + missed); F1; accuracy =
exact / all. With the confirmed reference a document counts only when none of its facts is still pending.
A re-mapped lab item (reviewer chose another item) shows as missed + added.

## Gold standard JSON

Import one or several `.json` files (Evaluation → Import gold-standard JSON). Documents are matched to the app's
documents by `sha256` when present, else by file name (case-insensitive, path dropped). Accepted forms:

```json
{ "schema": "cohort-atlas-gold/1", "name": "synthetic-30",
  "documents": [
    { "file": "SYN-001-D01_lab_report.pdf", "sha256": "…",
      "labs": [ { "item": "CEA" , "specimen": "serum", "value": "12.3", "unit": "ng/mL" },
                { "item": 900001, "value": 12.3, "unit": "ng/mL" } ],
      "observations": [ { "item": "体温", "value": "38.2", "unit": "℃" } ],
      "diagnoses": ["右侧胸腔积液"], "procedures": ["胸腔穿刺术"], "medications": ["吉非替尼"],
      "allergies": ["青霉素"], "pathology": ["找到腺癌细胞"],
      "events": [ { "kind": "diagnosis", "name": "肺腺癌" } ],
      "fields": { "final_label": "malignant" } } ] }
```

Also accepted: a bare array of documents; aliases `file_name` / `fileName` / `pdf`, `lab_results`, `name` / `test`
for `item`, `result` for `value`; and the synthetic test set's per-document files (`gold/documents/<id>.json`:
`file`, `sha256`, `mentions[]` with `kind` lab / observation / event, `app_item_id` / `item_label` / `item_key`,
`value_raw` / `value_num`, `unit`, `event_kind` (cytology → pathology), `name` / `drug` / `substance` / `conclusion`;
several mentions of one `target_id` count once). Lab items are mapped with the app's lab dictionary (numeric ids,
names, abbreviations, synonyms; `specimen` as a hint). Multi-file imports are merged and stored on the project in
the canonical form above.

## CSV export

`<project>_evaluation_<confirmed|gold>.zip`: `field_accuracy.csv` (one row per field key + `*` overall: exact,
corrected, missed, added, total, precision, recall, f1, accuracy), `comparisons.csv` (every comparison with both
values and the engine), `document_latency.csv` (read / rules / model / total seconds, pages, text source, model
status). UTF-8 with BOM (opens in Excel).
