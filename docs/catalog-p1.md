# P1 — field dictionary editor, template library, variable catalog pages, synonym table (b5)

## Field dictionary editor
- Variables (fields) are added, edited, deprecated or deleted in the app (变量目录 → ⋯ → 新建变量; field page → 编辑).
- **Field ID** (`fieldNumber`, shown as F1001) is assigned once — the next free number in the project — and never changes.
- Names in 5 languages: `label` (zh-Hans, required), `labelEn`, `labels["ja" | "de" | "zh-Hant"]`. Fallback: missing language → English → Chinese.
- Type, unit, coding table (code / label / English label), allowed range (min / max), requirement, collection, repeated
  instances, definition, condition, **extraction hint** (shown to reviewers and added to the model prompt), source lab /
  observation item.
- **Revisions:** every saved change to the definition (`definitionFingerprint`: names, type, unit, codes, range, texts,
  hint, source, instances) bumps `revision`; table `fieldRevision` keeps each revision's full JSON, actor, time and note.
  The field page lists the history with what changed.
- **Deprecate, don't delete:** a field with values, a derivation rule or a frozen release cannot be deleted or renamed
  (`RepositoryError.fieldHasData`). Deprecation keeps Field ID, values and history; deprecated fields leave the missing
  dashboard, new export field lists and the model prompt, and can be restored. A field without data can be deleted.

## Template library
- `ProjectTemplate` JSON, schema `oioi-cohort-atlas/project-template` v1: fields (with Field IDs and labels), derivation
  rules, QC rules, synonyms — no patients, values or documents. `ProjectTemplate.decode` checks schema, duplicate keys /
  Field IDs and rules for unknown fields.
- Bundled (synthetic examples, `TemplateLibrary`): **胸腔积液（合成示例）** = Wang-score catalog + ward-stay / outcome
  variables (20 fields, 14 rules); **围术期 / 麻醉（通用）** = ASA, urgency, anaesthesia type, airway, durations,
  intra-op hypotension / blood loss / transfusion, pre-op creatinine / albumin / glucose / WBC / ALT and post-op CRP /
  creatinine maxima derived around the index operation, PONV, pain NRS, delirium, ICU, LOS, in-hospital death
  (27 fields, 10 rules, QC: GA ⇒ airway).
- New project from any library template; apply a template to the current project (new keys added with the template's
  Field ID when free; same key keeps its Field ID and takes the template definition as a new revision; existing rules
  kept; QC rules and synonyms added); save the current project as a template; import / export JSON.

## Variable catalog pages / Codebook
- `VariableCatalog.build` → per field: coverage (patients with a value, values, missing codes, per-instance patients,
  code counts, pending, min / median / max), instance rule, time rule (rule text or summary + rule key / version).
- Field page shows names in 5 languages, hint, revision, instance rule, coverage per instance, observed range, history.
- 变量目录 → ⋯ → 导出 Codebook: `codebook.md` (one section per field, coding table with counts) + `codebook.csv`
  (one row per field, 34 columns), zipped for the share sheet.

## Synonym table
- `SynonymTable` with kinds `labItem` (printed name → item id), `unit` (→ canonical unit) and `drug` (→ generic name).
  Bundled default set (version 2026.12-p1: 26 item names incl. 谷丙转氨酶 / 谷草转氨酶 → new items ALT 900060 / AST
  900061, 16 units, 27 drug names); user rows and names learned in review in table `synonym` (device-wide); a stored
  row overrides the built-in with the same term, `enabled = false` switches one off.
- Used by: the rule extractor (item matching via `LabDictionary.applying`, units via `canonicalUnit`, Chinese unit words
  recognised as units), model output (medication names → generic, printed name kept in `detail.printedName`; units),
  evaluation (`ExtractionEvaluator.compare(…, dictionary:)` re-keys unmapped names the dictionary now knows, maps units
  and drug names on both sides).
- Migration v6 moves learned synonyms that b4 stored as `labItem` rows of built-in items into `synonym` (source learned).
- Item matching fix: a Latin abbreviation must end its word ("ALT" is not inside "Rivalta" / 李凡他试验).
