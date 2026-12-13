// b4: two-column lab tables, one report per page, qualitative / not-resulted results, unit qualifiers, SaO2.

import XCTest
@testable import CohortCore

final class TwoColumnLayoutTests: XCTestCase {
    func frag(_ t: String, _ x: Double, _ y: Double, _ w: Double = 0.05) -> TextFragment {
        TextFragment(text: t, box: SourceBox(x: x, y: y, width: w, height: 0.028))
    }

    /// Left | right blood count, both halves with their own header, as the synthetic set prints it.
    func twoColumnPage(header: Bool = true) -> [TextFragment] {
        var f: [TextFragment] = [frag("标本类型：", 0.517, 0.249, 0.067), frag("全血(EDTA-K2)", 0.584, 0.249, 0.09)]
        if header {
            f += [frag("No", 0.07, 0.335, 0.019), frag("项目", 0.099, 0.335, 0.028), frag("结果单位", 0.344, 0.335, 0.066), frag("参考值", 0.454, 0.335, 0.041),
                  frag("No", 0.507, 0.335, 0.019), frag("项目", 0.536, 0.335, 0.028), frag("结果单位", 0.762, 0.335, 0.066), frag("参考值", 0.88, 0.335, 0.041)]
        }
        let left = [("1", "白细胞计数(WBC)", "8.19", "×10^9/L", "3.5-9.5"), ("2", "中性粒细胞百分比(NEUT%)", "64.1", "%", "40-75"),
                    ("3", "淋巴细胞百分比(LYMPH%)", "28.8", "%", "20-50")]
        let right = [("7", "淋巴细胞绝对值(LYMPH#)", "2.36", "×10^9/L", "1.1-3.2"), ("8", "红细胞计数(RBC)", "4.74", "×10^12/L", "4.3-5.8"),
                     ("9", "血红蛋白(HGB)", "139", "g/L", "130-175")]
        for i in 0..<3 {
            let y = 0.371 + Double(i) * 0.034
            let l = left[i], r = right[i]
            f += [frag(l.0, 0.07, y, 0.008), frag(l.1, 0.099, y, 0.16), frag(l.2, 0.344, y, 0.027), frag(l.3, 0.383, y, 0.057), frag(l.4, 0.454, y, 0.043),
                  frag(r.0, 0.507, y, 0.008), frag(r.1, 0.536, y, 0.15), frag(r.2, 0.762, y, 0.027), frag(r.3, 0.8, y, 0.057), frag(r.4, 0.88, y, 0.043)]
        }
        f.append(frag("采样时间：2025-03-08 06:33　报告时间：2025-03-08 07:56", 0.065, 0.59, 0.491))
        return f
    }

    func testTwoColumnTableIsSplitIntoLeftThenRightRows() {
        let lines = RowAssembler.rows(twoColumnPage(), page: 1).map(\.text)
        let wbc = lines.firstIndex { $0.contains("白细胞计数") }!, hgb = lines.firstIndex { $0.contains("血红蛋白") }!
        let footer = lines.firstIndex { $0.contains("采样时间") }!
        XCTAssertTrue(wbc < hgb && hgb < footer, "left rows, then right rows, then the footer")
        XCTAssertFalse(lines.contains { $0.contains("白细胞计数") && $0.contains("淋巴细胞绝对值") })
        let report = LabReportParser().parse(pages: [PageText(page: 1, lines: RowAssembler.rows(twoColumnPage(), page: 1), source: .pdfText)])
        XCTAssertEqual(report.rows.count, 6)
        let hb = report.rows.first { $0.rawName.contains("血红蛋白") }
        XCTAssertEqual(hb?.value, 139)
        XCTAssertEqual(hb?.unit, "g/L")
        XCTAssertEqual(hb?.refLow, 130)
        // The right row keeps its own highlight box.
        XCTAssertGreaterThan(hb?.box?.x ?? 0, 0.5)
    }

