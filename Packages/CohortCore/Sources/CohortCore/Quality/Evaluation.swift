// OiOi Cohort Atlas · extraction evaluation (accuracy + latency), for the method paper.
//
// What is compared: the facts an engine produced for a document, frozen at extraction time (`EvalItem`s stored on
// the extraction run, so later review edits cannot change them) against a reference:
//   • the user's review ("confirmed"): accepted / edited facts plus facts the reviewer added by hand for that
//     document; rejected facts are not in the reference; still-pending facts are left out of the comparison;
//   • or a gold standard (`GoldStandard`, JSON imported from Files — e.g. a synthetic report set with answers).
// Each comparison unit is (document, field key, value):
//   exact     — engine value equals the reference value,
//   corrected — engine had the field but the reference value differs (the reviewer corrected it),
//   missed    — reference has it, engine did not,
//   added     — engine produced it, reference does not (spurious / rejected).
// Field keys: "lab:<itemId>" (or "lab:?<raw name>" when unmapped), "obs:<itemId>", "event:<kind>", "field:<key>".
// Several values per key (e.g. two diagnoses) are matched as multisets: equal values first, the rest paired in
// order as corrections. Values are compared after normalisation (numbers by value, text width/case-insensitive).

import Foundation

public enum EvalOutcome: String, Codable, Sendable, CaseIterable { case exact, corrected, missed, added }

public struct EvalItem: Codable, Sendable, Hashable {
    public var documentId: String
    public var key: String
    public var value: String
    /// Page / evidence for traceability (not used for matching).
    public var page: Int?
    public var engine: String
    public init(documentId: String, key: String, value: String, page: Int? = nil, engine: String = "") {
        self.documentId = documentId; self.key = key; self.value = value; self.page = page; self.engine = engine
    }
    public var normalized: String { EvalItem.normalize(value) }

    /// Same value: normalised text equal, or the same number with a unit missing on one side (the unit is then
    /// implied by the item; a different unit still counts as a difference).
    public func sameValue(as o: EvalItem) -> Bool {
        let a = normalized, b = o.normalized
        if a == b { return true }
        let pa = a.split(separator: " ", maxSplits: 1), pb = b.split(separator: " ", maxSplits: 1)
        guard let fa = pa.first, let fb = pb.first, fa == fb, Num.parse(String(fa.drop { "<>≤≥".contains($0) })) != nil else { return false }
        return pa.count == 1 || pb.count == 1
    }

    /// Numbers compare by value ("12.30" = "12.3"), text by TextNorm key; unit text is normalised too.
    public static func normalize(_ s: String) -> String {
        let parts = s.split(separator: " ", maxSplits: 1).map(String.init)
        if let first = parts.first, let n = Num.parse(first.trimmingCharacters(in: CharacterSet(charactersIn: "<>≤≥="))) {
            let cmp = first.prefix { "<>≤≥".contains($0) }
            let unit = parts.count > 1 ? TextNorm.key(Units.normalize(parts[1])) : ""
            return String(cmp) + Num.text(n) + (unit.isEmpty ? "" : " " + unit)
        }
        // Qualitative wording: "阳性(+)" ≡ "阳性", "阴性(-)" ≡ "阴性" (grades and titres keep their own text).
        let q = ResultValueParser.parse(s)
        if q.kind == .qualitative { return TextNorm.key(q.valueText) }
        return TextNorm.key(s)
    }
}

public struct EvalRow: Codable, Sendable, Hashable {
    public var documentId: String
    public var key: String
    public var outcome: EvalOutcome
    public var extracted: String?
    public var reference: String?
    public var engine: String
}

