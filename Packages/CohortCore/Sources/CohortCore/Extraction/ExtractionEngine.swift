// OiOi Cohort Atlas · extraction engines.
// Pipeline (app side): PDFKit text layer → (if empty) Vision OCR → RowAssembler → ExtractionEngine.
//   RuleEngine     — lab-report rows, diagnoses lists, thoracentesis / cytology mentions. Runs everywhere.
//   MedGemmaEngine — app target only, behind the COHORT_MEDGEMMA compile flag; it uses LLMExtraction (below)
//                    to build the prompt and to validate the model's JSON, so the model never writes to the
//                    database unchecked: unknown keys are dropped, codes must exist, evidence must be found in
//                    the source text or the confidence is cut.

import Foundation

public struct ExtractionInput: Sendable {
    public var documentId: String
    public var patientId: String
    public var kind: DocumentKind
    public var pages: [PageText]
    /// Research fields the engine should fill (model engines); the rule engine fills the fact layer.
    public var fields: [FieldDefinition]
    public init(documentId: String, patientId: String, kind: DocumentKind, pages: [PageText], fields: [FieldDefinition]) {
        self.documentId = documentId; self.patientId = patientId; self.kind = kind; self.pages = pages; self.fields = fields
    }
}

public struct ExtractionOutput: Sendable {
    public var labs: [LabResult]
    public var events: [ClinicalEvent]
    public var fieldValues: [FieldValue]
    /// One specimen per lab report: every lab row of the report points at it (MIMIC `specimen_id`).
    public var specimens: [Specimen]
    /// Vitals / measurements / scores / drainage found on the document (items outside the lab domain).
    public var observations: [ClinicalObservation]
    /// Suggested document kind when the input said `.other`.
    public var detectedKind: DocumentKind?
    public var engine: String
    public init(labs: [LabResult] = [], events: [ClinicalEvent] = [], fieldValues: [FieldValue] = [], detectedKind: DocumentKind? = nil,
                engine: String, specimens: [Specimen] = [], observations: [ClinicalObservation] = []) {
        self.labs = labs; self.events = events; self.fieldValues = fieldValues; self.detectedKind = detectedKind; self.engine = engine
        self.specimens = specimens; self.observations = observations
    }
}

public protocol ExtractionEngine: Sendable {
    var engineId: String { get }
    var version: String { get }
    func extract(_ input: ExtractionInput, projectId: String) async throws -> ExtractionOutput
}

// MARK: - Rule engine

public struct RuleEngine: ExtractionEngine {
    public let engineId = "rule"
    public let version = "1.1"
    /// Version of the lab-report parsing rules (recorded as `ruleVersion` on every extracted fact).
    public static let parserVersion = "lab-parser-3"
    public var parser: LabReportParser

    public init(dictionary: LabDictionary = .builtIn) { parser = LabReportParser(dictionary: dictionary) }

    public func extract(_ input: ExtractionInput, projectId: String) async throws -> ExtractionOutput {
        extractSync(input, projectId: projectId)
    }