    func testTwoColumnWithoutHeaderUsesRowNumbers() {
        let report = LabReportParser().parse(pages: [PageText(page: 1, lines: RowAssembler.rows(twoColumnPage(header: false), page: 1), source: .pdfText)])
        XCTAssertEqual(report.rows.count, 6)
        XCTAssertEqual(report.rows.first { $0.rawName.contains("红细胞计数") }?.value, 4.74)
    }

    func testTwoDigitResultsAreNotRowNumbers() {
        // One-column fluid routine: results 55 / 65 / 30 sit where a second row-number column could be.
        var f: [TextFragment] = []
        for (i, r) in [("6", "红细胞计数", "55", "×10^6/L"), ("7", "淋巴细胞百分比", "65", "%"), ("8", "中性粒细胞百分比", "30", "%")].enumerated() {
            let y = 0.54 + Double(i) * 0.034
            f += [frag(r.0, 0.07, y, 0.008), frag(r.1, 0.15, y, 0.1), frag(r.2, 0.501, y, 0.015), frag(r.3, 0.656, y, 0.057)]
        }
        let report = LabReportParser().parse(pages: [PageText(page: 1, lines: RowAssembler.rows(f, page: 1), source: .pdfText)])
        XCTAssertEqual(report.rows.map(\.value), [55, 65, 30])
    }
}

final class LabParserB4Tests: XCTestCase {
    let parser = LabReportParser()
    func row(_ s: String) -> ParsedLabRow? { parser.parseRow(s, line: TextLine(text: s, page: 1), specimenHint: nil) }

    func testQualitativeDescriptiveAndNotResulted() {
        XCTAssertEqual(row("3  李凡他试验 Rivalta  阳性(+)  阴性")?.valueText, "阳性(+)")
        XCTAssertEqual(row("3  李凡他试验 Rivalta  阳性(+)  阴性")?.refText, "阴性")
        XCTAssertEqual(row("1  颜色  淡红色")?.valueText, "淡红色")
        XCTAssertEqual(row("2  透明度  微浑")?.valueText, "微浑")
        XCTAssertEqual(row("1 细菌培养 肺炎克雷伯菌 (生长) 无细菌生长")?.valueText, "肺炎克雷伯菌(生长)")
        let dash = row("13 腺苷脱氨酶(ADA)  --  U/L  4-24")
        XCTAssertNil(dash?.value)
        XCTAssertEqual(dash?.valueText, "--")
        XCTAssertEqual(dash?.unit, "U/L")
    }

    func testUnitQualifiersAndGluedFlag() {
        XCTAssertEqual(row("D-二聚体  0.33  mg/L FEU  0-0.55")?.unit, "mg/L FEU")
        let tspot = row("抗原A(ESAT-6)孔斑点数  0  SFCs/2.5×10^5 PBMC  0-6")
        XCTAssertEqual(tspot?.value, 0)
        XCTAssertTrue(tspot?.unit.hasSuffix("PBMC") ?? false)
        XCTAssertTrue(tspot?.unit.contains("2.5") ?? false)
        let ada = row("13 腺苷脱氨酶(ADA)  29.9 ↑U/L  4-24")
        XCTAssertEqual(ada?.value, 29.9)
        XCTAssertEqual(ada?.flag, .high)
        XCTAssertEqual(ada?.unit, "U/L")
        XCTAssertEqual(Units.normalize("×10^9/L"), "10^9/L")
    }

