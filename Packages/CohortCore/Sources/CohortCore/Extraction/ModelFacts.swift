// OiOi Cohort Atlas · MedGemma fact extraction: prompt, JSON schema and validation (pure Swift, tested on Linux).
//
// The on-device model (MedGemma 2 E4B via LiteRT-LM, app target only) gets one de-identified document and the lab
// rows that OCR + rules already read from it, and answers ONE JSON object:
//   diagnoses / procedures / medications / allergies — what the document states, each with verbatim evidence + page;
//   lab_corrections — fixes to rule-read lab rows (OCR digit errors, wrong unit, wrong item), by row number.
// Nothing the model says is trusted as is:
//   • evidence must be found in the document text (normalised) — otherwise confidence ≤ 0.3;
//   • the evidence line gives the page and the highlight box shown in review;
//   • a correction must name an existing row, parse as a result, and differ from what the rules read;
//   • every value lands as a PENDING fact (method = model, modelVersion, ruleVersion = prompt version) that a person
//     confirms in the review screen. This is research data curation, not diagnosis.

import Foundation

public enum ModelFacts {
    public static let promptVersion = "medgemma-facts-1"

    public struct LabCorrection: Sendable, Hashable {
        public var row: Int
        public var item: String?
        public var value: String
        public var unit: String?
        public var evidence: String
        public var confidence: Double
    }

    public struct Result: Sendable {
        public var events: [ClinicalEvent] = []
        /// Rule lab rows rewritten by a model correction (same id: they replace the pending rule rows).
        public var correctedLabs: [LabResult] = []
        /// Raw candidates dropped by validation (for the evaluation log).
        public var dropped = 0
    }

    // MARK: prompt

    public static func prompt(pages: [PageText], labs: [LabResult], maxChars: Int = 14_000) -> (system: String, user: String) {
        let system = """
        You read ONE de-identified clinical document (Chinese, English or both) for research data curation. This is not diagnosis.
        Return ONLY one JSON object with these arrays (empty when the document has none):
        {"diagnoses":[{"text":string,"evidence":string,"page":int,"date":string|null,"confidence":number}],
         "procedures":[{"text":string,"evidence":string,"page":int,"date":string|null,"confidence":number}],
         "medications":[{"text":string,"dose":string|null,"route":string|null,"frequency":string|null,"evidence":string,"page":int,"confidence":number}],
         "allergies":[{"text":string,"evidence":string,"page":int,"confidence":number}],
         "lab_corrections":[{"row":int,"item":string|null,"value":string,"unit":string|null,"evidence":string,"confidence":number}]}
        Rules: copy "evidence" verbatim from the document (at most 80 characters); "text" is the term as written, without
        numbering; dates as YYYY-MM-DD or YYYY-MM-DD HH:mm only when written next to the item; list a diagnosis only when the
        document states it (not "rule out", not family history); "否认药物过敏" means no allergy — return none.
        lab_corrections: only when a numbered lab row below was misread (digits, decimal point, unit, comparator, item name)
        and the document text shows the correct result; never invent rows. Confidence 0–1. Do not explain.
        """
        var rows = ""
        for (i, l) in labs.enumerated() {
            rows += "\(i + 1). [p\(l.sourcePage ?? 1)] \(l.rawName) = \(l.valueRaw) \(l.unit)\(l.refText.isEmpty ? "" : " (ref \(l.refText))")\n"
        }
        var doc = ""
        for p in pages {
            let chunk = "[page \(p.page)]\n" + p.text + "\n"
            if doc.count + chunk.count > maxChars { doc += String(chunk.prefix(max(0, maxChars - doc.count))); break }
            doc += chunk
        }
        let user = (labs.isEmpty ? "Lab rows read by OCR + rules: none\n" : "Lab rows read by OCR + rules:\n" + rows) + "\nDocument:\n" + doc
        return (system, user)
    }

