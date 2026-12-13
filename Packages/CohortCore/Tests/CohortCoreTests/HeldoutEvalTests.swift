// Held-out evaluation harness (eval-heldout branch only; data in eval/heldout + work/synth-heldout, not in main).
// Env-gated, skipped in normal runs. Input HELDOUT_FRAGS = [{file, patient, pages:[[{t,x,y,w,h}]]}] — text-layer spans
// (PyMuPDF) or Apple Vision OCR observations (eval/heldout/ocr). Path = the app's: fragments → RowAssembler.rows →
// RuleEngine.extractSync. Writes HELDOUT_OUT/extraction.json (raw engine output per document, scored independently by
// score_heldout.py). Optional:
//   HELDOUT_PROMPTS=path  → MedGemma prompts (ModelFacts.prompt, same chunking as MedGemmaEngine: 4 500 chars) for
//                           documents whose file contains HELDOUT_PROMPT_FILTER (comma list), for an offline model run;
//   HELDOUT_RESPONSES=path → {"<file>#<chunk>": answer} → ModelFacts.parse + merge → extraction_model.json;
//   HELDOUT_APP_GOLD=dir   → the app's own ExtractionEvaluator on cohort-atlas-gold/1 files (app_eval_*.csv).
import XCTest
@testable import CohortCore

final class HeldoutEvalTests: XCTestCase {
    struct Frag: Decodable { var t: String; var x: Double; var y: Double; var w: Double; var h: Double; var c: Double? }
    struct Doc: Decodable { var file: String; var patient: String; var pages: [[Frag]] }
    struct DocOut: Encodable {
        var file: String; var engine: String; var pages: [String]
        var labs: [LabResult]; var events: [ClinicalEvent]; var observations: [ClinicalObservation]
        var modelStatus: String?
    }
    struct PromptOut: Encodable { var key: String; var file: String; var system: String; var user: String; var schema: String }

