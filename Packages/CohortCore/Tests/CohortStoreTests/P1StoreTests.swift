// P1 store (b5): v6 migration from b4 data, field editor rules (Field ID stable, revisions, deprecate not delete),
// templates and the device synonym table.

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

final class P1StoreTests: XCTestCase {
    /// A b4 (schema v5) database with a project, a field holding values, a learned synonym and a frozen release
    /// upgrades without losing anything.
    func testUpgradeFromB4KeepsDataAndMovesLearnedSynonyms() throws {
        let queue = try DatabaseQueue(configuration: AppDatabase.configuration())
        try AppDatabase.migrator.migrate(queue, upTo: "v5_model_metrics")
        let project = Project(name: "b4 project")
        let patient = Patient(projectId: project.id, studyCode: "C01-0001", sex: .female, dateShiftDays: 3)
        try queue.write { db in
            try project.insert(db)
            try patient.insert(db)
            for (i, key) in ["pf_ada", "unused_note"].enumerated() {
                try db.execute(sql: """
                    INSERT INTO fieldDefinition (id, projectId, key, fieldNumber, "group", label, labelEn, type, unit, codingTable,
                      requirement, condition, definition, collection, minValue, maxValue, labItemId, specimen, repeated, sortOrder)
                    VALUES (?, ?, ?, ?, '胸水', ?, '', 'number', 'U/L', NULL, 'required', '', '', 'derived', 0, 500, 900010, 'pleuralFluid', 0, ?)
                    """, arguments: ["f\(i)", project.id, key, 1001 + i, key == "pf_ada" ? "胸水 ADA" : "备注", i])
            }
            // b19: the row as that schema had it (fieldValue gained sourcePage / sourceBox in v12_b19).
            try db.execute(sql: """
                INSERT INTO fieldValue (id, projectId, patientId, fieldKey, instance, arrayIndex, value, origin, confidence, reviewStatus, updatedAt, updatedBy)
                VALUES (?, ?, ?, ?, 0, 0, ?, 'manual', 1, 'accepted', ?, '')
                """, arguments: [NewID.make(), project.id, patient.id, "pf_ada", "45.2", Date()])
            var learned = try XCTUnwrap(LabDictionary.builtInWithoutSynonymTable.item(id: 900001))
            learned.synonyms = ["癌胚抗原(电化学发光法)"]
            try learned.insert(db)
            var user = learned
            user.id = 990001; user.name = "User marker"; user.nameZh = "自定义标志物"; user.abbreviation = "UM"; user.synonyms = ["UM-1"]
            try user.insert(db)
        }
        let repo = CohortRepository(try AppDatabase(queue))
        let s = try repo.snapshot(projectId: project.id)
        XCTAssertEqual(s.fields.map(\.key), ["pf_ada", "unused_note"])
        XCTAssertTrue(s.fields.allSatisfy { $0.revision == 1 && $0.labels.isEmpty && !$0.isDeprecated && $0.extractionHint.isEmpty })
        XCTAssertEqual(s.fields.first?.fieldNumber, 1001)
        XCTAssertEqual(s.values.first?.value, "45.2")
        XCTAssertEqual(try repo.fieldRevisions(projectId: project.id, fieldId: "f0").map(\.note), ["baseline"])
        // Learned synonym moved to the synonym table and still matches; user item kept.
        let dict = try repo.labDictionary()
        XCTAssertEqual(dict.match("癌胚抗原(电化学发光法)")?.item.id, 900001)
        XCTAssertEqual(dict.match("UM-1")?.item.id, 990001)
        XCTAssertTrue(try repo.synonymTable().entries.contains { $0.source == .learned && $0.term == "癌胚抗原(电化学发光法)" })
        XCTAssertNil(try queue.read { try LabItem.fetchOne($0, key: 900001) })
        XCTAssertNotNil(try queue.read { try LabItem.fetchOne($0, key: 990001) })
        // Bundled synonyms are there too.
        XCTAssertEqual(dict.match("谷丙转氨酶")?.item.id, 900060)
    }