    /// JSON schema for constrained decoding (LiteRT-LM `ResponseFormat.json(schema:)`).
    public static var jsonSchema: [String: Any] {
        func item(_ extra: [String: Any] = [:], required: [String] = ["text", "evidence", "confidence"]) -> [String: Any] {
            var props: [String: Any] = ["text": ["type": "string"], "evidence": ["type": "string"], "page": ["type": "integer"],
                                        "confidence": ["type": "number"]]
            for (k, v) in extra { props[k] = v }
            return ["type": "array", "items": ["type": "object", "properties": props, "required": required]]
        }
        let nullableString: [String: Any] = ["type": ["string", "null"]]
        let corr: [String: Any] = ["type": "array", "items": ["type": "object", "properties": [
            "row": ["type": "integer"], "item": nullableString, "value": ["type": "string"], "unit": nullableString,
            "evidence": ["type": "string"], "confidence": ["type": "number"]], "required": ["row", "value", "evidence", "confidence"]]]
        return ["type": "object", "properties": [
            "diagnoses": item(["date": nullableString]), "procedures": item(["date": nullableString]),
            "medications": item(["dose": nullableString, "route": nullableString, "frequency": nullableString]),
            "allergies": item(), "lab_corrections": corr],
            "required": ["diagnoses", "procedures", "medications", "allergies", "lab_corrections"]]
    }

    // MARK: validation

    /// Parse and validate a model answer for one document. `ruleEvents` are the events the rules already found
    /// (the model does not add the same event twice); `labs` are the rule rows in the order they were numbered.
    public static func parse(_ response: String, pages: [PageText], labs: [LabResult], ruleEvents: [ClinicalEvent] = [],
                             patientId: String, documentId: String, modelVersion: String, dictionary: LabDictionary = .builtIn,
                             now: Date = Date()) -> Result {
        var result = Result()
        guard let json = LLMExtraction.firstJSONObject(in: response), let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return result }
        let lines = pages.flatMap(\.lines)
        let source = TextNorm.key(pages.map(\.text).joined(separator: "\n"))
        var seen = Set(ruleEvents.map { "\($0.kind.rawValue)|\(TextNorm.key($0.name))" })