    func testOneReportPerPageKeepsItsOwnSpecimen() {
        let serum = PageText.plain("标本类型：血清\n乳酸脱氢酶(LDH)  164  U/L  120-250\n采样时间：2025-03-08 06:30", page: 1)
        let fluid = PageText.plain("标本类型：胸水\n乳酸脱氢酶 LDH  234  U/L\n淋巴细胞百分比  80  %\n采样时间：2025-03-08 10:57", page: 2)
        let reports = parser.parseReports(pages: [serum, fluid])
        XCTAssertEqual(reports.count, 2)
        XCTAssertEqual(reports[0].rows.first?.item?.id, 900013)      // serum LDH
        XCTAssertEqual(reports[1].rows.first?.item?.id, 900012)      // pleural LDH
        XCTAssertEqual(reports[1].rows.last?.item?.id, 900031)       // pleural lymphocyte %
        let out = RuleEngine().extractSync(ExtractionInput(documentId: "d", patientId: "p", kind: .labReport, pages: [serum, fluid], fields: []), projectId: "x")
        XCTAssertEqual(out.specimens.count, 2)
        XCTAssertEqual(Set(out.labs.compactMap(\.specimenId)).count, 2)
        XCTAssertNotEqual(out.labs[0].sampledAt, out.labs[1].sampledAt)
    }

    func testBloodGasSaturationIsALab() {
        let page = PageText.plain("标本类型：动脉血\n血氧饱和度 SaO2  86.2 ↓  %  95-98", page: 1)
        let out = RuleEngine().extractSync(ExtractionInput(documentId: "d", patientId: "p", kind: .labReport, pages: [page], fields: []), projectId: "x")
        XCTAssertEqual(out.labs.first?.itemId, 900050)
        XCTAssertTrue(out.observations.isEmpty)
        XCTAssertEqual(LabDictionary.builtIn.match("血氧饱和度", specimenHint: .wholeBlood)?.item.id, 900050)
        XCTAssertEqual(LabDictionary.builtIn.match("血氧饱和度")?.item.id, 910006)
    }

    func testOneCharacterNamesAlignInEvaluation() {
        let ex = [EvalItem(documentId: "d", key: "lab:?氯cl", value: "101.4 mmol/L")]
        let ref = [EvalItem(documentId: "d", key: "lab:?氯", value: "101.4 mmol/L"), EvalItem(documentId: "d", key: "lab:?氯化物总量", value: "1")]
        let rows = ExtractionEvaluator.compare(extracted: ex, reference: ref)
        XCTAssertEqual(rows.filter { $0.outcome == .exact }.count, 1)
        // A one-character reference name does not swallow a longer Chinese name.
        let rows2 = ExtractionEvaluator.compare(extracted: [EvalItem(documentId: "d", key: "lab:?钠钾泵", value: "1")],
                                                reference: [EvalItem(documentId: "d", key: "lab:?钠", value: "1")])
        XCTAssertEqual(rows2.filter { $0.outcome == .exact }.count, 0)
    }
}

final class ModelRuntimeTests: XCTestCase {
    let sha = String(repeating: "a", count: 64)

    func config(parts: [ModelDistribution.Part], mirrors: [ModelDistribution.Mirror], total: Int64? = nil) -> ModelDistribution {
        ModelDistribution(schema: ModelDistribution.schemaId, modelId: "medgemma-2-e4b-it-litertlm", fileName: "m.litertlm", totalBytes: total,
                          sha256: nil, parts: parts, mirrors: mirrors, configUpdateURL: nil, huggingFaceURL: "https://huggingface.co/x",
                          termsURL: "https://developers.google.com/health-ai-developer-foundations/terms",
                          prohibitedUsePolicyURL: "https://developers.google.com/health-ai-developer-foundations/prohibited-use-policy",
                          notice: "HAI-DEF is provided under…", termsVersion: "2024-11-15")
    }

    func testBundledConfigIsTheModelScopeMirror() throws {
        // The app's bundled file: one unsplit 4.69 GB file on two ModelScope mirrors (no Range → background download).
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../CohortAtlas/Resources/model-distribution.json").standardized
        let c = try ModelDistribution.parse(Data(contentsOf: url))
        XCTAssertTrue(c.isReady, "\(c.problems)")
        XCTAssertTrue(c.usesBackgroundDownload)
        XCTAssertEqual(c.parts.first?.bytes, 4_692_606_976)
        XCTAssertEqual(c.parts.first?.sha256, "559f7104cf562b26d201019879ab3f122b5566817915bdb3b86099c3e6f4d793")
        XCTAssertEqual(c.mirrors.count, 2)
        XCTAssertTrue(c.url(of: c.parts[0], on: c.mirrors[0])?.absoluteString.hasPrefix("https://modelscope.cn/models/anita202504/") ?? false)
        XCTAssertEqual(c.diskBytesNeeded(joinedBytes: 0, currentPartBytes: 0), 4_692_606_976 + 200_000_000)
        XCTAssertTrue(c.notice.contains("https://developers.google.com/health-ai-developer-foundations/terms"))
        XCTAssertTrue(c.huggingFaceURL.hasPrefix("https://huggingface.co/"))
    }

