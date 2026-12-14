#!/usr/bin/env python3
# Builds appstore/metadata.json for OiOi Cohort Atlas 1.0.0 (4 store locales) and checks Apple's length limits.
import json, os
HERE = os.path.dirname(os.path.abspath(__file__))

L = {}
L["en-US"] = dict(
 name="OiOi Cohort Atlas",
 subtitle="Research data from PDF records",
 promotionalText="Turn de-identified records and lab reports into a clean, versioned research dataset — on your iPhone or iPad, offline, with the source page beside every value.",
 keywords="cohort,research,dataset,REDCap,codebook,clinical,lab report,OCR,de-identify,offline,study,CRF",
 description="""OiOi Cohort Atlas helps clinical research teams turn medical records and lab reports into a clean, versioned research dataset — entirely on iPhone or iPad, without an account or a server.

FROM PDF TO DATASET
• Import PDFs, photos or scans. Lab items, values, units and reference ranges are read on the device (PDF text layer and Apple's on-device text recognition).
• Optional on-device AI extraction: download an open-weight model once (about 4.7 GB) and it runs fully offline.
• Review with the original page beside the values, lowest confidence first. Accept, correct or mark missing in one tap; every change goes to the audit log.

A RESEARCH-GRADE CATALOG
• Variable catalog with stable field IDs, units, coding tables and missing codes (not done / not recorded / not applicable / unverifiable).
• Start from templates or import an existing spreadsheet; identifier columns are detected and never stored.
• Derived variables with time rules, for example the nearest value within ±3 days of a procedure.
• Missing-data dashboard and quality checks: ranges, codes, logic, time order, conflicting duplicates.

REPRODUCIBLE EXPORTS
• Freeze versions with a content hash and changelog; a pre-freeze check shows what is still unreviewed.
• Export wide or long tables, Excel or REDCap, with codebook, R and Python readers and a missing-data report. Reviewed values only by default.

PRIVACY BY DESIGN
• Identifiers are removed before storage; patients appear under study codes and dates can be shifted per patient.
• Several admissions of the same patient are filed automatically using encrypted fingerprints only.
• Data stays on the device, protected by iOS Data Protection; optional Face ID app lock; encrypted library backups with a recovery code.
• Department spaces: members exchange end-to-end encrypted packages directly between devices (AirDrop, Files or nearby sync) — redacted PDF copies only, no server.
• The developer collects no data.

IMPORTANT
OiOi Cohort Atlas is a research-data organisation tool. It is not a medical device: it does not diagnose, treat or monitor any condition and gives no medical advice. Use real records only with your institution's ethics approval.

Try it with the built-in synthetic demo project — no real data needed.""")

L["zh-Hans"] = dict(
 name="队列图谱 · OiOi Cohort Atlas",
 subtitle="病历PDF变科研数据，全程本机",
 promotionalText="把去标识的病历和化验单整理成干净、可追溯版本的科研数据集——在 iPhone 或 iPad 上离线完成，每个数值都能对照原文。",
 keywords="科研,队列,数据库,病历,化验单,临床研究,REDCap,数据字典,去标识,离线,OCR,CRF,统计",
 description="""队列图谱帮助临床科研团队把病历和化验单整理成干净、带版本的科研数据集——全部在 iPhone 或 iPad 上完成，无需账号，不经服务器。

从 PDF 到数据集
• 导入 PDF、照片或扫描件，本机读取化验项目、数值、单位和参考范围（PDF 文字层 + 系统自带的本机文字识别）。
• 可选本机 AI 抽取：一次下载开源权重模型（约 4.7 GB），之后完全离线运行。
• 核对时原文在左、字段在右，置信度最低的排在最前；一键确认、修改或标记缺失，每次改动都记入审计日志。

科研级变量字典
• 变量字典：稳定的字段编号、单位、编码表和缺失码（未做 / 未记录 / 不适用 / 无法核实）。
• 从模板开始，或导入已有表格；自动识别身份信息列且从不保存。
• 带时间规则的派生变量，例如手术前后 ±3 天内最近的一次结果。
• 缺失数据看板与质控：范围、编码、逻辑、时间顺序、重复冲突。

可复现的导出
• 冻结版本并记录内容哈希和变更说明；冻结前检查会列出尚未核对的数量。
• 导出宽表或长表、Excel、REDCap，附数据字典、R / Python 读取脚本和缺失报告；默认只导出已核对的值。

隐私优先
• 入库前去除身份信息，患者以研究编号出现，日期可按患者平移。
• 同一患者的多次住院自动归档，只使用加密指纹。
• 数据只存本机，受 iOS 数据保护；可开启 Face ID 应用锁；整库加密备份，凭恢复码恢复。
• 科室协作：成员之间通过隔空投送、文件或附近同步直接交换端到端加密的数据包，只含遮盖版 PDF，不经服务器。
• 开发者不收集任何数据。

重要说明
队列图谱是科研数据整理工具，不是医疗器械：不做诊断、治疗或监测，不提供医疗建议。使用真实病历须经所在机构伦理批准。

内置合成数据演示项目，无需真实数据即可上手体验。""")

