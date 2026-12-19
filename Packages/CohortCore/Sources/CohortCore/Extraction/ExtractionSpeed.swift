// OiOi Cohort Atlas · b17 抽取提速 (pure Swift, tested on Linux).
//
//   PageRouter        — what each page is (病案首页 / 入院记录 / 病程 / 化验 / 影像 / 医嘱 / 护理 / 知情同意 …, from its
//                       title lines; one page can carry several titles "病程记录 / 用药医嘱单 / 知情同意 / 护理记录摘要").
//                       Only pages that matter go to the model: nursing-only and consent-only pages never; lab pages
//                       whose table the rules read cleanly not for the facts step; research fields see only the pages
//                       that mention them — across the WHOLE record (fixes b16's "fields see the first 4 500
//                       characters" bug).
//   RuleFieldFiller   — research fields the rules can read (入院/出院日期, ASA, ECOG, TNM, "label：value", fields linked
//                       to a lab item the rules found). The model is asked only for the rest.
//   ModelPlanner      — the model calls of one document: compact constrained JSON, answer budget 300–600 tokens by
//                       field count / chunk size (was 1 500 per call), one shared system prompt per step (prefix reuse).
//   ExtractionStages  — per-stage timings stored with the run (diagnostic view).
//   ExtractionJobProgress / ExtractionETA — per-document progress and remaining time from measured rates.
// The offline model never computes statistics: it only reads values that the document states.

import Foundation

// MARK: - Page routing

public enum PageClass: String, Codable, Sendable, CaseIterable, Hashable {
    case frontPage, admissionNote, progressNote, dischargeSummary, operativeNote, anesthesiaRecord, pathologyReport,
         labReport, imagingReport, orders, consent, nursing
}

public struct PageRoute: Sendable, Hashable {
    public var page: Int
    public var classes: Set<PageClass>
    public var characters: Int
    /// Sent to the model for diagnoses / procedures / medications / allergies / lab corrections.
    public var toFacts: Bool
    /// Never sent to the model (nursing-only / consent-only).
    public var skipped: Bool { !toFacts && !toFieldsCandidate }
    /// May be sent for research fields (only when a field is mentioned on it).
    public var toFieldsCandidate: Bool
}

public enum PageRouter {
    /// Pages that never go to the model.
    public static let neverClasses: Set<PageClass> = [.nursing, .consent]
    /// Pages that are not read for facts (diagnoses / procedures / medications / allergies): reports whose content the
    /// rules or the fields step cover. Lab pages still go when a rule row there is unsure (lab corrections).
    public static let notForFacts: Set<PageClass> = [.labReport, .imagingReport]
    /// A rule lab row at or above this confidence needs no model correction.
    public static let sureLabConfidence = 0.9

    /// Every title kind printed in the first lines of a page ("病程记录 / 用药医嘱单 / 知情同意 / 护理记录摘要" → 4).
    public static func classes(lines: [String]) -> Set<PageClass> {
        var out = Set<PageClass>()
        let top = lines.lazy.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(5)
        for raw in top {
            let l = DocumentKindDetector.squeeze(raw)
            guard !l.isEmpty, l.count <= 60, !l.contains("：") || l.count <= 14 else { continue }
            for part in l.components(separatedBy: CharacterSet(charactersIn: "/／|")) where !part.isEmpty {
                for (kind, words) in DocumentKindDetector.titleKeywords where words.contains(where: { part.localizedCaseInsensitiveContains($0) }) {
                    if let c = PageClass(rawValue: kind.rawValue) { out.insert(c) }
                    break
                }
                // "知情同意" / "护理记录摘要" without the full keyword.
                if part.count <= 30 {
                    if part.contains("知情同意") { out.insert(.consent) }
                    if part.contains("护理记录") || part.contains("護理記錄") || part.hasPrefix("护理") { out.insert(.nursing) }
                }
            }
            if !out.isEmpty { break }
        }
        return out
    }

    public static func route(pages: [PageText], ruleLabs: [LabResult]) -> [PageRoute] {
        var unsureLabPages = Set<Int>(), labPages = Set<Int>()
        for l in ruleLabs {
            let p = l.sourcePage ?? 1
            labPages.insert(p)
            if l.confidence < sureLabConfidence || l.itemId == nil { unsureLabPages.insert(p) }
        }
        return pages.map { p in
            let c = classes(lines: p.lines.map(\.text))
            let never = !c.isEmpty && c.isSubset(of: neverClasses)
            var facts = !never
            if facts, !c.isEmpty, c.isSubset(of: notForFacts.union(neverClasses)) {
                // Lab table read by the rules: the model only looks again when a row there is unsure.
                facts = c.contains(.labReport) && (unsureLabPages.contains(p.page) || !labPages.contains(p.page))
                if c == [.imagingReport] { facts = false }
            }
            return PageRoute(page: p.page, classes: c, characters: p.text.count, toFacts: facts, toFieldsCandidate: !never)
        }
    }

    // MARK: field terms

    /// Generic words cut from a label to get its core ("原发灶大小" → "原发灶").
    static let genericSuffixes = ["分级", "分期", "日期", "时间", "大小", "结果", "情况", "类型", "评分", "水平", "数值", "状态", "方案", "（", "("]