    static func chunks(_ pages: [PageText], maxChars: Int) -> [[PageText]] {
        var out: [[PageText]] = [], cur: [PageText] = [], n = 0
        for p in pages {
            let c = p.text.count
            if !cur.isEmpty, n + c > maxChars { out.append(cur); cur = []; n = 0 }
            cur.append(p); n += c
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    func testHeldout() throws {
        let env = ProcessInfo.processInfo.environment
        guard let fragsPath = env["HELDOUT_FRAGS"] else { throw XCTSkip("HELDOUT_FRAGS not set") }
        let outDir = env["HELDOUT_OUT"] ?? NSTemporaryDirectory()
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let docs = try JSONDecoder().decode([Doc].self, from: Data(contentsOf: URL(fileURLWithPath: fragsPath)))
        let engine = RuleEngine()
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.sortedKeys]
        let responses: [String: String] = try env["HELDOUT_RESPONSES"].map {
            try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: $0)))
        } ?? [:]
        let filters = (env["HELDOUT_PROMPT_FILTER"] ?? "").split(separator: ",").map(String.init)
        let schemaText = String(data: try JSONSerialization.data(withJSONObject: ModelFacts.jsonSchema, options: [.sortedKeys]), encoding: .utf8)!
        var outs: [DocOut] = [], modelOuts: [DocOut] = [], prompts: [PromptOut] = []
        var documents: [Document] = [], runs: [ExtractionRun] = [], modelRuns: [ExtractionRun] = []
        for d in docs {
            let doc = Document(projectId: "heldout", patientId: d.patient, fileName: d.file, storedPath: "", kind: .other,
                               pageCount: d.pages.count, sha256: "", ocrText: "", textSource: .pdfText)
            documents.append(doc)
            let pages = d.pages.enumerated().map { i, frags in
                PageText(page: i + 1, lines: RowAssembler.rows(frags.map {
                    TextFragment(text: $0.t, box: SourceBox(x: $0.x, y: $0.y, width: $0.w, height: $0.h), confidence: $0.c ?? 1)
                }, page: i + 1), source: .pdfText)
            }
            let input = ExtractionInput(documentId: doc.id, patientId: d.patient, kind: .other, pages: pages, fields: [])
            let out = engine.extractSync(input, projectId: "heldout")
            outs.append(DocOut(file: d.file, engine: out.engine, pages: pages.map(\.text), labs: out.labs, events: out.events,
                               observations: out.observations))
            runs.append(ExtractionRun(projectId: "heldout", documentId: doc.id, engine: out.engine, pageCount: pages.count, textSource: "pdfText",
                                      characterCount: pages.reduce(0) { $0 + $1.text.count }, readSeconds: 0, ruleSeconds: 0,
                                      totalSeconds: 0, items: EvalItems.from(out, documentId: doc.id)))
            let wanted = !filters.isEmpty && filters.contains { d.file.contains($0) }
            if wanted {
                var m = out
                var status = "ok"
                for (ci, chunk) in Self.chunks(pages, maxChars: 4_500).enumerated() {
                    let inChunk = Set(chunk.map(\.page))
                    let labs = m.labs.filter { inChunk.contains($0.sourcePage ?? 1) && $0.reviewStatus == .pending }
                    let p = ModelFacts.prompt(pages: chunk, labs: labs, maxChars: 4_700)
                    let key = "\(d.file)#\(ci)"
                    prompts.append(PromptOut(key: key, file: d.file, system: p.system, user: p.user, schema: schemaText))
                    guard let answer = responses[key] else { status = "no-response"; continue }
                    let r = ModelFacts.parse(answer, pages: chunk, labs: labs, ruleEvents: m.events, patientId: d.patient,
                                             documentId: doc.id, modelVersion: "medgemma2-e4b-it/litertlm-0.20.1-linux-cpu")
                    ModelFacts.merge(r, into: &m)
                }
                if !responses.isEmpty {
                    modelOuts.append(DocOut(file: d.file, engine: m.engine, pages: pages.map(\.text), labs: m.labs, events: m.events,
                                            observations: m.observations, modelStatus: status))
                    modelRuns.append(ExtractionRun(projectId: "heldout", documentId: doc.id, engine: m.engine, pageCount: pages.count,
                                                   textSource: "pdfText", characterCount: 0, readSeconds: 0, ruleSeconds: 0, totalSeconds: 0,
                                                   modelStatus: status, items: EvalItems.from(m, documentId: doc.id)))
                }
            }
        }
        try enc.encode(outs).write(to: URL(fileURLWithPath: outDir + "/extraction.json"))
        if !prompts.isEmpty { try enc.encode(prompts).write(to: URL(fileURLWithPath: env["HELDOUT_PROMPTS"] ?? outDir + "/prompts.json")) }
        if !modelOuts.isEmpty { try enc.encode(modelOuts).write(to: URL(fileURLWithPath: outDir + "/extraction_model.json")) }
        if let goldDir = env["HELDOUT_APP_GOLD"] {
            let files = try FileManager.default.contentsOfDirectory(atPath: goldDir).filter { $0.hasSuffix(".json") }
            let gold = GoldStandard.merge(try files.map { try GoldStandard.parse(Data(contentsOf: URL(fileURLWithPath: goldDir + "/" + $0))) })
            let names = Dictionary(documents.map { ($0.id, $0.fileName) }, uniquingKeysWith: { a, _ in a })
            for (tag, rs) in [("rules", runs), ("model", modelRuns)] where !rs.isEmpty {
                let r = ExtractionEvaluator.evaluate(runs: rs, documents: documents, labs: [], events: [], observations: [], values: [], reference: .gold(gold))
                try ExtractionEvaluator.accuracyCSV(r.summary).write(toFile: outDir + "/app_eval_field_accuracy_\(tag).csv", atomically: true, encoding: .utf8)
                try ExtractionEvaluator.rowsCSV(r.rows, documentName: { names[$0] ?? $0 }).write(toFile: outDir + "/app_eval_comparisons_\(tag).csv", atomically: true, encoding: .utf8)
                let a = r.summary[0]
                print("HELDOUT[\(tag)] docs=\(r.evaluatedDocuments.count) exact=\(a.exact) corrected=\(a.corrected) missed=\(a.missed) added=\(a.added) P=\(a.precision ?? 0) R=\(a.recall ?? 0)")
            }
        }
        print("HELDOUT documents=\(outs.count) prompts=\(prompts.count) model=\(modelOuts.count)")
    }
}