    func testValidationOfParts() {
        let ok = config(parts: [.init(name: "m.part01", bytes: 1_900_000_000, sha256: sha), .init(name: "m.part02", bytes: 100, sha256: sha)],
                        mirrors: [.init(name: "A", baseURL: "https://a.example/models/")], total: 1_900_000_100)
        XCTAssertTrue(ok.isReady, "\(ok.problems)")
        XCTAssertEqual(ok.url(of: ok.parts[1], on: ok.mirrors[0])?.absoluteString, "https://a.example/models/m.part02")
        let big = config(parts: [.init(name: "m.part01", bytes: 2_000_000_000, sha256: sha), .init(name: "m.part02", bytes: 5, sha256: sha)],
                         mirrors: [.init(name: "A", baseURL: "https://a")])
        XCTAssertFalse(big.isReady)
        // One unsplit file on a mirror with a direct link (ModelScope style) is allowed above 2 GB.
        let single = config(parts: [.init(name: "medgemma-2-e4b-it.litertlm", bytes: 4_690_000_000, sha256: sha)],
                            mirrors: [.init(name: "ModelScope", baseURL: "", fileURL: "https://modelscope.cn/models/x/y/resolve/master/medgemma-2-e4b-it.litertlm")])
        XCTAssertTrue(single.isReady, "\(single.problems)")
        XCTAssertEqual(single.url(of: single.parts[0], on: single.mirrors[0])?.host, "modelscope.cn")
        let badHash = config(parts: [.init(name: "m", bytes: 5, sha256: "XYZ")], mirrors: [.init(name: "A", baseURL: "https://a")])
        XCTAssertFalse(badHash.problems.isEmpty)
        let http = config(parts: [.init(name: "m", bytes: 5, sha256: sha)], mirrors: [.init(name: "A", baseURL: "http://a")])
        XCTAssertFalse(http.isReady)
        let wrongTotal = config(parts: [.init(name: "m", bytes: 5, sha256: sha)], mirrors: [.init(name: "A", baseURL: "https://a")], total: 6)
        XCTAssertFalse(wrongTotal.isReady)
        let traversal = config(parts: [.init(name: "../m", bytes: 5, sha256: sha)], mirrors: [.init(name: "A", baseURL: "https://a")])
        XCTAssertFalse(traversal.isReady)
        let noMirror = config(parts: [.init(name: "m", bytes: 5, sha256: sha)], mirrors: [])
        XCTAssertTrue(noMirror.problems.isEmpty)
        XCTAssertFalse(noMirror.isReady)
    }

    func testUpdateMustKeepTheSameParts() {
        let parts: [ModelDistribution.Part] = [.init(name: "m.part01", bytes: 10, sha256: sha)]
        let bundled = config(parts: parts, mirrors: [.init(name: "A", baseURL: "https://a")])
        var more = bundled; more.mirrors.append(.init(name: "B", baseURL: "https://b"))
        XCTAssertTrue(bundled.accepts(more))
        var swapped = more; swapped.parts = [.init(name: "m.part01", bytes: 10, sha256: String(repeating: "b", count: 64))]
        XCTAssertFalse(bundled.accepts(swapped))
        var other = more; other.modelId = "other"
        XCTAssertFalse(bundled.accepts(other))
        let placeholder = config(parts: [], mirrors: [])
        XCTAssertTrue(placeholder.accepts(more))
    }

