// b19 acceptance metric (优化建议 v2 #8): 待处理 before / after on the synthetic report set (work/synth-reports, text-layer
// PDFs; never work/synth-heldout). Runs only with SYNTH_FRAGS (eval/synth_frags.json) and SYNTH_PATIENTS
// (gold/patients). Per patient: the rule engine reads every text-layer record, the rule fields are filled, the index
// thoracentesis is marked from the gold standard (as a reviewer would) and the Wang derivations run, as in the app.
// Then the b18 queue (legacy) and the b19 queue are built from the same data, and the b19 batch rule is applied.

import XCTest
@testable import CohortCore

final class B19QueueEvalTests: XCTestCase {
    struct Frag: Decodable { var t: String; var x: Double; var y: Double; var w: Double; var h: Double }
    struct Doc: Decodable { var file: String; var patient: String; var pages: [[Frag]] }

    func testQueueBeforeAndAfterOnSyntheticRecords() throws {
        let env = ProcessInfo.processInfo.environment
        guard let fragsPath = env["SYNTH_FRAGS"], let patientsDir = env["SYNTH_PATIENTS"] else { throw XCTSkip("SYNTH_FRAGS / SYNTH_PATIENTS not set") }
        let docs = try JSONDecoder().decode([Doc].self, from: Data(contentsOf: URL(fileURLWithPath: fragsPath)))
        let pid = "synth"
        let fields = StudyTemplates.pleuralWang(projectId: pid)
        let rules = StudyTemplates.pleuralWangRules(projectId: pid)
        let engine = RuleEngine()
        var patients: [Patient] = []
        var labs: [LabResult] = [], obs: [ClinicalObservation] = [], events: [ClinicalEvent] = [], values: [FieldValue] = []
        var docCount = 0
        let byPatient = Dictionary(grouping: docs, by: \.patient)
        for code in byPatient.keys.sorted() {
            let p = Patient(id: code, projectId: pid, studyCode: code)
            patients.append(p)
            var have = Set<String>()
            for d in byPatient[code] ?? [] {
                docCount += 1
                let docId = d.file
                let pages = d.pages.enumerated().map { i, frs in
                    PageText(page: i + 1, lines: RowAssembler.rows(frs.map { TextFragment(text: $0.t, box: SourceBox(x: $0.x, y: $0.y, width: $0.w, height: $0.h)) },
                                                                  page: i + 1), source: .pdfText)
                }
                let input = ExtractionInput(documentId: docId, patientId: p.id, kind: .other, pages: pages, fields: fields)
                var out = engine.extractSync(input, projectId: pid)
                let rf = RuleFieldFiller.fill(fields: fields.filter { !have.contains($0.key) && $0.collection != .derived }, pages: pages, ruleLabs: out.labs,
                                              derivationTargets: Set(rules.map(\.targetFieldKey)), patientId: p.id, projectId: pid, documentId: docId)
                out.fieldValues += rf.values
                SourceAttach.locate(&out, pages: pages, fields: fields)
                for v in out.fieldValues where !have.contains(v.fieldKey) { values.append(v); have.insert(v.fieldKey) }
                labs += out.labs; obs += out.observations; events += out.events
            }
            // Index thoracentesis from the gold standard (a reviewer marks it in the app).
            let gold = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: patientsDir + "/\(code).json"))) as? [String: Any]
            if let idx = gold?["index_thoracentesis"] as? [String: Any], let at = (idx["at"] as? String).flatMap(DayMath.parse) {
                events.append(ClinicalEvent(patientId: p.id, kind: .procedure, rawText: "诊断性胸腔穿刺", startAt: at, isIndexEvent: true,
                                            method: .manual, reviewStatus: .accepted))
            }
        }
        let ctx = DerivationContext(patients: patients, labs: labs, events: events, encounters: [], values: values, observations: obs)
        for r in rules {
            for d in DerivationEngine.run(r, ctx) {
                values.removeAll { $0.patientId == d.value.patientId && $0.fieldKey == d.value.fieldKey }
                values.append(d.value)
            }
        }
        let missing = MissingAnalysis.analyze(fields: fields, patients: patients, values: values)
        let legacy = WorkQueue.build(fields: fields, patients: patients, values: values, labs: labs, events: events, observations: obs,
                                     qc: [], missing: missing, rules: rules, legacy: true)
        let now = WorkQueue.build(fields: fields, patients: patients, values: values, labs: labs, events: events, observations: obs,
                                  qc: [], missing: missing, rules: rules)
        let rc = ReviewContext(fields: fields, values: values, labs: labs, observations: obs, events: events)
        let batch = ReviewBatch.eligible(now.review, in: rc, threshold: 0.8)
        let folded = now.review.filter { $0.linked != nil }.count
        let summary: [String: Any] = [
            "patients": patients.count, "textLayerRecords": docCount,
            "pendingFacts": ["labs": labs.filter { $0.reviewStatus == .pending }.count, "observations": obs.filter { $0.reviewStatus == .pending }.count,
                             "events": events.filter { $0.reviewStatus == .pending }.count, "values": values.filter { $0.reviewStatus == .pending }.count],
            "before": ["review": legacy.review.count, "missing": legacy.missing.count, "total": legacy.total],
            "after": ["review": now.review.count, "missing": now.missing.count, "total": now.total, "valueCardsWithFoldedFact": folded,
                      "otherLabsFolded": now.otherLabs.count, "unusedObservations": now.unusedObservations.count,
                      "batchConfirmable": batch.count, "oneByOne": now.review.count - batch.count],
        ]
        let data = try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
        if let out = env["SYNTH_QUEUE_OUT"] { try data.write(to: URL(fileURLWithPath: out)) }
        print("B19QUEUE before.review=\(legacy.review.count) after.review=\(now.review.count) batch=\(batch.count) oneByOne=\(now.review.count - batch.count) other=\(now.otherLabs.count) unused=\(now.unusedObservations.count) folded=\(folded)")
        XCTAssertLessThanOrEqual(now.review.count, legacy.review.count)
    }
}
