// OiOi Cohort Atlas · b19 核对卡 (proposal-b14-fixes.md A / B, 优化建议 v2 #1 #2 #7).
//
//  • ReviewEvidence: what one card shows for a queue item — the source document, page and highlight (stored box, or
//    found again by SourceLocator), where the value came from (规则 / 大模型 + confidence / 导入 / 手动 / 派生), the fact it
//    was taken from (来自化验项：癌胚抗原 1.04 ng/mL) and whether the printed text agrees with the extracted value.
//  • ReviewBatch: the items that may be confirmed together (按来源分级核对): read by the rules, highlighted on the
//    original page, printed value = extracted value, no QC finding, confidence at or above the project threshold.
//    Model values, values not found on the page, disagreeing values and anything QC flagged stay one by one.
//  • SourceAttach: after an extraction, every value without a place gets one (copied from its fact, or located), and a
//    model-corrected lab row whose printed text no longer shows the corrected number is located again.
// Pure Swift, tested on Linux (B19Tests).

import Foundation

public struct ReviewEvidence: Sendable, Hashable {
    public var documentId: String?
    public var page: Int?
    /// The highlight (nil = not located: the card shows the whole page and says so).
    public var box: SourceBox?
    public var tag: SourceTag
    public var confidence: Double?
    /// Extracted value as shown ("1.04", "<0.50", "阳性") and its unit.
    public var value: String
    public var unit: String
    /// The fact a research value was taken from: its item name, value and unit ("癌胚抗原", "1.04", "ng/mL").
    public var fromFact: (name: String, value: String, unit: String)?
    /// b20 (A7): the fact behind the value is an observation (体温 …), not a lab row — "来自观察记录".
    public var fromObservation = false
    /// What is printed at the highlight compared with the value (unknown until the page text is at hand).
    public var consistency: ValueConsistency

    public init(documentId: String?, page: Int?, box: SourceBox?, tag: SourceTag, confidence: Double?, value: String, unit: String,
                fromFact: (name: String, value: String, unit: String)? = nil, consistency: ValueConsistency = ValueConsistency(state: .unknown)) {
        self.documentId = documentId; self.page = page; self.box = box; self.tag = tag; self.confidence = confidence
        self.value = value; self.unit = unit; self.fromFact = fromFact; self.consistency = consistency
    }

    public var isLocated: Bool { box != nil }

    public static func == (a: ReviewEvidence, b: ReviewEvidence) -> Bool {
        a.documentId == b.documentId && a.page == b.page && a.box == b.box && a.tag == b.tag && a.confidence == b.confidence
            && a.value == b.value && a.unit == b.unit && a.fromFact?.name == b.fromFact?.name && a.fromFact?.value == b.fromFact?.value
            && a.consistency == b.consistency
    }
    public func hash(into h: inout Hasher) { h.combine(documentId); h.combine(page); h.combine(box); h.combine(value); h.combine(tag) }
}

/// What the evidence builder needs from the project (the app passes its snapshot).
public struct ReviewContext: Sendable {
    // b26: every lookup by id went through the whole array (待处理: each row, and every batch check scanned all lab
    // rows for a same-page competitor). The arrays are indexed once, here, and again whenever one is replaced.
    public var fields: [FieldDefinition] { didSet { fieldIndex = Self.firstIndex(fields, \.key) } }
    public var values: [FieldValue] { didSet { valueIndex = Self.firstIndex(values, \.id) } }
    public var labs: [LabResult] { didSet { indexLabs() } }
    public var observations: [ClinicalObservation] { didSet { indexObservations() } }
    public var events: [ClinicalEvent] { didSet { eventIndex = Self.firstIndex(events, \.id) } }
    public var dictionary: LabDictionary

    private var fieldIndex: [String: Int] = [:]
    private var valueIndex: [String: Int] = [:]
    private var labIndex: [String: Int] = [:]
    private var observationIndex: [String: Int] = [:]
    private var eventIndex: [String: Int] = [:]
    /// Rows of one patient × item × document × page (the same-page competitors of a fact), in array order.
    private var labsOnPage: [String: [Int]] = [:]
    private var observationsOnPage: [String: [Int]] = [:]