    func testMirrorRotationTriesEveryMirrorTwiceThenStops() {
        var r = MirrorRotation(mirrorCount: 3)
        XCTAssertEqual(r.index, 0)
        var seen = [r.index]
        while let n = r.fail() { seen.append(n) }
        XCTAssertEqual(seen, [0, 1, 2, 0, 1, 2])
        XCTAssertTrue(r.exhausted)
        var s = MirrorRotation(mirrorCount: 2, start: 1)
        XCTAssertEqual(s.fail(), 0)
        s.succeeded()
        XCTAssertEqual(s.failures, 0)
        XCTAssertNil(MirrorRotation(mirrorCount: 0).index == 0 ? nil : 1)
        XCTAssertTrue(MirrorRotation(mirrorCount: 0).exhausted)
    }

    func testDiskNeedIncludesOnePartForJoining() {
        let c = config(parts: [.init(name: "a", bytes: 1_000, sha256: sha), .init(name: "b", bytes: 3_000, sha256: sha)], mirrors: [])
        XCTAssertEqual(c.diskBytesNeeded(joinedBytes: 1_000, currentPartBytes: 500), 2_500 + 3_000 + 200_000_000)
    }

    func testErrorClassification() {
        XCTAssertEqual(ModelErrorKind.classify("Failed to allocate 2.1 GB buffer"), .memory)
        XCTAssertEqual(ModelErrorKind.classify("mmap failed: Cannot allocate memory"), .memory)
        XCTAssertEqual(ModelErrorKind.classify("Operation not permitted"), .entitlement)
        XCTAssertEqual(ModelErrorKind.classify("Failed to open file: No such file or directory"), .modelFile)
        XCTAssertEqual(ModelErrorKind.classify("Metal delegate failed"), .runtime)
        XCTAssertEqual(ModelErrorKind.classify("something odd", availableMemoryBytes: 2_000_000_000), .memory)
        XCTAssertEqual(ModelErrorKind.classify("something odd", availableMemoryBytes: 8_000_000_000), .other)
        XCTAssertEqual(ModelErrorKind.memory.messageKey, "model.error.memory")
    }

    func testMetricsRates() {
        var m = ModelRunMetrics()
        m.addCall(prefillTokens: 1000, prefillTokensPerSecond: 500, decodeTokens: 100, decodeTokensPerSecond: 10, timeToFirstToken: 2)
        m.addCall(prefillTokens: 1000, prefillTokensPerSecond: 250, decodeTokens: 100, decodeTokensPerSecond: 20, timeToFirstToken: 9)
        XCTAssertEqual(m.calls, 2)
        XCTAssertEqual(m.prefillTokensPerSecond ?? 0, 2000.0 / 6.0, accuracy: 1e-9)
        XCTAssertEqual(m.decodeTokensPerSecond ?? 0, 200.0 / 15.0, accuracy: 1e-9)
        XCTAssertEqual(m.timeToFirstTokenSeconds, 2)
        m.addCall(prefillTokens: 10, prefillTokensPerSecond: nil, decodeTokens: 5, decodeTokensPerSecond: nil, timeToFirstToken: nil)
        XCTAssertEqual(m.callsWithoutRates, 1)
        m.noteMemory(footprint: 3, peak: nil); m.noteMemory(footprint: 2, peak: nil)
        XCTAssertEqual(m.peakFootprintBytes, 3)
        XCTAssertEqual(m.footprintAfterBytes, 2)
        let t = ModelDeviceTest(deviceModel: "iPhone18,2", physicalMemoryBytes: 12_000_000_000, modelFileBytes: 4_690_000_000,
                                runtime: "litertlm-0.20.1", metrics: m, answerSeconds: 12.5, answerPreview: "{}")
        let csv = ModelDeviceTest.csv([t])
        XCTAssertTrue(csv.contains("decode_tok_s"))
        XCTAssertTrue(csv.contains("iPhone18,2"))
    }
}
