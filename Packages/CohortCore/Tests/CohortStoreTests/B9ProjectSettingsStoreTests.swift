// b9 project settings in the store: rename, template switch only appends (no deletion / deprecation / redefinition,
// values untouched), date-shift policy locked once patients or documents exist (enforced in the store, every path).
// Synthetic data only.

import XCTest
@testable import CohortCore
@testable import CohortStore

final class B9ProjectSettingsStoreTests: XCTestCase {
    func periopProject(_ repo: CohortRepository, policy: DateShiftPolicy = .applyOnImport) throws -> Project {
        let t = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
        let p = Project(name: "合成围术期", centerCode: "S01", templateKey: t.id, dateShiftPolicy: policy)
        let inst = t.instantiate(projectId: p.id)
        return try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "t")
    }

    func testRenameProject() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try periopProject(repo)
        try repo.renameProject(id: p.id, name: "  合成围术期 · 改名  ", actor: "t")
        XCTAssertEqual(try repo.snapshot(projectId: p.id).project.name, "合成围术期 · 改名")
        XCTAssertTrue(try repo.audit(projectId: p.id).contains { $0.entity == "project" && $0.field == "name" && $0.newValue == "合成围术期 · 改名" })
        XCTAssertThrowsError(try repo.renameProject(id: p.id, name: "   ", actor: "t")) { XCTAssertEqual($0 as? RepositoryError, .emptyProjectName) }
        var q = try repo.snapshot(projectId: p.id).project; q.name = " "
        XCTAssertThrowsError(try repo.updateProject(q, actor: "t")) { XCTAssertEqual($0 as? RepositoryError, .emptyProjectName) }
        XCTAssertThrowsError(try repo.renameProject(id: "nope", name: "x", actor: "t")) { XCTAssertEqual($0 as? RepositoryError, .projectNotFound) }
        XCTAssertEqual(try repo.snapshot(projectId: p.id).project.name, "合成围术期 · 改名")
    }

    func testTemplateSwitchOnlyAppendsAndNeverDeletes() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try periopProject(repo)
        let pt = Patient(projectId: p.id, studyCode: "S01-0001", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "t")
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "age_years", value: "63", missing: nil, actor: "t")
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "asa_class", value: "3", missing: nil, actor: "t")
        // A user edit and a deprecation that the switch must leave alone.
        var age = try repo.field(projectId: p.id, key: "age_years"); age.label = "年龄（本院定义）"
        _ = try repo.saveField(age, actor: "t")
        try repo.deprecateField(projectId: p.id, key: "asa_class", note: "合成：停用", replacedBy: nil, actor: "t")
        let before = try repo.snapshot(projectId: p.id)

        let pleural = TemplateLibrary.pleuralEffusion
        let preview = try repo.templateAppendPreview(pleural, projectId: p.id)
        XCTAssertFalse(preview.isEmpty)
        let sum = try repo.appendTemplate(pleural, projectId: p.id, actor: "t")
        XCTAssertEqual(sum.fieldsAdded, preview.count)
        XCTAssertEqual(sum.fieldsAdded + sum.fieldsAlreadyPresent, pleural.fields.count)

        let after = try repo.snapshot(projectId: p.id)
        XCTAssertEqual(after.fields.count, before.fields.count + sum.fieldsAdded)
        for old in before.fields {
            let now = try XCTUnwrap(after.fields.first { $0.id == old.id }, "existing variable \(old.key) kept")
            XCTAssertEqual(now, old, "existing variable \(old.key) unchanged (definition, Field ID, revision, deprecation)")
        }
        XCTAssertEqual(Set(after.fields.map(\.fieldNumber)).count, after.fields.count, "Field IDs stay unique")
        XCTAssertEqual(Set(after.fields.map(\.key)).count, after.fields.count, "keys stay unique")
        XCTAssertEqual(Set(after.values.map(\.id)), Set(before.values.map(\.id)))
        XCTAssertEqual(after.values.first { $0.fieldKey == "age_years" }?.value, "63")
        XCTAssertEqual(after.values.first { $0.fieldKey == "asa_class" }?.value, "3")
        XCTAssertEqual(try repo.field(projectId: p.id, key: "age_years").label, "年龄（本院定义）")
        XCTAssertNotNil(try repo.field(projectId: p.id, key: "asa_class").deprecatedAt, "deprecated stays deprecated")
        XCTAssertEqual(after.project.templateKey, pleural.id)
        XCTAssertTrue(after.rules.count >= before.rules.count)
        for r in before.rules { XCTAssertTrue(after.rules.contains(r), "existing rule kept") }

        // Again, or back to the first template: nothing left to add, nothing removed.
        XCTAssertEqual(try repo.appendTemplate(pleural, projectId: p.id, actor: "t").fieldsAdded, 0)
        let periop = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
        XCTAssertEqual(try repo.appendTemplate(periop, projectId: p.id, actor: "t").fieldsAdded, 0)
        XCTAssertEqual(try repo.snapshot(projectId: p.id).fields.count, after.fields.count)

        // A template that redefines an existing key: the project's definition wins; only the new key is added.
        let other = ProjectTemplate(name: "合成重叠模板", fields: [
            FieldDefinition(projectId: "", key: "age_years", fieldNumber: 1001, label: "年龄（模板版）", type: .text),
            FieldDefinition(projectId: "", key: "syn_new_score", fieldNumber: 1001, label: "合成新评分", type: .number),
        ])
        let s2 = try repo.appendTemplate(other, projectId: p.id, actor: "t")
        XCTAssertEqual(s2.fieldsAdded, 1); XCTAssertEqual(s2.fieldsAlreadyPresent, 1)
        let last = try repo.snapshot(projectId: p.id)
        XCTAssertEqual(last.fields.first { $0.key == "age_years" }?.label, "年龄（本院定义）")
        XCTAssertEqual(last.fields.first { $0.key == "age_years" }?.type, age.type)
        let added = try XCTUnwrap(last.fields.first { $0.key == "syn_new_score" })
        XCTAssertEqual(last.fields.filter { $0.fieldNumber == added.fieldNumber }.count, 1, "colliding Field ID re-numbered")
    }

    func testDateShiftPolicyLockedAfterImport() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try periopProject(repo)
        // No data yet: free to change, through either path.
        XCTAssertFalse(try repo.isDateShiftLocked(projectId: p.id))
        try repo.setDateShiftPolicy(projectId: p.id, policy: .alreadyShifted, actor: "t")
        XCTAssertEqual(try repo.snapshot(projectId: p.id).project.dateShiftPolicy, .alreadyShifted)
        var q = try repo.snapshot(projectId: p.id).project; q.dateShiftPolicy = .applyOnImport
        try repo.updateProject(q, actor: "t")
        XCTAssertEqual(try repo.snapshot(projectId: p.id).project.dateShiftPolicy, .applyOnImport)

        // Import a synthetic table row (one new patient + a value): locked.
        let pt = Patient(projectId: p.id, studyCode: "S01-0001", dateShiftDays: 42)
        let v = FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "age_years", value: "58")
        try repo.importTable(ImportResult(newPatients: [pt], values: [v], issues: [], rowsRead: 1), projectId: p.id, source: "synthetic.csv", actor: "t")
        XCTAssertTrue(try repo.isDateShiftLocked(projectId: p.id))
        XCTAssertThrowsError(try repo.setDateShiftPolicy(projectId: p.id, policy: .alreadyShifted, actor: "t")) {
            XCTAssertEqual($0 as? RepositoryError, .dateShiftLocked)
        }
        var r = try repo.snapshot(projectId: p.id).project; r.dateShiftPolicy = .alreadyShifted
        XCTAssertThrowsError(try repo.updateProject(r, actor: "t")) { XCTAssertEqual($0 as? RepositoryError, .dateShiftLocked) }
        XCTAssertEqual(try repo.snapshot(projectId: p.id).project.dateShiftPolicy, .applyOnImport)
        // Other settings still save; setting the same policy is not a change.
        var s = try repo.snapshot(projectId: p.id).project; s.name = "合成围术期（已导入）"; s.centerCode = "S02"
        try repo.updateProject(s, actor: "t")
        try repo.setDateShiftPolicy(projectId: p.id, policy: .applyOnImport, actor: "t")
        XCTAssertEqual(try repo.snapshot(projectId: p.id).project.name, "合成围术期（已导入）")

        // A document alone (no patient yet) also locks.
        let p2 = try periopProject(repo)
        try repo.addDocument(Document(projectId: p2.id, fileName: "syn.pdf", storedPath: "Files/syn.pdf", kind: .labReport, pageCount: 1, sha256: "b9syn"), actor: "t")
        XCTAssertThrowsError(try repo.setDateShiftPolicy(projectId: p2.id, policy: .alreadyShifted, actor: "t")) {
            XCTAssertEqual($0 as? RepositoryError, .dateShiftLocked)
        }
    }
}
