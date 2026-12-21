// b27: 全部重新抽取 keeps every value and lab row a person decided; pending values / rows are replaced with the old value
// in the audit trail; a lab row the reviewer changed is not added again. 模板删除: a project made from a template is
// unchanged after the template is deleted; built-ins cannot be deleted. Synthetic data only.
import XCTest
@testable import CohortCore
@testable import CohortStore

final class B27StoreTests: XCTestCase {
    private func setUp(_ repo: CohortRepository) throws -> (Project, Patient, Document) {
        let p = try repo.createProject(Project(name: "合成", centerCode: "S27", dateShiftPolicy: .alreadyShifted), actor: "t")
        for (i, k) in ["asa", "admit", "pdl1", "ecog"].enumerated() {
            _ = try repo.saveField(FieldDefinition(projectId: p.id, key: k, fieldNumber: 2701 + i, group: "合成", label: k, type: .text,
                                               collection: .extracted), actor: "t")
        }
        let pt = Patient(projectId: p.id, studyCode: "S27-0001", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "t")
        let d = Document(projectId: p.id, patientId: pt.id, fileName: "S27-0001_住院.pdf", storedPath: "Files/a.pdf", kind: .inpatientRecord,
                         pageCount: 2, sha256: "b27a")
        try repo.addDocument(d, actor: "t")
        return (p, pt, d)
    }