    func testFieldEditorKeepsFieldIdRevisesAndDeprecatesInsteadOfDeleting() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try repo.createProject(Project(name: "p"), fields: StudyTemplates.pleuralWang(projectId: ""), actor: "t")
        // New field: next Field ID, revision 1.
        var f = FieldDefinition(projectId: p.id, key: "pleural_ph", fieldNumber: 0, group: "胸水", label: "胸水 pH", labelEn: "Pleural fluid pH",
                                type: .number, minValue: 6, maxValue: 8)
        f.labels = ["ja": "胸水 pH", "de": "Pleura-pH", "zh-Hant": "胸水 pH"]
        f = try repo.saveField(f, actor: "t")
        XCTAssertEqual(f.fieldNumber, 1013)
        XCTAssertEqual(f.revision, 1)
        // Edit: Field ID cannot be changed, revision goes up, history keeps both.
        var e = f
        e.fieldNumber = 5; e.extractionHint = "胸水生化单"; e.unit = ""
        e = try repo.saveField(e, actor: "t")
        XCTAssertEqual(e.fieldNumber, 1013)
        XCTAssertEqual(e.revision, 2)
        let hist = try repo.fieldRevisions(projectId: p.id, fieldId: f.id)
        XCTAssertEqual(hist.map(\.revision), [2, 1])
        XCTAssertEqual(hist.last?.field?.extractionHint, "")
        // Saving the same definition does not add a revision.
        XCTAssertEqual(try repo.saveField(e, actor: "t").revision, 2)
        // Invalid / duplicate keys.
        var bad = FieldDefinition(projectId: p.id, key: "Bad Key", fieldNumber: 0, label: "x")
        XCTAssertThrowsError(try repo.saveField(bad, actor: "t")) { XCTAssertEqual($0 as? RepositoryError, .invalidFieldKey) }
        bad.key = "pf_ada"
        XCTAssertThrowsError(try repo.saveField(bad, actor: "t")) { XCTAssertEqual($0 as? RepositoryError, .duplicateFieldKey) }
        // A field without data can be renamed and deleted.
        var r = e; r.key = "pleural_ph_v2"
        XCTAssertNoThrow(try repo.saveField(r, actor: "t"))
        XCTAssertNoThrow(try repo.deleteField(projectId: p.id, key: "pleural_ph_v2", actor: "t"))
        // A field with data cannot be deleted or renamed: deprecate.
        let pat = Patient(projectId: p.id, studyCode: "C01-1")
        try repo.addPatient(pat, actor: "t")
        try repo.setValue(projectId: p.id, patientId: pat.id, fieldKey: "followup_days", value: "30", missing: nil, actor: "t")
        XCTAssertTrue(try repo.fieldHasData(projectId: p.id, key: "followup_days"))
        XCTAssertThrowsError(try repo.deleteField(projectId: p.id, key: "followup_days", actor: "t")) { XCTAssertEqual($0 as? RepositoryError, .fieldHasData) }
        var ren = try repo.field(projectId: p.id, key: "followup_days"); ren.key = "fu_days"
        XCTAssertThrowsError(try repo.saveField(ren, actor: "t")) { XCTAssertEqual($0 as? RepositoryError, .fieldHasData) }
        try repo.deprecateField(projectId: p.id, key: "followup_days", note: "改用随访表", replacedBy: "fu_days", actor: "t")
        let dep = try repo.field(projectId: p.id, key: "followup_days")
        XCTAssertTrue(dep.isDeprecated)
        XCTAssertEqual(dep.replacedByKey, "fu_days")
        XCTAssertEqual(dep.fieldNumber, 1012)
        XCTAssertEqual(try repo.snapshot(projectId: p.id).values.filter { $0.fieldKey == "followup_days" }.count, 1, "values kept")
        XCTAssertEqual(try repo.fieldRevisions(projectId: p.id, fieldId: dep.id).first?.note, "deprecated")
        try repo.restoreField(projectId: p.id, key: "followup_days", actor: "t")
        XCTAssertFalse(try repo.field(projectId: p.id, key: "followup_days").isDeprecated)
        // A field targeted by a rule counts as in use.
        let rules = StudyTemplates.pleuralWangRules(projectId: p.id)
        _ = try repo.saveRule(rules[1], actor: "t")
        XCTAssertTrue(try repo.fieldHasData(projectId: p.id, key: "esr"))
    }

    func testTemplatesSaveApplyAndRoundTrip() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        // New project from the perioperative template.
        let t = TemplateLibrary.perioperative
        let pid = NewID.make()
        let inst = t.instantiate(projectId: pid)
        let p = try repo.createProject(Project(id: pid, name: "围术期"), fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "t")
        var s = try repo.snapshot(projectId: p.id)
        XCTAssertEqual(s.fields.count, t.fields.count)
        XCTAssertEqual(s.fields.first { $0.key == "asa_class" }?.fieldNumber, 2004)
        XCTAssertEqual(s.rules.count, t.rules.count)
        XCTAssertEqual(s.settings.qc.logic.count, 1)
        // Apply the pleural template on top: new fields added, shared keys (age, sex, ICU, death) kept by Field ID.
        let sum = try repo.applyTemplate(TemplateLibrary.pleuralEffusion, projectId: p.id, actor: "t")
        s = try repo.snapshot(projectId: p.id)
        XCTAssertGreaterThan(sum.fieldsAdded, 10)
        XCTAssertEqual(s.fields.first { $0.key == "age_years" }?.fieldNumber, 2001)
        XCTAssertEqual(Set(s.fields.map(\.fieldNumber)).count, s.fields.count, "Field IDs stay unique")
        XCTAssertEqual(Set(s.fields.map(\.key)).count, s.fields.count)
        XCTAssertEqual(s.rules.filter { $0.targetFieldKey == "icu_admitted" }.count, 1, "no second rule for a field that has one")
        // Applying again changes nothing.
        let again = try repo.applyTemplate(TemplateLibrary.pleuralEffusion, projectId: p.id, actor: "t")
        XCTAssertEqual(again.fieldsAdded, 0)
        XCTAssertEqual(again.fieldsUpdated, 0)
        XCTAssertEqual(again.rulesAdded, 0)
        // Save as template → JSON → import into a new project.
        var mine = try repo.template(fromProject: p.id, name: "我的模板", summary: "合成")
        mine.synonyms = [SynonymEntry(kind: .drug, term: "某商品名", target: "丙泊酚")]
        try repo.saveTemplate(mine)
        XCTAssertEqual(try repo.storedTemplates().map(\.name), ["我的模板"])
        let imported = try ProjectTemplate.decode(mine.json())
        let p2 = try repo.createProject(Project(name: "导入"), actor: "t")
        let sum2 = try repo.applyTemplate(imported, projectId: p2.id, actor: "t")
        let s2 = try repo.snapshot(projectId: p2.id)
        XCTAssertEqual(sum2.fieldsAdded, s.fields.count)
        XCTAssertEqual(s2.fields.map(\.fieldNumber).sorted(), s.fields.map(\.fieldNumber).sorted(), "Field IDs travel with the template")
        XCTAssertEqual(sum2.synonymsAdded, 1)
        XCTAssertEqual(try repo.labDictionary().canonicalDrug("某商品名"), "丙泊酚")
        try repo.deleteTemplate(id: mine.id)
        XCTAssertTrue(try repo.storedTemplates().isEmpty)
    }

    func testSynonymEditingFeedsExtractionAndCanBeUndone() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let line = TextLine(text: "1 胸水腺苷酶 45.2 U/L 0-40", page: 1, box: nil)
        let page = PageText(page: 1, lines: [TextLine(text: "标本类型：胸水", page: 1), line], source: .pdfText)
        XCTAssertNil(LabReportParser(dictionary: try repo.labDictionary()).parse(pages: [page]).rows.first?.item)
        try repo.saveSynonym(SynonymEntry(kind: .labItem, term: "胸水腺苷酶", target: "900010"))
        XCTAssertEqual(LabReportParser(dictionary: try repo.labDictionary()).parse(pages: [page]).rows.first?.item?.id, 900010)
        XCTAssertThrowsError(try repo.saveSynonym(SynonymEntry(kind: .labItem, term: "x", target: "123"))) {
            XCTAssertEqual($0 as? RepositoryError, .invalidSynonym)
        }
        // Switch a built-in off, then delete the override to get it back.
        let builtIn = try XCTUnwrap(try repo.synonymTable().entries.first { $0.term == "罗氏芬" })
        try repo.setSynonymEnabled(builtIn, enabled: false)
        XCTAssertEqual(try repo.labDictionary().canonicalDrug("罗氏芬"), "罗氏芬")
        let override = try XCTUnwrap(try repo.synonymTable().entries.first { $0.term == "罗氏芬" })
        XCTAssertEqual(override.source, .user)
        try repo.deleteSynonym(id: override.id)
        XCTAssertEqual(try repo.labDictionary().canonicalDrug("罗氏芬"), "头孢曲松")
        // Review learning writes a learned row once.
        try repo.learnSynonym("CEA(发光)", itemId: 900001)
        try repo.learnSynonym("CEA(发光)", itemId: 900001)
        XCTAssertEqual(try repo.synonymTable().entries.filter { $0.term == "CEA(发光)" }.map(\.source), [.learned])
    }
}
