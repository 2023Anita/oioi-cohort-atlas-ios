// Offline evaluation harness for the synthetic report set (work/synth-reports, not in the repo).
// Runs only when SYNTH_FRAGS (text-layer fragments from tools: work/eval/extract_frags.py) and SYNTH_GOLD
// (directory of gold/documents/*.json) are set; writes CSVs to SYNTH_OUT. Path: fragments → RowAssembler →
// RuleEngine (OCR + rules path without OCR) → EvalItems → GoldStandard comparison.

import XCTest
@testable import CohortCore

final class SyntheticEvalTests: XCTestCase {
    func testRulesAgainstSyntheticGold() throws {
        let env = ProcessInfo.processInfo.environment
        guard let fragsPath = env["SYNTH_FRAGS"], let goldDir = env["SYNTH_GOLD"] else { throw XCTSkip("SYNTH_FRAGS / SYNTH_GOLD not set") }
        let outDir = env["SYNTH_OUT"] ?? NSTemporaryDirectory()
        struct Frag: Decodable { var t: String; var x: Double; var y: Double; var w: Double; var h: Double }
        struct Doc: Decodable { var file: String; var patient: String; var pages: [[Frag]] }
        let docs = try JSONDecoder().decode([Doc].self, from: Data(contentsOf: URL(fileURLWithPath: fragsPath)))
        let goldFiles = try FileManager.default.contentsOfDirectory(atPath: goldDir).filter { $0.hasSuffix(".json") }
        let gold = GoldStandard.merge(try goldFiles.map { try GoldStandard.parse(Data(contentsOf: URL(fileURLWithPath: goldDir + "/" + $0))) })
        let engine = RuleEngine()
        var documents: [Document] = [], runs: [ExtractionRun] = []
        let clock = ContinuousClock()
        for d in docs {
            let doc = Document(projectId: "synth", patientId: d.patient, fileName: d.file, storedPath: "", kind: .other,
                               pageCount: d.pages.count, sha256: "", ocrText: "", textSource: .pdfText)
            documents.append(doc)
            let t0 = clock.now
            let pages = d.pages.enumerated().map { i, frags in
                PageText(page: i + 1, lines: RowAssembler.rows(frags.map { TextFragment(text: $0.t, box: SourceBox(x: $0.x, y: $0.y, width: $0.w, height: $0.h)) },
                                                              page: i + 1), source: .pdfText)
            }
            if let dump = env["SYNTH_DUMP"], d.file.contains(dump) {
                let text = pages.flatMap { p in p.lines.map { "p\(p.page) | \($0.text)" } }.joined(separator: "\n")
                try? text.write(toFile: outDir + "/dump.txt", atomically: true, encoding: .utf8)
            }
            let out = engine.extractSync(ExtractionInput(documentId: doc.id, patientId: d.patient, kind: .other, pages: pages, fields: []), projectId: "synth")
            let dt = clock.now - t0
            let secs = Double(dt.components.seconds) + Double(dt.components.attoseconds) / 1e18
            runs.append(ExtractionRun(projectId: "synth", documentId: doc.id, engine: out.engine, pageCount: pages.count, textSource: "pdfText",
                                      characterCount: pages.reduce(0) { $0 + $1.text.count }, readSeconds: 0, ruleSeconds: secs,
                                      totalSeconds: secs, items: EvalItems.from(out, documentId: doc.id)))
        }
        let r = ExtractionEvaluator.evaluate(runs: runs, documents: documents, labs: [], events: [], observations: [], values: [],
                                             reference: .gold(gold))
        let names = Dictionary(documents.map { ($0.id, $0.fileName) }, uniquingKeysWith: { a, _ in a })
        let label: (String) -> String = { k in
            if k.hasPrefix("lab:"), let id = Int(k.dropFirst(4)), let it = LabDictionary.builtIn.item(id: id) { return "\(it.nameZh) (\(it.specimen.rawValue))" }
            if k.hasPrefix("obs:"), let id = Int(k.dropFirst(4)), let it = LabDictionary.builtIn.item(id: id) { return it.nameZh }
            return k
        }
        try ExtractionEvaluator.accuracyCSV(r.summary, label: label).write(toFile: outDir + "/field_accuracy.csv", atomically: true, encoding: .utf8)
        try ExtractionEvaluator.rowsCSV(r.rows, documentName: { names[$0] ?? $0 }, label: label).write(toFile: outDir + "/comparisons.csv", atomically: true, encoding: .utf8)
        try ExtractionEvaluator.latencyCSV(r.runs, documentName: { names[$0] ?? $0 }).write(toFile: outDir + "/document_latency.csv", atomically: true, encoding: .utf8)
        let all = r.summary[0]
        print("SYNTH documents=\(r.evaluatedDocuments.count) exact=\(all.exact) corrected=\(all.corrected) missed=\(all.missed) added=\(all.added) precision=\(all.precision ?? 0) recall=\(all.recall ?? 0) f1=\(all.f1 ?? 0) meanSeconds=\(r.latency?.meanSeconds ?? 0)")
        XCTAssertGreaterThan(r.evaluatedDocuments.count, 0)
    }
}
