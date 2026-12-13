// OiOi Cohort Atlas · synonym table (P1): lab item names, units and drug names as printed in Chinese hospital
// records, mapped to one canonical form. Used by the rule extractor (item matching, unit reading), by the model
// output (drug names) and by the evaluation (both sides are compared after mapping).
//
// Three sources, merged by (kind, normalised term):
//   builtIn  — the bundled default set below (versioned with `SynonymTable.version`);
//   user     — added or changed in the app (stored in the `synonym` table on this device);
//   learned  — a reviewer mapped an unknown printed name to an item during review.
// A user / learned row with the same term replaces the built-in one; `enabled = false` switches a term off.

import Foundation

public enum SynonymKind: String, Codable, Sendable, CaseIterable {
    /// Printed lab / observation name → item id (as text, e.g. "900060").
    case labItem
    /// Printed unit → canonical unit spelling ("毫摩尔/升" → "mmol/L").
    case unit
    /// Brand / salt / abbreviation of a drug → generic name ("罗氏芬" → "头孢曲松").
    case drug
}

public enum SynonymSource: String, Codable, Sendable, CaseIterable { case builtIn, user, learned }

public struct SynonymEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: SynonymKind
    /// Spelling as it appears in records.
    public var term: String
    /// Canonical form: item id (labItem), unit (unit) or generic drug name (drug).
    public var target: String
    public var note: String
    public var source: SynonymSource
    public var enabled: Bool
    public var updatedAt: Date

    public init(id: String = NewID.make(), kind: SynonymKind, term: String, target: String, note: String = "",
                source: SynonymSource = .user, enabled: Bool = true, updatedAt: Date = Date()) {
        self.id = id; self.kind = kind; self.term = term; self.target = target; self.note = note; self.source = source
        self.enabled = enabled; self.updatedAt = updatedAt
    }

    /// Merge key: kind + normalised term.
    public var mergeKey: String { "\(kind.rawValue)|\(SynonymTable.termKey(term, kind: kind))" }
    public var itemId: Int? { kind == .labItem ? Int(target) : nil }
}

public struct SynonymTable: Sendable, Hashable {
    public private(set) var entries: [SynonymEntry]

    public init(entries: [SynonymEntry]) { self.entries = entries }

    /// Version of the bundled default set (recorded with the dictionary version).
    public static let version = "2026.12-p1"

    /// Normalised form a term is matched by: names and drugs by TextNorm.key; units case-sensitively after
    /// width / space normalisation (mL vs ML matters less than mmol vs Mmol, but "U/L" ≠ "u/l" is handled by Units).
    public static func termKey(_ s: String, kind: SynonymKind) -> String {
        switch kind {
        case .unit: TextNorm.halfWidth(s).replacingOccurrences(of: " ", with: "").lowercased()
        case .labItem, .drug: TextNorm.key(s)
        }
    }

    /// Built-in rows overlaid with stored rows (same term → the stored row wins; disabled rows stay listed).
    public static func merged(stored: [SynonymEntry], builtIn: [SynonymEntry] = SynonymTable.builtInEntries) -> SynonymTable {
        var byKey: [String: SynonymEntry] = [:]
        var order: [String] = []
        for e in builtIn + stored {
            let k = e.mergeKey
            if byKey[k] == nil { order.append(k) }
            byKey[k] = e
        }
        return SynonymTable(entries: order.compactMap { byKey[$0] })
    }

    public static let builtIn = SynonymTable(entries: builtInEntries)

    public var active: [SynonymEntry] { entries.filter(\.enabled) }
    public func entries(_ kind: SynonymKind) -> [SynonymEntry] { entries.filter { $0.kind == kind } }

    /// Canonical unit for a printed unit (nil when the table has no row for it).
    public func unit(_ raw: String) -> String? {
        let k = Self.termKey(raw, kind: .unit)
        return active.first { $0.kind == .unit && Self.termKey($0.term, kind: .unit) == k }?.target
    }

    /// Generic name for a printed drug name. Exact term first, then the longest term contained in the text
    /// ("注射用头孢曲松钠 2g" → 头孢曲松).
    public func drug(_ raw: String) -> String? {
        let k = TextNorm.key(raw)
        guard !k.isEmpty else { return nil }
        let drugs = active.filter { $0.kind == .drug }
        if let e = drugs.first(where: { TextNorm.key($0.term) == k }) { return e.target }
        var best: (SynonymEntry, Int)?
        for e in drugs {
            let t = TextNorm.key(e.term)
            guard t.count >= 2, k.contains(t), t.count > (best?.1 ?? 0) else { continue }
            best = (e, t.count)
        }
        if let b = best { return b.0.target }
        // Already a generic name used as a target.
        if let e = drugs.first(where: { TextNorm.key($0.target) == k }) { return e.target }
        return nil
    }

    // MARK: bundled default set

    static func b(_ kind: SynonymKind, _ n: Int, _ term: String, _ target: String, _ note: String = "") -> SynonymEntry {
        SynonymEntry(id: "builtin.\(kind.rawValue).\(n)", kind: kind, term: term, target: target, note: note, source: .builtIn,
                     updatedAt: Date(timeIntervalSince1970: 1_797_120_000))
    }