public struct FieldAccuracy: Sendable, Hashable, Identifiable {
    public var id: String { key }
    public var key: String
    public var exact = 0, corrected = 0, missed = 0, added = 0
    public init(key: String) { self.key = key }
    public var total: Int { exact + corrected + missed + added }
    /// Share of reference values the engine got exactly right (exact / (exact + corrected + missed)).
    public var recall: Double? { let d = exact + corrected + missed; return d == 0 ? nil : Double(exact) / Double(d) }
    /// Share of engine values that were exactly right (exact / (exact + corrected + added)).
    public var precision: Double? { let d = exact + corrected + added; return d == 0 ? nil : Double(exact) / Double(d) }
    /// Exact / all units.
    public var accuracy: Double? { total == 0 ? nil : Double(exact) / Double(total) }
    public var f1: Double? {
        guard let p = precision, let r = recall, p + r > 0 else { return nil }
        return 2 * p * r / (p + r)
    }
    mutating func add(_ o: EvalOutcome) {
        switch o { case .exact: exact += 1; case .corrected: corrected += 1; case .missed: missed += 1; case .added: added += 1 }
    }
}

public enum ExtractionEvaluator {
    /// Compare engine output with a reference, document by document. Documents without any reference item are
    /// skipped (not reviewed / not in the gold set) unless `includeUnreferenced`.
    public static func compare(extracted: [EvalItem], reference: [EvalItem], documents: Set<String>? = nil,
                               dictionary: LabDictionary? = nil) -> [EvalRow] {
        let docs = documents ?? Set(reference.map(\.documentId))
        var extracted = extracted, reference = reference
        if let d = dictionary {
            extracted = extracted.map { canonical($0, d) }
            reference = reference.map { canonical($0, d) }
        }
        extracted = alignUnmapped(extracted, to: reference)
        var rows: [EvalRow] = []
        let exByKey = Dictionary(grouping: extracted.filter { docs.contains($0.documentId) }) { "\($0.documentId)\u{1}\($0.key)" }
        let refByKey = Dictionary(grouping: reference.filter { docs.contains($0.documentId) }) { "\($0.documentId)\u{1}\($0.key)" }
        for k in Set(exByKey.keys).union(refByKey.keys).sorted() {
            var ex = exByKey[k] ?? []
            var ref = refByKey[k] ?? []
            let doc = (ex.first ?? ref.first)!.documentId
            let key = (ex.first ?? ref.first)!.key
            // 1. equal values
            var i = 0
            while i < ex.count {
                if let j = ref.firstIndex(where: { $0.sameValue(as: ex[i]) }) {
                    rows.append(EvalRow(documentId: doc, key: key, outcome: .exact, extracted: ex[i].value, reference: ref[j].value, engine: ex[i].engine))
                    ex.remove(at: i); ref.remove(at: j)
                } else { i += 1 }
            }
            // 2. pairs left → corrections; 3. leftovers
            while !ex.isEmpty && !ref.isEmpty {
                let a = ex.removeFirst(), b = ref.removeFirst()
                rows.append(EvalRow(documentId: doc, key: key, outcome: .corrected, extracted: a.value, reference: b.value, engine: a.engine))
            }
            for a in ex { rows.append(EvalRow(documentId: doc, key: key, outcome: .added, extracted: a.value, reference: nil, engine: a.engine)) }
            for b in ref { rows.append(EvalRow(documentId: doc, key: key, outcome: .missed, extracted: nil, reference: b.value, engine: "")) }
        }
        return rows
    }

