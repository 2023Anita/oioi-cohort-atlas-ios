# App Review notes — OiOi Cohort Atlas 1.0 (draft)

**What the app is.** A research data curation tool for clinical researchers: it turns de-identified medical
records and lab reports into a structured research dataset (variable catalog, review with source, quality
control, versioned exports with codebook). It does **not** diagnose, treat, give medical advice, or recommend
clinical decisions; the app says so on first launch, in Settings, on the review screen and in every export.

**No human-subjects research by the app.** The app does not recruit participants or collect data for the
developer (Guideline 5.1.3(iii)/(iv) do not apply). Researchers use it on data their own institution holds;
the app tells them that research use requires their institution's ethics approval.

**Health data stays on the device (5.1.3(ii)).** No account, no server, no analytics, no iCloud/CloudKit: the
database and documents live in Application Support with NSFileProtectionComplete and are excluded from backup.
Privacy label: Data Not Collected. The only network request is an optional, user-initiated download of an
open-weight model file (Google MedGemma 2 E4B, Health AI Developer Foundations terms) from Hugging Face.

**How to review without real data (2.1).** First launch → tick the acknowledgement → "Try the demo (synthetic)".
This loads 24 synthetic patients. Then: Documents → + → "Add 3 demo lab reports" (synthetic PDFs, marked
SYNTHETIC on the page) → long-press a report → Extract → Review (original page left, values right) → QC →
Versions → Freeze → Export → Build export → Share.

**Accuracy statements.** The app makes no accuracy claim; every extracted value shows a confidence and must be
accepted by a person before it is treated as reviewed.

**Account type (5.1.1(ix)).** To be decided by the developer before submission: submit from an organisation
account, or keep the strictly non-clinical positioning described above. Category: Productivity (not Medical).
