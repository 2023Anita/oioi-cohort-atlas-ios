# STATUS — OiOi Cohort Atlas v1 (P0 + P1 + P2 + P3) · 2026-12-15

**TestFlight 1.0.0 (11) = build 10 + Settings privacy/support links on GitHub Pages** (branch b14-links, fast-forwarded
into main d32b0af, tag ios-v1.0.0-b11). Internal TestFlight only; App Review submission is paused until the user finishes testing.
Links: https://2023anita.github.io/oioi-cohort-atlas-ios/privacy.html and /support.html. P1UITests on iPad now skips
only the 变量目录操作 menu block (intermittent menu idle timeout on CI; the same steps run on iPhone).

**TestFlight 1.0.0 (10) = b12 identity linkage + b13 P0 + 好奇星 icon** (main ccbf913, tag ios-v1.0.0-b10, main CI
49361467790 green on attempt 2). Internal TestFlight only.

**TestFlight 1.0.0 (9) = b9 + b10 + b11 + iPad portrait fixes** (branch b11-flow merged into main, tag
ios-v1.0.0-b9). Internal TestFlight only; no App Review, no external testing, no release. See "b9 / b10 / b11 on
main" and the b11, b10, b9 sections below.

**b8 = polish + extractor generalisation + guide video (branch polish-b8).** See "b8" below. Internal TestFlight only;
no App Review, no external testing, no release.

## b18 — 大模型看门狗 (2026-12-17, branch b18-model-hang from main 214143b — not merged, not tagged, no TestFlight)

Device bug on build 13 (iPhone, MedGemma 2 E4B LiteRT-LM GPU): the extraction page stayed on "大模型 第 N/M 块"
forever (once at part 4/4 of the first record, after a restart at part 1/9 of another, app in the foreground).
`ExtractionQueue.full()` awaited `engine.generate(call)` without any limit, and LiteRT-LM's `sendMessage` is a blocking
native call (`SendMessageAsync` + `WaitUntilDone`).

- **Watchdog** (`Services/ModelCallGuard.swift`, logic in `CohortCore/Extraction/ModelWatchdog.swift`): each call runs in
  its own task; the guard returns on the first of answer / time limit / 跳过大模型 / back from a suspension, never
  awaiting the stuck call. Limit = measured seconds per work unit × 4 within 90 s … 240 s (UserDefaults
  `ca.model.timeoutFloor` / `ca.model.timeoutCeiling`; no measured rate → 240 s); loading the engine has its own 300 s.
  Over the limit: `Conversation.cancel()` (LiteRT-LM 0.20.1 → `litert_lm_conversation_cancel_process`), part skipped,
  answers of the other parts merged, the next records go on; run status `partial: 1 timeout`.
- **Stuck engine**: `MedGemmaEngine` counts calls whose native sendMessage has not returned; after a cancel a new call
  waits 20 s for it, then throws `ModelBusyError` (part skipped at once, "大模型无响应") — never a second 4.7 GB engine
  beside a stuck one. Once the cancelled call is back the engine is dropped and reloaded on next use.
- **Prefix reuse** (`ca.model.prefixReuse`, b17 Conversation.clone) is **off by default**, and turned off for the rest of
  the session after any timeout or error; the switch stays in the diagnostics.
- **Background**: no model call starts while the app is in the background (phase 等待回到前台; rules and saving go on,
  `UIApplication.beginBackgroundTask` asks for time). A call that ran through ≥ 5 s in the background is cancelled when
  the app is active again and the part is retried once.
- **跳过大模型** on the progress page (这份病历 / 全部): the running call is cancelled within half a second, the quick result
  stays pending review, the run is recorded `skipped: user`.
- **Diagnostics**: the running part shows its phase (加载模型 / 准备中 / 读入 / 生成 / 等待回到前台 — 读入 vs 生成 estimated
  from the measured prefill speed, the runtime does not report it during a synchronous call), seconds waited and limit;
  each finished part lists how it ended (完成 / 超时，已跳过 / 后台被挂起，回到前台后重试 / 已跳过大模型 / 大模型无响应 / 出错),
  its time and limit; timeouts and retries. Stored in `ExtractionStages` (new optional keys, b17 runs still decode).
- Tests: core `B18WatchdogTests` (limits, bounds, phase estimate, suspension rule, status, old stages decode); hosted
  `B18HostedTests` (stand-in model: hung part times out and the rest goes on; skip all; skip one record; suspended call
  retried once; no model call in the background); UI `B18UITests` (`-CA_B18_HANG n`, `-CA_B18_HANG_ALL`,
  `-ca.model.timeoutCeiling 12`; screenshots via demo-video only=B18UITests).
- Not confirmed on a device: which of (a) the clone + constrained-JSON path, (b) GPU work suspended in the background,
  (c) a LiteRT-LM GPU stall unrelated to both, caused the hang; whether `Conversation.cancel()` unblocks a stalled GPU
  call (if not, the engine stays busy until the app restarts — the parts are then skipped at once).

## b17 — 抽取提速 (2026-12-16, branch b17-extract-speed from main 8ced484 — not merged, not tagged, no TestFlight)

- **No modal overlay**: `Services/ExtractionQueue.swift` runs extraction in the background; a bar above the tab bar (iPad:
  bottom of the window) shows overall progress, the current step and the remaining time; the detail sheet lists each
  record (b16 admission segment) with 读页 n/N → 规则 → 大模型 第 k/N 块 and 快速 / 完整 chips, plus a diagnostics section
  (per-stage timings, measured rates, prefix-reuse switch). iOS 26: `BGContinuedProcessingTask` (Info.plist
  `BGTaskSchedulerPermittedIdentifiers` com.oioiacademy.cohortatlas.extract.*); earlier systems continue in the foreground.
- **Quick then full**: rules + rule fields are saved at once (pending); with the model on, the model step follows
  automatically and its merged result replaces the record's pending facts. A model error keeps the quick result.
- **Core** (`CohortCore/Extraction/ExtractionSpeed.swift`): `PageRouter` (page classes from title lines; nursing-only and
  consent-only pages never go to the model; lab pages the rules read cleanly are not read for facts), `RuleFieldFiller`
  (入院/出院日期, ASA of this admission only, ECOG, TNM, "label：value" incl. table cells, lab-linked fields),
  `ModelPlanner` (one combined facts + fields call per chunk, fields routed over the WHOLE record — fixes "research fields
  see only the first 4 500 characters" — compact JSON, 300–600-token caps), `ExtractionStages` (stored on
  `extractionRun.stages`, migration v11_b17), `ExtractionJobProgress` / `ExtractionETA` ("估算中" until measured).
- **MedGemma**: engine stays resident; one base conversation per shared system prompt is cloned per call
  (LiteRT-LM `Conversation.clone`) so the system prompt is not prefilled again — whether the runtime actually skips the
  prefill must be read from the prefill token counts on a device.
- Linux (complex60, 59 pages): research-field values read by a rule or asked on their page 24/24 (b16: 12/24); rule field
  values 17 right / 0 wrong; model answer budget 39 000 → 10 880 tokens, prompt characters 126.9k → 108.8k, calls 26 → 24.
  Model speed itself is not measurable on CI.

## b15 — v5 step 1 (2026-12-15, branch b15-v5s1 from main d32b0af — not merged, not tagged, no TestFlight)

Approved prototype: project work/v5-proto (user 2026-12-15 08:02). Synthetic data only.
- **Look** (`Design/Theme.swift`, AccentColor): warm grey #F3F1EE / graphite #121315 canvas, opaque cards, deep teal
  #1F6F8B (text #6CC0DB in dark; filled buttons keep #1F6F8B under white), red / amber / green / purple (AI suggestion)
  for state only, tabular figures; WCAG AA checked for every text colour on canvas / card / well in both modes. Glass only on
  the tab bar, banners, floating buttons and sheets (`glassEffect` on iOS 26, `.ultraThinMaterial` on iOS 18–25).
- **今天** (`Features/Today`): one 待处理 total + 待核对 / 缺失 / 冲突, 先处理, completeness ring, 继续上次 (last patient +
  variable, this device), 项目动态 from the department space's sync log (hidden without a space), four shortcuts
  (导入文档 · 扫描病历 · 队列检索 · 导出). The app opens on 今天 (UI tests keep 概览 unless -CA_SECTION).