    /// Same concept, same spelling on both sides (synonym table): an unmapped printed lab name the dictionary now
    /// knows ("lab:?谷丙转氨酶" → "lab:900060"), units through the unit synonyms, drug names to their generic name.
    static func canonical(_ e: EvalItem, _ d: LabDictionary) -> EvalItem {
        var c = e
        if let r = e.key.range(of: ":?") {
            let fam = String(e.key[..<r.lowerBound]), name = String(e.key[r.upperBound...])
            if (fam == "lab" || fam == "obs"), let m = d.match(name), m.confidence >= 0.9 { c.key = "\(fam):\(m.item.id)" }
        }
        if e.key == "event:medication" {
            c.value = d.canonicalDrug(e.value)
        } else {
            let parts = e.value.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, Num.parse(parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "<>≤≥="))) != nil,
               d.synonymTable.unit(parts[1]) != nil {
                c.value = parts[0] + " " + d.canonicalUnit(parts[1])
            }
        }
        return c
    }

    /// Items outside the dictionary are keyed by their printed name ("lab:?丙氨酸氨基转移酶alt"). An engine name that
    /// contains the reference name of the same document (or the other way round) is the same item: take the
    /// reference key, so "丙氨酸氨基转移酶 ALT" and "丙氨酸氨基转移酶" are compared, not counted as missed + added.
    static func alignUnmapped(_ extracted: [EvalItem], to reference: [EvalItem]) -> [EvalItem] {
        let refUnmapped = Dictionary(grouping: reference.filter { $0.key.contains(":?") }, by: \.documentId)
            .mapValues { Array(Set($0.map(\.key))).sorted { $0.count > $1.count } }
        return extracted.map { e in
            guard let r = e.key.range(of: ":?"), let keys = refUnmapped[e.documentId] else { return e }
            let fam = e.key[..<r.lowerBound], name = e.key[r.upperBound...]
            guard name.count >= 2 else { return e }
            for k in keys where k.hasPrefix(fam + ":?") {
                let other = k.dropFirst(fam.count + 2)
                // One-character names (氯, 钠, 钾) match only the same name followed by its Latin abbreviation ("氯cl").
                let oneChar = other.count == 1 && name.hasPrefix(other) && name.dropFirst().allSatisfy { $0.isASCII }
                if oneChar || (other.count >= 2 && (name.contains(other) || other.contains(name))) {
                    var c = e; c.key = k; return c
                }
            }
            return e
        }
    }

    /// Per field key (sorted by key), plus an overall row with key "*".
    public static func summarize(_ rows: [EvalRow]) -> [FieldAccuracy] {
        var byKey: [String: FieldAccuracy] = [:]
        var all = FieldAccuracy(key: "*")
        for r in rows {
            byKey[r.key, default: FieldAccuracy(key: r.key)].add(r.outcome)
            all.add(r.outcome)
        }
        return [all] + byKey.values.sorted { $0.key < $1.key }
    }

    /// Group of a key for summaries: "lab", "obs", "event", "field".
    public static func family(_ key: String) -> String { String(key.prefix { $0 != ":" }) }

    // MARK: CSV

    public static func accuracyCSV(_ summary: [FieldAccuracy], label: (String) -> String = { $0 }) -> String {
        var t = [["field_key", "field_label", "exact", "corrected", "missed", "added", "total", "precision", "recall", "f1", "accuracy"]]
        func f(_ d: Double?) -> String { d.map { String(format: "%.4f", $0) } ?? "" }
        for s in summary {
            t.append([s.key, s.key == "*" ? "ALL" : label(s.key), "\(s.exact)", "\(s.corrected)", "\(s.missed)", "\(s.added)", "\(s.total)",
                      f(s.precision), f(s.recall), f(s.f1), f(s.accuracy)])
        }
        return CSV.write(t, bom: true)
    }

    public static func rowsCSV(_ rows: [EvalRow], documentName: (String) -> String = { $0 }, label: (String) -> String = { $0 }) -> String {
        var t = [["document", "field_key", "field_label", "outcome", "extracted", "reference", "engine"]]
        for r in rows { t.append([documentName(r.documentId), r.key, label(r.key), r.outcome.rawValue, r.extracted ?? "", r.reference ?? "", r.engine]) }
        return CSV.write(t, bom: true)
    }

    public static func latencyCSV(_ runs: [ExtractionRun], documentName: (String) -> String = { $0 }) -> String {
        var t = [["document", "run_at", "engine", "pages", "text_source", "characters", "read_s", "rules_s", "model_s", "total_s", "items", "model_status",
                  "model_load_s", "model_calls", "prefill_tokens", "prefill_tok_s", "decode_tokens", "decode_tok_s", "ttft_s",
                  "mem_available_before_mb", "mem_footprint_after_mb", "mem_peak_mb", "model_error_kind"]]
        func s(_ x: Double?) -> String { x.map { String(format: "%.3f", $0) } ?? "" }
        func r1(_ x: Double?) -> String { x.map { String(format: "%.1f", $0) } ?? "" }
        func mb(_ x: Int64?) -> String { x.map { String(format: "%.0f", Double($0) / 1_048_576) } ?? "" }
        for r in runs {
            let m = r.modelMetrics
            t.append([documentName(r.documentId), DayMath.iso(r.startedAt), r.engine, "\(r.pageCount)", r.textSource, "\(r.characterCount)",
                      s(r.readSeconds), s(r.ruleSeconds), s(r.modelSeconds), s(r.totalSeconds), "\(r.items.count)", r.modelStatus,
                      s(m?.loadSeconds), m.map { "\($0.calls)" } ?? "", m.map { "\($0.prefillTokens)" } ?? "", r1(m?.prefillTokensPerSecond),
                      m.map { "\($0.decodeTokens)" } ?? "", r1(m?.decodeTokensPerSecond), s(m?.timeToFirstTokenSeconds),
                      mb(m?.availableMemoryBeforeBytes), mb(m?.footprintAfterBytes), mb(m?.peakFootprintBytes), m?.errorKind?.rawValue ?? ""])
        }
        return CSV.write(t, bom: true)
    }
}