    public init(fields: [FieldDefinition], values: [FieldValue], labs: [LabResult], observations: [ClinicalObservation],
                events: [ClinicalEvent], dictionary: LabDictionary = .builtIn) {
        self.fields = fields; self.values = values; self.labs = labs; self.observations = observations; self.events = events
        self.dictionary = dictionary
        fieldIndex = Self.firstIndex(fields, \.key)
        valueIndex = Self.firstIndex(values, \.id)
        eventIndex = Self.firstIndex(events, \.id)
        indexLabs()
        indexObservations()
    }

    /// Key → index of its first element (as `first(where:)` finds it).
    static func firstIndex<T>(_ xs: [T], _ key: KeyPath<T, String>) -> [String: Int] {
        var d: [String: Int] = [:]
        d.reserveCapacity(xs.count)
        for (i, x) in xs.enumerated() where d[x[keyPath: key]] == nil { d[x[keyPath: key]] = i }
        return d
    }

    static func pageKey(_ patientId: String, _ itemId: Int?, _ documentId: String?, _ page: Int?) -> String {
        "\(patientId)|\(itemId.map(String.init) ?? "-")|\(documentId ?? "-")|\(page.map(String.init) ?? "-")"
    }

    private mutating func indexLabs() {
        labIndex = Self.firstIndex(labs, \.id)
        var onPage: [String: [Int]] = [:]
        for (i, l) in labs.enumerated() { onPage[Self.pageKey(l.patientId, l.itemId, l.sourceDocumentId, l.sourcePage), default: []].append(i) }
        labsOnPage = onPage
    }

    private mutating func indexObservations() {
        observationIndex = Self.firstIndex(observations, \.id)
        var onPage: [String: [Int]] = [:]
        for (i, o) in observations.enumerated() {
            onPage[Self.pageKey(o.patientId, o.itemId, o.sourceDocumentId, o.sourcePage), default: []].append(i)
        }
        observationsOnPage = onPage
    }

    func field(_ k: String) -> FieldDefinition? { fieldIndex[k].map { fields[$0] } }
    func value(_ id: String) -> FieldValue? { valueIndex[id].map { values[$0] } }
    func lab(_ id: String) -> LabResult? { labIndex[id].map { labs[$0] } }
    func observation(_ id: String) -> ClinicalObservation? { observationIndex[id].map { observations[$0] } }
    func event(_ id: String) -> ClinicalEvent? { eventIndex[id].map { events[$0] } }

    /// Lab rows of the same patient, item, document and page as `l` (itself included), in array order.
    func labsOnSamePage(as l: LabResult) -> [LabResult] {
        (labsOnPage[Self.pageKey(l.patientId, l.itemId, l.sourceDocumentId, l.sourcePage)] ?? []).map { labs[$0] }
    }

    func observationsOnSamePage(as o: ClinicalObservation) -> [ClinicalObservation] {
        (observationsOnPage[Self.pageKey(o.patientId, o.itemId, o.sourceDocumentId, o.sourcePage)] ?? []).map { observations[$0] }
    }

    func itemName(_ id: Int?, raw: String) -> String {
        guard let id, let it = dictionary.item(id: id) else { return raw }
        return it.nameZh.isEmpty ? it.name : it.nameZh
    }
}