        func str(_ v: Any?) -> String? {
            if let s = v as? String { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
            if let n = v as? NSNumber { return Num.text(n.doubleValue) }
            return nil
        }
        /// Line holding the evidence (exact normalised containment first, then the line with the longest common run).
        func locate(_ evidence: String) -> TextLine? {
            let k = TextNorm.key(evidence)
            guard !k.isEmpty else { return nil }
            if let l = lines.first(where: { TextNorm.key($0.text).contains(k) }) { return l }
            if let l = lines.first(where: { let t = TextNorm.key($0.text); return t.count >= 4 && k.contains(t) }) { return l }
            return nil
        }
        func grounded(_ evidence: String, _ conf: Double) -> (Double, TextLine?) {
            let k = TextNorm.key(evidence)
            let ok = !k.isEmpty && source.contains(k)
            let c = min(1, max(0, conf))
            return (ok ? c : min(c, 0.3), locate(evidence))
        }

        let kinds: [(String, ClinicalEventKind)] = [("diagnoses", .diagnosis), ("procedures", .procedure),
                                                     ("medications", .medication), ("allergies", .allergy)]
        for (field, kind) in kinds {
            for item in (obj[field] as? [[String: Any]]) ?? [] {
                guard var text = str(item["text"]) else { result.dropped += 1; continue }
                text = text.replacingOccurrences(of: #"^\s*\d+[.、)]\s*"#, with: "", options: .regularExpression)
                // Negated allergy statements are not allergies.
                if kind == .allergy, ["否认", "无药物过敏", "无过敏", "no known", "nkda", "denies"].contains(where: { TextNorm.key(text).contains(TextNorm.key($0)) }) {
                    result.dropped += 1; continue
                }
                let key = "\(kind.rawValue)|\(TextNorm.key(text))"
                guard text.count >= 2, !seen.contains(key) else { result.dropped += 1; continue }
                seen.insert(key)
                let evidence = str(item["evidence"]) ?? ""
                let (conf, line) = grounded(evidence, (item["confidence"] as? NSNumber)?.doubleValue ?? 0.5)
                let date = str(item["date"]).flatMap(DayMath.parse)
                var detail: [String: String] = [:]
                for k in ["dose", "route", "frequency"] { if let v = str(item[k]) { detail[k] = v } }
                // Drugs: brand / salt names map to the generic name (synonym table); the printed name is kept.
                var name = text
                if kind == .medication {
                    let generic = dictionary.canonicalDrug(text)
                    if TextNorm.key(generic) != TextNorm.key(text) { detail["printedName"] = text; name = generic }
                }
                if !evidence.isEmpty { detail["evidence"] = String(evidence.prefix(120)) }
                let page = line?.page ?? (item["page"] as? NSNumber)?.intValue
                result.events.append(ClinicalEvent(patientId: patientId, kind: kind, rawText: line?.text ?? text, name: name, startAt: date,
                                                   detail: detail, sourceDocumentId: documentId, sourcePage: page, method: .model,
                                                   confidence: (conf * 100).rounded() / 100, reviewStatus: .pending,
                                                   startPrecision: date == nil ? nil : (str(item["date"])!.contains(":") ? .minute : .day),
                                                   sourceBox: line?.box, modelVersion: modelVersion, ruleVersion: promptVersion, extractedAt: now))
            }
        }

        for item in (obj["lab_corrections"] as? [[String: Any]]) ?? [] {
            guard let row = (item["row"] as? NSNumber)?.intValue, row >= 1, row <= labs.count, let raw = str(item["value"]) else { result.dropped += 1; continue }
            var l = labs[row - 1]
            guard l.reviewStatus == .pending, l.method != .manual else { result.dropped += 1; continue }
            let parsed = ResultValueParser.parse(raw)
            guard parsed.kind != .text || !parsed.valueText.isEmpty else { result.dropped += 1; continue }
            let unit = str(item["unit"]).map(dictionary.canonicalUnit) ?? l.unit
            var itemId = l.itemId
            if let name = str(item["item"]), let m = dictionary.match(name, specimenHint: l.specimen) { itemId = m.item.id }
            let changed = parsed.value != l.value || parsed.comparator != l.comparator || parsed.kind != l.valueKind
                || (parsed.value == nil && TextNorm.key(parsed.valueText) != TextNorm.key(l.valueText)) || unit != l.unit || itemId != l.itemId
            guard changed else { result.dropped += 1; continue }
            let evidence = str(item["evidence"]) ?? ""
            let (conf, _) = grounded(evidence, (item["confidence"] as? NSNumber)?.doubleValue ?? 0.5)
            // The printed literal (valueRaw) stays what OCR read, so the reviewer sees both.
            l.value = parsed.value; l.comparator = parsed.comparator; l.valueText = parsed.valueText; l.valueKind = parsed.kind
            if let f = parsed.flag { l.flag = f }
            l.unit = unit
            if itemId != l.itemId, let id = itemId, let it = dictionary.item(id: id) { l.itemId = id; l.specimen = it.specimen }
            l.method = .model
            l.modelVersion = modelVersion
            l.ruleVersion = l.ruleVersion.isEmpty ? promptVersion : "\(l.ruleVersion)+\(promptVersion)"
            l.confidence = (min(conf, 0.95) * 100).rounded() / 100
            l.extractedAt = now
            result.correctedLabs.append(l)
        }
        return result
    }

    /// Apply a model result to the rule output of the same document.
    public static func merge(_ r: Result, into out: inout ExtractionOutput) {
        for c in r.correctedLabs { if let i = out.labs.firstIndex(where: { $0.id == c.id }) { out.labs[i] = c } }
        out.events += r.events
    }
}