// MARK: - Extraction run (latency + frozen output)

/// One extraction of one document: timings and the engine output as it was before any review.
public struct ExtractionRun: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var projectId: String
    public var documentId: String
    public var startedAt: Date
    /// "rule-1.1" or "rule-1.1+medgemma2-e4b-…".
    public var engine: String
    public var pageCount: Int
    /// pdfText / ocr / mixed.
    public var textSource: String
    public var characterCount: Int
    /// Text layer + OCR.
    public var readSeconds: Double
    public var ruleSeconds: Double
    public var modelSeconds: Double?
    public var totalSeconds: Double
    /// "" = not used, "ok", "error: …", "skipped: …".
    public var modelStatus: String
    public var items: [EvalItem]
    /// Load time, memory and tokens / s of the model part of this run (b4; nil for rules-only runs and older runs).
    public var modelMetrics: ModelRunMetrics?
    /// b17: per-stage timings (read / route / rules / rule fields / model calls / save); nil for older runs.
    public var stages: ExtractionStages?

    public init(id: String = NewID.make(), projectId: String, documentId: String, startedAt: Date = Date(), engine: String,
                pageCount: Int, textSource: String, characterCount: Int, readSeconds: Double, ruleSeconds: Double,
                modelSeconds: Double? = nil, totalSeconds: Double, modelStatus: String = "", items: [EvalItem] = [],
                modelMetrics: ModelRunMetrics? = nil, stages: ExtractionStages? = nil) {
        self.id = id; self.projectId = projectId; self.documentId = documentId; self.startedAt = startedAt; self.engine = engine
        self.pageCount = pageCount; self.textSource = textSource; self.characterCount = characterCount
        self.readSeconds = readSeconds; self.ruleSeconds = ruleSeconds; self.modelSeconds = modelSeconds
        self.totalSeconds = totalSeconds; self.modelStatus = modelStatus; self.items = items; self.modelMetrics = modelMetrics
        self.stages = stages
    }
}

public struct LatencySummary: Sendable, Hashable {
    public var documents: Int
    public var meanSeconds: Double
    public var medianSeconds: Double
    public var p90Seconds: Double
    public var meanModelSeconds: Double?
    public var secondsPerPage: Double

    public static func of(_ runs: [ExtractionRun]) -> LatencySummary? {
        guard !runs.isEmpty else { return nil }
        let t = runs.map(\.totalSeconds).sorted()
        func q(_ p: Double) -> Double { t[min(t.count - 1, Int((Double(t.count - 1) * p).rounded()))] }
        let m = runs.compactMap(\.modelSeconds)
        let pages = max(1, runs.map(\.pageCount).reduce(0, +))
        return LatencySummary(documents: runs.count, meanSeconds: t.reduce(0, +) / Double(t.count), medianSeconds: q(0.5), p90Seconds: q(0.9),
                              meanModelSeconds: m.isEmpty ? nil : m.reduce(0, +) / Double(m.count),
                              secondsPerPage: t.reduce(0, +) / Double(pages))
    }
}