extension ReviewEvidence {
    /// The card's evidence for a queue item, from stored data only (no page text): stored boxes, the method of the
    /// fact, and the agreement between a research value and its fact (unit conversion included).
    public static func of(_ item: WorkItem, in c: ReviewContext) -> ReviewEvidence? {
        switch item.subject {
        case .value(let id):
            guard let v = c.value(id) else { return nil }
            let f = c.field(v.fieldKey)
            let unit = f?.type == .categorical ? "" : (f?.unit ?? "")
            let raw = v.value ?? v.missing?.rawValue ?? ""
            if let fid = v.sourceFactId, let l = c.lab(fid) {
                let base = lab(l, in: c)
                var e = ReviewEvidence(documentId: l.sourceDocumentId ?? v.sourceDocumentId, page: l.sourcePage, box: l.sourceBox,
                                       tag: SourceTag.of(v, fact: l.method), confidence: min(v.confidence, l.confidence),
                                       value: raw, unit: unit, fromFact: (c.itemName(l.itemId, raw: l.rawName), l.displayValue, l.unit))
                // The value agrees with its lab row (same number, or the same in the variable's unit) and the row with its print.
                let toRow = ValueConsistency.check(extracted: raw, unit: unit, printed: l.displayValue, printedUnit: l.unit, itemId: l.itemId)
                e.consistency = toRow.isConsistent ? base.consistency : ValueConsistency(state: .differs, printed: l.valueRaw, printedUnit: l.unit)
                return e
            }
            if let fid = v.sourceFactId, let o = c.observation(fid) {
                let base = observation(o, in: c)
                // b20 (A7): valueRaw keeps the printed unit ("36.8°C"): show the number, then the unit once.
                var e = ReviewEvidence(documentId: o.sourceDocumentId ?? v.sourceDocumentId, page: o.sourcePage, box: o.sourceBox,
                                       tag: SourceTag.of(v, fact: o.method), confidence: min(v.confidence, o.confidence), value: raw, unit: unit,
                                       fromFact: (c.itemName(o.itemId, raw: ""), o.valueWithoutUnit, o.unit))
                e.fromObservation = true
                // valueRaw keeps the printed unit ("36.8℃"): compare the number only, as the observation's own check does.
                let printed = o.unit.isEmpty ? o.valueRaw : o.valueRaw.replacingOccurrences(of: o.unit, with: "").trimmingCharacters(in: .whitespaces)
                let toRow = ValueConsistency.check(extracted: raw, unit: unit, printed: printed, printedUnit: o.unit, itemId: o.itemId)
                e.consistency = toRow.isConsistent ? base.consistency : ValueConsistency(state: .differs, printed: o.valueRaw, printedUnit: o.unit)
                return e
            }
            return ReviewEvidence(documentId: v.sourceDocumentId, page: v.sourcePage, box: v.sourceBox, tag: SourceTag.of(v, fact: nil),
                                  confidence: v.confidence, value: raw, unit: unit,
                                  // Located by value + label at extraction: the printed number is the value.
                                  consistency: v.sourceBox != nil ? ValueConsistency(state: .same, printed: raw) : ValueConsistency(state: .unknown))
        case .lab(let id):
            return c.lab(id).map { lab($0, in: c) }
        case .observation(let id):
            return c.observation(id).map { observation($0, in: c) }
        case .event(let id):
            guard let e = c.event(id) else { return nil }
            return ReviewEvidence(documentId: e.sourceDocumentId, page: e.sourcePage, box: e.sourceBox, tag: .of(e.method),
                                  confidence: e.confidence, value: e.name.isEmpty ? e.rawText : e.name, unit: "",
                                  consistency: ValueConsistency(state: .unknown))
        default:
            return nil
        }
    }

    static func lab(_ l: LabResult, in c: ReviewContext) -> ReviewEvidence {
        // valueRaw = what OCR / the text layer read on the row; value = after parsing (and a model correction).
        let cons = l.valueRaw.isEmpty ? ValueConsistency(state: .unknown)
            : ValueConsistency.check(extracted: l.displayValue, unit: l.unit, printed: l.valueRaw, printedUnit: "", itemId: l.itemId)
        return ReviewEvidence(documentId: l.sourceDocumentId, page: l.sourcePage, box: l.sourceBox, tag: .of(l.method),
                              confidence: l.confidence, value: l.displayValue, unit: l.unit, consistency: cons)
    }

    static func observation(_ o: ClinicalObservation, in c: ReviewContext) -> ReviewEvidence {
        let shown = o.value.map(Num.text) ?? o.valueText
        let cons = o.valueRaw.isEmpty ? ValueConsistency(state: .unknown)
            : ValueConsistency.check(extracted: (o.comparator == .eq ? "" : o.comparator.rawValue) + shown, unit: o.unit,
                                     printed: o.valueRaw.replacingOccurrences(of: o.unit, with: ""), printedUnit: "", itemId: o.itemId)
        return ReviewEvidence(documentId: o.sourceDocumentId, page: o.sourcePage, box: o.sourceBox, tag: .of(o.method),
                              confidence: o.confidence, value: shown.isEmpty ? o.valueRaw : shown, unit: o.unit, consistency: cons)
    }
}

// MARK: - 按来源分级核对 (优化建议 v2 #1)

extension ClinicalObservation {
    /// b20 (A7): the value as printed without a unit the text already carried ("36.8°C" → "36.8").
    public var valueWithoutUnit: String {
        if let v = value { return (comparator == .eq ? "" : comparator.rawValue) + Num.text(v) }
        return ReviewUnitText.strip(valueRaw, unit: unit)
    }
    /// "36.8 °C" — the unit once, also when the printed value already had it.
    public var shownWithUnit: String { ReviewUnitText.join(valueWithoutUnit.isEmpty ? valueRaw : valueWithoutUnit, unit: unit) }
}