L["ja"] = dict(
 name="OiOi コホートアトラス",
 subtitle="診療記録PDFを研究データに",
 promotionalText="匿名化した診療記録や検査報告を、出典ページ付きのバージョン管理された研究データセットに。iPhone・iPad だけでオフライン完結。",
 keywords="臨床研究,コホート,データベース,検査,カルテ,REDCap,コードブック,匿名化,OCR,オフライン,CRF,統計",
 description="""OiOi コホートアトラスは、診療記録や検査報告を、整った・バージョン管理された研究データセットに変える臨床研究チーム向けツールです。iPhone・iPad だけで完結し、アカウントもサーバーも不要です。

PDF からデータセットへ
• PDF・写真・スキャンを読み込み、検査項目・値・単位・基準範囲を端末内で読み取ります（PDF テキスト層と iOS の端末内文字認識）。
• オプションの端末内 AI 抽出：オープンウェイトのモデル（約 4.7 GB）を一度ダウンロードすれば完全オフラインで動作します。
• 元のページを横に表示して確認。信頼度の低いものから順に、ワンタップで承認・修正・欠測指定。すべての変更は監査ログに記録されます。

研究品質の変数カタログ
• 安定したフィールド ID、単位、コード表、欠測コード（未実施 / 未記録 / 該当なし / 確認不能）。
• テンプレートから開始、または既存の表を取り込み。個人識別列は自動検出され保存されません。
• 時間ルール付きの派生変数（例：手技前後 ±3 日以内で最も近い値）。
• 欠測ダッシュボードと品質チェック：範囲、コード、論理、時間順序、重複の矛盾。

再現可能な書き出し
• コンテンツハッシュと変更履歴付きでバージョンを凍結。凍結前チェックで未確認の件数を表示。
• 横長・縦長の表、Excel、REDCap 形式で書き出し。コードブック、R / Python 読み込みスクリプト、欠測レポート付き。既定では確認済みの値のみ。

プライバシー重視の設計
• 保存前に識別情報を削除。患者は研究 ID で表示され、日付は患者ごとにシフト可能。
• 同一患者の複数回の入院を、暗号化された指紋だけで自動的に紐付け。
• データは端末内に保存され iOS のデータ保護で暗号化。Face ID によるアプリロック、リカバリーコード付きの暗号化バックアップ。
• 部門スペース：メンバー同士が AirDrop・ファイル・近距離同期でエンドツーエンド暗号化パッケージを直接交換（墨消し版 PDF のみ、サーバー不要）。
• 開発者はデータを一切収集しません。

ご注意
本アプリは研究データ整理ツールであり、医療機器ではありません。診断・治療・モニタリングは行わず、医療上の助言も提供しません。実データの使用には所属機関の倫理承認が必要です。

内蔵の合成データのデモプロジェクトで、実データなしにお試しいただけます。""")