// MARK: - Fact → EvalItem

public enum EvalItems {
    public static func labKey(_ l: LabResult) -> String { l.itemId.map { "lab:\($0)" } ?? "lab:?\(TextNorm.key(l.rawName))" }
    public static func labValue(_ l: LabResult) -> String { l.displayValue + (l.unit.isEmpty ? "" : " " + l.unit) }
    public static func eventValue(_ e: ClinicalEvent) -> String { e.name.isEmpty ? e.rawText : e.name }

    /// Engine output of one document (labs, observations, events, field values) — frozen on the run.
    public static func from(_ out: ExtractionOutput, documentId: String) -> [EvalItem] {
        var items: [EvalItem] = []
        for l in out.labs { items.append(EvalItem(documentId: documentId, key: labKey(l), value: labValue(l), page: l.sourcePage, engine: engineOf(l.method, l.modelVersion, out.engine))) }
        for o in out.observations {
            items.append(EvalItem(documentId: documentId, key: "obs:\(o.itemId)", value: obsValue(o), page: o.sourcePage, engine: engineOf(o.method, o.modelVersion, out.engine)))
        }
        for e in out.events { items.append(EvalItem(documentId: documentId, key: "event:\(e.kind.rawValue)", value: eventValue(e), page: e.sourcePage, engine: engineOf(e.method, e.modelVersion, out.engine))) }
        for v in out.fieldValues {
            items.append(EvalItem(documentId: documentId, key: "field:\(v.fieldKey)", value: v.value ?? v.missing?.rawValue ?? "", engine: ModelValueFlag.base(v.updatedBy)))
        }
        return items
    }

    static func obsValue(_ o: ClinicalObservation) -> String {
        let v = o.value.map(Num.text) ?? (o.valueText.isEmpty ? o.valueRaw : o.valueText)
        return v + (o.unit.isEmpty ? "" : " " + o.unit)
    }

    static func engineOf(_ m: ExtractionMethod, _ version: String, _ fallback: String) -> String {
        m == .model ? (version.isEmpty ? "model" : version) : (version.isEmpty ? fallback : version)
    }

    /// The user's confirmed reference for the given documents: reviewed (accepted / edited) facts and facts added
    /// by hand with that document as source. Rejected and pending facts are not part of it.
    public static func confirmed(documents: Set<String>, labs: [LabResult], events: [ClinicalEvent],
                                 observations: [ClinicalObservation], values: [FieldValue]) -> (items: [EvalItem], reviewedDocuments: Set<String>, pendingDocuments: Set<String>) {
        var items: [EvalItem] = []
        var reviewed = Set<String>(), pending = Set<String>()
        func note(_ doc: String?, _ s: ReviewStatus) -> String? {
            guard let d = doc, documents.contains(d) else { return nil }
            if s == .pending { pending.insert(d); return nil }
            reviewed.insert(d)
            return s == .rejected ? nil : d
        }
        for l in labs { if let d = note(l.sourceDocumentId, l.reviewStatus) { items.append(EvalItem(documentId: d, key: labKey(l), value: labValue(l), page: l.sourcePage)) } }
        for o in observations { if let d = note(o.sourceDocumentId, o.reviewStatus) { items.append(EvalItem(documentId: d, key: "obs:\(o.itemId)", value: obsValue(o), page: o.sourcePage)) } }
        for e in events { if let d = note(e.sourceDocumentId, e.reviewStatus) { items.append(EvalItem(documentId: d, key: "event:\(e.kind.rawValue)", value: eventValue(e), page: e.sourcePage)) } }
        for v in values where v.origin == .extracted || v.origin == .manual {
            if let d = note(v.sourceDocumentId, v.reviewStatus) {
                items.append(EvalItem(documentId: d, key: "field:\(v.fieldKey)", value: v.value ?? v.missing?.rawValue ?? ""))
            }
        }
        return (items, reviewed, pending)
    }
}

// MARK: - Gold standard (imported JSON)