/// b20 (A7): a value and its unit, the unit never twice ("36.8°C °C").
public enum ReviewUnitText {
    static func norm(_ s: String) -> String {
        TextNorm.halfWidth(s).replacingOccurrences(of: "℃", with: "°c").replacingOccurrences(of: " ", with: "").lowercased()
    }
    public static func strip(_ raw: String, unit: String) -> String {
        let u = norm(unit)
        guard !u.isEmpty else { return raw }
        let t = raw.trimmingCharacters(in: .whitespaces)
        if norm(t).hasSuffix(u) {
            // Drop the trailing unit characters (whatever spelling: ℃ / °C).
            var out = t
            while let last = out.last, !(last.isNumber || last == "." || last == ")" || last == "）") { out.removeLast() }
            return out.trimmingCharacters(in: .whitespaces)
        }
        return t
    }
    public static func join(_ value: String, unit: String) -> String {
        let v = strip(value, unit: unit)
        return unit.isEmpty ? v : v + " " + unit
    }
}

/// b20 (A8): other values of the same patient and item on the same page as the item's own (体温 36.8 next to
/// 体温（复测）38.2). With one, the item is never confirmed in a batch, and the card lists every candidate.
public struct ReviewCandidate: Sendable, Hashable {
    public var name: String
    public var value: String
    public var unit: String
    public var isOwn: Bool
    /// Rejected by a person (still listed: a second reading on the page is a reason to look, not to batch).
    public var excluded: Bool
}

extension ReviewBatch {
    public static func candidates(_ item: WorkItem, in c: ReviewContext) -> [ReviewCandidate] {
        var subject = item.subject
        if case .value(let id) = item.subject, let v = c.value(id), let fid = v.sourceFactId {
            if c.lab(fid) != nil { subject = .lab(fid) } else if c.observation(fid) != nil { subject = .observation(fid) }
        }
        switch subject {
        case .lab(let id):
            guard let l = c.lab(id), let item = l.itemId else { return [] }
            let same = c.labsOnSamePage(as: l).filter { $0.patientId == l.patientId && $0.itemId == item && $0.sourceDocumentId == l.sourceDocumentId
                && $0.sourcePage == l.sourcePage }
            guard Set(same.map(\.displayValue)).count > 1 else { return [] }
            return same.map { ReviewCandidate(name: $0.rawName.isEmpty ? c.itemName($0.itemId, raw: "") : $0.rawName, value: $0.displayValue,
                                              unit: $0.unit, isOwn: $0.id == l.id, excluded: $0.reviewStatus == .rejected) }
        case .observation(let id):
            guard let o = c.observation(id) else { return [] }
            let same = c.observationsOnSamePage(as: o).filter { $0.patientId == o.patientId && $0.itemId == o.itemId && $0.sourceDocumentId == o.sourceDocumentId
                && $0.sourcePage == o.sourcePage }
            guard Set(same.map(\.valueWithoutUnit)).count > 1 else { return [] }
            return same.map { ReviewCandidate(name: c.itemName($0.itemId, raw: ""), value: $0.valueWithoutUnit, unit: $0.unit, isOwn: $0.id == o.id, excluded: $0.reviewStatus == .rejected) }
        default:
            return []
        }
    }
}

public enum ReviewBatch {
    /// Queue items that may be confirmed in one go. Each must be read by the rules (a value: from a rule-read fact or a
    /// rule-read label), be highlighted on its page, agree with what is printed there, carry no QC finding and reach
    /// `threshold` confidence. Events (diagnoses, drugs) are always reviewed one by one.
    public static func eligible(_ items: [WorkItem], in c: ReviewContext, threshold: Double) -> [WorkItem] {
        items.filter { isEligible($0, in: c, threshold: threshold) }
    }

    public static func isEligible(_ item: WorkItem, in c: ReviewContext, threshold: Double) -> Bool {
        guard item.bucket == .review, item.findings.isEmpty else { return false }
        switch item.subject {
        case .value, .lab, .observation: break
        default: return false
        }
        guard let e = ReviewEvidence.of(item, in: c) else { return false }
        guard e.tag == .rule || e.tag == .derived, e.isLocated, e.consistency.isConsistent, (e.confidence ?? 0) >= threshold else { return false }
        // b20 (A8): a competing value on the same page (体温 / 体温复测) → one by one.
        if !candidates(item, in: c).isEmpty { return false }
        // A derived value counts only when the fact it came from was read by the rules.
        if case .value(let id) = item.subject, let v = c.value(id) {
            // b21: a model value with a note (also marked missing / another specimen) → one by one.
            if !v.modelFlags.isEmpty { return false }
            if let fid = v.sourceFactId {
                if let l = c.lab(fid) { return l.method == .rule }
                if let o = c.observation(fid) { return o.method == .rule }
                return false
            }
            return e.tag == .rule
        }
        return true
    }
}