    public func extractSync(_ input: ExtractionInput, projectId: String) -> ExtractionOutput {
        let fullText = input.pages.map(\.text).joined(separator: "\n")
        let kind = input.kind == .other ? Self.detectKind(fullText) : input.kind
        var out = ExtractionOutput(detectedKind: kind, engine: "\(engineId)-\(version)")

        let now = Date()
        let engineVersion = "\(engineId)-\(version)"
        if kind == .labReport || kind == .other || kind == .inpatientRecord {
            // One parsed report per page header: a PDF with several reports gets one specimen (and its own times)
            // per report, and each report's specimen maps only its own rows.
            for report in parser.parseReports(pages: input.pages) {
                let labRows = report.rows.filter { $0.item?.domain.isLab ?? true }
                let obsRows = report.rows.filter { !($0.item?.domain.isLab ?? true) }
                // One report = one specimen: all its rows share the id; the report number is stored only hashed.
                var specimenId: String?
                if !labRows.isEmpty {
                    let type = report.specimen ?? labRows.compactMap { $0.item?.specimen }.first ?? .unknown
                    let sp = Specimen(patientId: input.patientId, type: type, collectedAt: report.sampledAt,
                                      reportNo: ReportNumber.deidentify(report.reportNumberRaw, salt: projectId),
                                      collectedPrecision: report.sampledPrecision, receivedAt: report.receivedAt,
                                      reportedAt: report.reportedAt, reportedPrecision: report.reportedPrecision,
                                      orderDept: report.orderDept, priority: report.priority, sourceDocumentId: input.documentId,
                                      sourcePage: labRows.first?.page, method: .rule, modelVersion: engineVersion,
                                      ruleVersion: Self.parserVersion, confidence: labRows.map(\.confidence).min() ?? 1,
                                      reviewStatus: .pending, extractedAt: now)
                    out.specimens.append(sp)
                    specimenId = sp.id
                }
                out.labs += labRows.map { r in
                    LabResult(patientId: input.patientId, specimenId: specimenId, specimen: r.item?.specimen ?? report.specimen ?? .unknown,
                              itemId: r.item?.id, rawName: r.rawName, comparator: r.comparator, value: r.value, valueText: r.valueText,
                              unit: r.unit, refLow: r.refLow, refHigh: r.refHigh, refText: r.refText, flag: r.flag,
                              sampledAt: report.sampledAt, reportedAt: report.reportedAt,
                              sourceDocumentId: input.documentId, sourcePage: r.page, sourceBox: r.box,
                              method: .rule, modelVersion: engineVersion, confidence: r.confidence, reviewStatus: .pending,
                              valueRaw: r.valueRaw, valueKind: r.valueKind, sampledPrecision: report.sampledPrecision,
                              reportedPrecision: report.reportedPrecision, receivedAt: report.receivedAt,
                              ruleVersion: Self.parserVersion, extractedAt: now)
                }
                // Vital signs printed on a report go to the observation table (one concept, one table).
                out.observations += obsRows.compactMap { r in
                    guard let item = r.item else { return nil }
                    return ClinicalObservation(patientId: input.patientId, itemId: item.id, observedAt: report.sampledAt ?? report.reportedAt,
                                       timePrecision: report.sampledAt != nil ? report.sampledPrecision : report.reportedPrecision,
                                       valueRaw: r.valueRaw, valueKind: r.valueKind, comparator: r.comparator, value: r.value,
                                       valueText: r.valueText, unit: r.unit, sourceDocumentId: input.documentId, sourcePage: r.page,
                                       sourceBox: r.box, method: .rule, modelVersion: engineVersion, ruleVersion: Self.parserVersion,
                                       confidence: r.confidence, reviewStatus: .pending, extractedAt: now)
                }
            }
        }
        out.events += Self.diagnoses(input, fullText: fullText, isLabReport: kind == .labReport)
        out.events += Self.procedures(input)
        out.events += Self.cytology(input)
        return out
    }

    public static func detectKind(_ text: String) -> DocumentKind {
        // b16: the heading wins over words in the body (a discharge summary quotes 参考范围 from its lab table; a
        // 59-page chart was named 化验单). Page breaks are not known here: the first lines are the title region.
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let title = DocumentKindDetector.titleKind(Array(lines.prefix(AdmissionSplitter.headerLines))) {
            let k = DocumentKindDetector.kind(titles: [title], fallbackText: "")
            if k != .other { return k }
        }
        let t = text
        if ["病案首页", "病案首頁"].contains(where: t.contains) { return .inpatientRecord }
        if ["检验报告", "檢驗報告", "检验项目", "参考范围", "參考範圍", "Reference range", "LABORATORY"].contains(where: t.contains) { return .labReport }
        if ["出院小结", "出院記錄", "出院记录", "Discharge summary"].contains(where: t.contains) { return .dischargeSummary }
        if ["入院记录", "入院記錄", "Admission note"].contains(where: t.contains) { return .admissionNote }
        if ["病理诊断", "病理診斷", "细胞学", "細胞學", "Pathology"].contains(where: t.contains) { return .pathologyReport }
        if ["手术记录", "手術記錄", "操作记录", "Operative note"].contains(where: t.contains) { return .operativeNote }
        if ["病程记录", "病程記錄"].contains(where: t.contains) { return .progressNote }
        return .other
    }

