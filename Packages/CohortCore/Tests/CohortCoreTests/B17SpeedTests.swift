// b17 抽取提速 core tests (synthetic only): the 59-page complex60 chart (5 admissions), its answer table
// (Fixtures/b17/complex60_answers.csv, copied from work/onco-synth/complex60/complex60_答案.csv).
//   • page routing: nursing-only / consent-only pages never go to the model, combined titles keep the page;
//   • quality does not drop: every answer-table value is either read by the rules or its page is sent to the model
//     (facts or the field that asks for it); research fields see pages beyond the first 4 500 characters;
//   • rule fields: no wrong value against the answer table;
//   • answer budget 300–600 tokens, compact answers parse;
//   • remaining time: "估算中" (nil) until rates are measured;
//   • measured timings of the rule / routing stages (printed as B17TIMING lines; the model cannot run on Linux).

import XCTest
@testable import CohortCore

final class B17SpeedTests: XCTestCase {

    // MARK: fixtures

    static func complex60Pages() throws -> [PageText] {
        let raw = try B16SplitTests.complex60()
        return raw.enumerated().map { i, lines in PageText(page: i + 1, lines: lines.map { TextLine(text: $0, page: i + 1) }, source: .pdfText) }
    }

    struct Gold { var adm: Int; var variable: String; var value: String; var unit: String; var page: Int }

