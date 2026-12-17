// b19 acceptance metric (proposal-b14-fixes.md 优化建议 v2 #8): how many model values SourceLocator puts back on the
// original page, and how many of those highlights are wrong. Runs only with SYNTH_LOCATE (fixture written by
// work/eval/b19/make_locate_fixture.py from work/synth-reports — the held-out set is never used). Each query stands for
// one model answer: the item's labels and the value as the model returns it (no page, no box). Correct = the
// highlight overlaps a gold box of that fact; "same value, other time" = it overlaps another printed fact of the same
// item with the same value; anything else located is an error.

import XCTest
@testable import CohortCore

final class B19LocateEvalTests: XCTestCase {
    struct Frag: Decodable { var t: String; var x: Double; var y: Double; var w: Double; var h: Double }
    struct GBox: Decodable { var page: Int; var x: Double; var y: Double; var w: Double; var h: Double }
    struct Query: Decodable {
        var id: String; var kind: String; var item: String?; var label: String; var abbr: String; var appItem: Int?
        var value: String; var num: Double; var unit: String; var boxes: [GBox]; var sameValueBoxes: [GBox]; var unboxedPages: [Int]
    }
    struct Doc: Decodable { var file: String; var doc: String; var type: String; var pages: [[Frag]]; var queries: [Query] }

    static func hits(_ b: SourceBox, page: Int, _ gs: [GBox], tol: Double = 0.003) -> Bool {
        gs.contains { g in
            g.page == page && b.x < g.x + g.w + tol && g.x - tol < b.x + b.width && b.y < g.y + g.h + tol && g.y - tol < b.y + b.height
        }
    }

    func testLocateModelValuesOnSyntheticPages() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SYNTH_LOCATE"] else { throw XCTSkip("SYNTH_LOCATE not set") }
        let docs = try JSONDecoder().decode([Doc].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        var total = 0, evaluable = 0, located = 0, correct = 0, sameValue = 0, errors = 0, noGold = 0, unverifiable = 0
        var dict = [0, 0, 0, 0, 0, 0]   // dictionary items only: evaluable, located, correct, sameValue, errors, unverifiable
        var byKind: [String: [Int]] = [:]       // kind → [evaluable, located, correct, sameValue, errors]
        var byType: [String: [Int]] = [:]
        var errorRows: [[String: String]] = []
        var missRows: [[String: String]] = []
        for d in docs {
            let pages = d.pages.enumerated().map { i, frs in
                PageText(page: i + 1, lines: RowAssembler.rows(frs.map { TextFragment(text: $0.t, box: SourceBox(x: $0.x, y: $0.y, width: $0.w, height: $0.h)) },
                                                              page: i + 1), source: .pdfText)
            }
            for q in d.queries {
                total += 1
                guard !q.boxes.isEmpty else { noGold += 1; continue }
                evaluable += 1
                // As in the app: the printed row name (LabResult.rawName) plus the labels of the dictionary item the row was
                // mapped to at extraction (the gold item, else what LabDictionary.match finds for the name).
                let item = q.appItem ?? LabDictionary.builtIn.match(q.label)?.item.id
                let labels = SourceLocator.clean([q.label, q.abbr] + SourceLocator.labels(itemId: item))
                let query = LocateQuery(values: [q.value], labels: labels, pairSecond: SourceLocator.isPairSecond(itemId: q.appItem))
                var k = byKind[q.kind] ?? [0, 0, 0, 0, 0], t = byType[d.type] ?? [0, 0, 0, 0, 0]
                k[0] += 1; t[0] += 1
                let inDict = q.appItem != nil
                if inDict { dict[0] += 1 }
                if let loc = SourceLocator.locate(query, pages: pages) {
                    located += 1; k[1] += 1; t[1] += 1
                    if inDict { dict[1] += 1 }
                    if Self.hits(loc.box, page: loc.page, q.boxes) { correct += 1; k[2] += 1; t[2] += 1; if inDict { dict[2] += 1 } }
                    else if Self.hits(loc.box, page: loc.page, q.sameValueBoxes) { sameValue += 1; k[3] += 1; t[3] += 1; if inDict { dict[3] += 1 } }
                    else if q.unboxedPages.contains(loc.page) { unverifiable += 1; if inDict { dict[5] += 1 } }
                    else {
                        errors += 1; k[4] += 1; t[4] += 1; if inDict { dict[4] += 1 }
                        if errorRows.count < 80 {
                            errorRows.append(["doc": d.file, "fact": q.id, "label": q.label, "value": q.value, "page": "\(loc.page)",
                                              "line": loc.lineText, "basis": loc.basis.rawValue, "box": loc.box.text,
                                              "gold": q.boxes.map { "p\($0.page) \(String(format: "%.3f,%.3f,%.3f,%.3f", $0.x, $0.y, $0.w, $0.h))" }.joined(separator: " | ")])
                        }
                    }
                } else if missRows.count < 3000 {
                    missRows.append(["doc": d.file, "fact": q.id, "label": q.label, "value": q.value, "kind": q.kind])
                }
                byKind[q.kind] = k; byType[d.type] = t
            }
        }
        func rate(_ a: Int, _ b: Int) -> Double { b == 0 ? 0 : (Double(a) / Double(b) * 10_000).rounded() / 10_000 }
        let summary: [String: Any] = [
            "documents": docs.count, "queries": total, "queriesWithoutGoldBox": noGold, "evaluable": evaluable,
            "located": located, "correct": correct, "sameValueOtherTime": sameValue, "errors": errors,
            "unverifiableNoGoldBoxOnThatPage": unverifiable,
            "dictionaryItems": ["evaluable": dict[0], "located": dict[1], "correct": dict[2], "sameValueOtherTime": dict[3], "errors": dict[4],
                                "unverifiable": dict[5], "locateRate": rate(dict[1], dict[0])],
            "locateRate": rate(located, evaluable), "correctRate": rate(correct + sameValue, evaluable),
            "byKind": byKind.mapValues { ["evaluable": $0[0], "located": $0[1], "correct": $0[2], "sameValueOtherTime": $0[3], "errors": $0[4],
                                          "locateRate": rate($0[1], $0[0])] },
            "byDocType": byType.mapValues { ["evaluable": $0[0], "located": $0[1], "correct": $0[2], "sameValueOtherTime": $0[3], "errors": $0[4],
                                             "locateRate": rate($0[1], $0[0])] },
            "errorSamples": errorRows, "missSamples": missRows,
        ]
        let data = try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
        if let out = env["SYNTH_LOCATE_OUT"] { try data.write(to: URL(fileURLWithPath: out)) }
        print("B19LOCATE evaluable=\(evaluable) located=\(located) correct=\(correct) sameValue=\(sameValue) errors=\(errors) unverifiable=\(unverifiable) rate=\(rate(located, evaluable)) dict=\(dict) dictRate=\(rate(dict[1], dict[0]))")
        XCTAssertGreaterThan(evaluable, 0)
    }
}