    /// "出院诊断：1. 右侧胸腔积液 2. 肺腺癌" → one diagnosis event per numbered item.
    /// On a lab report "临床诊断" is the ordering diagnosis printed in the header (not a documented diagnosis): skipped.
    /// A diagnosis ends at the next "label:" on the same line ("… 送检医生: …").
    static func diagnoses(_ input: ExtractionInput, fullText: String, isLabReport: Bool = false) -> [ClinicalEvent] {
        var out: [ClinicalEvent] = []
        for page in input.pages {
            let lines = page.lines.map { TextNorm.halfWidth($0.text) }
            for (i, line) in lines.enumerated() {
                guard let r = line.range(of: #"(出院诊断|入院诊断|初步诊断|诊断|診斷|Diagnos[ie]s)\s*[:：]"#, options: .regularExpression) else { continue }
                if isLabReport, line[..<r.upperBound].contains("临床诊断") || line[..<r.upperBound].contains("臨床診斷") { continue }
                var body = String(line[r.upperBound...])
                if let next = body.range(of: #"\s[\p{Han}A-Za-z]{2,8}\s*[:：]"#, options: .regularExpression) { body = String(body[..<next.lowerBound]) }
                // Continuation lines that start with a number ("2. 肺腺癌").
                var j = i + 1
                while j < lines.count, lines[j].range(of: #"^\s*\d+[.、)]"#, options: .regularExpression) != nil { body += " " + lines[j]; j += 1 }
                let items = body.components(separatedBy: CharacterSet(charactersIn: "；;")).flatMap { part in
                    part.replacingOccurrences(of: #"\d+[.、)]\s*"#, with: "\n", options: .regularExpression).split(separator: "\n")
                }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }
                for item in items {
                    out.append(ClinicalEvent(patientId: input.patientId, kind: .diagnosis, rawText: item,
                                             sourceDocumentId: input.documentId, sourcePage: page.page, method: .rule,
                                             confidence: 0.7, reviewStatus: .pending, ruleVersion: "diagnosis-list-1", extractedAt: Date()))
                }
            }
        }
        return out
    }

    /// "2024-03-02 10:15 行右侧胸腔穿刺术" → procedure event (candidate index event, reviewer confirms).
    static func procedures(_ input: ExtractionInput) -> [ClinicalEvent] {
        var out: [ClinicalEvent] = []
        for page in input.pages {
            for l in page.lines {
                let t = TextNorm.halfWidth(l.text)
                guard t.contains("胸腔穿刺") || t.contains("胸穿") || t.lowercased().contains("thoracentesis") else { continue }
                let date = t.range(of: #"\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}日?(\s+\d{1,2}:\d{2})?"#, options: .regularExpression).flatMap { DayMath.parse(String(t[$0])) }
                let side = t.contains("右") ? "右侧" : t.contains("左") ? "左侧" : ""
                out.append(ClinicalEvent(patientId: input.patientId, kind: .procedure, rawText: t, name: "胸腔穿刺术",
                                         startAt: date, detail: side.isEmpty ? [:] : ["side": side],
                                         sourceDocumentId: input.documentId, sourcePage: page.page, method: .rule,
                                         confidence: date == nil ? 0.5 : 0.75, reviewStatus: .pending,
                                         startPrecision: date == nil ? nil : (t.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression) == nil ? TimePrecision.day : .minute),
                                         sourceBox: l.box, modelVersion: "rule", ruleVersion: "thoracentesis-1", extractedAt: Date()))
            }
        }
        return out
    }

    /// Cytology / pathology conclusion: "找到癌细胞" / "未见恶性肿瘤细胞" → pathology event with a category.
    static func cytology(_ input: ExtractionInput) -> [ClinicalEvent] {
        var out: [ClinicalEvent] = []
        for page in input.pages {
            for l in page.lines {
                let t = TextNorm.halfWidth(l.text)
                guard t.contains("癌细胞") || t.contains("癌細胞") || t.contains("肿瘤细胞") || t.contains("恶性") || t.contains("異型") || t.contains("异型") else { continue }
                let category: String
                if t.contains("未见") || t.contains("未找到") || t.contains("未發現") || t.contains("阴性") { category = "阴性" }
                else if t.contains("可疑") || t.contains("异型") || t.contains("異型") || t.contains("非典型") { category = "可疑或非典型" }
                else if t.contains("找到") || t.contains("见") || t.contains("阳性") { category = "恶性阳性" }
                else { continue }
                out.append(ClinicalEvent(patientId: input.patientId, kind: .pathology, rawText: t, name: category,
                                         sourceDocumentId: input.documentId, sourcePage: page.page, method: .rule,
                                         confidence: 0.65, reviewStatus: .pending, sourceBox: l.box, modelVersion: "rule",
                                         ruleVersion: "cytology-1", extractedAt: Date()))
            }
        }
        return out
    }
}

// MARK: - LLM prompt + response validation (used by the MedGemma adapter)

public enum LLMExtraction {
    public struct Candidate: Sendable, Hashable {
        public var fieldKey: String
        public var value: String?
        public var missing: MissingCode?
        public var evidence: String
        public var page: Int?
        public var confidence: Double
        /// b21: what the card should tell the reviewer about this answer (the model also marked it missing …).
        public var flags: [ModelValueFlag] = []
    }

    /// System + user prompt. The page text is passed already scrubbed. Output contract: one JSON object.
    public static func prompt(fields: [FieldDefinition], pages: [PageText], maxChars: Int = 12_000) -> (system: String, user: String) {
        let system = """
        You extract research variables from one de-identified clinical document (Chinese or English).
        Return ONLY a JSON object: {"fields":[{"key":string,"value":string|null,"missing":null|"ND"|"NR"|"NA"|"UV","evidence":string,"page":int,"confidence":number}]}.
        Rules: use only the keys listed; copy "evidence" verbatim from the document (≤ 80 characters); for coded fields
        answer with one of the listed codes exactly; numbers without units, in the unit given; dates as YYYY-MM-DD or
        YYYY-MM-DD HH:mm; if the document does not mention a field, omit it; never guess; confidence 0–1.
        This is research data curation, not diagnosis.
        """
        var spec = ""
        for f in fields where !f.isDeprecated {
            spec += "- \(f.key) (\(f.type.rawValue)\(f.unit.isEmpty ? "" : ", unit \(f.unit)")): \(f.label)"
            if let codes = f.codingTable?.codes, !codes.isEmpty { spec += " — codes: " + codes.map(\.code).joined(separator: " | ") }
            if !f.condition.isEmpty { spec += " — \(f.condition)" }
            if !f.extractionHint.isEmpty { spec += " — hint: \(f.extractionHint)" }
            spec += "\n"
        }
        var doc = ""
        for p in pages {
            let chunk = "[page \(p.page)]\n" + p.text + "\n"
            if doc.count + chunk.count > maxChars { doc += String(chunk.prefix(max(0, maxChars - doc.count))); break }
            doc += chunk
        }
        return (system, "Fields:\n\(spec)\nDocument:\n\(doc)")
    }

    /// Parse and validate a model response against the field list and the source text.
    public static func parse(_ response: String, fields: [FieldDefinition], sourceText: String) -> [Candidate] {
        guard let json = firstJSONObject(in: response), let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = (obj["fields"] ?? obj["f"]) as? [[String: Any]] else { return [] }
        let byKey = Dictionary(fields.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let normalizedSource = TextNorm.key(sourceText)
        var out: [Candidate] = []
        for item in arr {
            // b17: compact answers use k / v / m / e / c / p.
            func any(_ long: String, _ short: String) -> Any? { item[long] ?? item[short] }
            guard let key = any("key", "k") as? String, let f = byKey[key] else { continue }
            let raw = (any("value", "v") as? String) ?? (any("value", "v") as? NSNumber)?.stringValue
            let markedMissing = (any("missing", "m") as? String).flatMap(modelMissingCode)
            var conf = min(1, max(0, (any("confidence", "c") as? NSNumber)?.doubleValue ?? 0.5))
            let evidence = (any("evidence", "e") as? String) ?? ""
            // Grounding: evidence must be found in the (normalised) source, otherwise the value is suspect.
            if evidence.isEmpty || !normalizedSource.contains(TextNorm.key(evidence)) { conf = min(conf, 0.3) }
            // b21 (proposal-b21-missing-marker.md R1–R4): read the value first, then decide between it and the code.
            var value: String?, missing: MissingCode?, flags: [ModelValueFlag] = []
            var cleaned = raw.map(cleanModelValue) ?? ""
            if ["null", "none", "nil"].contains(cleaned.lowercased()) { cleaned = "" }   // a JSON null written as text
            if !cleaned.isEmpty {
                let word = f.codingTable?.match(cleaned) == nil ? modelMissingWord(cleaned) : nil
                let (v, m, issue) = TableImporter.normalize(cleaned, for: f)
                if let w = word ?? m {
                    missing = w                                   // R3: the value is itself a missing word ("未记录", "不详")
                } else if issue == nil, let v {
                    value = v                                     // R2: a clean value wins over a contradicting code
                    if markedMissing != nil { conf = min(conf, 0.6); flags.append(.alsoMarkedMissing) }
                } else if let m = markedMissing {
                    missing = m                                   // R4: unreadable text + a code → the code
                } else {
                    value = v; conf = min(conf, 0.2)              // unreadable text, no code: kept for review (as before)
                }
            } else {
                missing = markedMissing                           // R4: no value → the code (none → skipped)
            }
            guard value != nil || missing != nil else { continue }
            out.append(Candidate(fieldKey: key, value: value, missing: missing, evidence: evidence,
                                 page: (any("page", "p") as? NSNumber)?.intValue, confidence: (conf * 100).rounded() / 100, flags: flags))
        }
        return out
    }

    // MARK: b21 — model answers: "值 + 缺失标记" and a leading colon

    /// R1: what MedGemma writes before a value under constrained decoding (":64", "：12.0", " = 155") is dropped — only at
    /// the start, so "1:320", "<0.5" and "-3.2" are untouched. Table import keeps `Num.parse` / `MissingCode.parse` as they are.
    public static func cleanModelValue(_ raw: String) -> String {
        let lead: Set<Character> = [":", "：", ";", "；", ",", "，", "、", "=", "＝"]
        var t = Substring(raw)
        while let c = t.first, c.isWhitespace || lead.contains(c) { t = t.dropFirst() }
        return String(t).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The model's `m`: trimmed, half-width, upper-cased, then ND / NR / NA / UV ("nd", " ND" count).
    public static func modelMissingCode(_ raw: String) -> MissingCode? {
        MissingCode(rawValue: TextNorm.halfWidth(raw).trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }

    /// R3: a value that only says nothing is written. The table-import words plus 不详 / 未知 / 未提及 (→ 未记录), on the
    /// model path only.
    public static func modelMissingWord(_ raw: String) -> MissingCode? {
        if let m = MissingCode.parse(raw) { return m }
        switch TextNorm.key(raw) {
        case "不详", "未知", "未提及", "unknown": return .notRecorded
        default: return nil
        }
    }

    /// The first balanced {...} in a response (tolerates ```json fences and chatter).
    /// The model's JSON object from a free-text answer. Real MedGemma answers (device test, b4) start with a
    /// ```json markdown fence; others add a sentence before or after, or stop mid-object at the token limit.
    /// Order: (1) the body of the first ```json / ``` fence, (2) every "{" in turn whose balanced object parses as a
    /// JSON object, (3) a truncated object closed by `repairTruncated`. Returns the JSON text of the object.
    public static func firstJSONObject(in s: String) -> String? {
        var candidates: [String] = []
        if let fenced = fencedBody(s) { candidates.append(fenced) }
        candidates.append(s)
        for text in candidates {
            var from = text.startIndex
            while let start = text[from...].firstIndex(of: "{") {
                // Unbalanced from here = truncated: an inner object must not be taken for the answer.
                guard let obj = balancedObject(text, from: start) else { break }
                if isJSONObject(obj) { return obj }
                from = text.index(after: start)
            }
        }
        // Truncated answer: close what is open, keep it only if it then parses.
        for text in candidates {
            guard let start = text.firstIndex(of: "{"), balancedObject(text, from: start) == nil,
                  let repaired = repairTruncated(String(text[start...])), isJSONObject(repaired) else { continue }
            return repaired
        }
        return nil
    }

    /// Body of the first markdown code fence (```json … ``` or ``` … ```); an unclosed fence runs to the end.
    static func fencedBody(_ s: String) -> String? {
        guard let open = s.range(of: "```") else { return nil }
        var body = s[open.upperBound...]
        if let nl = body.firstIndex(of: "\n") , body[..<nl].allSatisfy({ $0.isLetter || $0 == " " }) {
            body = body[body.index(after: nl)...]          // language tag ("json", "JSON")
        }
        if let close = body.range(of: "```") { body = body[..<close.lowerBound] }
        let t = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    static func balancedObject(_ s: String, from start: String.Index) -> String? {
        var depth = 0, inString = false, escaped = false
        var i = start
        while i < s.endIndex {
            let c = s[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
            } else if c == "\"" { inString = true }
            else if c == "{" { depth += 1 }
            else if c == "}" { depth -= 1; if depth == 0 { return String(s[start...i]) } }
            i = s.index(after: i)
        }
        return nil
    }

    static func isJSONObject(_ s: String) -> Bool {
        guard let d = s.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: d)) is [String: Any]
    }

    /// Close an object cut off at the token limit: drop a dangling partial token after the last complete value,
    /// close an open string, then the open arrays / objects in reverse order. Values cut mid-way are lost, never invented.
    static func repairTruncated(_ s: String) -> String? {
        var stack: [Character] = []
        var inString = false, escaped = false
        var lastSafe: String.Index?            // after the last complete value / container end, outside strings
        var stackAtSafe: [Character] = []
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
            } else {
                switch c {
                case "\"": inString = true
                case "{": stack.append("}")
                case "[": stack.append("]")
                case "}", "]":
                    guard stack.popLast() == c else { return nil }
                    lastSafe = s.index(after: i); stackAtSafe = stack
                case ",":
                    lastSafe = i; stackAtSafe = stack
                default: break
                }
            }
            i = s.index(after: i)
        }
        guard let cut = lastSafe, !stackAtSafe.isEmpty else { return nil }
        var out = String(s[..<cut])
        while let last = out.last, last == "," || last.isWhitespace { out.removeLast() }
        out += String(stackAtSafe.reversed())
        return out
    }
}
