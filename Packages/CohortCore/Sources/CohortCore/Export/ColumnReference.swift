// OiOi Cohort Atlas · reference of every non-field column an export can contain. Written into the codebook
// (codebook.md section, codebook_columns.csv, XLSX "columns" sheet) so analysts never guess what a column means.

import Foundation

public struct ExportColumnDoc: Sendable, Hashable {
    /// Column name as exported.
    public var name: String
    /// File / shape it appears in ("long", "value_times.csv", "per admission", "per stay").
    public var appearsIn: String
    public var meaning: String
    public var meaningZh: String
}

public enum ColumnReference {
    static let basisValues = TimeBasis.allCases.map(\.rawValue).joined(separator: " | ")
    static let precisionValues = TimePrecision.allCases.map(\.rawValue).joined(separator: " | ")

    /// Time / provenance columns of each value (long table and value_times.csv).
    public static let valueColumns: [ExportColumnDoc] = [
        .init(name: "fact_time", appearsIn: "long, value_times.csv",
              meaning: "Clinical time of the fact the value came from (UTC wall clock, date-shifted per patient). Empty for imported / manual values.",
              meaningZh: "取值所依据事实的临床时间（按患者平移后的 UTC 时钟）；导入或手填的值为空。"),
        .init(name: "time_basis", appearsIn: "long, value_times.csv",
              meaning: "Which time placed the value: \(basisValues). sample = specimen collection (MIMIC charttime); report = report/verification time (storetime), used when no sample time is printed.",
              meaningZh: "用的是哪个时间：sample = 采样时间（MIMIC charttime）；report = 报告/审核时间（storetime，只在没有采样时间时使用）；observation = 观察时间；event = 事件开始；stay = 病区/住院时间。"),
        .init(name: "time_precision", appearsIn: "long, value_times.csv",
              meaning: "Precision of fact_time: \(precisionValues). 'day' means only the date is known (time printed as 00:00 means unknown, not midnight).",
              meaningZh: "fact_time 的精度；day 表示只知道日期（00:00 表示不知道几点，而非午夜）。"),
        .init(name: "rule_key", appearsIn: "long, value_times.csv",
              meaning: "Stable name of the derivation rule that produced the value (empty when not derived).",
              meaningZh: "产生该值的派生规则稳定名（非派生值为空）。"),
        .init(name: "rule_version", appearsIn: "long, value_times.csv",
              meaning: "Version of that rule at derivation time; compare with the release metadata to spot stale values.",
              meaningZh: "派生时规则的版本号；可与版本元数据对照，发现过期值。"),
        .init(name: "source_fact_id", appearsIn: "value_times.csv",
              meaning: "Id of the lab result / observation / event / ICU episode / admission the value was taken from.",
              meaningZh: "取值来源事实的 id（化验、观察、事件、ICU 段或住院）。"),
        .init(name: "encounter_id", appearsIn: "long, per admission, per stay",
              meaning: "Admission (MIMIC hadm_id-like) the source fact falls in; empty when outside every admission. Timed facts compare by timestamp; date-only facts (time_precision = day) belong to an admission when their date is any day from admit day to discharge day inclusive; on a day shared by two admissions the one that begins that day wins (rule stay.dateOnly v1).",
              meaningZh: "来源事实所在的住院（类似 MIMIC hadm_id）；不在任何住院内则为空。有具体时刻的事实按时间戳严格比较；只有日期的事实（time_precision = day）只要日期落在入院日至出院日（含两端）任一天即归入该住院；同一天属于两次住院时归入当天开始的那次（规则 stay.dateOnly v1）。"),
        .init(name: "stay_id", appearsIn: "long, per stay",
              meaning: "Ward stay (transfer) the source fact falls in; empty when in no stay (never assigned to the nearest stay). Date-only facts use calendar days; on a transfer day the stay that begins that day wins.",
              meaningZh: "来源事实所在的病区停留（transfer）；不在任何停留内则为空，不会就近归段。只有日期的事实按自然日归段；转科当天归入当天开始的停留。"),
        .init(name: "care_unit", appearsIn: "long, per stay",
              meaning: "Care-unit type of that stay: ward | icu | ed | or | other.", meaningZh: "该停留的病区类型。"),
        .init(name: "department", appearsIn: "long, per stay",
              meaning: "Bed department / care unit of that stay as written.", meaningZh: "该停留的床位科室（原文）。"),
    ]