    /// Common spellings on Chinese lab reports and drug charts. Kept small and unambiguous; specimen-specific twins
    /// (serum vs pleural CEA) are resolved by the dictionary's specimen rule, not here.
    public static let builtInEntries: [SynonymEntry] = {
        var out: [SynonymEntry] = []
        let items: [(String, Int)] = [
            ("谷丙转氨酶", 900060), ("丙氨酸氨基转移酶", 900060), ("丙氨酸转氨酶", 900060), ("GPT", 900060), ("SGPT", 900060),
            ("谷草转氨酶", 900061), ("天门冬氨酸氨基转移酶", 900061), ("天冬氨酸氨基转移酶", 900061), ("GOT", 900061), ("SGOT", 900061),
            ("血肌酐(酶法)", 900019), ("肌酐(酶法)", 900019), ("肌酐(苦味酸法)", 900019),
            ("白蛋白(溴甲酚绿法)", 900018), ("血清白蛋白测定", 900018),
            ("快速C反应蛋白", 900042), ("全程C反应蛋白", 900042), ("CRP(全程)", 900042),
            ("白细胞数", 900041), ("WBC计数", 900041),
            ("血沉(魏氏法)", 900040), ("ESR(魏氏法)", 900040),
            ("糖类抗原125测定", 900003), ("CA125测定", 900003),
            ("胸水腺苷脱氨酶测定", 900010), ("胸腔积液腺苷脱氨酶", 900010),
        ]
        for (i, (t, id)) in items.enumerated() { out.append(b(.labItem, i + 1, t, String(id))) }
        let units: [(String, String)] = [
            ("毫摩尔/升", "mmol/L"), ("微摩尔/升", "μmol/L"), ("克/升", "g/L"), ("毫克/升", "mg/L"), ("单位/升", "U/L"),
            ("国际单位/升", "U/L"), ("纳克/毫升", "ng/mL"), ("微克/升", "μg/L"), ("毫米/小时", "mm/h"),
            ("mmol/l", "mmol/L"), ("umol/l", "μmol/L"), ("IU/l", "U/L"), ("u/l", "U/L"), ("ng/ml", "ng/mL"),
            ("10E9/L", "10^9/L"), ("10E6/L", "10^6/L"),
        ]
        for (i, (t, u)) in units.enumerated() { out.append(b(.unit, i + 1, t, u)) }
        let drugs: [(String, String, String)] = [
            ("头孢曲松钠", "头孢曲松", "ceftriaxone"), ("罗氏芬", "头孢曲松", "ceftriaxone"),
            ("头孢哌酮舒巴坦钠", "头孢哌酮舒巴坦", "cefoperazone-sulbactam"), ("舒普深", "头孢哌酮舒巴坦", "cefoperazone-sulbactam"),
            ("哌拉西林他唑巴坦钠", "哌拉西林他唑巴坦", "piperacillin-tazobactam"), ("特治星", "哌拉西林他唑巴坦", "piperacillin-tazobactam"),
            ("泰能", "亚胺培南西司他丁", "imipenem-cilastatin"), ("美平", "美罗培南", "meropenem"),
            ("拜复乐", "莫西沙星", "moxifloxacin"), ("盐酸莫西沙星", "莫西沙星", "moxifloxacin"),
            ("可乐必妥", "左氧氟沙星", "levofloxacin"), ("乳酸左氧氟沙星", "左氧氟沙星", "levofloxacin"),
            ("甲强龙", "甲泼尼龙", "methylprednisolone"), ("甲泼尼龙琥珀酸钠", "甲泼尼龙", "methylprednisolone"),
            ("速尿", "呋塞米", "furosemide"), ("INH", "异烟肼", "isoniazid"), ("RFP", "利福平", "rifampicin"),
            ("PZA", "吡嗪酰胺", "pyrazinamide"), ("EMB", "乙胺丁醇", "ethambutol"),
            ("丙泊酚中/长链脂肪乳", "丙泊酚", "propofol"), ("得普利麻", "丙泊酚", "propofol"),
            ("枸橼酸舒芬太尼", "舒芬太尼", "sufentanil"), ("盐酸瑞芬太尼", "瑞芬太尼", "remifentanil"),
            ("苯磺顺阿曲库铵", "顺阿曲库铵", "cisatracurium"), ("罗库溴铵注射液", "罗库溴铵", "rocuronium"),
            ("盐酸右美托咪定", "右美托咪定", "dexmedetomidine"), ("盐酸昂丹司琼", "昂丹司琼", "ondansetron"),
        ]
        for (i, (t, g, inn)) in drugs.enumerated() { out.append(b(.drug, i + 1, t, g, inn)) }
        return out
    }()
}

extension LabDictionary {
    /// Copy of the dictionary with the table's active item synonyms added and its unit / drug rows attached.
    public func applying(_ table: SynonymTable) -> LabDictionary {
        var d = self
        d.synonymTable = table
        for e in table.active where e.kind == .labItem {
            if let id = e.itemId, d.item(id: id) != nil { d.addSynonym(e.term, to: id) }
        }
        return d
    }

    /// Canonical unit: the synonym table first, then the generic normalisation.
    public func canonicalUnit(_ raw: String) -> String {
        if let u = synonymTable.unit(raw) { return Units.normalize(u) }
        return Units.normalize(raw)
    }

    /// Generic drug name for a printed one, or the printed name when the table does not know it.
    public func canonicalDrug(_ raw: String) -> String { synonymTable.drug(raw) ?? raw }
}