    /// Words that tell a page mentions a field (normalised with TextNorm.key).
    public static func terms(_ f: FieldDefinition) -> [String] {
        var raw: [String] = [f.label, f.labelEn] + Array(f.labels.values)
        var core = f.label
        for s in genericSuffixes { if let r = core.range(of: s), r.lowerBound > core.startIndex { core = String(core[..<r.lowerBound]) } }
        raw.append(core)
        raw += f.key.split(separator: "_").map(String.init)
        raw += f.extractionHint.components(separatedBy: CharacterSet(charactersIn: "，,；;、/ 。：:（）()")).filter { $0.count >= 2 && $0.count <= 12 }
        if f.type == .categorical, let codes = f.codingTable?.codes {
            raw += codes.flatMap { [$0.label] }.filter { $0.count >= 2 && !$0.allSatisfy(\.isNumber) }
        }
        var out: [String] = [], seen = Set<String>()
        for t in raw {
            let k = TextNorm.key(t)
            let isAscii = k.unicodeScalars.allSatisfy(\.isASCII)
            guard !k.isEmpty, isAscii ? k.count >= 3 : k.count >= 2, !stopTerms.contains(k), seen.insert(k).inserted else { continue }
            out.append(k)
        }
        return out
    }

    /// Too common to tell anything (every page has them).
    static let stopTerms: Set<String> = ["患者", "病人", "日期", "时间", "结果", "记录", "情况", "the", "and", "date", "time", "status",
                                         "value", "type", "level", "score", "total", "first", "last", "class"]

    /// Field key → pages that mention it.
    public static func fieldPages(fields: [FieldDefinition], pages: [PageText]) -> [String: [Int]] {
        let norm = pages.map { ($0.page, TextNorm.key($0.text)) }
        var out: [String: [Int]] = [:]
        for f in fields {
            let ts = terms(f)
            out[f.key] = norm.filter { p in ts.contains { p.1.contains($0) } }.map(\.0)
        }
        return out
    }
}

// MARK: - Rule fields

public enum RuleFieldFiller {
    public static let version = "rule-fields-1"
    /// A rule value at or above this confidence is not asked of the model again.
    public static let sureConfidence = 0.8

    public struct Result: Sendable {
        public var values: [FieldValue] = []
        /// Fields the rules settled (a value read, or a lab item the rules found that a derivation fills).
        public var covered: Set<String> = []
    }

    static let roman: [String: String] = ["Ⅰ": "1", "Ⅱ": "2", "Ⅲ": "3", "Ⅳ": "4", "Ⅴ": "5", "Ⅵ": "6",
                                           "I": "1", "II": "2", "III": "3", "IV": "4", "V": "5", "VI": "6"]