L["de-DE"] = dict(
 name="OiOi Cohort Atlas",
 subtitle="Studiendaten aus PDF-Befunden",
 promotionalText="Aus pseudonymisierten Befunden und Laborberichten einen sauberen, versionierten Forschungsdatensatz erstellen – offline auf iPhone oder iPad, mit Quelle zu jedem Wert.",
 keywords="Kohorte,Studie,Forschung,Datensatz,REDCap,Codebuch,Labor,Befund,OCR,offline,CRF,Pseudonym",
 description="""OiOi Cohort Atlas hilft klinischen Forschungsteams, Befunde und Laborberichte in einen sauberen, versionierten Forschungsdatensatz zu verwandeln – vollständig auf iPhone oder iPad, ohne Konto und ohne Server.

VOM PDF ZUM DATENSATZ
• PDFs, Fotos oder Scans importieren. Laborparameter, Werte, Einheiten und Referenzbereiche werden auf dem Gerät gelesen (PDF-Textebene und Apples Texterkennung auf dem Gerät).
• Optionale KI-Extraktion auf dem Gerät: ein Open-Weight-Modell einmal laden (ca. 4,7 GB), danach vollständig offline.
• Prüfen mit der Originalseite neben den Werten, niedrigste Konfidenz zuerst. Übernehmen, korrigieren oder als fehlend markieren mit einem Tipp; jede Änderung landet im Audit-Log.

VARIABLENKATALOG IN FORSCHUNGSQUALITÄT
• Stabile Feld-IDs, Einheiten, Codetabellen und Fehlwert-Codes (nicht erhoben / nicht dokumentiert / nicht zutreffend / nicht prüfbar).
• Mit Vorlagen starten oder eine vorhandene Tabelle importieren; Identifikationsspalten werden erkannt und nie gespeichert.
• Abgeleitete Variablen mit Zeitregeln, z. B. der nächstgelegene Wert innerhalb von ±3 Tagen um einen Eingriff.
• Fehlwert-Übersicht und Qualitätsprüfungen: Bereiche, Codes, Logik, zeitliche Reihenfolge, widersprüchliche Duplikate.

REPRODUZIERBARE EXPORTE
• Versionen mit Inhalts-Hash und Änderungsprotokoll einfrieren; eine Prüfung vor dem Einfrieren zeigt, was noch ungeprüft ist.
• Export als Wide- oder Long-Tabelle, Excel oder REDCap, mit Codebuch, R- und Python-Leseskripten und Fehlwertbericht. Standardmäßig nur geprüfte Werte.

DATENSCHUTZ VON ANFANG AN
• Identifikatoren werden vor dem Speichern entfernt; Patienten erscheinen unter Studiencodes, Datumsangaben lassen sich pro Patient verschieben.
• Mehrere Aufenthalte desselben Patienten werden automatisch zugeordnet – nur über verschlüsselte Fingerabdrücke.
• Daten bleiben auf dem Gerät, geschützt durch den iOS-Datenschutz; optionale App-Sperre mit Face ID; verschlüsselte Bibliotheks-Backups mit Wiederherstellungscode.
• Abteilungsbereiche: Mitglieder tauschen Ende-zu-Ende-verschlüsselte Pakete direkt zwischen Geräten aus (AirDrop, Dateien oder Nahbereichs-Sync) – nur geschwärzte PDF-Kopien, kein Server.
• Der Entwickler erhebt keine Daten.

WICHTIG
OiOi Cohort Atlas ist ein Werkzeug zur Organisation von Forschungsdaten und kein Medizinprodukt: Es stellt keine Diagnosen, behandelt oder überwacht keine Erkrankungen und gibt keine medizinischen Ratschläge. Echte Patientendaten nur mit Zustimmung der zuständigen Ethikkommission verwenden.

Mit dem integrierten synthetischen Demo-Projekt sofort ausprobieren – ganz ohne echte Daten.""")