/// Gold-standard answers for a set of documents. Schema "cohort-atlas-gold/1" (app/docs/evaluation.md):
/// { "schema": "cohort-atlas-gold/1", "name": "...", "documents": [ { "file": "P001_lab.pdf", "sha256": "…"?,
///   "labs": [ { "item": "CEA" | 900123, "specimen": "pleuralFluid"?, "value": "12.3" | 12.3, "unit": "ng/mL" } ],
///   "observations": [ { "item": "体温", "value": "38.2", "unit": "℃" } ],
///   "diagnoses": ["…"], "procedures": ["…"], "medications": ["…"], "allergies": ["…"], "pathology": ["…"],
///   "events": [ { "kind": "diagnosis", "name": "…" } ], "fields": { "field_key": "value" } } ] }
/// Aliases accepted: "file_name"/"fileName"/"pdf", "lab_results"/"labResults", "name"/"test" for "item", "result" for "value".
public struct GoldStandard: Sendable, Hashable {
    public struct Doc: Sendable, Hashable {
        public var file: String
        public var sha256: String?
        public var labs: [(item: String, specimen: String?, value: String, unit: String)] = []
        public var observations: [(item: String, value: String, unit: String)] = []
        public var events: [(kind: ClinicalEventKind, name: String)] = []
        public var fields: [String: String] = [:]
        public static func == (a: Doc, b: Doc) -> Bool { a.file == b.file && a.sha256 == b.sha256 }
        public func hash(into h: inout Hasher) { h.combine(file); h.combine(sha256) }
    }
    public var name: String
    public var documents: [Doc]

    public enum ParseError: Error, Equatable { case notJSON, noDocuments }