    /// First regex capture group on any line, in page order.
    static func firstCapture(_ pattern: String, in pages: [PageText]) -> (String, Int)? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        for p in pages {
            for l in p.lines {
                let t = TextNorm.halfWidth(l.text)
                let ns = t as NSString
                if let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1,
                   m.range(at: 1).location != NSNotFound {
                    return (ns.substring(with: m.range(at: 1)), p.page)
                }
            }
        }
        return nil
    }

    static func codeValue(_ candidates: [String], for f: FieldDefinition) -> String? {
        for c in candidates {
            let (v, m, issue) = TableImporter.normalize(c, for: f)
            if issue == nil, m == nil, let v { return v }
        }
        return nil
    }

    /// Value + page for one field, when a rule can read it.
    static func read(_ f: FieldDefinition, pages: [PageText]) -> (String, Int)? {
        let k = f.key.lowercased(), label = f.label
        let hay = (k + " " + label + " " + f.labelEn).lowercased()
        // 入院 / 出院日期 (running header or 病案首页).
        if f.type == .date || f.type == .datetime {
            let word: String? = label.contains("入院") || k.contains("admi") ? "入院" : label.contains("出院") || k.contains("discharge") ? "出院" : nil
            if let w = word, let (d, p) = firstCapture(w + #"(?:日期|时间)\s*[:：]?\s*(\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2})"#, in: pages),
               let v = codeValue([d], for: f) { return (v, p) }
        }
        if hay.contains("asa") {
            guard let (r, p) = asaGrade(pages) else { return nil }
            let digit = roman[r] ?? r
            let romanChar = ["1": "Ⅰ", "2": "Ⅱ", "3": "Ⅲ", "4": "Ⅳ", "5": "Ⅴ", "6": "Ⅵ"][digit] ?? r
            if let v = codeValue([digit, romanChar + "级", romanChar, "ASA " + romanChar, "ASA " + digit, "ASA" + digit], for: f) { return (v, p) }
            return nil
        }
        if hay.contains("ecog") {
            if let (r, p) = firstCapture(#"ECOG\s*(?:评分|PS)?\s*[:：]?\s*([0-5])\s*分?"#, in: pages),
               let v = codeValue([r, r + "分", "ECOG " + r], for: f) { return (v, p) }
            return nil
        }
        if hay.contains("tnm") {
            if let (r, p) = firstCapture(#"((?:yp|rp|yc|c|p|r)?T[0-4xX](?:is|[a-c])?N[0-3xX][a-c]?M[01xX][a-c]?)"#, in: pages),
               let v = codeValue([r], for: f) { return (v, p) }
            return nil
        }
        return labelled(f, pages: pages)
    }

    static let grade = #"(Ⅵ|Ⅴ|Ⅳ|Ⅲ|Ⅱ|Ⅰ|VI|IV|V|III|II|I|[1-6])"#

    /// ASA grade of THIS admission: "ASA分级：Ⅲ级" (or the label cell with the grade on the next line), or a narrative
    /// "ASA Ⅲ级" only on an anaesthesia / operative page — a past-history mention in an admission note is not read.
    static func asaGrade(_ pages: [PageText]) -> (String, Int)? {
        let labelled = try! NSRegularExpression(pattern: #"ASA\s*(?:分级|分級|評級|评级)\s*[:：]?\s*"# + grade + #"\s*级?"#)
        let cellNext = try! NSRegularExpression(pattern: "^" + grade + #"\s*级"#)
        let narrative = try! NSRegularExpression(pattern: #"ASA\s*"# + grade + #"\s*级"#)
        func cap(_ re: NSRegularExpression, _ t: String) -> String? {
            let ns = t as NSString
            guard let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)), m.range(at: 1).location != NSNotFound else { return nil }
            return ns.substring(with: m.range(at: 1))
        }
        var fallback: (String, Int)?
        for p in pages {
            let lines = p.lines.map { TextNorm.halfWidth($0.text).trimmingCharacters(in: .whitespaces) }
            let cls = PageRouter.classes(lines: lines)
            for (i, t) in lines.enumerated() where t.contains("ASA") {
                if let g = cap(labelled, t) { return (g, p.page) }
                let bare = t.replacingOccurrences(of: " ", with: "")
                if ["ASA分级", "ASA分级:", "ASA分级：", "ASA分級"].contains(bare), i + 1 < lines.count, let g = cap(cellNext, lines[i + 1]) {
                    return (g, p.page)
                }
                if fallback == nil, !cls.isDisjoint(with: [.anesthesiaRecord, .operativeNote]), let g = cap(narrative, t) { fallback = (g, p.page) }
            }
        }
        return fallback
    }

    /// "label：value" / "label value unit" on one line, or a label cell with its value on the next line.
    static func labelled(_ f: FieldDefinition, pages: [PageText]) -> (String, Int)? {
        let labels = [f.label, f.labels["zh-Hant"] ?? ""].filter { $0.count >= 2 }
        guard !labels.isEmpty, f.type != .text else { return nil }
        for p in pages {
            let lines = p.lines.map { TextNorm.halfWidth($0.text) }
            for (i, t) in lines.enumerated() {
                for label in labels {
                    guard let r = t.range(of: label) else { continue }
                    var rest = t[r.upperBound...].drop { " :：\t".contains($0) }
                    // Table cell: the label alone on its line, the value in the next one.
                    if rest.isEmpty, i + 1 < lines.count { rest = Substring(lines[i + 1]) }
                    rest = rest.prefix(24)
                    let s = String(rest)
                    switch f.type {
                    case .integer, .number:
                        if let m = s.range(of: #"^[<>≤≥]?\s*\d+(\.\d+)?"#, options: .regularExpression),
                           let v = codeValue([String(s[m])], for: f) { return (v, p.page) }
                    case .date, .datetime:
                        if let m = s.range(of: #"^\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}日?(\s+\d{1,2}:\d{2})?"#, options: .regularExpression),
                           let v = codeValue([String(s[m])], for: f) { return (v, p.page) }
                    case .categorical:
                        // Longest code label the text starts with ("Ⅲ级", "男", "腺癌").
                        let codes = (f.codingTable?.codes ?? []).flatMap { [$0.label, $0.code] }.filter { !$0.isEmpty }
                            .sorted { $0.count > $1.count }
                        if let c = codes.first(where: { TextNorm.key(s).hasPrefix(TextNorm.key($0)) && !TextNorm.key($0).isEmpty }),
                           let v = codeValue([c], for: f) { return (v, p.page) }
                    case .boolean:
                        if let c = ["是", "否", "有", "无"].first(where: { s.hasPrefix($0) }), let v = codeValue([c], for: f) { return (v, p.page) }
                    case .text:
                        break
                    }
                }
            }
        }
        return nil
    }

    /// `ruleLabs`: the rule-read lab rows of this document; `derivationTargets`: fields a derivation rule fills from labs.
    public static func fill(fields: [FieldDefinition], pages: [PageText], ruleLabs: [LabResult], derivationTargets: Set<String>,
                            patientId: String, projectId: String, documentId: String) -> Result {
        var r = Result()
        let items = Set(ruleLabs.compactMap(\.itemId))
        for f in fields where !f.isDeprecated && f.collection != .derived {
            if let item = f.labItemId, items.contains(item) {
                r.covered.insert(f.key)
                if derivationTargets.contains(f.key) { continue }
                // No derivation fills it: the earliest rule row of that item in this document.
                let rows = ruleLabs.filter { $0.itemId == item && $0.value != nil }
                if let first = rows.min(by: { ($0.timelineAt ?? .distantFuture) < ($1.timelineAt ?? .distantFuture) }),
                   let v = codeValue([first.valueRaw.isEmpty ? Num.text(first.value!) : first.valueRaw, Num.text(first.value!)], for: f) {
                    r.values.append(FieldValue(projectId: projectId, patientId: patientId, fieldKey: f.key, value: v, origin: .extracted,
                                               sourceFactId: first.id, sourceDocumentId: documentId, confidence: min(first.confidence, 0.9),
                                               reviewStatus: .pending, updatedBy: version))
                }
                continue
            }
            if derivationTargets.contains(f.key) { continue }
            guard let (v, _) = read(f, pages: pages) else { continue }
            r.values.append(FieldValue(projectId: projectId, patientId: patientId, fieldKey: f.key, value: v, origin: .extracted,
                                       sourceDocumentId: documentId, confidence: 0.85, reviewStatus: .pending, updatedBy: version))
            r.covered.insert(f.key)
        }
        return r
    }
}

// MARK: - Model plan

public struct ModelCall: Sendable, Hashable {
    public enum Kind: String, Sendable, Codable { case facts, fields, combined }
    public var kind: Kind
    public var pages: [Int]
    public var fieldKeys: [String]
    /// Ids of the rule lab rows numbered in a facts prompt (same order).
    public var labIds: [String]
    public var system: String
    public var user: String
    public var schemaJSON: String?
    public var maxTokens: Int
    /// Prompt size + answer budget, the unit the remaining-time estimate counts in.
    public var workUnits: Double { Double(system.count + user.count) + 4 * Double(maxTokens) }
}

public struct ModelPlan: Sendable {
    public var routes: [PageRoute]
    public var calls: [ModelCall]
    /// Fields the rules settled (not asked of the model).
    public var fieldsByRules: [String]
    public var fieldsToModel: [String]
    public var pagesToModel: Set<Int> { Set(calls.flatMap(\.pages)) }
    public var skippedPages: [Int] { routes.map(\.page).filter { !pagesToModel.contains($0) } }
    public var promptCharacters: Int { calls.reduce(0) { $0 + $1.system.count + $1.user.count } }
    public var maxTokensTotal: Int { calls.reduce(0) { $0 + $1.maxTokens } }
    public var workUnits: Double { calls.reduce(0) { $0 + $1.workUnits } }
}

public enum ModelPlanner {
    public static let chunkChars = 4_500
    /// The b16 answer budget of every call (for comparisons).
    public static let legacyMaxTokens = 1_500
    /// At most this many fields per call (answers stay inside the token cap).
    public static let fieldsPerCall = 12

    /// 300–600 tokens by field count (compact answers ≈ 35 tokens per field).
    public static func fieldsTokenCap(fieldCount n: Int) -> Int { min(600, max(300, 120 + 40 * n)) }
    /// 300–600 tokens by chunk size (facts of ~4 pages) and numbered lab rows.
    public static func factsTokenCap(pageCount: Int, labRows: Int) -> Int { min(600, max(300, 200 + 60 * pageCount + 10 * labRows)) }

    static func json(_ obj: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Consecutive pages up to `maxChars` (a longer single page is its own chunk).
    public static func chunks(_ pages: [PageText], maxChars: Int) -> [[PageText]] {
        var out: [[PageText]] = [], cur: [PageText] = [], n = 0
        for p in pages {
            let c = p.text.count
            if !cur.isEmpty, n + c > maxChars { out.append(cur); cur = []; n = 0 }
            cur.append(p); n += c
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// The model calls for one document. `llmFields`: research fields still open (rule-settled ones already removed).
    public static func plan(input: ExtractionInput, ruleOutput: ExtractionOutput, llmFields: [FieldDefinition],
                            fieldsByRules: [String] = [], maxChars: Int = chunkChars) -> ModelPlan {
        let routes = PageRouter.route(pages: input.pages, ruleLabs: ruleOutput.labs)
        let byPage = Dictionary(routes.map { ($0.page, $0) }, uniquingKeysWith: { a, _ in a })
        var calls: [ModelCall] = [], fieldOnly: [ModelCall] = []
        let fields = llmFields.filter { !$0.isDeprecated }
        let mentions = fields.isEmpty ? [:] : PageRouter.fieldPages(fields: fields, pages: input.pages.filter { byPage[$0.page]?.toFieldsCandidate ?? true })
        func group(_ fs: [FieldDefinition]) -> [[FieldDefinition]] {
            stride(from: 0, to: fs.count, by: fieldsPerCall).map { Array(fs[$0..<min($0 + fieldsPerCall, fs.count)]) }
        }
        var asked = Set<String>()
        // 1. Facts on the routed pages; the fields mentioned in a chunk ride along in the same call (one prefill).
        let factPages = input.pages.filter { byPage[$0.page]?.toFacts ?? true }
        for chunk in chunks(factPages, maxChars: maxChars) {
            let inChunk = Set(chunk.map(\.page))
            let labs = ruleOutput.labs.filter { inChunk.contains($0.sourcePage ?? 1) && $0.reviewStatus == .pending
                && ($0.confidence < PageRouter.sureLabConfidence || $0.itemId == nil) }
            let here = fields.filter { f in (mentions[f.key] ?? []).contains { inChunk.contains($0) } }
            let groups = group(here)
            if fields.isEmpty {
                let p = ModelFacts.compactPrompt(pages: chunk, labs: labs, maxChars: maxChars + 200)
                calls.append(ModelCall(kind: .facts, pages: chunk.map(\.page), fieldKeys: [], labIds: labs.map(\.id), system: p.system,
                                       user: p.user, schemaJSON: json(ModelFacts.compactJSONSchema),
                                       maxTokens: factsTokenCap(pageCount: chunk.count, labRows: labs.count)))
            } else {
                let first = groups.first ?? []
                let p = CombinedPrompt.compact(pages: chunk, labs: labs, fields: first, maxChars: maxChars + 200)
                calls.append(ModelCall(kind: .combined, pages: chunk.map(\.page), fieldKeys: first.map(\.key), labIds: labs.map(\.id),
                                       system: p.system, user: p.user, schemaJSON: json(CombinedPrompt.jsonSchema(keys: first.map(\.key))),
                                       maxTokens: min(600, factsTokenCap(pageCount: chunk.count, labRows: labs.count) + 40 * first.count)))
                asked.formUnion(first.map(\.key))
                for g in groups.dropFirst() { fieldOnly.append(fieldCall(g, pages: chunk, maxChars: maxChars)); asked.formUnion(g.map(\.key)) }
            }
        }
        // 2. Research fields on pages the facts step does not read (lab / imaging reports), over the whole record.
        if !fields.isEmpty {
            let wanted = Set(mentions.values.flatMap { $0 }).subtracting(factPages.map(\.page))
            for chunk in chunks(input.pages.filter { wanted.contains($0.page) }, maxChars: maxChars) {
                let inChunk = Set(chunk.map(\.page))
                // Only fields that this chunk mentions and that no facts chunk carried for these pages already.
                let here = fields.filter { f in (mentions[f.key] ?? []).contains { inChunk.contains($0) } }
                for g in group(here) { fieldOnly.append(fieldCall(g, pages: chunk, maxChars: maxChars)); asked.formUnion(g.map(\.key)) }
            }
            // Fields no page mentions: one look at the summary pages (病案首页 / 出院小结 / 入院记录), else the first chunk.
            let unasked = fields.filter { !asked.contains($0.key) }
            if !unasked.isEmpty {
                let summary: Set<PageClass> = [.frontPage, .dischargeSummary, .admissionNote]
                var pages = input.pages.filter { !(byPage[$0.page]?.classes ?? []).isDisjoint(with: summary) }
                if pages.isEmpty { pages = input.pages.filter { byPage[$0.page]?.toFieldsCandidate ?? true } }
                if let first = chunks(pages, maxChars: maxChars).first {
                    for g in group(unasked) { fieldOnly.append(fieldCall(g, pages: first, maxChars: maxChars)) }
                }
            }
        }
        calls += fieldOnly          // same system prompt in a row: the shared prefix is reused within each step
        return ModelPlan(routes: routes, calls: calls, fieldsByRules: fieldsByRules, fieldsToModel: fields.map(\.key))
    }

    static func fieldCall(_ fields: [FieldDefinition], pages: [PageText], maxChars: Int) -> ModelCall {
        let p = LLMExtraction.compactPrompt(fields: fields, pages: pages, maxChars: maxChars + 200)
        return ModelCall(kind: .fields, pages: pages.map(\.page), fieldKeys: fields.map(\.key), labIds: [], system: p.system, user: p.user,
                         schemaJSON: json(LLMExtraction.compactJSONSchema(keys: fields.map(\.key))),
                         maxTokens: fieldsTokenCap(fieldCount: fields.count))
    }

    /// What b16 sent for the same document: every page in 4 500-character chunks with a 1 500-token answer each, plus
    /// one field call on the first 4 500 characters only.
    public static func legacyStats(pages: [PageText], fields: [FieldDefinition]) -> (calls: Int, promptCharacters: Int, maxTokensTotal: Int, fieldPagesSeen: Set<Int>) {
        var calls = 0, chars = 0, tokens = 0
        for chunk in chunks(pages, maxChars: chunkChars) {
            let p = ModelFacts.prompt(pages: chunk, labs: [], maxChars: chunkChars + 200)
            calls += 1; chars += p.system.count + p.user.count; tokens += legacyMaxTokens
        }
        var seen = Set<Int>()
        if !fields.isEmpty {
            let p = LLMExtraction.prompt(fields: fields, pages: pages, maxChars: chunkChars)
            calls += 1; chars += p.system.count + p.user.count; tokens += legacyMaxTokens
            var n = 0
            for pg in pages { if n < chunkChars { seen.insert(pg.page) }; n += pg.text.count + 10 }
        }
        return (calls, chars, tokens, seen)
    }

    /// Merge one model answer into the document's output (everything stays pending review).
    public static func apply(_ answer: String, call: ModelCall, input: ExtractionInput, fields: [FieldDefinition],
                             out: inout ExtractionOutput, projectId: String, modelVersion: String, dictionary: LabDictionary) {
        let pages = input.pages.filter { call.pages.contains($0.page) }
        switch call.kind {
        case .facts:
            let labs = call.labIds.compactMap { id in out.labs.first { $0.id == id } }
            let r = ModelFacts.parse(answer, pages: pages, labs: labs, ruleEvents: out.events, patientId: input.patientId,
                                     documentId: input.documentId, modelVersion: modelVersion, dictionary: dictionary)
            ModelFacts.merge(r, into: &out)
        case .combined:
            var factsOnly = call; factsOnly.kind = .facts
            apply(answer, call: factsOnly, input: input, fields: fields, out: &out, projectId: projectId, modelVersion: modelVersion, dictionary: dictionary)
            var fieldsOnly = call; fieldsOnly.kind = .fields
            apply(answer, call: fieldsOnly, input: input, fields: fields, out: &out, projectId: projectId, modelVersion: modelVersion, dictionary: dictionary)
        case .fields:
            let asked = fields.filter { call.fieldKeys.contains($0.key) }
            let source = pages.map(\.text).joined(separator: "\n")
            let byKey = Dictionary(asked.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            for var c in LLMExtraction.parse(answer, fields: asked, sourceText: source) {
                // b21 (risk 2): a value whose evidence sits under another specimen (血清 ADA for 胸水 ADA) → ≤ 0.3 + a note.
                if c.value != nil, let f = byKey[c.fieldKey], SpecimenCheck.mismatch(field: f, evidence: c.evidence, pages: pages) {
                    c.confidence = min(c.confidence, 0.3); c.flags.append(.specimenMismatch)
                }
                let v = FieldValue(projectId: projectId, patientId: input.patientId, fieldKey: c.fieldKey, value: c.value, missing: c.missing,
                                   origin: .extracted, sourceDocumentId: input.documentId, confidence: c.confidence, reviewStatus: .pending,
                                   updatedBy: ModelValueFlag.tag(modelVersion, c.flags))
                // One value per field: a value beats a missing code, then the higher confidence.
                if let i = out.fieldValues.firstIndex(where: { $0.fieldKey == c.fieldKey }) {
                    let o = out.fieldValues[i]
                    let better = (v.value != nil && o.value == nil) || ((v.value != nil) == (o.value != nil) && v.confidence > o.confidence)
                    if better { out.fieldValues[i] = v }
                } else {
                    out.fieldValues.append(v)
                }
            }
        }
    }
}

// MARK: - Compact prompts (b17)

extension ModelFacts {
    public static let compactPromptVersion = "medgemma-facts-2"

    /// Same contract as `prompt`, shorter answer: no page (the evidence line gives it), evidence ≤ 40 characters.
    /// The system text is the same for every chunk (prefix reuse).
    public static func compactPrompt(pages: [PageText], labs: [LabResult], maxChars: Int = 4_700) -> (system: String, user: String) {
        let system = """
        You read part of ONE de-identified clinical record for research data curation (not diagnosis). Return ONLY one JSON object:
        {"diagnoses":[{"text","evidence","date","confidence"}],"procedures":[same],"medications":[{"text","dose","route","frequency","evidence","confidence"}],
        "allergies":[{"text","evidence","confidence"}],"lab_corrections":[{"row","item","value","unit","evidence","confidence"}]}
        Empty arrays when none. "evidence": verbatim, at most 40 characters. "text": the term as written. "date" YYYY-MM-DD only when
        written next to the item, else null. Only what the record states (no "rule out", no family history); "否认药物过敏" = none.
        lab_corrections only for a numbered row below that was misread. Never compute or infer values. No explanation.
        """
        var rows = ""
        for (i, l) in labs.enumerated() {
            rows += "\(i + 1). [p\(l.sourcePage ?? 1)] \(l.rawName) = \(l.valueRaw) \(l.unit)\n"
        }
        var doc = ""
        for p in pages {
            let chunk = "[page \(p.page)]\n" + p.text + "\n"
            if doc.count + chunk.count > maxChars { doc += String(chunk.prefix(max(0, maxChars - doc.count))); break }
            doc += chunk
        }
        return (system, (labs.isEmpty ? "" : "Rows:\n" + rows + "\n") + "Record:\n" + doc)
    }

    public static var compactJSONSchema: [String: Any] {
        let s: [String: Any] = ["type": "string"], ns: [String: Any] = ["type": ["string", "null"]], n: [String: Any] = ["type": "number"]
        func arr(_ props: [String: Any], _ req: [String]) -> [String: Any] {
            ["type": "array", "items": ["type": "object", "properties": props, "required": req]]
        }
        return ["type": "object", "properties": [
            "diagnoses": arr(["text": s, "evidence": s, "date": ns, "confidence": n], ["text", "evidence", "confidence"]),
            "procedures": arr(["text": s, "evidence": s, "date": ns, "confidence": n], ["text", "evidence", "confidence"]),
            "medications": arr(["text": s, "dose": ns, "route": ns, "frequency": ns, "evidence": s, "confidence": n], ["text", "evidence", "confidence"]),
            "allergies": arr(["text": s, "evidence": s, "confidence": n], ["text", "evidence", "confidence"]),
            "lab_corrections": arr(["row": ["type": "integer"], "item": ns, "value": s, "unit": ns, "evidence": s, "confidence": n],
                                   ["row", "value", "evidence", "confidence"]),
        ], "required": ["diagnoses", "procedures", "medications", "allergies", "lab_corrections"]]
    }
}

extension LLMExtraction {
    public static let compactPromptVersion = "fields-2"

    /// Compact field prompt: {"f":[{"k","v","m","e","c"}]}. The system text is the same for every call (prefix reuse);
    /// the field list and pages are in the user turn.
    public static func compactPrompt(fields: [FieldDefinition], pages: [PageText], maxChars: Int = 4_700) -> (system: String, user: String) {
        let system = """
        You read part of ONE de-identified clinical record (Chinese or English) and copy research variables that it states.
        Return ONLY JSON: {"f":[{"k":key,"v":value or null,"m":null|"ND"|"NR"|"NA"|"UV","e":evidence,"c":confidence}]}.
        Only listed keys; omit a key the text does not mention; "e" verbatim, at most 40 characters; coded fields: one listed
        code exactly; numbers without units, in the unit given; dates YYYY-MM-DD. Never guess, compute or summarise. No explanation.
        """
        var spec = ""
        for f in fields where !f.isDeprecated {
            spec += "- \(f.key) (\(f.type.rawValue)\(f.unit.isEmpty ? "" : ", \(f.unit)")): \(f.label)"
            if let codes = f.codingTable?.codes, !codes.isEmpty { spec += " — codes: " + codes.map { "\($0.code)=\($0.label)" }.joined(separator: " | ") }
            if !f.extractionHint.isEmpty { spec += " — \(f.extractionHint.prefix(60))" }
            spec += "\n"
        }
        var doc = ""
        for p in pages {
            let chunk = "[page \(p.page)]\n" + p.text + "\n"
            if doc.count + chunk.count > maxChars { doc += String(chunk.prefix(max(0, maxChars - doc.count))); break }
            doc += chunk
        }
        return (system, "Keys:\n\(spec)\nRecord:\n\(doc)")
    }

    public static func compactJSONSchema(keys: [String]) -> [String: Any] {
        ["type": "object", "properties": ["f": ["type": "array", "items": ["type": "object", "properties": [
            "k": ["type": "string", "enum": keys], "v": ["type": ["string", "null"]], "m": ["type": ["string", "null"]],
            "e": ["type": "string"], "c": ["type": "number"]], "required": ["k", "v", "e", "c"]]]], "required": ["f"]]
    }
}

/// Facts + research fields of one chunk in one call (one prefill of the pages). The system text is the same for every
/// chunk of every document (prefix reuse); the key list goes in the user turn ("Keys: none" when no field is mentioned).
public enum CombinedPrompt {
    public static func compact(pages: [PageText], labs: [LabResult], fields: [FieldDefinition], maxChars: Int = 4_700) -> (system: String, user: String) {
        let facts = ModelFacts.compactPrompt(pages: pages, labs: labs, maxChars: maxChars)
        let system = facts.system.replacingOccurrences(of: "\"lab_corrections\":[{\"row\",\"item\",\"value\",\"unit\",\"evidence\",\"confidence\"}]}",
                                                       with: "\"lab_corrections\":[{\"row\",\"item\",\"value\",\"unit\",\"evidence\",\"confidence\"}],\n\"f\":[{\"k\",\"v\",\"m\",\"e\",\"c\"}]}")
            + """

            "f": research variables listed under Keys only (k = key, v = value or null, m = null|"ND"|"NR"|"NA"|"UV",
            e = evidence ≤ 40 characters, c = confidence); omit keys the text does not mention; coded fields: one listed
            code exactly; numbers without units, in the unit given; dates YYYY-MM-DD.
            """
        var spec = ""
        for f in fields where !f.isDeprecated {
            spec += "- \(f.key) (\(f.type.rawValue)\(f.unit.isEmpty ? "" : ", \(f.unit)")): \(f.label)"
            if let codes = f.codingTable?.codes, !codes.isEmpty { spec += " — codes: " + codes.map { "\($0.code)=\($0.label)" }.joined(separator: " | ") }
            if !f.extractionHint.isEmpty { spec += " — \(f.extractionHint.prefix(60))" }
            spec += "\n"
        }
        return (system, "Keys:\n" + (spec.isEmpty ? "none\n" : spec) + "\n" + facts.user)
    }

    public static func jsonSchema(keys: [String]) -> [String: Any] {
        var s = ModelFacts.compactJSONSchema
        var props = s["properties"] as? [String: Any] ?? [:]
        let field: [String: Any] = ["type": "object", "properties": [
            "k": keys.isEmpty ? ["type": "string"] as [String: Any] : ["type": "string", "enum": keys], "v": ["type": ["string", "null"]],
            "m": ["type": ["string", "null"]], "e": ["type": "string"], "c": ["type": "number"]], "required": ["k", "v", "e", "c"]]
        props["f"] = ["type": "array", "items": field]
        s["properties"] = props
        s["required"] = ["diagnoses", "procedures", "medications", "allergies", "lab_corrections", "f"]
        return s
    }
}

// MARK: - Timings

/// Per-stage timings of one extraction run (stored with the run; the progress sheet's diagnostics show them).
public struct ExtractionStages: Codable, Sendable, Hashable {
    public var readSeconds: Double = 0
    public var routeSeconds: Double = 0
    public var ruleSeconds: Double = 0
    public var ruleFieldSeconds: Double = 0
    /// Start → quick result saved (rules + lab tables).
    public var quickReadySeconds: Double = 0
    public var modelLoadSeconds: Double?
    public var modelCallSeconds: [Double] = []
    public var modelSeconds: Double?
    public var saveSeconds: Double = 0
    public var totalSeconds: Double = 0
    public var pages = 0
    public var pagesToModel = 0
    public var pagesSkipped = 0
    public var modelCalls = 0
    public var promptCharacters = 0
    public var maxTokensTotal = 0
    public var fieldsByRules = 0
    public var fieldsToModel = 0
    /// "clone" (system-prompt prefix reused), "fresh" (new conversation per call) or nil (no model).
    public var prefixReuse: String?
    /// b18 (optional so runs stored by b17 still decode): how each planned model call ended, in call order (a part
    /// retried after a suspension lists .suspended, then its retry's end), model calls over their time limit,
    /// retries after the app was suspended, and whether the person skipped the model.
    public var modelCallEnds: [ModelCallEnd]?
    public var modelTimeouts: Int?
    public var modelRetries: Int?
    public var modelSkippedByUser: Bool?
    /// Time limit used for each model call (seconds), in call order.
    public var modelCallLimits: [Double]?
    /// Seconds of each attempt, aligned with modelCallEnds.
    public var modelAttemptSeconds: [Double]?
    /// Part (call) index of each attempt, aligned with modelCallEnds (a retried part appears twice).
    public var modelAttemptParts: [Int]?
    /// b20: what each native model call of this record did (queue wait, conversation creation, cancel → stop, reset,
    /// designer running), in the order the engine ran them.
    public var modelTraces: [ModelCallTrace]?
    /// b22: where each part that ended without an answer stood (ModelStep + seconds, e.g. "create 31 s").
    public var modelStuckAt: [String]?
    /// b22: the model was off (engine unresponsive) — quick result kept, model step to be re-run (待补全).
    public var modelDeferred: Bool?
    public init() {}

    public var secondsPerPageRead: Double? { pages > 0 && readSeconds > 0 ? readSeconds / Double(pages) : nil }
}

// MARK: - Progress + remaining time

public struct ExtractionJobProgress: Sendable, Hashable, Identifiable {
    public enum Step: String, Sendable, Hashable { case queued, reading, rules, quickReady, model, saving, done, failed }
    public var id: String
    public var title: String
    public var pageCount: Int
    public var pagesRead = 0
    public var step: Step = .queued
    public var modelDone = 0
    public var modelTotal = 0
    /// Work units of the planned model calls (and of those done).
    public var unitsTotal: Double = 0
    public var unitsDone: Double = 0
    public var characters = 0
    public var usesModel: Bool
    public var quickReady = false
    public var modelSkippedReason: String?
    public var stages = ExtractionStages()
    public var error: String?
    /// b18: the running model call — its phase, seconds waited so far (the app's watchdog ticks it) and time limit.
    public var callPhase: ModelCallPhase?
    public var callWaited: Double = 0
    public var callLimit: Double = 0
    /// b20: the part waits because the template designer holds the on-device model.
    public var waitingForDesigner = false
    /// Parts skipped because they ran over their limit / the engine stayed busy; retries after a suspension.
    public var timeouts = 0
    public var busyParts = 0
    public var retries = 0
    /// The person tapped 跳过大模型 (this record or all).
    public var modelSkippedByUser = false
    /// b22 (P5): when the running part started and its phase began (the row counts from these, so the seconds keep
    /// moving even when nothing ticks), and the watchdog's last tick (heartbeat).
    public var callStartedAt: Date?
    public var phaseSince: Date?
    public var lastHeartbeat: Date?
    /// b22 (P4/P6): quick result kept, the model step still to be done (待补全): engine unresponsive, or the app was
    /// closed before it ran.
    public var modelDeferred = false

    public init(id: String, title: String, pageCount: Int, usesModel: Bool) {
        self.id = id; self.title = title; self.pageCount = max(1, pageCount); self.usesModel = usesModel
    }

    public var isFinished: Bool { step == .done || step == .failed }

    /// 0…1 for this document. With the model: reading 15 %, rules 5 %, model 80 %; without: reading 75 %, rules 25 %.
    public var fraction: Double {
        if isFinished { return 1 }
        let read = Double(pagesRead) / Double(pageCount)
        let (wr, wu, wm) = usesModel ? (0.15, 0.05, 0.80) : (0.75, 0.25, 0.0)
        var f = wr * read
        if quickReady || step == .model || step == .saving { f = wr + wu }
        if step == .model || step == .saving {
            let m = unitsTotal > 0 ? unitsDone / unitsTotal : (modelTotal > 0 ? Double(modelDone) / Double(modelTotal) : 0)
            f += wm * min(1, m)
        }
        return min(0.99, f)
    }
}

/// Measured rates: seconds per page read and seconds per model work unit (prompt characters + 4 × answer budget).
public struct ExtractionRates: Codable, Sendable, Hashable {
    public var readSeconds: Double = 0
    public var readPages = 0
    public var modelSeconds: Double = 0
    public var modelUnits: Double = 0
    public var modelCalls = 0
    public init() {}

    public var secondsPerPage: Double? { readPages >= 3 && readSeconds > 0 ? readSeconds / Double(readPages) : nil }
    public var secondsPerUnit: Double? { modelCalls >= 1 && modelUnits > 0 ? modelSeconds / modelUnits : nil }

    public mutating func notePages(_ n: Int, seconds: Double) { readPages += n; readSeconds += seconds }
    public mutating func noteCall(units: Double, seconds: Double) { modelCalls += 1; modelUnits += units; modelSeconds += seconds }

    /// Older measurements fade (keep the last ~50 pages / ~20 calls worth).
    public func decayed() -> ExtractionRates {
        var r = self
        if r.readPages > 50 { let k = 50 / Double(r.readPages); r.readSeconds *= k; r.readPages = 50 }
        if r.modelCalls > 20 { let k = 20 / Double(r.modelCalls); r.modelSeconds *= k; r.modelUnits *= k; r.modelCalls = 20 }
        return r
    }
}

public enum ExtractionETA {
    /// Rules ≈ this per page (measured on Linux: well under 10 ms a page; kept generous).
    public static let ruleSecondsPerPage = 0.02
    /// Before the plan is known: model work ≈ this share of the characters + one answer budget per ~4 pages.
    public static let unplannedUnitsPerCharacter = 0.75

    /// Remaining seconds for the queue, or nil ("估算中") while a needed rate is still unknown.
    public static func remaining(_ jobs: [ExtractionJobProgress], rates: ExtractionRates) -> Double? {
        var total = 0.0
        for j in jobs where !j.isFinished {
            let pagesLeft = j.pageCount - j.pagesRead
            if pagesLeft > 0 {
                guard let spp = rates.secondsPerPage else { return nil }
                total += Double(pagesLeft) * spp
            }
            if !j.quickReady { total += Double(j.pageCount) * ruleSecondsPerPage }
            guard j.usesModel, j.modelSkippedReason == nil, !j.modelSkippedByUser else { continue }
            let unitsLeft: Double
            if j.unitsTotal > 0 { unitsLeft = max(0, j.unitsTotal - j.unitsDone) }
            else {
                let chars = j.characters > 0 ? Double(j.characters) : Double(j.pageCount) * 1_100
                unitsLeft = chars * unplannedUnitsPerCharacter + Double(max(1, j.pageCount / 4)) * 4 * 450
            }
            guard unitsLeft > 0 else { continue }
            guard let spu = rates.secondsPerUnit else { return nil }
            total += unitsLeft * spu
        }
        return total
    }

    /// Whole-queue fraction (documents weighted by pages).
    public static func fraction(_ jobs: [ExtractionJobProgress]) -> Double {
        let w = jobs.reduce(0) { $0 + Double($1.pageCount) }
        guard w > 0 else { return 0 }
        return jobs.reduce(0) { $0 + $1.fraction * Double($1.pageCount) } / w
    }
}