- **Navigation**: iPhone bottom tabs 今天 · 待处理 · 患者 · 收集 (→ 文档) · 分析 (→ 队列检索) over the existing split view;
  every section stays in the full list (今天's project menu → 全部功能, or back). iPad: 今天 and 待处理 at the top of the
  sidebar. The badge is the 待处理 total; the separate review / QC sidebar counts were removed.
- **待处理** (`Features/Inbox`, `CohortCore/Quality/WorkQueue.swift`): review queue + missing dashboard + QC in one list,
  one number. QC's unreviewedLowConfidence is never counted again; a finding about a waiting item folds into it; gaps
  are per patient × non-optional variable (coded ND/NR/NA/UV are answers), grouped by variable with 缺 N 人 · M 份文档可补
  and 逐个补录; 冲突 = sync conflicts (both values, both members — `CohortStore/B15Store.swift`) + QC contradictions.
- **修正卡**: 第 n / N 条 with 上一条 / 下一条, patient + definition + unit, original-text snippet with the line
  highlighted, input, 未查 ND / 未记录 NR / 不适用 NA / 无法核实 UV, purple suggestion when an extracted candidate exists,
  保存并下一条 / 打开原文 / 去患者页; after a save a ~5 s 已保存 · 撤销 bar restores the value exactly
  (`undoValueEdit`, audited). ND reads 未查 in Chinese everywhere (5 languages updated).
- **Deep link**: 待处理 / QC / 缺失 → the patient page scrolls to the variable, highlights it, glass banner
  来自待处理 · 第 n / N 条 · 回到队列 (回到队列 reopens the card).
- Tests: core B15WorkQueueTests (counting once, buckets, order, focus / anchor, evidence snippet, session stepping),
  store B15StoreTests (undo of a filled gap / an edited extracted value, sync conflict → two values + members, activity),
  hosted B15FlowTests, UI B15UITests (today = inbox = badge, card save + 撤销, deep link + 回到队列, dark screenshots).
- Not in this step: 评测 → 设置 · 高级 (still under 整理), 重新抽取 button, 统计出图 shortcut (step 4; 导出 for now).

## b13 (2026-12-14, branch b13-p0 from b12-linkage 79c6058 — not merged, not tagged, no TestFlight)

The six P0 items of the project's polish-audit-b13.md, approved by the user 2026-12-14 19:24. Synthetic data only.
- **P0-1 整库备份 / 恢复 / 换机迁移** (`CohortCore/Backup/LibraryBackup.swift`, `CohortStore/B13Store.swift`,
  `Services/BackupServices.swift`, `Features/Backup/B13Views.swift`): encrypted `.cohortbackup` (SQLite online copy +
  Files/ originals + manifest + device identity) under a 26-character recovery code (Crockford base32, same form as
  the b12 recovery code), shown once before the first backup and kept in the Keychain (this device only) so later
  backups use it; 更换恢复码 makes a new one (older backups keep the old code). Restore checks the code and the
  database (opens + quick_check on a staged copy) before anything live changes; the current library moves to
  `PreRestore-<time>`; optional 换机迁移 takes over the backed-up device's place in department spaces. Entry points:
  下一步 board row 整库备份 · 距上次备份 N 天 (prominent after the reminder rule), Settings → 备份与恢复, welcome 从备份恢复.
  A local snapshot is kept before every database migration (`AppDatabase.openWithSnapshot`). `error.generic` /
  `notice.backup` / delete-project confirmation rewritten to point to the real backup.
- **P0-2 startup failure**: when the database cannot be opened the app shows a full-screen 数据库暂时无法打开 ·
  请勿删除 App with 重试 / 导出诊断信息 (no patient data, no file names) / 从备份恢复; locked-device case says so and
  retries when protected data becomes available. Never an empty library.
- **P0-3 passcode / app lock / privacy cover**: no device passcode → warning (overview, new project, Settings → 安全)
  and real records cannot be added (demo projects still work); optional app lock (Face ID / Touch ID / passcode on
  opening or after 0/1/5/15 min away); brand cover while the app is inactive. Lock screen + cover live in their own
  window above sheets. UI tests count as protected unless `-CA_NO_PASSCODE`.
- **P0-4 originals and names**: department packages carry a **redacted copy** of each PDF (every page rendered to an
  image, each line the de-identifier changes covered by a black box, written again with no text layer —
  `PDFRedactor`); a file whose copy cannot be made is withheld. The original stays on the uploading device and goes
  sealed to the space owner only. Files are stored as 文档类型_日期_序号.pdf; the picked name is shown during that
  import only and kept in the identity table on identity-admin devices; older documents are renamed at launch.
  Scrubber: spaced labels (姓 名), label without colon (table layout), spaced given names, more label kinds. Document
  page: 预览同步遮盖版 (what a package carries) / 遮盖版 PDF note on members' devices / 原文件名 on identity-admin devices.
- **P0-5 review state**: export defaults to reviewed values only (turning it off shows a warning); export page shows
  待核对 N · QC 未处理 M and what README / export_summary.json will say; `value_times.csv` has `review_status`;
  freezing shows 冻结前检查 and asks a second time (确认冻结这个版本？ · 仍要冻结) with both counts, which go into the
  version note and DatasetMetadata (`冻结时：待核对 N · QC 未处理 M` on the version row).
- **P0-6 deletion**: deleting a project deletes its originals, cached redacted copies and identity table on this
  device; a tombstone outside the project keeps who / when / counts / the archived audit log; Settings → 备份与恢复 →
  删除记录与销毁证明 exports a certificate (certificate.md + audit_log.csv, zip). Launch sweep removes orphan files;
  a failed import removes its file.
- **Tests**: Linux 220 tests (B13StoreTests, B13DeidTests + b12 name check), 1 skipped; hosted `B13HostedTests`
  (redacted copy has no text layer); `B13UITests` (5 tests, iPhone + iPad in CI: backup code once → 备份已生成,
  restore + startup failure, no passcode (添加病历 blocked, warning, 安全), lock screen, export 核对状态 + reviewed-only
  default, 冻结前检查 + second confirmation + counts on the version, tombstone + certificate, redacted preview, stored
  name). StoryWalkthrough taps 仍要冻结. ios-nearby self-test now checks the member receives a redacted copy.
- **Screenshots**: work/b13-shots/*_iphone.png / *_ipad.png (evidence only).
- **App icon**: OiOi spark star (work/logo/AppIcon_final_spark.png, user-approved 2026-12-14), own commit.
- **Known limits**: backup is manual (no scheduled/automatic backup); the redacted copy covers whole lines the
  de-identifier recognises — an identifier the scrubber misses is not covered (same limit as the text); OCR-only
  pages need the Vision text boxes, otherwise the file is withheld; app lock is off by default.

## b12 (2026-12-14, branch b12-linkage from b11-flow 27ebdb1 — not merged, not tagged, no TestFlight)

同一患者多次住院自动归档 · 身份对照表, as agreed in the project's patient-linkage-proposal.md §11 (A 加强版).
- **Identity table** (`CohortCore/Linkage`, `CohortStore/B12Store.swift`): one encrypted file per project
  (`Application Support/CohortAtlas/Identity/<project>.idvault`, ChaCha20-Poly1305, AAD = project id, Data Protection
  Complete, excluded from backup), separate from the research database, never synced, never exported. Each patient:
  research ID ↔ fingerprints. Fingerprint = HMAC-SHA256 under a per-project (= per department space) key kept in the
  Keychain (`…WhenUnlockedThisDeviceOnly`, not synchronisable). Kinds are domain-separated: `nid` national ID (GB 11643
  check must pass, X upper-case; 15-digit legacy IDs never primary), `mrn` lifelong medical record number (project
  setting, off by default), `aux` name (spaces / middle dots removed, traditional → simplified by a fixed OpenCC-derived
  table, `HantHansTable.swift`) + sex + birth date, `adm` admission number (attached to its admission). No identity
  value is stored anywhere.
- **Matching** (`LinkageMatcher`): ID or MRN on exactly one patient and nothing contradicting → automatic (audit note
  `identity-link auto (nationalId) · 通过身份指纹自动归档`, no value). ID hit but name/sex/birth date differ → suggestion
  with a warning. **Admission number (住院号指纹) on exactly one patient → automatic** (user decision 2026-12-14; audit
  note `identity-link auto (admissionNumber) · 通过住院号指纹自动归档`), except: the admission number and an ID / MRN
  point to different patients (the record's ID or MRN is someone else's, or the matched patient has a different one),
  or the number is on more than one patient → 待归档 with the candidates and a warning; an admission-number hit whose
  name + sex + birth date disagree with the patient stays a warned suggestion. **Name check** (user decision
  2026-12-14 18:13): an admission-number hit is filed automatically only when the record's name + sex + birth date
  match the patient or its **name fingerprint** (kind `nam`, normalised like the other identifiers, HMAC only — no
  plaintext) is one of the patient's; a different name (e.g. an OCR-misread 住院号 that lands on another patient), no
  name on the record, or no name stored for the patient → suggestion 可能是 CS-xxxx（住院号一致） in 待归档 with the reason
  (`LinkDecision.nameCheck` = mismatch / missingOnRecord / missingOnPatient; an ID on the record that the patient does
  not have yet does not skip the check). Name fingerprints are registered from master tables, records linked by ID,
  confirmations and 新建患者 from a record. Name + sex + birth date alone →
  suggestion only (可能是 CS-xxxx, a person confirms).
  Patients with a different valid ID are excluded from name-based suggestions (namesakes). Several candidates or none →
  待归档 (一键新建患者 registers the record's fingerprints). Placement: admission-number fingerprint → that admission;
  else the record's admission day (shifted by the patient's offset) inside an admission; else 新建第 N 次住院 waits on
  the patient page for confirmation. An admission that already carries another admission number never swallows a
  later one, and 新建第 N 次住院 is numbered among all the patient's admissions (fix for CI run 49230639939, where
  CS-0001's second admission read 第 1 次 on iPhone and iPad and B12UITests failed).
- **Flow**: 添加病历 reads the raw lines in memory (`DocumentPipeline.readPagesKeepingRaw`), fingerprints them on an
  identity-admin device, then the text is scrubbed as before and the raw lines are dropped. Records that arrive by sync
  (or before the table existed) are linked when the inbox opens or after a package / nearby import
  (`LinkageService.resolveInbox`, reads the stored PDF again in memory). Master table import: `IdentityLinker.registerTable`
  (ID / name / sex / birth / MRN / admission columns; identifier columns still dropped). New patient (sheet, decision 4
  of 2026-12-14): an ID typed with a valid check digit fills 性别 and 出生年份 at once, and 新建患者 from a 待归档 record
  takes them from that record's valid ID (`IdentityDemographics`, `IdentityProbe.derivedSex / derivedBirthYear`); the
  person can change both; only the derived sex and birth year reach the research database, the ID only as a
  fingerprint in the table (check digit and duplicates refused). Scrubber also removes 出生日期 / 证件号码 / 公民身份号码 /
  患者ID / 登记号 labels and the given name of a name written with a space ("姓名：王 沐辰").
- **Roles**: 身份管理员 = devices holding the table — the project owner (who turns it on) plus at most two designated
  space members; a designated member gets the table by importing a recovery file + code on their device. Other members
  only upload: their records wait in 待归档, are linked on an identity admin's device and the link (document → patient,
  new patients, confirmed admissions) syncs back through the normal encrypted packages; fingerprints never do.
- **Recovery / destroy** (decision 2 of 2026-12-14: stays recovery file + recovery code): recovery code = 26 Crockford
  base32 characters (130 bits, shown once) + recovery file sealed under HKDF(code, random salt); both are needed — the
  table is in the file, the code only opens it. The UI says so wherever recovery appears (section 恢复文件 + 恢复码,
  intro, footers, restore sheet). 销毁对照表 deletes file + key (audited), research database untouched.
- **UI**: 待归档 row 可能是 CS-xxxx（依据）+ 确认 / 换人… / 新建患者 (opens the new-patient sheet), warnings for
  contradictions and unreadable IDs; above the list, 最近自动归档（无需处理）: file → CS-xxxx · 通过住院号指纹自动归档 /
  通过身份指纹自动归档 (from the audit log, `IdentityLinker.recentlyAutoFiled`); 添加病历 result shows
  已通过身份指纹自动归档到 … / 已通过住院号指纹自动归档到 …; patient page 身份对照 已登记 ✓ / 未登记 (tap to register an ID) /
  仅身份管理员设备可见, and 待确认的住院; 项目设置 → 身份对照表 (switch, MRN switch, counts, 身份管理员, 恢复码,
  从恢复文件导入, 销毁). Five languages (105 new keys), build_strings --check clean.
- **Tests (Linux, synthetic only)**: B12LinkageTests (9: check digit incl. every single-digit misreading, normalisation,
  extraction, keyed fingerprints, matcher decisions, name check on admission-number hits — name ok → automatic,
  name differs → suggestion, no name → suggestion, OCR-misread 住院号 landing on another patient with a different name →
  not automatic, no stored name → suggestion, legacy tables still decode —, admission placement, sealed vault +
  recovery + destroy, master table) and B12LinkageStoreTests (2). Simulation: 60 synthetic patients, 2–3 admissions each, a new admission number
  every time, 5 namesake pairs, 20 records with a one-digit OCR error in the ID, no-ID records, traditional characters
  / spaces in names; half registered from a master table. 450 records → **automatic 386 (85.8 %)** = 156 by ID + 230
  by admission number (all with the name check passed), **wrong automatic links 0**, suggestions 32 (1 wrong
  suggestion, a namesake, caught by the reviewer), inbox 32; **waiting for a person 14.2 %** (before decision 1:
  automatic 34.7 %, waiting 65.3 %). Name normalisation fix found by the name check: Han characters with a numeric
  value (一, 陆, 万, 伍 …) were treated as digits, so 金一诺 / 陆瑾瑜 read as "no name" (that alone would have dropped
  automatic to 80.0 %).
  Metrics in the project's work/b12-metrics.json.
  All 150 admissions created by confirmation, 0 records in a wrong admission. Leak scan: every export shape × csv/xlsx/REDCap,
  codebooks, variable catalog, frozen version, evaluation CSVs, audit log, second-centre table and every text cell of
  the research database — 0 fingerprints, 0 identity values. Two-device test: member upload → owner links on sync →
  member receives the link; neither database contains a fingerprint. Linux `swift test` 203 tests, 0 failures.
  UI: B12UITests (iPhone + iPad; fixture `-CA_UITEST_FIXTURE b12`, screens opened with `-CA_B12_SCREEN`; the fixture
  has a lab report whose 住院号 hits CS-0004 under another name → 待归档 with the name-mismatch reason).
- New-patient sheet copy (2026-12-14 18:13): 将自动分配下一个研究编号；身份证号可不填，填了也只存加密指纹 (5 languages).
- Known limits:
  - **No sync between identity-admin devices** (decision 3 of 2026-12-14). Each identity admin (owner + at most two)
    holds its own copy of the table from the recovery file it imported; a patient registered, a record linked or an
    admission number learnt on one admin device is not known to the others. Records linked on one admin device still
    reach everyone through the normal research-database sync (the link, never a fingerprint), but another admin's
    table does not learn the fingerprints, so the same person may be suggested or put in 待归档 there. Workaround:
    one admin device does the linking, or re-hand a fresh recovery file + code to the other admins.
  - Admission-number auto-filing: since the name check, a 住院号 misread into another patient's admission number is
    filed only if the names also match (namesake whose 住院号 was misread onto the namesake — not seen in the
    simulation; the audit note 通过住院号指纹自动归档 and the 最近自动归档 list make it visible). Tables made before the
    name check hold no name fingerprints, so admission-number hits there wait as suggestions until a record linked by
    ID or a confirmation adds the name.
  - Recovery needs the file and the code (a code alone cannot carry the table); department-space members still receive the original PDFs
  (P2 design) — the table only keeps fingerprints out of sync; Swift strings cannot be zeroed, raw lines are dropped,
  not wiped; name extraction needs a 姓名 label.

## b9 / b10 / b11 on main (2026-12-14) — TestFlight 1.0.0 (9), internal only

- b11-flow (b9 aa58557, b10, b11 and the fixes below) merged into main after b8 (tag ios-v1.0.0-b8 @60ef5dc); the
  video-b8 branch is not merged. Version 1.0.0; build number = run number of ios-testflight.yml (9).
- **iPad portrait fixes** (from the b11 screenshots): opening a detail on a narrow iPad (window < 1100 pt) folds the
  sidebar away so list + detail share the width (it comes back when the detail closes; the system sidebar button
  shows it any time); review focus mode is its own flag (`AppModel.reviewFocus`). Research IDs, dates and units wrap
  only at spaces (`String.noMidBreak`: non-breaking hyphen / word joiner, display only, accessibility label
  unchanged); lab rows stack name over value when the column is narrow. Review queue, patient / document / variable lists
  and the 待归档 inbox: a selected row keeps a soft accent background and readable text (`selectableRowBackground`). The undo bar sits at the bottom of the content area on iPad
  instead of over the sidebar's 导出 row.
- Internal TestFlight group "Internal" (tester 524607986@qq.com). No App Review submission, no external testing, no
  release.

## b11 (2026-12-14, branch b11-flow from b10-onboarding — merged into main, TestFlight 1.0.0 (9))

Principle unchanged: nothing reduced (field dictionary, human review, audit trail, version freeze, de-identification);
guidance and shortcuts only move focus or open pages — nothing is confirmed by itself.
- **Sidebar in work order**: 概览, then 收集（患者、文档）· 整理（核对、缺失、质控、评测）· 分析（队列检索、变量目录）·
  发布（版本、导出、协作）, then 设置 (also still the gear button). All 12 sections kept, same identifiers
  (`section.*`); group headers `sidebar.group.*`. 评测 sits in 整理 (it checks extraction quality); 协作 keeps its name
  (it holds the department space and the multi-centre tables). Order lives in Core (`WorkflowLayout`, tested).
- **下一步 board** on the overview (above the 上手清单, which stays): values waiting for review (labs + events + field
  values + observations), the variable with the most unexplained gaps, last export (and whether data changed since,
  from the audit trail); each with a button to its page; items that need work come first. The old 最值得补 card is
  folded into it; the 7-step workflow card stays.
- **Review**: after 确认 / 不采用 / 修改 / 标记缺失 the focus moves to the next waiting item (`ReviewNavigator`) and
  scrolls to it; when the document is done a "下一份文档" button offers the next one (not opened by itself).
  Swipe right = 确认, swipe left = 修改 (labs) or 不采用 (events, observations). iPad hardware keyboard: Return
  confirms the focused (or first waiting) item, E edits a lab, ↓ moves on. Every decision shows an undo bar for 10 s;
  撤销 writes the row back exactly as before (pending, no reviewer) — `undoReview`, audited as `update`/`undo`, the
  decision's own entry stays. 全部确认高置信度 is one undo for the batch.
- **Deletes**: still confirmed first; then hidden at once and carried out after 10 s (or when the app goes to the
  background). The confirmation is audited (`delete`, "confirmed; undo window 10 s"), an undo too (`update`/`undo`,
  "delete undone"). Covers projects, documents, fields, saved cohort queries, export recipes, stored templates,
  admissions, ward stays, observations, centre tables. Model files in Settings delete at once (not study data).
- **Global search** in the sidebar: research ID, variable (key, every language label, Field ID), document name;
  width/case/hyphen-insensitive (`GlobalSearch`); a hit opens its section and the item.
- **Terminology**: docs/TERMINOLOGY.md (5 languages); `build_strings.py --check` fails when paired keys
  (`SAME_TERM`) differ. New text wraps (fixedSize / ViewThatFits) instead of truncating at large sizes.
- Small fix carried in: project-settings template section header reads 起点模板 (`projectSettings.template.header`).
- Core: `Onboarding/Workflow.swift`, `CohortStore/B11Store.swift` (+ `RepositoryError.reviewItemNotFound`); tests
  B11WorkflowTests (5), B11UndoStoreTests (4) — Linux `swift test` 192 tests, 0 failures. UI: B11UITests (grouped
  sidebar, 下一步 board, review + undo, global search; iPhone + iPad), fixture `-CA_UITEST_FIXTURE b11`.

## b10 (2026-12-14, branch b10-onboarding from b9-project-settings — merged into main via b11-flow, TestFlight 1.0.0 (9))

Principle: nothing reduced (field dictionary, human review, audit trail, version freeze, de-identification all
kept); guidance never confirms, edits or assigns data by itself.
- **Welcome**: three pages — what it is / is not (not a diagnostic tool) → main line 建项目 → 加病历 → 核对 → 导出 →
  the unchanged notices + acknowledgement + 看演示 / 新建项目. UI tests open on page 3 (as before) unless `-CA_WELCOME`.
- **New project** as a guided 3-step form (第 1/3 步 name → 第 2/3 步 starting template with a variable preview →
  第 3/3 步 date shift, recommended default + one line, detail on demand). Steps 2–3 appear once a name is typed; the
  same screen and identifiers as before, so existing UI tests and the story flow are unchanged.
- **上手清单** on the overview: 6 steps with progress (project, first patient, first record, one extraction, 10 values
  reviewed — counted from the audit trail —, one export); each step opens its page; collapsible / hideable;
  Settings → 使用指南 shows it (and all screen tips) again and replays the welcome.
- **Tips and help**: one-time tip per main screen (one line + 知道了; off in UI tests unless `-CA_TIPS`) and a "?" help
  sheet on every section (12 sections × 5 languages).
- **Empty states** with one primary action (projects → 新建项目, patients → 添加患者, documents → 添加病历, review → 文档,
  fields → 导入字段字典).
- **添加病历** (overview button, patients toolbar, patient detail, documents menu + empty state): photo library
  (PhotosPicker multi-select, HEIC → PDF, no library permission), Files (PDF + images, multi-select), scan
  (VisionKit). Duplicates (same SHA-256 as a stored record or repeated in the batch) are listed and skipped after a
  prompt; progress per file; optional 导入后自动抽取 (only records with a patient; results still reviewed).
- **Material first, patient after**: suggestion from a research ID in the file name (then the de-identified text);
  each suggestion is a switch the person keeps or turns off; the rest go to **待归档** (inbox in Documents) with
  select-all, 按建议归属 and 归属到患者…; assignment is audited and never moves a record that already has a patient.
- **iPad drag & drop**: PDFs / images onto the patient list, a patient row, a patient page or the document list.
- The older patient-first import ("从“文件”导入" / "扫描" in the documents menu) stays for the story walkthrough.
- Core: `Onboarding.swift` (OnboardingChecklist, PatientSuggester, ImportBatch), `B10Store` (onboarding counts,
  inbox, documentHashes, assignDocuments); tests B10OnboardingTests, B10InboxStoreTests; UI test B10UITests.
- Not in b10: share extension (needs separate approval); b11 (sidebar groups, 下一步 board, review shortcuts, undo,
  global search).

## b9 (2026-12-14, branch b9-project-settings — merged into main via b11-flow, TestFlight 1.0.0 (9))

- **Project settings** for an existing project (long-press a project in the list → 项目设置, or 概览 → 项目设置):
  title / centre code / ethics / summary; **starting template** — switching only appends the new template's
  variables the project does not have yet (match by variable name or label, case-insensitive; a colliding Field ID
  alone is not a match, the new variable is renumbered), with a confirmation that says how many will be added;
  nothing is deleted, deprecated or redefined and values are untouched; **date shift** — editable while the project
  has no patients and no documents, then shown locked with a one-line reason. The store enforces the lock on every
  path (`setDateShiftPolicy`, `updateProject` → `RepositoryError.dateShiftLocked`).
- **Selected project** in the list: soft accent background (light / dark), checkmark, bold title, filled folder
  icon; `.isSelected` accessibility trait.
- Core: `ProjectAdjust` (CohortCore), `B9Store` (rename, append template, lock); tests B9ProjectAdjustTests,
  B9ProjectSettingsStoreTests; UI test B9UITests (fixture `-CA_UITEST_FIXTURE b9`, screenshots exported in CI).
- 16 new strings × 5 languages; `project.edit` retired (the sheet is now 项目设置).

## b8 (2026-12-13) — polish, extractor, guide video

### Polish
- Confirm before every delete (project, document, model, admission, stay, observation, search, export recipe,
  template, centre import); plain-language messages for every repository error + generic fallback; accessibility
  labels (documents + menu); 13 + 1 new strings × 5 languages (tools/build_strings.py --check).
- Review queue: pending values that have no source document (imported tables, demo data) used to show "nothing to
  review" while the overview counted them; the queue now says how many and links to 质控 (`review.noSource`).
- Stat tiles wrap their caption at large text (was "Pflicht- und Bedingungsfelder; codie…" at AX sizes).
  (`.scrollDismissesKeyboard(.immediately)` on the new-project form was tried in 93a11b9 and removed again: it
  dismissed the keyboard as soon as the field was focused — story run 49124248303.)
- ScreenTourUITests (47 screens, iPhone, de dark accessibility-XXXL, run 49120078835) read screen by screen; remaining
  cosmetic: inline nav title "Neues P…" next to Cancel/Create at AX sizes, long placeholders truncate (system).

### Extractor (rules 2026.12-6; LabDictionary.version unchanged), B8ExtractorTests on invented inputs
- RowAssembler: 2–4 side-by-side table blocks (was 2), one line per block, blocks in reading order.
- Header lines printed without colons ("科室 呼吸科  标本类型 胸水  标本编号 …") are metadata, not result rows.
- Specimen from the report title ("胸水生化检验报告单") → pleural-fluid TP / LDH / glucose map to the fluid twin; serum
  titles map 血糖 to serum glucose.
- Unit printed inside the item name ("总蛋白(g/L)", "白细胞计数 WBC (10^9/L)") when there is no unit column.
- Sampling time: single-digit month/day/hour, slash/dot dates with seconds, more labels (采样日期 / 采集日期 /
  取样时间 / 抽血时间); analyser time (测定时间) only as fallback.
- OCR decimal loss (integer far above a two-sided decimal range, value ÷ 10/100 fits): value kept, confidence ≤ 0.5
  so it is reviewed first (`ParsedLabRow.implausible`).
- Tuning set (220 docs): App-metric comparisons identical to b7 (no regression).
- Held-out set (work/eval/heldout-report.md §3.6; changes were informed by its error taxonomy, so "after" is
  contaminated): text-layer lab rows F1 0.797 → 0.882 (P 0.951 / R 0.823); scan 0.495 → 0.550; photo 0.263 → 0.276.
  Still weak: 3-column L4 recall 0.41, sampling time 0.665, reference range 0.858.

### Guide video
- StoryWalkthroughUITests (one continuous curation story, -CA_STORY synthetic files). Run 49120068016 failed: iPad
  zh-Hans Pinyin keyboard — swiping over it typed letters (fixed: hideKeyboard()); iPhone runner never got
  accessibility (fixed: warm-up + one reboot retry in demo-video.yml).

### b8 CI / TestFlight
B8_CI_PLACEHOLDER

**b7 = multi-device hardening + P3 (cohort search, patient timeline, second-centre mapping / 多中心汇总) + no-truncation
pass + OCR fix-ups.** See "b7" below. No App Review submission, no external testing, no release.

## b7 (2026-12-13) — P3, multi-device hardening, no truncation

### Where to find P3 in the app
- **队列检索** (sidebar section "队列检索"): conditions on variables by Field ID, step-by-step attrition ("本条命中"),
  result count, export the cohort's wide table, save the query (synced with the department space) or share it as a
  file. Read-only devices can search but not save.
- **病程时间轴** (患者 → open a patient → 病程时间轴): every dated fact by day relative to the index event (D0), filters
  and search, admission / ward of each fact, lab trends (Swift Charts) with reference range band.
- **第二中心 变量映射 / 多中心汇总** (协作 → 多中心（第二中心） → 变量映射 / 多中心汇总): per-centre mapping (remote variable → local key, remote code →
  local code, unit factor; suggestions only for identical names + types, a person accepts them) applied to the match
  report and merged CSV; 多中心汇总 = rows + completeness per centre, flags columns where one centre is clearly less
  complete, CSV export.

### Multi-device hardening (docs/sync-p2.md "b7 changes")
Device binding, viewer / removed-device read-only lock (UI disabled + store refuses writes), owner-signed Field ID
blocks per member and research ID ranges, canonical PDF copy = smaller id on every device, nearby reject message and
per-epoch discovery tags, removed-device list in key records, self-closing conflicts, late joiners re-wrapped,
saved cohort queries synced. Migration v8_b7. MultiDeviceSimulationTests (3–5 simulated devices) on Linux.

### No truncation (zh / de / ja at accessibility sizes)
- Lab review row (5317037): AdaptiveActionRow — chips keep their full text, buttons scale then wrap, shorter labels
  不采用 / 未匹配; segmented pickers fall back to menus when they do not fit; date-shift note is its own caption line.
- Pill (8ce72cb): one line at natural width, wraps at the word break when wider than the row (de "Nicht zugeordnet"
  at accessibility5 = 325 pt > 303 pt).
- Sweep (0a349b6): field / lab item / QC / centre-column labels wrap to 2 lines instead of "…"; file names truncate in
  the middle. Hosted TruncationLayoutTests (lab review row in 5 languages × large sizes, date-shift note).

### OCR fix-ups (CohortCore, B7OCRFixTests)
Sa02 → SaO2, "96" misread for "%" and EYMPH → LYMPH (EYMPH96 → LYMPH%), Japanese / Traditional glyph folding
(e.g. 単核細胞 → 单核细胞); blood LYMPH% / MONO% items added.

### Tests
- Hosted B7FlowTests (file-open path, viewer lock, cohort query) + TruncationLayoutTests; XCUITest B7UITests (viewer
  read-only, cohort search add condition + save, opening a .cohortsync file) + P1UITests on iPhone and iPad.
- UI test screenshots are evidence only: a CI screenshot timeout is a non-strict expected failure (0a349b6; on 8ce72cb
  iPhone cohort search passed every assertion and then timed out taking its final screenshot).
- ios-nearby (two simulators, in-app nearby self-test) is informational: on CI the two simulators never discover each
  other ("synced": false); Multipeer still needs a two-device check.

### b7 CI / TestFlight
CI run 49114088479 on main@945dedd: strings, core-linux, ios, ios-medgemma, ios-ui (iphone) green; ios-ui (ipad) green
on re-run (job 151103338231; first attempt hung in hosted tests → b8 adds a 35-min watchdog + retry); ios-nearby
informational (cancelled). Tag ios-v1.0.0-b7 → TestFlight run 49124004287 → **1.0.0 (7) VALID, internal group,
IN_BETA_TESTING** (uploaded 2026-12-13 23:15 CST). Not submitted for external testing or review.

### Known issues (b7)
- Nearby sync not verified between two real devices (and not between CI simulators).
- Export compliance: ITSAppUsesNonExemptEncryption stays false for internal TestFlight; must be reviewed before any
  App Store submission (CryptoKit end-to-end encryption).
- File packages relay only the sender's own changes; packages built in memory, no compression.
- OCR fix-ups tuned on synthetic reports; real-report accuracy (rules and MedGemma) not measured.

## b6 (2026-12-13) — P1 test pass, P2

### P1 tests (user 12:27 "你帮我测试通过继续进行")
- Hosted (CohortAtlasTests/P1FlowTests.swift, same code paths as the screens): new project from 围术期 / 麻醉 template
  (27 fields, 10 rules, template Field IDs); field add → edit (revision 2, Field ID kept, history) → value → delete refused →
  deprecate (leaves missing dashboard, value kept) → restore; synthetic PDF (PDFKit text layer) with an unknown item name →
  rule engine leaves it unmapped → add synonym → re-extract maps it to ALT 900060, no duplicate row; Codebook zip
  (codebook.md > 1 kB, codebook.csv = fields + 1 rows); template JSON export → import (copy id, source imported) → new
  project with identical keys / Field IDs / rules; invalid template refused; P2 strings + Info.plist keys; Multipeer
  frame ordering; space create → invite → join → full package through AppModel. **14/14 pass on iPhone 17 Pro and on an
  iPad simulator (CI run for 0729dc4).**
- XCUITest (CohortAtlasUITests/P1UITests.swift, scheme CohortAtlasDemo, launch argument -CA_UITEST = in-memory DB +
  first-run + language from the command line): launch in zh-Hans / en / ja / de / zh-Hant (first-run button text) —
  **passed on iPad**; flow: first run → New project → 围术期 template → variable catalog (Field IDs listed) → ⋯ menu
  (新建变量 / 模板库 / 同义词表 / 导出 Codebook) → Codebook share → field editor → template library → 协作 → create
  space → invite (QR + code).
- **Bugs found and fixed:** (1) re-extracting a document after adding a synonym skipped rows already reviewed without
  an item (they stayed unmapped) → the reviewed row now takes the item (decision and value kept; B6StoreTests);
  (2) Codebook share link appeared at the bottom of a 27-variable catalog, off screen → moved to the top (UI test);
  (3) TemplateIO / CodebookExport extracted from the views so tests and screens share them.
- Model-JSON parser hardening (32b7206) ships in b6.

### P2 — department space, encrypted sync, second centre (docs/sync-p2.md)
- **Space** (协作 section, new): create from a project (owner); invite code `OIOICA1.…` + QR `oioicohortatlas://join?c=…`
  (role editor / viewer, 1 / 7 / 30 days, device limit); join by paste, in-app QR scan (VisionKit) or opening the QR
  link; members list with role and per-member "last synced"; owner changes roles / removes members (removal rotates the
  space key: epoch N+1 wrapped per remaining member with X25519; removed device can no longer read or send).
- **Packages** `.cohortsync` (opens from AirDrop / Files; exported UTI): ChaCha20-Poly1305 under HKDF(space key, package
  id), header as AAD, Ed25519 signature by the author device; payload = roster + changed rows + **source PDFs** (SHA-256
  deduplicated). Rows: project, settings, reviewers, patients, admissions, stays, documents, specimens, fields +
  revisions, rules, non-derived values, labs, events, observations, audit entries (derived values recomputed locally).
  Change tracking by content hash with per-row version / author / time / hash history; incremental per peer (nearby: not
  yet acknowledged, never echoed back; file: own changes since last export; full package for new members).
  Idempotent merge (duplicate / fast-forward / stale / insert / conflict); conflicts listed (mine vs theirs per column)
  and resolved by a person; same PDF from two members kept once (first copy's facts only); documents show "来自 <成员>";
  sync log + project audit entries. Roles enforced by every receiver (viewer packages carry no data).
- **Nearby auto-sync** (Multipeer Connectivity, foreground only): discovery tag = HMAC(space key, space id); handshake =
  HMAC proof + Ed25519 roster signature; one incremental sealed package each way + ack; progress per peer; re-sync every
  2 min in range; Info.plist NSLocalNetworkUsageDescription (5 languages) + NSBonjourServices _oioi-cohortsync._tcp/_udp.
  No new capability / entitlement (nothing changed in the developer portal).
- **Transport protocol**: SyncPackageTransport (files now, intranet relay later) and SyncPeerChannel (Multipeer now);
  FolderPackageTransport + MemoryChannel for tests. No server built.
- **Second centre**: export de-identified analysis zip (analysis.csv + manifest.json: centre code, research IDs, shifted
  dates, no free text / PDFs / facts / date shifts, SHA-256); import with checksum + identifier scan; dictionary match by
  Field ID + key → report (10 mismatch kinds); merged CSV (re-import of a centre replaces it).
- **Migration v7_sync** (syncSpace, syncSpaceKey, syncMember, syncPeer, syncState, syncConflict, syncLog, centerImport);
  upgrade from a b5 (v6) database tested. swift-crypto (Linux only; CryptoKit on iOS) added to the package.
- **Linux tests:** P2CoreTests 12 (crypto round trip, tamper, wrong key, wrap / unwrap, invite forgery / expiry, roster
  rules, key epochs, merge decisions, nearby handshake members / outsider / removed / wrong space over a mocked channel,
  discovery tags, centre table report / merge / tamper / identifiers) + P2SyncStoreTests 9 (full package with facts +
  PDF + attribution, idempotent + incremental + convergence, conflict → resolution converges, tampered package, viewer
  refused + invite device limit + removal / key rotation, duplicate PDF kept once, nearby exchange between two databases,
  b5 migration, centre tables) + B6StoreTests 1.

### Known issues (b6)
- Viewer devices: data never leaves them, but editing is not disabled in the UI yet (banner only).
- Two devices adding variables independently can collide on a Field ID (listed as conflict); patient study codes are
  per device — coordinate.
- File packages relay only the sender's own changes; nearby sync relays everything. Packages are built in memory.
- Nearby sync only while the app is open on both devices (iOS stops Multipeer in the background).
- **Export compliance:** ITSAppUsesNonExemptEncryption stays false for internal TestFlight; with CryptoKit E2E the answer
  must be reviewed before any App Store submission.
- Not yet tried on two real devices (Multipeer discovery, local-network permission prompt, AirDrop of .cohortsync).

---

## P0 device result — MedGemma 2 E4B on a real iPhone (b4, 2026-12-13 11:42 CST, reported by the user)

- Device iPhone19,2, 11.36 GB RAM; TestFlight 1.0.0 (4); Settings → "在本机测试模型" (fixed synthetic prompt).
- Model download from the ModelScope mirror (4.69 GB, Wi-Fi): about 10 min.
- **Time to first token 0.3 s · prefill 581.6 tok/s · decode 28.2 tok/s · whole test answer 5.3 s.**
- **Memory: 5.21 GB available before load, peak footprint 4.44 GB** — the model loads and runs inside the app's limit
  (Increased Memory Limit + Extended Virtual Addressing entitlements); no memory error, no termination during load.
- First real answer begins with a ```json markdown fence. b4's parser already started at the first "{"; on main after
  b5 (`LLMExtraction.firstJSONObject`) it now takes the fenced body first, skips braces in prose before the object,
  ignores braces inside strings and closes an answer cut off at the token limit (complete items kept, the partial one
  dropped, nothing invented). Tests: ModelJSONTests (fences in several forms, leading / trailing prose, braces in
  strings, truncated answer, empty fence). Ships in the next build after b5.
- Still open: extraction quality on real or synthetic documents with the model on (accuracy vs rules only, per-document
  latency); measured so far = speed and memory only.

## b5 (2026-12-13) — P1: field dictionary editor, template library, variable catalog pages, synonym table

Full description: docs/catalog-p1.md.
- **Field dictionary editor** (变量目录 → ⋯ → 新建变量; field page → 编辑 / 停用 / 恢复 / 删除): names in 5 languages
  (`label` zh-Hans required, `labelEn`, `labels[ja|de|zh-Hant]`, fallback → English → Chinese; the whole UI uses
  `FieldDefinition.label(for:)`), type, unit, coding table editor, min / max, requirement, collection, repeated
  instances, definition, condition, **extraction hint** (shown on the field page, added to the model prompt), source
  lab / observation item. **Field ID assigned once (next free number) and never changed.** Every definition change
  bumps `revision`; new table `fieldRevision` keeps each revision (full JSON, actor, time, note); the field page lists
  the history with what changed. **A field with values, a rule or a frozen release cannot be deleted or renamed — it is
  deprecated** (keeps Field ID, values, history; leaves the missing dashboard, new export field lists, the model prompt;
  restorable). Fields without data can be renamed / deleted. Errors: invalid / duplicate key, key in use, range, codes.
- **Template library** (变量目录 → ⋯ → 模板库; also in 新建项目): `ProjectTemplate` JSON (schema
  `oioi-cohort-atlas/project-template` v1: fields with Field IDs + labels, derivation rules, QC rules, synonyms; no
  patient data; validated on import). Bundled synthetic designs: **胸腔积液（合成示例）** (Wang score + ward-stay /
  outcome variables, 20 fields, 14 rules) and **围术期 / 麻醉（通用）** (ASA, urgency, anaesthesia type, airway,
  durations, intra-op hypotension / blood loss / transfusion, pre-op creatinine / albumin / glucose / WBC / ALT and
  post-op CRP / creatinine maxima around the index operation, PONV, NRS, delirium, ICU, LOS, death; 27 fields, 10
  rules, QC GA ⇒ airway). Apply to the current project (new keys keep the template Field ID when free; same key keeps
  its Field ID, takes the template definition as a new revision; existing rules kept), save current project as a
  template, import / export JSON (share sheet). Stored in new table `projectTemplate`.
  `anchor.indexEvent` / `review.setIndex` now say 索引事件 (index event = thoracentesis or operation).
- **Variable catalog pages / Codebook:** `VariableCatalog` → per field coverage (patients with a value / all, values,
  missing codes, patients per instance, code counts incl. codes not in the table, pending, observed min / median / max),
  instance rule, time rule (rule text or summary + rule key / version). Field page shows labels, hint, revision,
  instance rule, coverage per instance, observed range, history. 变量目录 → ⋯ → 导出 Codebook = zip of `codebook.md`
  (one section per field, coding table with counts) + `codebook.csv` (34 columns, one row per field).
- **Synonym table** (变量目录 → ⋯ → 同义词表; Settings): kinds lab item / unit / drug. Bundled default set
  (`SynonymTable.version` 2026.12-p1: 26 item names incl. 谷丙转氨酶 / 谷草转氨酶 → new built-in items **ALT 900060 /
  AST 900061** (LOINC 1742-6 / 1920-8), 16 units incl. 毫摩尔/升 / 微摩尔/升 / 单位/升, 27 drug names incl. 罗氏芬 →
  头孢曲松, 甲强龙 → 甲泼尼龙, anaesthesia drugs). User rows and names learned in review live in new table `synonym`
  (device-wide); a stored row overrides a built-in with the same term; built-ins can be switched off; deleting the
  override restores the built-in. Used by the **rule extractor** (`LabDictionary.applying`, `canonicalUnit`, Chinese
  unit words recognised), the **model output** (medication names → generic, printed name in `detail.printedName`;
  units) and the **evaluation** (`ExtractionEvaluator.compare(…, dictionary:)` re-keys unmapped names the dictionary
  now knows, maps units and drug names on both sides). Dictionary version 2026.12-4.
- **Matching fix:** a Latin abbreviation must end its word in containment matching ("ALT" is not inside "Rivalta" /
  李凡他试验 — found by the synthetic re-run, where it had turned Rivalta results into 21 spurious ALT values).
- **Migration `v6_catalog`:** fieldDefinition + labels / extractionHint / revision / deprecatedAt / deprecationNote /
  replacedByKey (defaults), baseline revision row for every existing field, `synonym` table (learned synonyms that b4
  stored as labItem rows of built-in items move here as `learned`; user items 990001+ kept), `projectTemplate` table.
  `AppDatabase.schemaVersion` = v6_catalog (was still reporting v4_evaluation in b4).
- **Tests:** core 122 on Linux (P1Tests: synonyms improve rule matching 0 → 4 of 4 rows on a synthetic liver panel with
  Chinese spellings, user override / disable, drug + unit synonyms, model drug names, evaluation alignment 0 → 3 of 3
  exact; Rivalta guard; labels / fallback, old JSON decodes, fingerprint / changes, catalog coverage + Markdown + CSV;
  bundled templates valid + round trip + labels in every language + no institution names, bad template files,
  instantiate / from project. P1StoreTests: **upgrade from a b4 (v5) database** with a field holding values, a learned
  synonym and a user item; field editor (Field ID stable, revisions, invalid / duplicate key, rename / delete without
  data, deprecate / restore with data, rule counts as in use); templates (new project from template, apply on top,
  idempotent re-apply, save / JSON / import keeps Field IDs and synonyms); synonym editing feeds extraction, invalid
  target, disable / restore built-in, learned once). build_strings.py --check passes: 885 keys × 5 languages.
- **Synthetic re-run (220 text-layer PDFs, b5 code):** identical to b4 — lab rows on lab reports exact 2 200 / 2 200
  (P 1.000 / R 1.000); all fact types exact 2 338, corrected 81, missed 5 282, added 40 (P 0.951 / R 0.304). ALT / AST
  rows are now keyed to items 900060 / 900061 instead of their printed names. Files: work/eval/comparisons_b5.csv,
  field_accuracy_b5.csv (project workspace, not in repo).
- **Not verified on a device:** the new screens (field editor, template library, synonym table, codebook share) only
  compiled and passed hosted tests on CI; no UI walkthrough yet. Synonyms apply to new extractions (stored facts are not
  re-matched; re-extract a document to apply them).

## b4 (2026-12-13) — two-column lab tables, model setup screen, model metrics

- **Two-column lab tables (RowAssembler.columnSplits).** A header row whose words (No / 项目 / 结果) appear twice ≥ 0.2
  page widths apart splits the table at the second copy; each row becomes a left and a right line (own highlight box),
  the right column is emitted after the left one; a fragment across the split or a "label：value" footer ends the
  region. Header-less fallback (OCR lost the header): ≥ 3 consecutive rows with row numbers at the same two x
  positions, both followed by a name and both counting up by one (a two-digit result is not a row number). Works for
  the PDFKit text layer and Vision OCR boxes (same RowAssembler).
- **One report per page (LabReportParser.parseReports).** A page that prints its own header (specimen / sample time /
  report no.) is its own report: its specimen maps only its rows (before, the last page's specimen re-mapped every
  row — serum LDH/TP/GLU on a multi-report PDF became pleural), and RuleEngine writes one Specimen per report with its
  own times. `parse(pages:)` still returns one merged report. parserVersion lab-parser-3.
- **Values / units:** qualitative "阳性(+)/阴性(-)", colour / clarity words (淡红色, 微浑 …), "未找到抗酸杆菌", culture
  organism with growth note ("肺炎克雷伯菌 (生长)"); "--" kept as a not-resulted row (no value) only on a real table row
  (known item or unit / range after it); unit qualifiers "mg/L FEU", "SFCs/2.5×10^5 PBMC" (Units.normalize now drops
  only a leading ×10); flag glued to the unit ("29.9 ↑U/L"); new lab item 900050 SaO2 (blood gas) — "血氧饱和度" on a
  blood specimen is a lab, not the SpO2 vital; "动脉血/静脉血" parse as whole blood; "淋巴细胞百分比" on a pleural report
  maps to the pleural item. Dictionary version 2026.12-3.
- **Evaluator alignment:** one-character unmapped names (氯 / 钠 / 钾) align with "氯cl" etc.; qualitative values compare
  by meaning ("阳性(+)" ≡ "阳性"). These are comparison fixes, not extraction changes (100 rows of 2 200).
- **Re-run 2026-12-13 09:30 (both versions on the same 220 text-layer PDFs, b3 from tag ios-v1.0.0-b3 in a worktree):**
  lab rows on lab reports b3 0.894 / 0.623 → b4 1.000 / 1.000 (precision / recall); all fact types b3 0.834 / 0.196 →
  b4 0.951 / 0.304. Report: work/eval/b4-report.md (project workspace, not in repo). Linux core: 105 tests, 0 failures.
  Mirror config = work/model-mirror.json (URLs, size, SHA-256 checked); build_strings.py --check passes (5 languages).
- **Synthetic set, lab rows on lab reports, 220 text-layer PDFs (Linux harness):** before (b3 rules) exact 1 371,
  corrected 59, missed 770, added 104 → precision 0.894, recall 0.623. **After (b4): exact 2 200 / 2 200, 0 corrected,
  0 missed, 0 added → precision 1.000, recall 1.000** (of these, 35 are "--" rows and 100 rows need the 1-character
  alignment; without the alignment fix 0.955 / 0.955). All fact types: precision 0.951, recall 0.304 (narrative vitals /
  observations are not a rules target). Tuned on this synthetic set (template generated) — real reports will be lower;
  the 108 scanned PDFs (Vision OCR) were not run. CSVs: work/eval/field_accuracy_b4.csv, comparisons_b4.csv.
- **Model setup = one screen (ModelSetupView):** what the model is, HAI-DEF terms summary, the §3.2 use restrictions
  as in-app terms (binding on agreement), the full Terms of Use and the Prohibited Use Policy (English originals, bundled
  in Resources/Legal, CC BY 4.0 attribution), NOTICE text, and one button "同意并下载" (5 languages). Advanced fold:
  Hugging Face token (Keychain) + "从文件导入". Agreement stored with the terms version (2024-11-15) and time.
- **Mirror download (ModelDownloader + CohortCore ModelDistribution):** config Resources/model-distribution.json
  (schema cohort-atlas-model-distribution/1): parts (each < 2 GB when split; a single unsplit file may be larger and
  can use a direct `fileURL`, e.g. ModelScope), SHA-256 per part, mirrors tried in order (2 rounds) with fallback on
  HTTP errors / corrupt parts, HTTP Range resume of a partial part across pause / relaunch (part re-hashed on resume),
  parts appended to a joined file with crash-safe state, disk-space check, optional `configUpdateURL` (accepted only for
  the same model / parts). **Configured mirrors (2026-12-13 09:11): ModelScope, one unsplit file 4 692 606 976 bytes,
  SHA-256 559f7104cf562b26d201019879ab3f122b5566817915bdb3b86099c3e6f4d793 — primary
  modelscope.cn/models/anita202504/medgemma-2-e4b-it-litert-lm, fallback modelscope.cn/models/litert-community/… .**
  ModelScope ignores HTTP Range (answers 200 with the whole file), so `rangeResume: false` → BackgroundModelDownload:
  background URLSession (Wi-Fi only, continues while suspended / locked, relaunch via `.backgroundTask(.urlSession)`),
  failure → start over on the next mirror (2 rounds), then size + SHA-256 check before the file is moved into place.
  No pause for this path (Cancel discards); UI shows "需要 Wi‑Fi、约 4.7 GB". The Range/parts path stays for future
  split mirrors. tools/split_model.py prepares parts + config + NOTICE + terms copies
  (nothing uploaded). work/apply_mirror.py writes a single-file mirror from work/model-mirror.json.
- **Model metrics:** MedGemmaEngine turns on LiteRT-LM benchmark info (ExperimentalFlags.enableBenchmark) →
  prefill / decode tokens and tokens / s per call, time to first token; load time; memory (os_proc_available_memory
  before, phys_footprint after and peak). Stored on ExtractionRun.modelMetrics (migration v5_model_metrics), shown in
  Evaluation (per run + summary) and exported in document_latency.csv (model_load_s, prefill/decode tokens and tok/s,
  ttft, memory, error kind). Settings → "在本机测试模型": loads, answers a fixed synthetic prompt, shows load time /
  ttft / tok/s / memory / errors; exported as device_test.csv. Errors are classified (ModelErrorKind: memory,
  entitlement, modelFile, runtime, terminatedDuringLoad, other) into sentences; a load that ends with iOS killing the
  app is detected on the next launch from a marker.
- **Entitlement:** com.apple.developer.kernel.extended-virtual-addressing added (with increased-memory-limit);
  fastlane enables EXTENDED_VIRTUAL_ADDRESSING on the App ID and regenerates the profile when a capability was added.
- **Signing note (b4):** the App Store Connect API cannot create EXTENDED_VIRTUAL_ADDRESSING (nor INCREASED_MEMORY_LIMIT) —
  attempt 1 of the b4 run failed with "profile doesn't include Extended Virtual Addressing". Fixed once by hand in the
  developer portal (EVA checked on App ID com.oioiacademy.cohortatlas; the invalidated App Store profile deleted so sigh
  recreated it under the same name). Fastfile (e5812c4) now only creates Data Protection via the API, warns about the
  portal-only ones, deletes an invalidated profile of that name, and signs with the name sigh returns. Any future
  capability change: portal first.
- First 80be6a4 CI run hung in the simulator test step (runner lost, no logs) and was cancelled; the d2c6358 re-run passed.
- Swift 6 warning ReviewViews.swift:126 fixed (`nonisolated static let sideBySideWidth`).
- Tests: core 105 on Linux (B4Tests: two-column split, header-less fallback, two-digit values, qualitative / "--",
  units, per-page specimen, SaO2, evaluator alignment, ModelDistribution / MirrorRotation / error kinds / metrics;
  B4StoreTests: v5 migration + metrics round trip + CSV).

## b3 (P0 finish, 2026-12-13) — TestFlight 1.0.0 (3), see top

- **MedGemma 2 E4B on device (LiteRT-LM v0.20.1 Swift package, product LiteRTLM, prebuilt CLiteRTLM.xcframework
  ios-arm64 + ios-arm64-simulator).** Compiled into TestFlight builds (`COHORT_MEDGEMMA=YES xcodegen generate` includes
  `project-medgemma.yml`); CI job `ios-medgemma` builds the device app with it. The Intel CI host keeps simulator tests
  without it (no x86_64 simulator slice). Resolve with `GIT_LFS_SKIP_SMUDGE=1`.
  `MedGemmaEngine` (actor): EngineConfig(.gpu, maxNumTokens 8192) → per page-chunk (≤ 4 500 chars) a facts prompt
  (`ModelFacts`, prompt version medgemma-facts-1) with constrained JSON decoding (`ResponseFormat.json`, falls back to
  free text), thinking off, ≤ 1 500 answer tokens; then the research-field prompt (`LLMExtraction`).
  Output: diagnoses / procedures / medications (dose, route, frequency) / allergies (new `ClinicalEventKind.allergy`;
  negated allergy statements dropped) + corrections of rule-read lab rows (OCR literal kept in `valueRaw`,
  method = model, ruleVersion `lab-parser-2+medgemma-facts-1`). Evidence must be found in the document (else
  confidence ≤ 0.3); the evidence line gives page + highlight box; everything lands **pending review**.
  Settings: HAI-DEF terms acknowledgement toggle, HF token in Keychain (this device only), download with progress,
  pause / resume (resume data survives relaunch), import from Files, ≥ 11 × 10⁹ bytes RAM gate (else rules only with an
  explanation), model file excluded from backup (protection: until first unlock). **Never run on a device yet**: load
  time, memory, tokens/s and answer quality unmeasured; Increased Memory Limit entitlement present, Extended Virtual
  Addressing not requested.
- **Evaluation (new section 评测, docs/evaluation.md).** Every extraction stores an `ExtractionRun` (migration
  `v4_evaluation`): read / rules / model / total seconds, pages, text source, engine, model status, and the output frozen
  before review. Reference = reviewer (accept = exact, edit = corrected, added by hand = missed, reject = added;
  documents with pending items excluded) or an imported gold-standard JSON (canonical schema, or the synthetic set's
  per-document `mentions` files; matched by SHA-256 or file name). Per-field precision / recall / F1, differences list,
  latency mean / median / P90 / per page; CSV zip (field_accuracy, comparisons, document_latency). Review screen: “补录漏提取”
  (missed lab / event). Demo project: “添加合成评测样本” loads 18 bundled synthetic PDFs (SYN-001, SYN-008, SYN-011) +
  gold standard.
- **Synthetic set, OCR + rules (Linux harness `SyntheticEvalTests`, text-layer PDFs only — 220 of 328; the 108
  scans need Apple Vision OCR and were not run):** all fact types: precision 0.83, recall 0.20 (narrative vitals /
  observations are not a rules target: 4 008 missed). Lab rows on lab reports: exact 1 371, corrected 59, missed 770,
  added 104 → **precision 0.89, recall 0.62**. Main misses: two-column CBC / chemistry tables; corrected: units like
  “mg/L FEU”, T-SPOT “SFCs/2.5×10^5 PBMC”, some 李凡他 qualitative results; ~20 ms per document for rules.
- **Date shift on import (P1 pulled in).** `Project.dateShiftPolicy` (new projects: applyOnImport; existing projects
  migrated as alreadyShifted; demo: alreadyShifted). Extraction output, spreadsheet date / datetime fields, admissions /
  ward stays import move by the patient's private `dateShiftDays`; the review screen shows the shift, the lab editor
  explains which dates it shows. New-project sheet asks for the policy.
- **UI:** QC shows readable sentences in 5 languages (`QCExplain` → `qc.msg.*`, field and code labels filled in);
  iPad/Mac: sidebar + one wide area (pages full width, list sections list | detail; review focus hides the list);
  original-PDF view fits the width (also in the iPhone sheet), zooms narrow highlights up to 2.2× and centres the line,
  stronger highlight with an accent frame; events from the model highlight their source line too; first-launch screen
  keeps the “我已了解” toggle and stays open on a language switch (sheet + state moved outside the language rebuild).
- **Rules:** report footers (“第 1 页 / 共 2 页”) are no longer read as lab rows; a lab report's 临床诊断 is not a
  diagnosis; a diagnosis ends at the next “label:” on the line.
- Tests: core 89 on Linux (incl. B3Tests, B3StoreTests; synthetic harness skipped unless SYNTH_* set); hosted tests
  add QC strings in every language, highlight zoom, bundled synthetic sample.

## Verified here (Linux, Swift 6.2.1)

- `Packages/CohortCore`: `swift test` → **72/72 pass on CI core-linux (2026-12-13, 4a7eb41)**; earlier 68/68 locally (incl. MimicAlignmentTests, MimicStoreTests, StayTests,
  StayStoreTests), Swift 6 language mode, no warnings. Last Linux run 2026-12-12 10:31 CST.
  (Toolchain: Swift 6.2.1 **aarch64** Debian 12 tarball; /tmp had < 1 GB free, so it was unpacked under the project's
  `work/` and removed afterwards — reinstall before the next Linux run.)
- GRDB 7.12.1 builds and runs on Linux; migrations, repository, audit log, freeze, on-disk DB tested.
- XLSX reader/writer/refill checked externally with openpyxl: refilled 补录模板 opens, 8 drop-down validations intact,
  values land under the 必填/建议 hint row; new workbooks open without style warnings.
- String Catalog: 448 keys × 5 languages (zh-Hans, en, ja, de, zh-Hant), `build_strings.py --check` passes
  (every key used in Swift exists, placeholders match, L()/LF() usage consistent).
- All app Swift files pass `swiftc -parse` (syntax only), incl. the new `Features/Patients/StayViews.swift`.

## Verified on macOS CI (2026-12-12, Xcode 26.6, macos-26 image)

- App target builds (Debug simulator iPhone + generic iOS Simulator for iPad, Release device archive), Swift 6 language
  mode, strict concurrency complete. Hosted tests 3/3 pass (string bundles, demo PDF → PDFKit → rule engine, backup
  exclusion). core-linux job: 68/68.
- Fixes needed for the first compile: CohortCore `Observation` → `ClinicalObservation` (the type shadowed the
  `Observation` module, so every `@Observable` macro expansion failed; DB table name stays `observation`);
  `CohortCore.Table` explicit (SwiftUI.Table); VisionKit scanner coordinator `@preconcurrency` delegate;
  `Section { } header: { } footer: { }` in the lab editor; two slow-to-type-check expressions split; hosted test
  methods `@MainActor`. CI: SwiftPM resolve into build/SourcePackages with retries (runner cache flake), XcodeGen from
  the release zip.
- First launch: FirstRunView sheet (acknowledge toggle) → "Start with demo" calls `installDemo` and selects the demo
  project (code path reviewed; not yet tapped through on a device).

## NOT verified yet

- Nothing tapped through on a real device or simulator UI yet.
- Liquid Glass (`glassEffect`, iOS 26 SDK), PDFKit line boxes, Vision OCR quality on real Chinese reports, VisionKit
  scanner, file importers, layout on iPhone / iPad / Mac — all unseen.
- MedGemma: compiles and links in the device build (b3); never run on a device.

## Architecture

- **CohortCore (pure Swift):** fact layer (Patient with study code + per-patient date shift, Encounter, Document,
  Specimen, LabItem d_labitems-style dictionary with synonyms/LOINC, LabResult with comparator/ref range/flag/source
  page+box/method/confidence/verifier, ClinicalEvent for diagnosis / medication / procedure / pathology / follow-up —
  one table with a `kind`, typed `detail`); research layer (FieldDefinition with stable key + numeric Field ID,
  coding tables, 4 missing codes ND/NR/NA/UV = −91…−94, instances + array slots, DerivationRule, AuditEntry,
  DatasetVersion with content hash + changelog, ExportRecipe).
- **CohortStore (GRDB 7):** explicit schema + migration v1, foreign keys, one value per patient×field×instance×slot,
  every research write audited, manual/edited values never overwritten by derivation or extraction.
  GRDB over SwiftData: relational fact tables with indices, SQL-scale analysis, deterministic Linux tests, no implicit
  CloudKit (5.1.3(ii)).
- **Storage:** `Application Support/CohortAtlas` — excluded from backup, NSFileProtectionComplete (also the
  entitlement default). Exports are written to a protected temp folder, latest only.
- **Pipeline:** PDFKit text layer per line with boxes → Vision OCR (zh-Hans, zh-Hant, en) where the layer is missing →
  RowAssembler → Deidentifier.scrub → RuleEngine (lab rows, diagnosis lists, thoracentesis, cytology) → pending facts
  → review → derivations.
- **App:** NavigationSplitView 3 columns (projects & sections → list → detail), collapses to a stack on iPhone.
  In-app language switch (follow system + 5), Dynamic Type capped at xxLarge, one accent (#1F5C78 / #6FB3D2),
  SF Mono tabular numbers, hairline cards, glass only on bars.

## Date-only facts → admission (rule `stay.dateOnly` v1, added 2026-12-13, commit 4a7eb41)

- Facts whose time precision is `.day` (height / weight / scores / drainage recorded as a date, stored at 00:00 UTC) are
  placed by **calendar day**: they belong to an admission when their date is any day from admit day to discharge day
  inclusive (an admission at 00:40 no longer excludes a weight dated that day), and to the ward stay whose days include it.
  All other precisions (minute / hour / month / unknown, and nil) keep the strict timestamp rule.
- **Tie-break on a shared day** (discharge day = next admit day, or a ward-transfer day): the admission / stay that
  **begins latest — the one starting that day — wins** (date-only entries on such days are typically 入院/转入 assessments;
  matches the existing "overlapping stays → most recent transfer" rule). Equal starts → id order (deterministic).
  If no admission covers the day but a stay does (stay outside its admission), that stay and its admission are used.
- Code: `StayResolver.resolve(patientId:at:precision:)` / `resolveDay`; `StayAssignment` passes each fact's precision
  (lab `timelinePrecision`, event `startPrecision`, observation `timePrecision`, document `documentDatePrecision`);
  export placement uses `FieldValue.timePrecision`. QC `outsideStay` no longer flags such facts (demo height/weight clean).
  Rule text in the codebook (`encounter_id`, `stay_id`) and in the export README (admission / stay rows).
- Tests: `DateOnlyStayTests` (4) → core 72/72 on CI core-linux.

## Ward stays / transfers (added 2026-12-12, MIMIC-IV `transfers` model)

- **Model:** `Encounter` stays the hospital admission (hadm). New `Transfer` (ward stay): id, encounterId, patientId,
  department, careUnitType (ward / icu / ed / or / other — inferred from the name, e.g. 重症医学科 / RICU / 監護 → icu,
  呼吸与危重症医学科 → ward), inAt, outAt (nil = until next transfer → discharge → open), sourceDocumentId, method.
  `LabResult`, `ClinicalEvent`, `Document` got `transferId`; `Document` got `documentDate` (clinical date).
- **Migration `v2_transfers`:** `transfer` table (FK encounter cascade, index patientId+inAt), `transferId` columns
  (FK set null) on labResult / clinicalEvent / document, `document.documentDate`, `derivationRule.scope` + `stayMeasure`.
  Tested from a real v1 database.
- **Auto-assign (`StayAssignment`, `StayResolver`):** every dated fact (lab sample time → report time, event start,
  document date) resolves by time to admission + stay. Stays are half-open [in, out); the last stay of an admission
  is closed at discharge. Outside every stay → no transferId; outside every admission → no encounterId (unassigned).
  Hand-entered facts (method manual) keep their admission link; a mismatch is reported, not overwritten. Undated
  facts and patients without dated admissions are left untouched. The repository re-places a patient's facts on
  every stay/encounter save/delete, extraction, event add/edit, document add/update; `assignFactsToStays(projectId:)`
  re-runs it for a project. Extraction sets a report's `documentDate` to its earliest sample time.
- **Store APIs:** `saveEncounter`, `deleteEncounter`, `saveTransfer` (validates same patient, out ≥ in),
  `deleteTransfer`, `encounters(patientId:)`, `transfers(patientId:)`, `facts(transferId:)`, `patientTimeline(patientId:)`,
  `assignFactsToStays`; all audited. `ProjectSnapshot.transfers`.
- **QC:** `outsideStay` (dated fact of a patient with stays in no stay; detail says outside admission or in a gap),
  `stayConflict` (manual link ≠ time), `stayTiming` (out before in, overlap, outside the admission). Patients without
  any transfer raise nothing (legacy data stays quiet).
- **Timeline:** `PatientTimeline` (encounters → stays → facts, plus outside-stay / unassigned / conflicts / undated,
  ICU summary, LOS). Patient page: one section per admission, each ward stay folds open to its facts; add / edit /
  delete admissions and stays (UTC wall-clock pickers, care unit auto-inferred). Replaces the old flat timeline.
- **Derivation:** anchor `icuAdmission`; rule `scope` = during ICU stay / first N h of first ICU admission
  ([in, in+N h)) / during department X (内科=科, 病区 numbers dropped, containment match); `stayMeasure` =
  ICU admitted (1/0), number of ICU stays, ICU LOS days (sum; NA when never in ICU; no value while an ICU stay is open
  or when the patient has no stays). Rule editor + summaries localised; "add admission / ICU variable" on non-lab fields.
  Template `StudyTemplates.stayVariables` (icu_admitted, icu_stay_count, icu_los_days, crp_icu_24h_max,
  wbc_resp_first).
- **Export:** new row levels `widePerEncounter` (one row per admission: seq, id, kind, dates, LOS, stays, ICU stays,
  ICU days) and `widePerStay` (one row per stay: department, care unit, in/out, hours, is_icu); per-patient stays the
  existing wide table. Fields with a rule are re-derived inside each row's interval (anchor dropped, nearest → first,
  stay scope kept, ICU measures count ICU stays starting in the interval); other fields repeat the patient-level
  value. README documents this.
- **Demo:** every admission has a 呼吸科 stay; patients 1, 5, 9, 13, 17, 21 go 急诊 → 呼吸科 → ICU → 呼吸科 after the
  index thoracentesis (CRP / WBC inside the ICU stay); patients 6, 12, 18, 24 have an earlier admission (12's with a
  RICU stay). Separate RNG, so the Wang-score data are unchanged. Some pre-admission serum CEA samples show up as
  `outsideStay` in QC on purpose.
- **Not done:** extracting transfers from discharge-summary text is not built (spreadsheet import and the document-date
  editor were added with the MIMIC alignment below).

## MIMIC-IV alignment (added 2026-12-12, migration `v3_mimic_alignment`; spec ../mimic-alignment.md §3.1)

- **P0-1 raw value + kind:** `labResult.valueRaw` (literal as printed) + `valueKind` (numeric / censored / ordinal /
  qualitative / titer / text); `ResultValueParser` keeps comparator, titre (1:320) and grade (++/+++) parts.
- **P0-2 time semantics:** precision columns (minute / hour / day / month / unknown) on lab results, events, documents,
  encounters, transfers, specimens; `receivedAt`, `document.signedAt`; date-only legacy times back-filled as `day`.
  Derivation honours precision (optional `excludeImpreciseTimes`); export recipes have a **prediction cut-off** by report
  time (known-by) to avoid leakage; `fieldValue` records factTime / timeBasis / timePrecision.
- **P0-3 specimen = report:** one parsed report = one specimen with hashed `reportNo`, priority, orderDept,
  received/reported times; re-importing the same report is not duplicated.
- **P0-4 item dictionary + observations:** `labItem.domain / valueType / deprecatedBy / mappingSource`; new
  `observation` table (vitals, measurements, scores, daily drainage…) on the timeline and in stays; temperature moved
  from the lab dictionary to observation item 910001.
- **P0-5 outcomes:** encounter admitSource / admitType / dischargeDisposition (incl. 自动出院) / deathAt /
  inHospitalDeath; patient deathDate / deathSource / lastKnownAliveDate; outcome QC; derivations in-hospital death,
  discharge against advice, hospital LOS.
- **P0-6 transfers:** ICU episodes merge contiguous ICU transfers with the gap as a rule parameter (`icuMergeGapHours`);
  hour windows around ICU admission; transfer import from spreadsheet columns.
- **P0-7 provenance:** unified provenance columns on every fact table; `reviewer` table, `verifiedBy` = reviewer id.
- **P0-8 item ids:** built-in labs 900001+, observations 910001+, user items 990001+ (`ItemIDs.migrate` maps the old
  50001… ids); optional `mimicItemId` only where mimic-code maps the same fluid + analyte.
- **P0-9 versioned derivations:** rule `ruleKey` / `version` / `definitionText` / `reference` / hour windows /
  `supersedes`; values stamped with rule key + version; release `metadataJSON` (app, dictionary, rules, row counts).
- **P1-2 (partial):** `transfer.serviceDepartment` separates the responsible service from the bed unit (borrowed beds);
  department scopes match on the service.
- Upgrade from a v2 database tested (`testUpgradeFromV2DatabaseMigratesEverything`). Demo carries specimens,
  observations and outcomes.

## Open items

- Not built yet from mimic-alignment.md: 30/90-day mortality and admission-age derivations, Light criteria pairing,
  P1-1 microbiology, P1-3 orders/administration, P1-4 typed diagnoses + ICD dictionary, P1-5 document versions,
  P1-6 fact-layer snapshot hash.
- Native review of ja / de / zh-Hant strings; real app icon; privacy/support pages; account type decision for 5.1.1(ix).

## Done (P0 scope)

Projects (empty / Wang-score template / bundled 补录模板 dictionary) · first-run notice with ethics acknowledgement ·
import xlsx/csv with identifier-column detection and mapping review · field dictionary import (template JSON from
`work/deid/field_dictionary.json`, generic JSON, REDCap CSV) · variable catalog + field page (definition, unit, coding
table with counts, missing codes, completeness, patients lacking, derivation rule editor) · missing dashboard
(worth = weight × gap × fillability) · admissions & ward stays (see above) · documents (Files, camera scan, demo PDFs) · extraction · review (page left with
highlight, values right, low confidence first, accept / edit / reject / mark missing, set index event, accept all
high-confidence, synonym learning) · QC (range, plausibility, coding, type, logic, temporal, duplicate conflicts, unit,
low confidence) · versions + audit log · export (wide per patient / per instance / long; CSV, XLSX with codebook +
missing sheets, REDCap dictionary + import CSV; codebook.csv/.md, README with version id + ethics ref, read_data.R,
read_data.py, missing_report.csv, recipe.json; saved recipes with time-rule overrides; frozen-version exports;
refill of the original Excel template) · demo mode (24 synthetic patients, 3 synthetic lab-report PDFs) · settings
(language, reviewer, model manager, demo, privacy).

## Stubbed / limited

- **MedGemma:** compiled into TestFlight builds since b3 (LiteRT-LM v0.20.1, "Early Preview"); HF repo is **gated** →
  user's own token or Files import. Output validated and always pending review. Not run or evaluated on a device yet.
- **Legacy .xls** (some hospital master tables are .xls) is not read: the app asks to save as .xlsx/.csv. The 总表 has a 3-row header —
  the auto header detector picks one row; check the mapping screen on the real file.
- Unlabelled personal names inside narrative text are not detectable by rules (labelled ones, ID numbers and phones are).
- Date shifting: applied on import since b3 (project policy); facts stored before b3 are not shifted retroactively.
- Not in P0 (per proposal): Parquet, OMOP CDM, department spaces / invite codes / E2E sync, field-dictionary editor
  UI beyond rule editing, template library, patient timeline charts. Lab dictionary LOINC filled only for unambiguous
  serum items.
- App icon is a clean placeholder (table glyph); zh-Hant is OpenCC s2t + fixes; ja/de are my translations — both need
  native review. Privacy/support URLs: https://2023anita.github.io/oioi-cohort-atlas-ios/privacy.html and /support.html (GitHub Pages; Settings links switched in b14 / build 11).

## Steps to TestFlight

1. ~~Create the GitHub repo; add the 6 secrets.~~ Done (public repo oioi-cohort-atlas-ios).
2. ~~First CI run: fix compile errors until build + hosted tests are green.~~ Done 2026-12-12.
3. Developer portal: App ID `com.oioiacademy.cohortatlas` with **Data Protection (Complete)** and **Increased Memory
   Limit** (fastlane tries to enable both). App Store Connect: create the app record (Productivity).
4. Decide account type for 5.1.1(ix) (organisation vs. individual + non-clinical positioning); publish privacy/support pages.
5. Device check: demo flow, real PDF text layer, OCR on 20–30 de-identified reports, iPad split view, Mac.
6. ~~Tag `ios-v1.0.0-b1` → TestFlight internal only.~~ Done: 1.0.0 (1) VALID, Ready to Test. ~~b2~~ Done 2026-12-13: 1.0.0 (2)
   VALID (run 49028832449; status run 49031387247). Next build: tag ios-v1.0.0-b3 (build number = run number of ios-testflight.yml).
7. Optional: enable LiteRT-LM, measure on a 12 GB device, evaluate accuracy before turning the model on.

## Release setup progress — internal TestFlight only, no review submission

- **GitHub (current):** PUBLIC repo https://github.com/2023Anita/oioi-cohort-atlas-ios (created 2026-12-12 ~19:30 CST so
  Actions run free). History starts from one clean commit (660d455); everything in it is synthetic. Actions allowed,
  workflow permissions read/write, 6 secrets (ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8, IOS_DIST_P12_A/B,
  IOS_DIST_P12_PASSWORD; filled from the vault, never displayed). Local remote `origin` = this repo.
- **Old private repo** https://github.com/2023Anita/oioi-cohort-atlas (local remote `old-private`): left as is, main
  force-pushed to the same clean commit, but GitHub still serves the replaced commits by SHA (3426cfd / fceeae7 /
  d270cef contained the original hospital supplement template). Keep it private; archive or delete it once the user
  decides. Never make it public.
- **Scrub before publishing (2026-12-12):** supplement template fixture rewritten in place (institution name, real
  master-table column letters/headers and the centre example removed; sheets, inline strings, header/hint rows and 8
  drop-down validations kept); field dictionary JSON (bundled + fixture) generic; centre example `CS` → `C01` in strings
  and tests; synthetic master table and the scrub test use ID numbers with the non-existent region 999999 (valid
  checksum); no hospital names, real IDs or phone numbers anywhere (fixtures unzipped and grepped). LICENSE (MIT, code)
  + ART_LICENSE.md (icon, OiOi marks and capybara reserved; all data synthetic).
- **Apple:** App ID com.oioiacademy.cohortatlas (portal id 2P98QSLT5D) with Data Protection = Complete + Increased
  Memory Limit. ASC app "OiOi Cohort Atlas", **Apple ID 6846394040**, SKU oioi-cohort-atlas, primary language
  Chinese (Simplified), category Productivity, 1.0 Prepare for Submission (nothing else filled).
- **CI / TestFlight (2026-12-12):** CI run on b6b9780 green. Tag `ios-v1.0.0-b1` → ios-testflight.yml run 48974587964
  → **1.0.0 (1)** uploaded 20:55 CST; testflight-status (run 48976889102): processing **VALID**, internal
  **IN_BETA_TESTING**, in group "Internal" (created by the workflow, all builds) with tester 524607986@qq.com.
  External state READY_FOR_BETA_SUBMISSION only means nothing was submitted — do not submit.
- **b2 (2026-12-13):** CI run on 4a7eb41 green (core-linux 72/72, strings, ios app + 3 hosted tests + iPad build). Tag
  `ios-v1.0.0-b2` → run 49028832449 → **1.0.0 (2)** uploaded 05:55 CST → VALID, IN_BETA_TESTING, in group "Internal".
  Demo guide video (iPhone, demo-video run 48988055520 recorded on 0088083): work/demo/cohort-atlas-guide.mp4, 320.5 s, 6.5 MB.


- UI test `B7UITests.testCohortSearchAddConditionAndSave` is skipped on iPhone (CI simulator timed out evaluating UI queries on the long cohort editor list in two runs); it runs on iPad and the flow is covered by hosted B7FlowTests.