    /// Admission-row columns (wide per admission).
    public static let encounterColumns: [ExportColumnDoc] = [
        .init(name: "encounter_seq", appearsIn: "per admission, per stay", meaning: "Order of the admission within the patient (1 = first).", meaningZh: "该患者第几次住院。"),
        .init(name: "admit_at / discharge_at", appearsIn: "per admission", meaning: "Admission and discharge time (date only when admit_precision / discharge_precision is day).", meaningZh: "入院、出院时间。"),
        .init(name: "admit_precision / discharge_precision", appearsIn: "per admission", meaning: "Precision of the two times: \(precisionValues).", meaningZh: "两个时间的精度。"),
        .init(name: "los_days", appearsIn: "per admission", meaning: "Hospital length of stay in days (MIMIC los_hospital).", meaningZh: "住院天数。"),
        .init(name: "admit_source", appearsIn: "per admission", meaning: "outpatient | emergency | transferIn | other | unknown.", meaningZh: "入院来源：门诊 / 急诊 / 外院转入 / 其他 / 未知。"),
        .init(name: "admit_type", appearsIn: "per admission", meaning: "elective | emergency | unknown.", meaningZh: "入院类型：择期 / 急诊 / 未知。"),
        .init(name: "discharge_disposition", appearsIn: "per admission",
              meaning: "home | transferHospital | communityFacility | againstAdvice (自动出院, kept apart from home) | died | other | unknown.",
              meaningZh: "出院去向；自动出院 againstAdvice 单独一类，不并入回家。"),
        .init(name: "death_at", appearsIn: "per admission", meaning: "In-hospital death time (MIMIC deathtime).", meaningZh: "院内死亡时间。"),
        .init(name: "in_hospital_death", appearsIn: "per admission", meaning: "1 = died in hospital, 0 = discharged alive, empty = unknown (MIMIC hospital_expire_flag).", meaningZh: "院内死亡：1 是，0 否，空 = 未知。"),
        .init(name: "stay_count / icu_stays / icu_los_days", appearsIn: "per admission",
              meaning: "Ward stays; ICU episodes (consecutive ICU transfers merged, MIMIC icustays); summed ICU days.",
              meaningZh: "病区停留数；ICU 段数（连续 ICU 转科合并）；ICU 总天数。"),
        .init(name: "death_date / death_source / last_known_alive_date", appearsIn: "per admission",
              meaning: "Patient-level death date (any place, MIMIC dod), its source (hospitalRecord | followUpCall | registry | other | unknown) and the follow-up cut-off; survival is censored at last_known_alive_date when no death is recorded.",
              meaningZh: "患者级死亡日期（院内外，MIMIC dod）、来源，以及末次确认存活日期；无死亡记录时生存时间在该日删失。"),
    ]

    /// Stay-row columns (wide per stay).
    public static let stayColumns: [ExportColumnDoc] = [
        .init(name: "stay_seq", appearsIn: "per stay", meaning: "Order of the stay within its admission.", meaningZh: "在该次住院内的顺序。"),
        .init(name: "service_department", appearsIn: "per stay",
              meaning: "Responsible (treating) department when it differs from the bed department (MIMIC services; 借床). Empty = same as department.",
              meaningZh: "负责科室（与床位科室不同时，如借床）；空表示与床位科室相同。"),
        .init(name: "in_at / out_at, in_precision / out_precision", appearsIn: "per stay", meaning: "Stay times and their precision.", meaningZh: "转入转出时间及精度。"),
        .init(name: "los_hours / is_icu", appearsIn: "per stay", meaning: "Stay length in hours; 1 when the care unit is an ICU.", meaningZh: "停留小时数；ICU 为 1。"),
        .init(name: "icu_episode_id", appearsIn: "per stay",
              meaning: "ICU episode the stay belongs to (= id of the episode's first ICU transfer, MIMIC stay_id rule); merge rule: contiguous transfers only.",
              meaningZh: "该停留所属 ICU 段（= 段内第一个 ICU 转科的 id）；合并规则：仅合并连续转科。"),
    ]

    public static var all: [ExportColumnDoc] { valueColumns + encounterColumns + stayColumns }

    public static func table() -> Table {
        Table(name: "columns", header: ["column", "appears_in", "meaning", "meaning_zh"],
              rows: all.map { [$0.name, $0.appearsIn, $0.meaning, $0.meaningZh] })
    }

    public static func markdown() -> String {
        var md = "## Columns other than fields\n\n| Column | In | Meaning |\n|---|---|---|\n"
        for c in all { md += "| `\(c.name)` | \(c.appearsIn) | \(c.meaning) — \(c.meaningZh) |\n" }
        md += "\nValue kinds of the source facts (raw literal kept in the app): numeric · censored (\"<0.5\") · titer (\"1:320\") · "
        md += "semiQuantitative (\"++\") · qualitative (\"阴性\") · text.\n\n"
        return md
    }
}
