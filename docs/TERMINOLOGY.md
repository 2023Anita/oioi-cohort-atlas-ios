# 术语统一表 · Terminology (b11)

Generated from `tools/strings_table.py` (zh-Hant from `strings_zh_hant.json`). The same thing has the same word on every screen;
`tools/build_strings.py --check` fails when the paired keys in `SAME_TERM` differ in any language.

“事实 / fact” is the internal name for an extracted lab value, event or observation; the UI shows the specific word (化验 / 事件 / 观察记录) instead.

| 概念 | key | zh-Hans | en | ja | de | zh-Hant |
|---|---|---|---|---|---|---|
| 项目 / project | `projects.title` | 项目 | Projects | プロジェクト | Projekte | 項目 |
| 患者 / patient | `section.patients` | 患者 | Patients | 患者 | Patienten | 患者 |
| 文档 / document | `section.documents` | 文档 | Documents | 文書 | Dokumente | 文檔 |
| 变量（目录） / variable | `section.fields` | 变量目录 | Variable catalog | 変数カタログ | Variablenkatalog | 變量目錄 |
| 变量（搜索） / variable | `search.kind.variable` | 变量 | Variables | 変数 | Variablen | 變量 |
| 核对 / review | `section.review` | 核对 | Review | 確認 | Prüfung | 核對 |
| 确认 / accept | `review.accept` | 确认 | Accept | 承認 | Übernehmen | 確認 |
| 修改 / edit | `review.edit` | 修改 | Edit | 修正 | Ändern | 修改 |
| 不采用 / reject | `review.reject` | 不采用 | Reject | 採用しない | Verwerfen | 不採用 |
| 缺失 / missing | `section.missing` | 缺失 | Missing data | 欠測 | Fehlende Daten | 缺失 |
| 质控 / QC | `section.qc` | 质控 | Quality control | 品質管理 | Qualitätskontrolle | 品管 |
| 队列检索 / cohort search | `section.cohort` | 队列检索 | Cohort search | コホート検索 | Kohortensuche | 隊列檢索 |
| 版本 / version | `section.versions` | 版本 | Versions | バージョン | Versionen | 版本 |
| 导出 / export | `section.export` | 导出 | Export | 書き出し | Export | 匯出 |
| 协作 / sharing (含多中心) | `section.sharing` | 协作 | Sharing | 共有 | Zusammenarbeit | 協作 |
| 评测 / evaluation | `section.evaluation` | 评测 | Evaluation | 評価 | Evaluation | 評測 |
| 收集 | `group.collect` | 收集 | Collect | 収集 | Erfassen | 收集 |
| 整理 | `group.organize` | 整理 | Curate | 整理 | Aufbereiten | 整理 |
| 分析 | `group.analyze` | 分析 | Analyze | 分析 | Analysieren | 分析 |
| 发布 | `group.publish` | 发布 | Publish | 公開 | Veröffentlichen | 發佈 |
| 下一步 | `next.title` | 下一步 | Next steps | 次にやること | Nächste Schritte | 下一步 |
| 撤销 / undo | `undo.action` | 撤销 | Undo | 取り消す | Widerrufen | 撤銷 |
| 设置 / settings | `settings.title` | 设置 | Settings | 設定 | Einstellungen | 設定 |

Sidebar order (b11): 概览 → 收集（患者、文档）→ 整理（核对、缺失、质控、评测）→ 分析（队列检索、变量目录）→ 发布（版本、导出、协作）→ 设置。

b12 (身份对照表):

| 概念 | key | zh-Hans | en | ja | de | zh-Hant |
|---|---|---|---|---|---|---|
| 身份对照表 / identity link table | `identity.title` | 身份对照表 | Identity link table | 本人照合表 | Identitätsabgleich | 身份對照表 |
| 身份对照（患者页） | `identity.status.title` | 身份对照 | Identity link | 本人照合 | Identitätsabgleich | 身份對照 |
| 身份管理员 / identity admin | `identity.section.admins` | 身份管理员 | Identity admins | 本人照合の管理者 | Identitätsverwalter | 身份管理員 |
| 恢复（文件 + 码）/ recovery | `identity.section.recovery` | 恢复文件 + 恢复码 | Recovery file + code | 復元ファイル＋復元コード | Wiederherstellungsdatei + Code | 恢復文件 + 恢復碼 |
| 恢复码 / recovery code | `identity.restore.code` | 恢复码 | Recovery code | 復元コード | Wiederherstellungscode | 恢復碼 |
| 通过住院号指纹自动归档 | `identity.autoFiled.admissionNumber` | 通过住院号指纹自动归档 | Filed automatically by admission-number fingerprint | 入院番号の指紋で自動振り分け | Per Aufnahmenummer-Fingerabdruck automatisch zugeordnet | 通過住院號指紋自動歸檔 |
| 通过身份指纹自动归档 | `identity.autoFiled.identity` | 通过身份指纹自动归档 | Filed automatically by identity fingerprint | 本人の指紋で自動振り分け | Per Identitäts-Fingerabdruck automatisch zugeordnet | 通過身份指紋自動歸檔 |
| 待确认的住院 | `identity.admission.header` | 待确认的住院 | Admissions to confirm | 確認待ちの入院 | Zu bestätigende Aufnahmen | 待確認的住院 |
| 新建患者 | `identity.newPatient` | 新建患者 | New patient | 新しい患者 | Neuer Patient | 新建患者 |
| 销毁对照表 | `identity.destroy.button` | 销毁对照表 | Destroy the table | 照合表を破棄 | Tabelle vernichten | 銷燬對照表 |

“指纹 / fingerprint” = keyed HMAC of an identity value; the UI never shows a fingerprint or an identity value. 待归档 keeps its b10 words (Inbox · 未振り分け · Eingang).