REVIEW_NOTES = """No login, no account, no in-app purchases, no ads, no analytics, no server. Free.

WHAT THE APP IS: a research-data organisation tool for clinical research teams. It turns de-identified medical records and lab reports (PDF, photo, scan) into a structured research dataset (variable catalog, review against the source page, quality checks, frozen versions, exports with codebook). It is NOT a medical device: it gives no diagnosis, treatment or monitoring and no medical advice; the app says so on the first-run pages, in Settings and in every export. It does not recruit participants or collect data for the developer; researchers use it on data their own institution holds, under their ethics approval.

HOW TO REVIEW WITH SYNTHETIC DATA (no real data needed):
1. First launch: read the welcome pages (Next), switch on the acknowledgement toggle, tap "Try the demo (synthetic)". This loads a demo project with 24 synthetic patients (it can also be loaded later from Settings > Demo data > Load demo project).
2. Overview shows the next steps. Documents > + > "Add 3 demo lab reports" adds synthetic PDFs (marked SYNTHETIC on the page); then + > "Extract all new documents" (on-device, a few seconds, no model needed).
3. Review: open a report; the original page is shown beside the extracted values; Accept, Edit or mark missing. Tap a row to see the source line highlighted.
4. Missing data, Quality control, Versions (Freeze; a pre-freeze check appears), Export (build an export and share it).
5. Settings: language (5 languages), app lock (Face ID / passcode), Backup & restore, privacy.
Note: on a device without a passcode the app blocks importing REAL records (so iOS encrypts files); the demo project works regardless.

NETWORK: the only network request is OPTIONAL and user-initiated: Settings > On-device model downloads an open-weight model file (Google MedGemma 2 E4B, Health AI Developer Foundations terms, ~4.7 GB) from a public ModelScope mirror (modelscope.cn); the model then runs on device. It is not needed to review the app — text-layer PDFs and Apple's on-device text recognition work without it. No patient data is ever sent.

DEPARTMENT SPACES (optional): members exchange end-to-end encrypted packages (Apple CryptoKit standard algorithms) directly between their devices via AirDrop/Files or nearby sync (Multipeer Connectivity, local network permission); no developer server. Packages carry only redacted PDF copies. Encryption is limited to standard OS-provided algorithms, hence ITSAppUsesNonExemptEncryption = NO (exempt).

PRIVACY: Data Not Collected. Privacy policy: https://2023anita.github.io/oioi-cohort-atlas-ios/privacy.html

Contact: Lixin Yin, MD (anesthesiologist, developer), ylx3020129@gmail.com, +86 17766380822."""

META = {
 "version": "1.0.0", "build": "10", "copyright": "2026 Lixin Yin", "releaseType": "AFTER_APPROVAL",
 "primaryCategory": "PRODUCTIVITY", "secondaryCategory": "MEDICAL",
 "privacyPolicyUrl": "https://2023anita.github.io/oioi-cohort-atlas-ios/privacy.html",
 "supportUrl": "https://2023anita.github.io/oioi-cohort-atlas-ios/support.html",
 "fallbackName": "OiOi Cohort Atlas", "contentRights": "DOES_NOT_USE_THIRD_PARTY_CONTENT",
 "healthOrWellnessTopics": True,
 "screenshotFolders": {"en-US": "en", "zh-Hans": "zh-Hans", "ja": "ja", "de-DE": "de"},
 "review": {"contactFirstName": "Lixin", "contactLastName": "Yin", "contactPhone": "+86 17766380822",
            "contactEmail": "ylx3020129@gmail.com", "demoAccountRequired": False, "notes": REVIEW_NOTES},
 "locales": L,
}
lim = {"name": 30, "subtitle": 30, "promotionalText": 170, "keywords": 100, "description": 4000}
bad = 0
for loc, d in L.items():
    for k, n in lim.items():
        ln = len(d[k])
        if ln > n: print("TOO LONG", loc, k, ln, n); bad += 1
    print(loc, {k: len(d[k]) for k in lim})
print("review notes", len(REVIEW_NOTES), "(limit 4000)")
json.dump(META, open(os.path.join(HERE, "metadata.json"), "w"), ensure_ascii=False, indent=1)
raise SystemExit(bad)