    public static func parse(_ data: Data) throws -> GoldStandard {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw ParseError.notJSON }
        let obj: [String: Any]
        if let o = root as? [String: Any] { obj = o } else if let a = root as? [[String: Any]] { obj = ["documents": a] } else { throw ParseError.notJSON }
        // One document per file (synthetic test set: gold/documents/<id>.json with "file" + "mentions").
        let list = (obj["documents"] as? [[String: Any]]) ?? (obj["reports"] as? [[String: Any]])
            ?? (obj["file"] != nil || obj["file_name"] != nil ? [obj] : [])
        guard !list.isEmpty else { throw ParseError.noDocuments }
        func str(_ v: Any?) -> String? {
            if let s = v as? String { return s }
            if let n = v as? NSNumber { return Num.text(n.doubleValue) }
            return nil
        }
        func first(_ d: [String: Any], _ keys: [String]) -> Any? { keys.lazy.compactMap { d[$0] }.first }
        var docs: [Doc] = []
        for d in list {
            guard let file = str(first(d, ["file", "file_name", "fileName", "pdf", "filename"])) else { continue }
            var doc = Doc(file: (file as NSString).lastPathComponent, sha256: str(d["sha256"]))
            for l in (first(d, ["labs", "lab_results", "labResults"]) as? [[String: Any]]) ?? [] {
                guard let item = str(first(l, ["item", "itemId", "name", "test", "abbreviation"])),
                      let value = str(first(l, ["value", "result", "valueRaw"])) else { continue }
                doc.labs.append((item, str(l["specimen"]), value, str(l["unit"]) ?? ""))
            }
            for o in (first(d, ["observations", "vitals"]) as? [[String: Any]]) ?? [] {
                guard let item = str(first(o, ["item", "itemId", "name"])), let value = str(first(o, ["value", "result"])) else { continue }
                doc.observations.append((item, value, str(o["unit"]) ?? ""))
            }
            let lists: [(String, ClinicalEventKind)] = [("diagnoses", .diagnosis), ("procedures", .procedure), ("medications", .medication),
                                                         ("allergies", .allergy), ("pathology", .pathology)]
            for (k, kind) in lists {
                for v in (d[k] as? [Any]) ?? [] {
                    if let s = str(v) ?? str((v as? [String: Any])?["name"]) { doc.events.append((kind, s)) }
                }
            }
            for e in (d["events"] as? [[String: Any]]) ?? [] {
                if let k = str(e["kind"]).flatMap(ClinicalEventKind.init(rawValue:)), let n = str(first(e, ["name", "text"])) { doc.events.append((k, n)) }
            }
            for (k, v) in (d["fields"] as? [String: Any]) ?? [:] { if let s = str(v) { doc.fields[k] = s } }
            // "mentions": one entry per place a fact is printed (several per fact: value, time …) → one item per fact.
            var seenTargets = Set<String>()
            for m in (d["mentions"] as? [[String: Any]]) ?? [] {
                if let t = str(m["target_id"]) { if seenTargets.contains(t) { continue }; seenTargets.insert(t) }
                if str(m["value_kind"]) == "missing" { continue }
                switch str(m["kind"]) ?? "" {
                case "lab", "observation":
                    guard let item = str(first(m, ["app_item_id", "item_label", "abbr", "item_key", "item"])),
                          let value = str(first(m, ["value_raw", "value_num", "value", "result"])) else { continue }
                    let unit = str(m["unit"]) ?? ""
                    if str(m["kind"]) == "lab" { doc.labs.append((item, str(m["specimen"]), value, unit)) }
                    else { doc.observations.append((item, value, unit)) }
                case "event":
                    let raw = str(m["event_kind"]) ?? ""
                    let kind: ClinicalEventKind? = raw == "cytology" ? .pathology : ClinicalEventKind(rawValue: raw)
                    guard let k = kind, let name = str(first(m, ["name", "drug", "substance", "conclusion", "result", "text"])) else { continue }
                    doc.events.append((k, name))
                default: continue
                }
            }
            docs.append(doc)
        }
        guard !docs.isEmpty else { throw ParseError.noDocuments }
        return GoldStandard(name: str(obj["name"]) ?? "", documents: docs)
    }

    /// Specimen as printed ("血清", "胸水") → type, for item matching (nil when not recognised).
    static func specimen(zh s: String) -> SpecimenType? {
        let t = SpecimenType.parse(s)
        return t == .other || t == .unknown ? nil : t
    }

    /// Several gold files (one per document, or sets) imported together.
    public static func merge(_ parts: [GoldStandard]) -> GoldStandard {
        var seen = Set<String>(), docs: [Doc] = []
        for p in parts { for d in p.documents where !seen.contains(d.file.lowercased()) { seen.insert(d.file.lowercased()); docs.append(d) } }
        return GoldStandard(name: parts.map(\.name).filter { !$0.isEmpty }.first ?? "", documents: docs)
    }

    /// Re-encode in the canonical schema (stored on the project after a multi-file import).
    public func json() -> Data {
        let docs: [[String: Any]] = documents.map { d in
            var o: [String: Any] = ["file": d.file]
            if let h = d.sha256 { o["sha256"] = h }
            o["labs"] = d.labs.map { l -> [String: Any] in
                var x: [String: Any] = ["item": l.item, "value": l.value, "unit": l.unit]
                if let s = l.specimen { x["specimen"] = s }
                return x
            }
            o["observations"] = d.observations.map { ["item": $0.item, "value": $0.value, "unit": $0.unit] }
            o["events"] = d.events.map { ["kind": $0.kind.rawValue, "name": $0.name] }
            o["fields"] = d.fields
            return o
        }
        let root: [String: Any] = ["schema": "cohort-atlas-gold/1", "name": name, "documents": docs]
        return (try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .prettyPrinted])) ?? Data()
    }

    /// Gold items for the app's documents, matched by SHA-256 when given, else by file name (case-insensitive).
    /// Returns the items and the ids of the app documents that were matched.
    public func items(for documents: [Document], dictionary: LabDictionary) -> (items: [EvalItem], matched: Set<String>, unmatchedFiles: [String]) {
        var items: [EvalItem] = []
        var matched = Set<String>()
        var unmatched: [String] = []
        for g in self.documents {
            // SHA-256 first (a renamed copy still matches), then the file name.
            let doc = documents.first { d in g.sha256.map { !$0.isEmpty && d.sha256.lowercased() == $0.lowercased() } ?? false }
                ?? documents.first { $0.fileName.lowercased() == g.file.lowercased() }
            guard let d = doc else { unmatched.append(g.file); continue }
            matched.insert(d.id)
            for l in g.labs {
                let hint = l.specimen.flatMap { SpecimenType(rawValue: $0) ?? Self.specimen(zh: $0) }
                let itemId = Int(l.item) ?? dictionary.match(l.item, specimenHint: hint)?.item.id
                let key = itemId.map { "lab:\($0)" } ?? "lab:?\(TextNorm.key(l.item))"
                items.append(EvalItem(documentId: d.id, key: key, value: l.value + (l.unit.isEmpty ? "" : " " + l.unit)))
            }
            for o in g.observations {
                let itemId = Int(o.item) ?? dictionary.match(o.item)?.item.id
                items.append(EvalItem(documentId: d.id, key: itemId.map { "obs:\($0)" } ?? "obs:?\(TextNorm.key(o.item))",
                                      value: o.value + (o.unit.isEmpty ? "" : " " + o.unit)))
            }
            for e in g.events { items.append(EvalItem(documentId: d.id, key: "event:\(e.kind.rawValue)", value: e.name)) }
            for (k, v) in g.fields.sorted(by: { $0.key < $1.key }) { items.append(EvalItem(documentId: d.id, key: "field:\(k)", value: v)) }
        }
        return (items, matched, unmatched)
    }
}