// MARK: - 原图定位 after extraction

public enum SourceAttach {
    /// Give every research value of an extraction a place on its page: from its source fact when it has one, otherwise
    /// by SourceLocator (label + value). A lab row the model corrected keeps its row box only while the corrected number
    /// is printed on that row; otherwise it is located again (and keeps no box when it cannot be found).
    /// Returns how many values were located / left without a place.
    @discardableResult
    public static func locate(_ out: inout ExtractionOutput, pages: [PageText], fields: [FieldDefinition],
                              dictionary: LabDictionary = .builtIn) -> (located: Int, notLocated: Int) {
        let fieldByKey = Dictionary(fields.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        // Model-corrected lab rows.
        for i in out.labs.indices where out.labs[i].method == .model {
            let l = out.labs[i]
            guard let v = l.value else { continue }
            let literal = (l.comparator == .eq ? "" : l.comparator.rawValue) + Num.text(v)
            if let box = l.sourceBox, let page = l.sourcePage, let line = SourceLocator.line(at: box, page: page, pages: pages),
               SourceLocator.numbers(in: line.text).contains(where: { SourceLocator.same($0.value, v) }) { continue }
            let q = LocateQuery(values: [literal], labels: SourceLocator.clean([l.rawName] + SourceLocator.labels(itemId: l.itemId, dictionary: dictionary)),
                                preferPage: l.sourcePage, pairSecond: SourceLocator.isPairSecond(itemId: l.itemId))
            if let loc = SourceLocator.locate(q, pages: pages) { out.labs[i].sourcePage = loc.page; out.labs[i].sourceBox = loc.box }
        }
        var located = 0, missed = 0
        for i in out.fieldValues.indices {
            let v = out.fieldValues[i]
            guard v.isPresent, v.sourceBox == nil else { continue }
            if let fid = v.sourceFactId {
                if let l = out.labs.first(where: { $0.id == fid }), let b = l.sourceBox {
                    out.fieldValues[i].sourcePage = l.sourcePage; out.fieldValues[i].sourceBox = b; located += 1; continue
                }
                if let o = out.observations.first(where: { $0.id == fid }), let b = o.sourceBox {
                    out.fieldValues[i].sourcePage = o.sourcePage; out.fieldValues[i].sourceBox = b; located += 1; continue
                }
            }
            guard let f = fieldByKey[v.fieldKey], f.type == .number || f.type == .integer, let raw = v.value else { missed += 1; continue }
            var values = [raw]
            // The same quantity in the lab item's own unit (a variable in mg/dL, a report in mmol/L).
            if let item = f.labItemId, let it = dictionary.item(id: item), !f.unit.isEmpty, Units.normalize(it.unit) != Units.normalize(f.unit),
               let x = Num.parse(raw), let c = Units.convert(x, from: f.unit, to: it.unit, itemId: item) { values.append(Num.text(c)) }
            let q = LocateQuery(values: values, labels: SourceLocator.labels(field: f, dictionary: dictionary),
                                pairSecond: SourceLocator.isPairSecond(itemId: f.labItemId))
            if let loc = SourceLocator.locate(q, pages: pages) {
                out.fieldValues[i].sourcePage = loc.page; out.fieldValues[i].sourceBox = loc.box; located += 1
            } else { missed += 1 }
        }
        return (located, missed)
    }
}

// MARK: - 核对留痕 (优化建议 v2 #7)

/// Review trace of a project for the export README: how many facts and values a person confirmed, how many of those
/// with the original page on screen, by how many reviewers, between when.
public struct ReviewTrace: Sendable, Hashable, Codable {
    public var confirmed: Int
    public var withOriginal: Int
    public var reviewers: Int
    public var first: Date?
    public var last: Date?
    /// b19 (2026-12-17 18:15): confirmations by 批量+抽检 vs 逐条, and the spot checks behind the batches.
    public var batchConfirmed: Int = 0
    public var oneByOne: Int = 0
    public var auditSessions: Int = 0
    public var auditSamples: Int = 0
    public var auditErrors: Int = 0

