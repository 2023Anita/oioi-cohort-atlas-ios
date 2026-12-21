// b26: what a launch with the b26 UI-test fixture asks of the store and the core, timed (printed as "B26LAUNCH …").
// Same writes as the app's installB26Fixture (60 patients, one report each with 50 unrelated accepted lab rows,
// 108 pending values, 171 entered values, 16 duplicate-moment pleural LDH pairs), then one reload's core work
// (snapshot, missing analysis, QC, work queue). Used to tell a slow fixture from a slow app start. Synthetic data only.
import XCTest
@testable import CohortCore
@testable import CohortStore

final class B26LaunchStoreTests: XCTestCase {
    static func ms(_ t0: Date) -> Double { Date().timeIntervalSince(t0) * 1000 }

    func testFixtureInstallAndReloadTimes() throws {
        let items = [900001, 900002, 900042, 900013, 900017, 900044, 900003, 900004, 900005, 900006, 900007, 900008]
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = Project(name: "合成（待处理 565 条）", centerCode: "S", dateShiftPolicy: .alreadyShifted)
        let fields = items.enumerated().map { i, item in
            FieldDefinition(projectId: p.id, key: "b26_\(i)", fieldNumber: 2601 + i, group: "检验", label: "变量\(i)", type: .number,
                            unit: "U/L", requirement: .required, collection: .extracted, labItemId: item)
        }
        var t0 = Date()
        try repo.createProject(p, fields: fields, actor: "t")
        let at = Date(timeIntervalSince1970: 1_796_000_000)
        var tPatient = 0.0, tDoc = 0.0, tSave = 0.0, tMissed = 0.0
        for pi in 0..<60 {
            var t = Date()
            let pt = Patient(projectId: p.id, studyCode: String(format: "S-%03d", pi + 1), sex: pi % 2 == 0 ? .female : .male, dateShiftDays: 0)
            try repo.addPatient(pt, actor: "t")
            tPatient += Self.ms(t); t = Date()
            let doc = Document(projectId: p.id, patientId: pt.id, fileName: String(format: "检验_S-%03d.pdf", pi + 1),
                               storedPath: "Files/\(pi).pdf", kind: .labReport, pageCount: 1, sha256: "b26-\(pi)",
                               ocrText: "合成", textSource: .pdfText)
            try repo.addDocument(doc, actor: "t")
            tDoc += Self.ms(t); t = Date()
            var labs: [LabResult] = (0..<50).map { j in
                LabResult(patientId: pt.id, specimen: .serum, itemId: 901000 + j, rawName: "合成项目\(j + 1)", value: Double(j % 9 + 1),
                          unit: "U/L", sampledAt: at, sourceDocumentId: doc.id, sourcePage: 1, method: .rule, confidence: 0.95,
                          reviewStatus: .accepted, valueRaw: "\(j % 9 + 1)")
            }
            var values: [FieldValue] = []
            for fi in 0..<12 {
                let k = pi * 12 + fi
                let r = (k * 37) % 720
                let v = 10 + Double((k * 7) % 50) / 10
                if r < 108 {
                    let rule = k % 2 == 0
                    let lab = LabResult(patientId: pt.id, specimen: .serum, itemId: items[fi], rawName: "变量\(fi)", value: v, unit: "U/L",
                                        sampledAt: at, sourceDocumentId: doc.id, sourcePage: 1,
                                        sourceBox: SourceBox(x: 0.5, y: 0.1 + Double(fi) * 0.04, width: 0.1, height: 0.03),
                                        method: rule ? .rule : .model, confidence: rule ? 0.95 : 0.72, valueRaw: Num.text(v))
                    labs.append(lab)
                    values.append(FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "b26_\(fi)", value: Num.text(v), origin: .extracted,
                                             sourceFactId: lab.id, sourceDocumentId: doc.id, confidence: rule ? 0.95 : 0.72,
                                             reviewStatus: .pending, updatedBy: rule ? "rule" : "medgemma"))
                } else if r < 279 {
                    values.append(FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "b26_\(fi)", value: Num.text(v), origin: .manual,
                                             reviewStatus: .accepted, updatedBy: "t"))
                }
            }
            _ = try repo.saveExtraction(ExtractionOutput(labs: labs, fieldValues: values, engine: "rule+medgemma"), document: doc, actor: "t")
            tSave += Self.ms(t); t = Date()
            if pi < 16 {
                let pfAt = Date(timeIntervalSince1970: 1_741_053_600 + Double(pi) * 86_400)
                for v in [268.0, 612.0] {
                    try repo.addMissedLab(LabResult(patientId: pt.id, specimen: .pleuralFluid, itemId: 900012, rawName: "胸水乳酸脱氢酶(LDH)",
                                                    value: v, unit: "U/L", refLow: 0, refHigh: 245, refText: "0-245", sampledAt: pfAt,
                                                    confidence: 0.95, valueRaw: Num.text(v)),
                                          projectId: p.id, actor: "t")
                }
            }
            tMissed += Self.ms(t)
        }
        let install = Self.ms(t0)
        print(String(format: "B26LAUNCH install=%.0fms (addPatient %.0f, addDocument %.0f, saveExtraction %.0f, addMissedLab %.0f)",
                     install, tPatient, tDoc, tSave, tMissed))

        // One reload, as AppModel.reloadNow does it.
        t0 = Date()
        let s = try repo.snapshot(projectId: p.id)
        let tSnap = Self.ms(t0); t0 = Date()
        let dict = try repo.labDictionary()
        var factHints: [String: Set<String>] = [:]
        for f in s.fields { if let item = f.labItemId { factHints[f.key] = Set(s.labs.filter { $0.itemId == item }.map(\.patientId)) } }
        let missing = MissingAnalysis.analyze(fields: s.fields.filter { !$0.isDeprecated }, patients: s.patients, values: s.values,
                                              fillableHints: [], factHints: factHints)
        let tMissing = Self.ms(t0); t0 = Date()
        let qc = QCEngine.run(fields: s.fields, values: s.values, labs: s.labs, config: s.settings.qc, dictionary: dict,
                              events: s.events, documents: s.documents, encounters: s.encounters, transfers: s.transfers,
                              observations: s.observations, patients: s.patients)
        let tQC = Self.ms(t0); t0 = Date()
        let conflicts = (try? repo.workConflicts(projectId: p.id)) ?? []
        let q = WorkQueue.build(fields: s.fields, patients: s.patients, values: s.values, labs: s.labs, events: s.events,
                                observations: s.observations, qc: qc, missing: missing, conflicts: conflicts, rules: s.rules)
        let tQueue = Self.ms(t0); t0 = Date()
        _ = try repo.projectActivity(projectId: p.id)
        let tAct = Self.ms(t0); t0 = Date()
        let ctx = ReviewContext(fields: s.fields, values: s.values, labs: s.labs, observations: s.observations, events: s.events, dictionary: dict)
        let tCtx = Self.ms(t0)
        print(String(format: "B26LAUNCH reload snapshot=%.0fms missing=%.0fms qc=%.0fms workQueue=%.0fms activity=%.0fms reviewContext=%.0fms labs=%d review=%d missing=%d conflict=%d",
                     tSnap, tMissing, tQC, tQueue, tAct, tCtx, s.labs.count, q.review.count, q.missing.count, q.conflicts.count))
        _ = ctx
        XCTAssertEqual(s.patients.count, 60)
    }
}