    private func value(_ p: Project, _ pt: Patient, _ d: Document, _ key: String, _ v: String) -> FieldValue {
        FieldValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: v, origin: .extracted, sourceDocumentId: d.id, confidence: 0.8,
                   reviewStatus: .pending)
    }

    private func lab(_ pt: Patient, _ d: Document, _ name: String, _ v: Double, page: Int) -> LabResult {
        LabResult(patientId: pt.id, specimen: .serum, itemId: nil, rawName: name, value: v, unit: "mg/L",
                  sampledAt: Date(timeIntervalSince1970: 1_790_000_000 + Double(page) * 60), sourceDocumentId: d.id, sourcePage: page,
                  method: .rule, confidence: 0.9, valueRaw: Num.text(v))
    }

    func testReextractionKeepsDecidedValuesAndAuditsReplacedOnes() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let (p, pt, d) = try setUp(repo)
        // First extraction: four values, three lab rows (pending).
        try repo.saveExtraction(ExtractionOutput(labs: [lab(pt, d, "CRP", 8.2, page: 1), lab(pt, d, "PCT", 0.4, page: 1), lab(pt, d, "IL6", 12, page: 2)],
                                                 fieldValues: [value(p, pt, d, "asa", "2"), value(p, pt, d, "admit", "2026-03-01"),
                                                               value(p, pt, d, "pdl1", "30")], engine: "rule"),
                                document: d, actor: "t")
        var s = try repo.snapshot(projectId: p.id)
        let asa = try XCTUnwrap(s.values.first { $0.fieldKey == "asa" })
        let crp = try XCTUnwrap(s.labs.first { $0.rawName == "CRP" })
        let pct = try XCTUnwrap(s.labs.first { $0.rawName == "PCT" })
        // A person confirms ASA and CRP, changes 入院日期 and PCT.
        try repo.confirmReview([.value(asa.id), .lab(crp.id)], projectId: p.id, actor: "王医生", sawOriginal: true, batch: false)
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "admit", value: "2026-03-02", missing: nil, actor: "王医生")
        var editedPct = pct; editedPct.value = 0.5; editedPct.valueRaw = "0.5"
        try repo.review(labId: pct.id, decision: .edit(editedPct), actor: "王医生", projectId: p.id)

        // 全部重新抽取: what the rules / model may touch for this record.
        s = try repo.snapshot(projectId: p.id)
        let settled = ReextractTargets.settled(values: s.values, patientId: pt.id, documentId: d.id, reextract: true)
        XCTAssertEqual(settled, ["asa", "admit"], "confirmed + changed stay out of the run; pdl1 (pending, this record) and ecog (gap) are read")

        // The new run reads different things everywhere (a template change, a better model …). Even if a decided
        // variable came back, the store keeps the decided value.
        let again = ExtractionOutput(labs: [lab(pt, d, "CRP", 8.2, page: 1), lab(pt, d, "PCT", 0.4, page: 1), lab(pt, d, "IL6", 15, page: 2)],
                                     fieldValues: [value(p, pt, d, "asa", "3"), value(p, pt, d, "admit", "2026-03-05"),
                                                   value(p, pt, d, "pdl1", "35"), value(p, pt, d, "ecog", "1")], engine: "rule+model")
        try repo.saveExtraction(again, document: d, actor: "t")
        s = try repo.snapshot(projectId: p.id)
        func v(_ k: String) -> FieldValue? { s.values.first { $0.fieldKey == k } }
        XCTAssertEqual(v("asa")?.value, "2"); XCTAssertEqual(v("asa")?.reviewStatus, .accepted, "confirmed value kept as confirmed")
        XCTAssertEqual(v("admit")?.value, "2026-03-02"); XCTAssertEqual(v("admit")?.reviewStatus, .edited, "changed value kept")
        XCTAssertEqual(v("pdl1")?.value, "35"); XCTAssertEqual(v("pdl1")?.reviewStatus, .pending, "pending value replaced, still pending")
        XCTAssertEqual(v("ecog")?.value, "1"); XCTAssertEqual(v("ecog")?.reviewStatus, .pending, "new variable → 待处理")
        // Labs: the confirmed CRP once (accepted), the changed PCT once (0.5, not 0.4 again), IL6 replaced (15 pending).
        XCTAssertEqual(s.labs.filter { $0.rawName == "CRP" }.map(\.reviewStatus), [.accepted])
        XCTAssertEqual(s.labs.filter { $0.rawName == "PCT" }.count, 1, "the line the reviewer changed is not added again")
        XCTAssertEqual(s.labs.first { $0.rawName == "PCT" }?.value, 0.5)
        XCTAssertEqual(s.labs.filter { $0.rawName == "IL6" }.map(\.value), [15])
        XCTAssertEqual(s.labs.first { $0.rawName == "IL6" }?.reviewStatus, .pending)

        // Audit: pdl1 30 → 35, the replaced IL6 12, and the decided ASA's different reading (kept).
        let audit = try repo.audit(projectId: p.id, limit: 1000)
        XCTAssertTrue(audit.contains { $0.entity == "fieldValue" && $0.field == "pdl1" && $0.oldValue == "30" && $0.newValue == "35" }, "old pending value audited")
        XCTAssertTrue(audit.contains { $0.entity == "labResult" && $0.field == "IL6" && $0.oldValue.hasPrefix("12") && $0.note.contains("replaced") })
        XCTAssertTrue(audit.contains { $0.field == "asa" && $0.oldValue == "2" && $0.newValue == "3" && $0.note.contains("kept") })
        XCTAssertFalse(audit.contains { $0.field == "admit" && $0.newValue == "2026-03-05" && $0.action == .update }, "edited value never updated")
    }

    /// A value taken from a lab row keeps one 待核对 card with its row after re-extraction (the row gets a new id).
    func testReextractionKeepsValueAndItsLabRowOneCard() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let (p, pt, d) = try setUp(repo)
        _ = try repo.saveField(FieldDefinition(projectId: p.id, key: "cea", fieldNumber: 2799, group: "检验", label: "CEA", type: .number,
                                               unit: "ng/mL", collection: .extracted, labItemId: 900001), actor: "t")
        func run() throws {
            var l = lab(pt, d, "癌胚抗原(CEA)", 6.1, page: 1); l.itemId = 900001; l.unit = "ng/mL"
            let v = FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "cea", value: "6.1", origin: .extracted, sourceFactId: l.id,
                               sourceDocumentId: d.id, confidence: 0.9, reviewStatus: .pending)
            try repo.saveExtraction(ExtractionOutput(labs: [l], fieldValues: [v], engine: "rule"), document: d, actor: "t")
        }
        func reviewCount() throws -> Int {
            let s = try repo.snapshot(projectId: p.id)
            return WorkQueue.build(fields: s.fields, patients: s.patients, values: s.values, labs: s.labs, events: s.events,
                                   observations: s.observations, qc: [], missing: []).review.count
        }
        try run()
        let before = try reviewCount()
        try run()                                   // 全部重新抽取: new lab row ids
        let s = try repo.snapshot(projectId: p.id)
        let v = try XCTUnwrap(s.values.first { $0.fieldKey == "cea" })
        XCTAssertEqual(s.labs.filter { $0.rawName.contains("CEA") }.count, 1)
        XCTAssertEqual(v.sourceFactId, s.labs.first { $0.rawName.contains("CEA") }?.id, "the value follows its new row")
        XCTAssertEqual(try reviewCount(), before, "no extra 待核对 card after re-extraction")
        XCTAssertFalse(try repo.audit(projectId: p.id, limit: 500).contains { $0.field == "cea" && $0.action == .update }, "no value change audited")
    }

    func testDeletingTemplateLeavesItsProjectsAlone() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        var mine = TemplateLibrary.builtIn.first!
        mine.id = NewID.make(); mine.source = .user; mine.name = "我的合成模板"
        try repo.saveTemplate(mine)
        let p = Project(name: "来自模板", centerCode: "T27", templateKey: mine.id, dateShiftPolicy: .alreadyShifted)
        let inst = mine.instantiate(projectId: p.id)
        _ = try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "t")
        let pt = Patient(projectId: p.id, studyCode: "T27-0001", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "t")
        let key = try XCTUnwrap(inst.fields.first { $0.type == .number || $0.type == .text }?.key)
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: "12", missing: nil, actor: "t")
        let before = try repo.snapshot(projectId: p.id)

        XCTAssertTrue(try repo.deleteTemplate(id: mine.id))
        XCTAssertTrue(try repo.storedTemplates().isEmpty)
        let after = try repo.snapshot(projectId: p.id)
        XCTAssertEqual(after.fields.map(\.key), before.fields.map(\.key), "fields unchanged")
        XCTAssertEqual(after.fields.map(\.id), before.fields.map(\.id))
        XCTAssertEqual(after.rules.map(\.id), before.rules.map(\.id), "rules unchanged")
        XCTAssertEqual(after.values.map(\.value), before.values.map(\.value), "values unchanged")
        XCTAssertEqual(after.project.templateKey, mine.id, "the project still says which template it came from")
        XCTAssertEqual(after.settings.qc, before.settings.qc)

        // Built-ins cannot be deleted.
        let builtIn = TemplateLibrary.builtIn.first!
        XCTAssertFalse(try repo.deleteTemplate(id: builtIn.id))
        XCTAssertTrue(TemplateLibrary.builtIn.contains { $0.id == builtIn.id })
    }
}