    public init(confirmed: Int = 0, withOriginal: Int = 0, reviewers: Int = 0, first: Date? = nil, last: Date? = nil,
                batchConfirmed: Int = 0, oneByOne: Int = 0, auditSessions: Int = 0, auditSamples: Int = 0, auditErrors: Int = 0) {
        self.confirmed = confirmed; self.withOriginal = withOriginal; self.reviewers = reviewers; self.first = first; self.last = last
        self.batchConfirmed = batchConfirmed; self.oneByOne = oneByOne
        self.auditSessions = auditSessions; self.auditSamples = auditSamples; self.auditErrors = auditErrors
    }

    /// Audit note written with every confirmation from the 核对卡: "批量+抽检" (batch) or "逐条" (one-by-one).
    public static func note(sawOriginal: Bool, batch: Bool) -> String {
        "b19 review · " + (sawOriginal ? "original-viewed" : "original-not-viewed") + (batch ? " · batch+audit" : " · one-by-one")
    }

    /// Audit note of one spot check of a batch: cards checked, cards changed / not taken, batch size.
    public static func auditNote(samples: Int, errors: Int, batch: Int) -> String {
        "b19 audit · samples=\(samples) · errors=\(errors) · batch=\(batch)"
    }

    public static func from(_ audit: [AuditEntry]) -> ReviewTrace {
        let rows = audit.filter { $0.action == .verify && $0.note.hasPrefix("b19 review") }
        var t = ReviewTrace(confirmed: rows.count, withOriginal: rows.filter { $0.note.contains("original-viewed") }.count,
                            reviewers: Set(rows.map(\.actor)).count, first: rows.map(\.at).min(), last: rows.map(\.at).max())
        t.batchConfirmed = rows.filter { $0.note.contains("batch") }.count
        t.oneByOne = rows.count - t.batchConfirmed
        for a in audit where a.note.hasPrefix("b19 audit") {
            func num(_ key: String) -> Int {
                guard let r = a.note.range(of: key + "=") else { return 0 }
                return Int(a.note[r.upperBound...].prefix { $0.isNumber }) ?? 0
            }
            t.auditSessions += 1; t.auditSamples += num("samples"); t.auditErrors += num("errors")
        }
        return t
    }

    public var rate: Double? { confirmed == 0 ? nil : Double(withOriginal) / Double(confirmed) }
    /// Share of spot-checked cards that were changed or not taken (nil before the first spot check).
    public var auditErrorRate: Double? { auditSamples == 0 ? nil : Double(auditErrors) / Double(auditSamples) }

    public var readmeLine: String {
        guard confirmed > 0 else { return "- Review trace: no value was confirmed from the review card yet." }
        let pct = Int(((rate ?? 0) * 100).rounded())
        var s = "- Review trace: \(confirmed) facts / values confirmed by \(reviewers) reviewer(s) on the review card, \(withOriginal) (\(pct) %) with the original page shown"
            + (first.map { ", \(DayMath.iso($0, time: false))" } ?? "") + (last.map { " – \(DayMath.iso($0, time: false))" } ?? "")
            + "; \(oneByOne) one by one, \(batchConfirmed) in spot-checked batches (audit_log: action verify, note \"b19 review …\")."
        if auditSessions > 0 {
            let err = String(format: "%.1f", (auditErrorRate ?? 0) * 100)
            s += "\n- Spot checks: \(auditSessions) batch(es), \(auditSamples) cards checked at random (10 %, 3–5 per batch), \(auditErrors) changed or not taken (error rate \(err) %); a batch is confirmed only when every checked card was taken as extracted."
        }
        return s
    }
}

/// 抽检 of a batch (2026-12-17 18:15): 10 % of the batch at random, at least 3 and at most 5 cards (all when fewer).
public enum ReviewAudit {
    public static func sampleSize(_ n: Int) -> Int {
        guard n > 0 else { return 0 }
        return min(n, min(5, max(3, Int((Double(n) * 0.1).rounded(.up)))))
    }

    public static func sample<G: RandomNumberGenerator>(_ items: [WorkItem], using g: inout G) -> [WorkItem] {
        Array(items.shuffled(using: &g).prefix(sampleSize(items.count)))
    }

    public static func sample(_ items: [WorkItem]) -> [WorkItem] {
        var g = SystemRandomNumberGenerator()
        return sample(items, using: &g)
    }
}