// MARK: - One call for the app

public enum EvalReference: Sendable {
    /// What the reviewer accepted / corrected / added in the review screen.
    case confirmed
    /// An imported gold standard.
    case gold(GoldStandard)
}

public struct EvaluationReport: Sendable {
    public var rows: [EvalRow]
    public var summary: [FieldAccuracy]
    public var latency: LatencySummary?
    /// Latest run per evaluated document.
    public var runs: [ExtractionRun]
    public var evaluatedDocuments: Set<String>
    /// Documents with an extraction run but still pending review (left out of a `confirmed` evaluation).
    public var pendingDocuments: Set<String>
    public var unmatchedGoldFiles: [String]
}

extension ExtractionEvaluator {
    /// Latest extraction run per document, compared with the reference. For `confirmed`, a document counts once
    /// nothing from it is pending any more; for `gold`, every document named in the gold file with a run counts.
    public static func evaluate(runs allRuns: [ExtractionRun], documents: [Document], labs: [LabResult], events: [ClinicalEvent],
                                observations: [ClinicalObservation], values: [FieldValue], reference: EvalReference,
                                dictionary: LabDictionary = .builtIn) -> EvaluationReport {
        var latest: [String: ExtractionRun] = [:]
        for r in allRuns where (latest[r.documentId]?.startedAt ?? .distantPast) <= r.startedAt { latest[r.documentId] = r }
        let withRuns = Set(latest.keys)
        var refItems: [EvalItem] = []
        var docs = Set<String>()
        var pending = Set<String>()
        var unmatched: [String] = []
        switch reference {
        case .confirmed:
            let c = EvalItems.confirmed(documents: withRuns, labs: labs, events: events, observations: observations, values: values)
            pending = c.pendingDocuments
            docs = c.reviewedDocuments.subtracting(pending)
            refItems = c.items.filter { docs.contains($0.documentId) }
        case .gold(let g):
            let m = g.items(for: documents, dictionary: dictionary)
            docs = m.matched.intersection(withRuns)
            unmatched = m.unmatchedFiles
            refItems = m.items
        }
        let runs = docs.compactMap { latest[$0] }.sorted { $0.startedAt < $1.startedAt }
        let extracted = runs.flatMap(\.items)
        let rows = compare(extracted: extracted, reference: refItems, documents: docs, dictionary: dictionary)
        return EvaluationReport(rows: rows, summary: summarize(rows), latency: LatencySummary.of(runs), runs: runs,
                                evaluatedDocuments: docs, pendingDocuments: pending, unmatchedGoldFiles: unmatched)
    }
}