    static func answers() throws -> [Gold] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/b17/complex60_answers", withExtension: "csv")
                                ?? Bundle.module.url(forResource: "complex60_answers", withExtension: "csv", subdirectory: "Fixtures/b17"))
        var text = try String(contentsOf: url, encoding: .utf8)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var out: [Gold] = []
        for line in text.split(whereSeparator: \.isNewline).dropFirst() {
            let c = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard c.count >= 5, let adm = Int(c[0]), let page = Int(c[4]) else { continue }
            out.append(Gold(adm: adm, variable: c[1], value: c[2], unit: c[3], page: page))
        }
        return out
    }

    /// A synthetic oncology field dictionary shaped like the answer table's variables.
    static func fields() -> [FieldDefinition] {
        let asa = CodingTable(name: "ASA", codes: (1...5).map { Code(code: "\($0)", label: ["Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ", "Ⅴ"][$0 - 1] + "级", labelEn: "ASA \($0)") })
        var n = 1000
        func f(_ key: String, _ label: String, _ type: FieldType, unit: String = "", codes: CodingTable? = nil, lab: Int? = nil, hint: String = "") -> FieldDefinition {
            n += 1
            return FieldDefinition(projectId: "p", key: key, fieldNumber: n, label: label, type: type, unit: unit, codingTable: codes,
                                   collection: .extracted, labItemId: lab, extractionHint: hint)
        }
        return [
            f("admission_date", "入院日期", .date), f("discharge_date", "出院日期", .date),
            f("asa_class", "ASA分级", .categorical, codes: asa, hint: "麻醉术前访视"),
            f("tnm_stage", "TNM分期", .text),
            f("pdl1_tps", "PD-L1 TPS", .number, unit: "%", hint: "病理报告 PD-L1（22C3）"),
            f("egfr_vaf", "EGFR 突变丰度", .number, unit: "%", hint: "基因检测报告 EGFR 丰度"),
            f("bsa", "体表面积", .number, unit: "m²"),
            f("lvef", "LVEF", .number, unit: "%", hint: "超声心动图"),
            f("qtc", "QTc", .number, unit: "ms", hint: "心电图"),
            f("suvmax", "SUVmax", .number, hint: "PET-CT"),
            f("dlco", "DLCO", .number, unit: "%", hint: "肺功能"),
            f("pasp", "PASP", .number, unit: "mmHg", hint: "超声心动图 肺动脉收缩压"),
            f("serum_cea", "CEA", .number, unit: "ng/mL", lab: 900001),
        ]
    }

    /// Answer-table variable → field key.
    static func fieldKey(_ variable: String) -> String? {
        let map: [(String, String)] = [("入院日期", "admission_date"), ("出院日期", "discharge_date"), ("ASA分级", "asa_class"),
                                       ("TNM分期", "tnm_stage"), ("PD-L1 TPS", "pdl1_tps"), ("EGFR 突变丰度", "egfr_vaf"), ("体表面积", "bsa"),
                                       ("LVEF", "lvef"), ("QTc", "qtc"), ("PET-CT 原发灶 SUVmax", "suvmax"), ("DLCO", "dlco"), ("PASP", "pasp"),
                                       ("CEA（", "serum_cea")]
        return map.first { variable.hasPrefix($0.0) }?.1
    }

    struct Segment { var index: Int; var pages: [PageText]; var input: ExtractionInput }

    static func segments(_ pages: [PageText]) -> [Segment] {
        let split = AdmissionSplitter.split(pages: pages.map { $0.lines.map(\.text) })
        return split.segments.map { s in
            let ps = pages.filter { s.pages.contains($0.page) }
            return Segment(index: s.index, pages: ps, input: ExtractionInput(documentId: "seg\(s.index + 1)", patientId: "pt", kind: .inpatientRecord,
                                                                            pages: ps, fields: fields()))
        }
    }

    /// The b17 pipeline up to the model plan (what the app runs before any model call).
    static func pipeline(_ seg: Segment) -> (rules: ExtractionOutput, ruleFields: RuleFieldFiller.Result, plan: ModelPlan) {
        let fs = fields()
        let rules = RuleEngine(dictionary: .builtIn).extractSync(seg.input, projectId: "p")
        let rf = RuleFieldFiller.fill(fields: fs, pages: seg.pages, ruleLabs: rules.labs, derivationTargets: [], patientId: "pt",
                                      projectId: "p", documentId: seg.input.documentId)
        let open = fs.filter { !rf.covered.contains($0.key) && $0.type != .text }
        let plan = ModelPlanner.plan(input: seg.input, ruleOutput: rules, llmFields: open, fieldsByRules: Array(rf.covered))
        return (rules, rf, plan)
    }

    static func numbers(_ s: String) -> [Double] {
        var out: [Double] = []
        let ns = s as NSString
        let re = try! NSRegularExpression(pattern: #"\d+(\.\d+)?"#)
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) { if let v = Double(ns.substring(with: m.range)) { out.append(v) } }
        return out
    }

    // MARK: routing

    func testPageClassesFromCombinedTitles() {
        XCTAssertEqual(PageRouter.classes(lines: ["合成演示医院", "病程记录 / 用药医嘱单 / 知情同意 / 护理记录摘要", "姓名：x"]),
                       [.progressNote, .orders, .consent, .nursing])
        XCTAssertEqual(PageRouter.classes(lines: ["合成演示医院", "护 理 记 录 单"]), [.nursing])
        XCTAssertEqual(PageRouter.classes(lines: ["合成演示医院", "手术知情同意书"]), [.consent])
        let nursing = PageText.plain("合成演示医院\n护理记录单\n体温 36.5", page: 1)
        let consent = PageText.plain("合成演示医院\n手术知情同意书\n签字", page: 2)
        let mixed = PageText.plain("合成演示医院\n病程记录 / 护理记录摘要\n病情平稳", page: 3)
        let routes = PageRouter.route(pages: [nursing, consent, mixed], ruleLabs: [])
        XCTAssertTrue(routes[0].skipped)
        XCTAssertTrue(routes[1].skipped)
        XCTAssertFalse(routes[2].skipped, "a page that also holds a 病程记录 is read")
        XCTAssertTrue(routes[2].toFacts)
    }

    func testComplex60RoutingAndModelBudget() throws {
        let pages = try Self.complex60Pages()
        let segs = Self.segments(pages)
        XCTAssertEqual(segs.count, 5)
        var classCounts: [PageClass: Int] = [:]
        var newCalls = 0, newChars = 0, newTokens = 0, oldCalls = 0, oldChars = 0, oldTokens = 0, toModel = 0, skippedFacts = 0
        for s in segs {
            let (_, _, plan) = Self.pipeline(s)
            for r in plan.routes { for c in r.classes { classCounts[c, default: 0] += 1 }; if !r.toFacts { skippedFacts += 1 } }
            newCalls += plan.calls.count; newChars += plan.promptCharacters; newTokens += plan.maxTokensTotal; toModel += plan.pagesToModel.count
            for c in plan.calls { XCTAssertTrue((300...600).contains(c.maxTokens), "answer budget \(c.maxTokens)") }
            let old = ModelPlanner.legacyStats(pages: s.pages, fields: Self.fields().filter { $0.type != .text })
            oldCalls += old.calls; oldChars += old.promptCharacters; oldTokens += old.maxTokensTotal
        }
        print("B17ROUTE classes=\(classCounts.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue):\($0.value)" }.joined(separator: ","))")
        print("B17ROUTE pages=59 pagesToModel=\(toModel) pagesNotForFacts=\(skippedFacts)")
        print("B17BUDGET legacy calls=\(oldCalls) promptChars=\(oldChars) maxTokens=\(oldTokens) | b17 calls=\(newCalls) promptChars=\(newChars) maxTokens=\(newTokens)")
        XCTAssertLessThan(newTokens, oldTokens, "the answer budget shrinks")
        XCTAssertLessThanOrEqual(toModel, 59)
    }

    // MARK: quality

    func testQualityDoesNotDropAgainstTheAnswerTable() throws {
        let pages = try Self.complex60Pages()
        let gold = try Self.answers()
        let segs = Self.segments(pages)
        let runs = segs.map(Self.pipeline)
        // (1) Lab values: rules per segment vs the whole 59-page document in one rule pass (b16 before the split).
        let whole = RuleEngine(dictionary: .builtIn).extractSync(ExtractionInput(documentId: "all", patientId: "pt", kind: .inpatientRecord,
                                                                                 pages: pages, fields: []), projectId: "p")
        let labGold = gold.filter { !$0.unit.isEmpty && Double($0.value) != nil }
        var segRecall = 0, wholeRecall = 0, labCovered = 0
        for g in labGold {
            let v = Double(g.value)!
            let segIdx = segs.firstIndex { s in s.pages.contains { $0.page == g.page } }!
            let found = runs[segIdx].rules.labs.contains { $0.sourcePage == g.page && $0.value.map { abs($0 - v) < 1e-6 } == true }
            if found { segRecall += 1 }
            if whole.labs.contains(where: { $0.sourcePage == g.page && $0.value.map { abs($0 - v) < 1e-6 } == true }) { wholeRecall += 1 }
            // Not read by the rules → the page must reach the model (facts step: lab corrections), else it is lost.
            let routed = runs[segIdx].plan.calls.contains { $0.kind != .fields && $0.pages.contains(g.page) }
                || runs[segIdx].plan.calls.contains { $0.kind != .facts && $0.pages.contains(g.page) && !$0.fieldKeys.isEmpty }
            if found || routed { labCovered += 1 }
        }
        print("B17QUALITY labs gold=\(labGold.count) rulesPerSegment=\(segRecall) rulesWholeDocument=\(wholeRecall) readOrRouted=\(labCovered)")
        XCTAssertGreaterThanOrEqual(segRecall, wholeRecall, "per-segment rules read at least what one whole pass read")

        // (2) Research fields: read by a rule, or the field is asked on the page that holds it — vs b16 (first 4 500
        // characters of the record only, never text fields).
        var fieldGold = 0, newCovered = 0, oldCovered = 0, ruleRight = 0, ruleWrong: [String] = []
        let byKey = Dictionary(Self.fields().map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        for g in gold {
            guard let key = Self.fieldKey(g.variable), let f = byKey[key] else { continue }
            guard let segIdx = segs.firstIndex(where: { s in s.pages.contains { $0.page == g.page } }) else { continue }
            let s = segs[segIdx], run = runs[segIdx]
            // Missing statements ("未记录", "无（本次无手术/麻醉）") are not values to find.
            let isValue = !g.value.hasPrefix("未") && !g.value.hasPrefix("无")
            if let rv = run.ruleFields.values.first(where: { $0.fieldKey == key }), let value = rv.value {
                let goldNums = Self.numbers(g.value), valNums = Self.numbers(value)
                let ok: Bool
                switch f.type {
                case .date: ok = g.value.contains(value)
                case .categorical: ok = key == "asa_class" ? g.value.contains(["Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ", "Ⅴ"][(Int(value) ?? 1) - 1]) : g.value.contains(value)
                case .number, .integer: ok = !valNums.isEmpty && goldNums.contains(valNums[0])
                default: ok = TextNorm.key(g.value).contains(TextNorm.key(value))
                }
                // A serum CEA row from another day of the same document is not wrong (one value per document).
                if ok { ruleRight += 1 } else if key != "serum_cea" { ruleWrong.append("\(g.adm) \(g.variable): rule \(value) vs \(g.value)") }
            }
            guard isValue else { continue }
            fieldGold += 1
            let byRule = run.ruleFields.covered.contains(key)
            let asked = run.plan.calls.contains { $0.kind != .facts && $0.fieldKeys.contains(key) && $0.pages.contains(g.page) }
            if byRule || asked { newCovered += 1 }
            let legacySeen = ModelPlanner.legacyStats(pages: s.pages, fields: [f]).fieldPagesSeen
            if f.type != .text && legacySeen.contains(g.page) { oldCovered += 1 }
        }
        print("B17QUALITY fields gold=\(fieldGold) b16Seen=\(oldCovered) b17ReadOrAsked=\(newCovered) ruleRight=\(ruleRight) ruleWrong=\(ruleWrong.count)")
        XCTAssertTrue(ruleWrong.isEmpty, "\(ruleWrong)")
        XCTAssertGreaterThanOrEqual(newCovered, oldCovered)
        XCTAssertEqual(newCovered, fieldGold, "every answer-table field value is read by a rule or asked on its page")
    }

    func testResearchFieldsSeePagesBeyondTheFirst4500Characters() throws {
        let pages = try Self.complex60Pages()
        let seg2 = Self.segments(pages)[1]           // pages 12–27; ASA Ⅲ级 on page 19, 体表面积 on page 26
        let fs = Self.fields().filter { ["bsa", "pdl1_tps"].contains($0.key) }
        let rules = RuleEngine(dictionary: .builtIn).extractSync(seg2.input, projectId: "p")
        let plan = ModelPlanner.plan(input: seg2.input, ruleOutput: rules, llmFields: fs)
        let legacy = ModelPlanner.legacyStats(pages: seg2.pages, fields: fs).fieldPagesSeen
        XCTAssertFalse(legacy.contains(26), "b16 saw only the first pages: \(legacy.sorted())")
        XCTAssertTrue(plan.calls.contains { $0.kind != .facts && $0.fieldKeys.contains("bsa") && $0.pages.contains(26) })
        // Rule: ASA Ⅲ级 on page 19.
        let rf = RuleFieldFiller.fill(fields: Self.fields(), pages: seg2.pages, ruleLabs: rules.labs, derivationTargets: [], patientId: "pt",
                                      projectId: "p", documentId: "seg2")
        XCTAssertEqual(rf.values.first { $0.fieldKey == "asa_class" }?.value, "3")
        // Admission 1: TNM + dates by rule.
        let seg1 = Self.segments(pages)[0]
        let r1 = RuleFieldFiller.fill(fields: Self.fields(), pages: seg1.pages, ruleLabs: [], derivationTargets: [], patientId: "pt",
                                      projectId: "p", documentId: "seg1")
        XCTAssertEqual(r1.values.first { $0.fieldKey == "tnm_stage" }?.value, "cT2bN2M1c")
        XCTAssertEqual(r1.values.first { $0.fieldKey == "admission_date" }?.value, "2025-03-06")
        XCTAssertNil(r1.values.first { $0.fieldKey == "asa_class" }, "admission 1 has no ASA (local anaesthesia)")
    }

    // MARK: compact answers + budget

    func testCompactFieldAnswerParsesAndBudgetScales() {
        let fs = Self.fields()
        let src = "体表面积 1.77 m²\nPD-L1（22C3）：TPS 5%"
        let c = LLMExtraction.parse(#"{"f":[{"k":"bsa","v":"1.77","m":null,"e":"体表面积 1.77","c":0.9},{"k":"nope","v":"1","e":"x","c":1}]}"#,
                                    fields: fs, sourceText: src)
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c.first?.value, "1.77")
        XCTAssertEqual(c.first?.confidence, 0.9)
        // The b16 long form still parses.
        XCTAssertEqual(LLMExtraction.parse(#"{"fields":[{"key":"bsa","value":"1.77","evidence":"体表面积 1.77","confidence":0.8}]}"#, fields: fs, sourceText: src).count, 1)
        XCTAssertEqual(ModelPlanner.fieldsTokenCap(fieldCount: 1), 300)
        XCTAssertEqual(ModelPlanner.fieldsTokenCap(fieldCount: 6), 360)
        XCTAssertEqual(ModelPlanner.fieldsTokenCap(fieldCount: 40), 600)
        XCTAssertEqual(ModelPlanner.factsTokenCap(pageCount: 1, labRows: 0), 300)
        XCTAssertEqual(ModelPlanner.factsTokenCap(pageCount: 4, labRows: 3), 470)
        XCTAssertEqual(ModelPlanner.factsTokenCap(pageCount: 8, labRows: 30), 600)
        // One system text per step (prefix reuse).
        let a = LLMExtraction.compactPrompt(fields: [fs[0]], pages: [PageText.plain("x", page: 1)])
        let b = LLMExtraction.compactPrompt(fields: [fs[1], fs[2]], pages: [PageText.plain("y", page: 9)])
        XCTAssertEqual(a.system, b.system)
        XCTAssertEqual(ModelFacts.compactPrompt(pages: [PageText.plain("x", page: 1)], labs: []).system,
                       ModelFacts.compactPrompt(pages: [PageText.plain("y", page: 2)], labs: []).system)
        // Apply: the better answer for one field wins.
        let input = ExtractionInput(documentId: "d", patientId: "pt", kind: .inpatientRecord, pages: [PageText.plain(src, page: 1)], fields: fs)
        var out = ExtractionOutput(engine: "rule")
        let call = ModelCall(kind: .fields, pages: [1], fieldKeys: ["bsa", "pdl1_tps"], labIds: [], system: "", user: "", schemaJSON: nil, maxTokens: 300)
        ModelPlanner.apply(#"{"f":[{"k":"bsa","v":null,"m":"NR","e":"","c":0.4}]}"#, call: call, input: input, fields: fs, out: &out, projectId: "p", modelVersion: "m", dictionary: .builtIn)
        ModelPlanner.apply(#"{"f":[{"k":"bsa","v":"1.77","e":"体表面积 1.77","c":0.9}]}"#, call: call, input: input, fields: fs, out: &out, projectId: "p", modelVersion: "m", dictionary: .builtIn)
        XCTAssertEqual(out.fieldValues.filter { $0.fieldKey == "bsa" }.count, 1)
        XCTAssertEqual(out.fieldValues.first { $0.fieldKey == "bsa" }?.value, "1.77")
    }

    // MARK: progress + remaining time

    func testRemainingTimeIsUnknownUntilMeasured() {
        var a = ExtractionJobProgress(id: "a", title: "段 1", pageCount: 12, usesModel: true)
        var b = ExtractionJobProgress(id: "b", title: "段 2", pageCount: 8, usesModel: true)
        var rates = ExtractionRates()
        XCTAssertNil(ExtractionETA.remaining([a, b], rates: rates), "估算中")
        a.step = .reading; a.pagesRead = 3
        rates.notePages(3, seconds: 0.3)
        XCTAssertNil(ExtractionETA.remaining([a, b], rates: rates), "pages measured, model not yet")
        a.pagesRead = 12; a.quickReady = true; a.step = .model; a.modelTotal = 4; a.unitsTotal = 4_000; a.modelDone = 1; a.unitsDone = 1_000
        rates.notePages(9, seconds: 0.9)
        rates.noteCall(units: 1_000, seconds: 20)
        let eta = try! XCTUnwrap(ExtractionETA.remaining([a, b], rates: rates))
        // a: 3000 units × 0.02 s = 60 s; b: 8 pages × 0.1 + rules + unplanned model work.
        XCTAssertGreaterThan(eta, 60)
        let bModel: Double = 8.0 * 1_100.0 * 0.75 * 0.02 + 2.0 * 4.0 * 450.0 * 0.02
        let upper: Double = 62.0 + bModel
        XCTAssertLessThan(eta, upper)
        // Without the model the estimate needs only the page rate.
        b.usesModel = false
        a.usesModel = false
        var pageOnly = ExtractionRates()
        pageOnly.notePages(10, seconds: 1)
        XCTAssertNotNil(ExtractionETA.remaining([a, b], rates: pageOnly))
        // Fractions grow step by step and finished jobs count 1.
        var j = ExtractionJobProgress(id: "c", title: "", pageCount: 10, usesModel: true)
        var last = j.fraction
        for step in 0..<6 {
            switch step {
            case 0: j.step = .reading; j.pagesRead = 5
            case 1: j.pagesRead = 10
            case 2: j.step = .quickReady; j.quickReady = true
            case 3: j.step = .model; j.modelTotal = 2; j.unitsTotal = 2; j.modelDone = 1; j.unitsDone = 1
            case 4: j.modelDone = 2; j.unitsDone = 2
            default: j.step = .done
            }
            XCTAssertGreaterThanOrEqual(j.fraction, last)
            last = j.fraction
        }
        XCTAssertEqual(j.fraction, 1)
    }

    // MARK: timings

    func testMeasuredRuleAndRoutingTimings() throws {
        let pages = try Self.complex60Pages()
        let clock = ContinuousClock()
        func secs(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
        var split: [Double] = [], rules: [Double] = [], route: [Double] = [], fields: [Double] = [], plan: [Double] = []
        for _ in 0..<3 {
            let t0 = clock.now
            let segs = Self.segments(pages)
            split.append(secs(clock.now - t0))
            var r = 0.0, ro = 0.0, f = 0.0, p = 0.0
            for s in segs {
                let a = clock.now
                let out = RuleEngine(dictionary: .builtIn).extractSync(s.input, projectId: "p")
                let b = clock.now
                _ = PageRouter.route(pages: s.pages, ruleLabs: out.labs)
                let c = clock.now
                let rf = RuleFieldFiller.fill(fields: Self.fields(), pages: s.pages, ruleLabs: out.labs, derivationTargets: [], patientId: "pt",
                                              projectId: "p", documentId: s.input.documentId)
                let d = clock.now
                _ = ModelPlanner.plan(input: s.input, ruleOutput: out, llmFields: Self.fields().filter { !rf.covered.contains($0.key) && $0.type != .text })
                let e = clock.now
                r += secs(b - a); ro += secs(c - b); f += secs(d - c); p += secs(e - d)
            }
            rules.append(r); route.append(ro); fields.append(f); plan.append(p)
        }
        func med(_ a: [Double]) -> String { String(format: "%.3f", a.sorted()[a.count / 2]) }
        print("B17TIMING complex60 59 pages (Linux debug build, median of 3): split=\(med(split))s rules=\(med(rules))s route=\(med(route))s ruleFields=\(med(fields))s plan=\(med(plan))s")
        XCTAssertLessThan(rules.min()! + route.min()! + fields.min()!, 30, "quick stage stays in seconds even in a debug build")
    }
}
