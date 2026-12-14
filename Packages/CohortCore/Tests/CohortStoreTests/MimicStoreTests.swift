import XCTest
import GRDB
@testable import CohortStore
@testable import CohortCore

/// v3 migration (MIMIC alignment) from a real v2 database, unified provenance, reviewer table, re-import dedupe,
/// rule versioning, release metadata, document date editor, transfer import and outcomes through the repository.
final class MimicStoreTests: XCTestCase {
    let d0 = DayMath.parse("2025-01-10 08:00")!
    func t(_ days: Double, _ hours: Double = 0) -> Date { d0.addingTimeInterval(days * 86_400 + hours * 3600) }

    func testUpgradeFromV2DatabaseMigratesEverything() throws {
        let queue = try DatabaseQueue(configuration: AppDatabase.configuration())
        try AppDatabase.migrator.migrate(queue, upTo: "v2_transfers")
        let midnight = DayMath.parse("2025-01-10")!
        let oldRule = """
        [{"fieldKey":"temp_max","rule":{"id":"rr","projectId":"P","targetFieldKey":"temp_max","labItemIds":[50050],"specimen":"bodyTemperature",
          "anchor":{"indexEvent":{}},"windowBeforeDays":3,"windowAfterDays":3,"selection":"max","preferBeforeAnchor":true,"instance":0,"censored":"keep"}},
         {"fieldKey":"serum_cea"}]
        """
        try queue.write { db in
            try db.execute(sql: "INSERT INTO project (id, name, summary, ethicsApprovalRef, centerCode, createdAt, isDemo) VALUES ('P', 'old', '', '', '', ?, 0)", arguments: [Date()])
            try db.execute(sql: "INSERT INTO patient (id, projectId, studyCode, sex, dateShiftDays, sourceRecordId, createdAt) VALUES ('pt', 'P', 'C01-1', 'male', 0, 'A1', ?)", arguments: [Date()])
            try db.execute(sql: "INSERT INTO encounter (id, patientId, kind, admitAt, dischargeAt, department) VALUES ('e1', 'pt', 'inpatient', ?, ?, '呼吸科')", arguments: [midnight, t(5)])
            try db.execute(sql: "INSERT INTO transfer (id, encounterId, patientId, department, careUnitType, inAt, method, createdAt) VALUES ('t1', 'e1', 'pt', '呼吸科', 'ward', ?, 'manual', ?)", arguments: [midnight, Date()])
            try db.execute(sql: """
                INSERT INTO labResult (id, patientId, specimen, itemId, rawName, comparator, value, valueText, unit, refText, sampledAt, method,
                                       modelVersion, confidence, reviewStatus, verifiedBy)
                VALUES ('l1', 'pt', 'serum', 50001, 'CEA', '<', 0.5, '', 'ng/mL', '', ?, 'rule', 'rule-1.0', 0.9, 'accepted', 'dr.old'),
                       ('l2', 'pt', 'bodyTemperature', 50050, '体温', '=', 38.2, '', '°C', '', ?, 'rule', 'rule-1.0', 0.9, 'accepted', 'dr.old'),
                       ('l3', 'pt', 'serum', 90001, '自定义', '=', NULL, '阳性', '', '', ?, 'manual', '', 1, 'edited', 'dr.two')
                """, arguments: [t(1), t(1, 2), t(2)])
            try db.execute(sql: "INSERT INTO labItem (id, name, nameZh, abbreviation, synonyms, unit, specimen, category) VALUES (50001, 'Carcinoembryonic antigen', '癌胚抗原', 'CEA', '[\"CEA(电化学发光)\"]', 'ng/mL', 'serum', 'tumour_marker')")
            try db.execute(sql: "INSERT INTO labItem (id, name, nameZh, abbreviation, synonyms, unit, specimen, category) VALUES (50050, 'Body temperature', '体温', 'TEMP', '[\"腋下体温\"]', '°C', 'bodyTemperature', 'vital_sign')")
            try db.execute(sql: """
                INSERT INTO fieldDefinition (id, projectId, key, fieldNumber, "group", label, labelEn, type, unit, requirement, condition, definition,
                                             collection, labItemId, specimen, repeated, sortOrder)
                VALUES ('f1', 'P', 'temp_max', 1001, '', '体温', '', 'number', '°C', 'required', '', '', 'derived', 50050, 'bodyTemperature', 0, 1),
                       ('f2', 'P', 'serum_cea', 1002, '', 'CEA', '', 'number', 'ng/mL', 'required', '', '', 'derived', 50001, 'serum', 0, 2)
                """)
            try db.execute(sql: """
                INSERT INTO derivationRule (id, projectId, targetFieldKey, labItemIds, specimen, anchor, windowBeforeDays, windowAfterDays, selection,
                                            preferBeforeAnchor, instance, censored)
                VALUES ('r1', 'P', 'temp_max', '[50050]', 'bodyTemperature', '{"none":{}}', NULL, NULL, 'max', 1, 0, 'keep'),
                       ('r2', 'P', 'serum_cea', '[50001]', 'serum', '{"none":{}}', NULL, NULL, 'first', 1, 0, 'keep')
                """)
            try db.execute(sql: """
                INSERT INTO exportRecipe (id, projectId, name, fields, shape, formats, missingStyle, reviewedOnly, labelRow, createdAt)
                VALUES ('x1', 'P', 'old recipe', ?, 'long', '["csv"]', 'code', 0, 0, ?)
                """, arguments: [oldRule, Date()])
            try db.execute(sql: """
                INSERT INTO datasetVersion (id, projectId, label, frozenAt, frozenBy, contentHash, patientCount, valueCount, fieldCount, changelog, snapshotCSV)
                VALUES ('v1', 'P', 'v1.0', ?, 'dr.old', 'abc', 1, 0, 0, '', '')
                """, arguments: [Date()])
        }
        let repo = CohortRepository(try AppDatabase(queue))      // runs v3_mimic_alignment

        // Unified provenance columns on every fact table; new tables exist.
        try queue.read { db in
            for table in ProvenanceColumns.factTables {
                let cols = Set(try db.columns(in: table).map(\.name))
                for c in ProvenanceColumns.names { XCTAssertTrue(cols.contains(c), "\(table).\(c)") }
            }
            XCTAssertTrue(try db.tableExists("reviewer"))
            XCTAssertTrue(try db.tableExists("observation"))
        }
        let s = try repo.snapshot(projectId: "P")
        // Raw literal + kind backfilled; ids renumbered; temperature moved to observations.
        let cea = try XCTUnwrap(s.labs.first { $0.id == "l1" })
        XCTAssertEqual(cea.itemId, 900001); XCTAssertEqual(cea.valueRaw, "<0.5"); XCTAssertEqual(cea.valueKind, .censored)
        XCTAssertEqual(cea.sampledPrecision, .minute)
        XCTAssertEqual(s.labs.first { $0.id == "l3" }?.itemId, 990002, "user item range moved too")
        XCTAssertEqual(s.labs.first { $0.id == "l3" }?.valueKind, .qualitative)
        XCTAssertNil(s.labs.first { $0.id == "l2" })
        let temp = try XCTUnwrap(s.observations.first { $0.id == "l2" })
        XCTAssertEqual(temp.itemId, ItemIDs.temperature); XCTAssertEqual(temp.value, 38.2); XCTAssertEqual(temp.timePrecision, .minute)
        XCTAssertEqual(temp.transferId, nil, "placement is re-run by the repository, not by the migration")
        XCTAssertEqual(s.encounters[0].admitPrecision, .day, "00:00 legacy admission time read as date-only")
        XCTAssertEqual(s.encounters[0].dischargeDisposition, .unknown)
        XCTAssertNil(s.encounters[0].inHospitalDeath)
        XCTAssertEqual(s.transfers[0].inPrecision, .day)
        // Reviewers: verifiedBy now holds ids.
        XCTAssertEqual(Set(s.reviewers.map(\.displayName)), ["dr.old", "dr.two"])
        XCTAssertEqual(cea.verifiedBy, Reviewer.legacyId("dr.old"))
        XCTAssertEqual(s.reviewerName(temp.verifiedBy), "dr.old")
        // Dictionary overlay, fields, rules and recipes follow the new ids.
        let dict = try repo.labDictionary()
        XCTAssertEqual(dict.match("CEA(电化学发光)")?.item.id, 900001)
        XCTAssertEqual(dict.item(id: ItemIDs.temperature)?.synonyms.contains("腋下体温"), true)
        XCTAssertEqual(dict.item(id: ItemIDs.temperature)?.domain, .vital)
        XCTAssertEqual(s.fields.first { $0.key == "temp_max" }?.labItemId, ItemIDs.temperature)
        XCTAssertNil(s.fields.first { $0.key == "temp_max" }?.specimen)
        XCTAssertEqual(s.fields.first { $0.key == "serum_cea" }?.labItemId, 900001)
        let r1 = try XCTUnwrap(s.rules.first { $0.id == "r1" })
        XCTAssertEqual(r1.labItemIds, [ItemIDs.temperature]); XCTAssertNil(r1.specimen)
        XCTAssertEqual(r1.ruleKey, "temp_max"); XCTAssertEqual(r1.version, 1); XCTAssertEqual(r1.windowUnit, .day)
        let recipe = try XCTUnwrap(try repo.recipes(projectId: "P").first)
        XCTAssertEqual(recipe.fields.first?.rule?.labItemIds, [ItemIDs.temperature])
        XCTAssertNil(recipe.fields.first?.rule?.specimen)
        XCTAssertNil(recipe.predictionCutoff)
        XCTAssertEqual(s.versions.first?.metadataJSON, "{}")
        XCTAssertNil(s.versions.first?.metadata)

        // The migrated data works end to end: placement, derivation from the observation, a new release with metadata.
        XCTAssertEqual(try repo.assignFactsToStays(projectId: "P", actor: "t").inStay, 3)
        XCTAssertEqual(try repo.snapshot(projectId: "P").observations.first?.transferId, "t1")
        _ = try repo.runDerivations(projectId: "P", actor: "rule")
        let s2 = try repo.snapshot(projectId: "P")
        let v = try XCTUnwrap(s2.values.first { $0.fieldKey == "temp_max" })
        XCTAssertEqual(v.value, "38.2"); XCTAssertEqual(v.timeBasis, .observation); XCTAssertEqual(v.derivedByRuleKey, "temp_max")
        XCTAssertEqual(s2.values.first { $0.fieldKey == "serum_cea" }?.value, "<0.5")
        let rel = try repo.freeze(projectId: "P", major: false, note: "", actor: "t", appVersion: "1.0 (7)")
        XCTAssertEqual(rel.metadata?.schemaVersion, AppDatabase.schemaVersion)
        XCTAssertEqual(rel.metadata?.factCounts["observation"], 1)
    }

    func testReimportOfTheSameReportIsNotDuplicated() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = try repo.createProject(Project(name: "x"), actor: "t")
        let p = Patient(projectId: project.id, studyCode: "P1")
        try repo.addPatient(p, actor: "t")
        let report = DemoData.reports()[0]
        let pages = [PageText.plain(report.lines.joined(separator: "\n"))]
        let pdf = Document(projectId: project.id, patientId: p.id, fileName: "a.pdf", storedPath: "a.pdf", kind: .labReport, sha256: "aaa")
        let scan = Document(projectId: project.id, patientId: p.id, fileName: "scan.pdf", storedPath: "b.pdf", kind: .labReport, sha256: "bbb")
        try repo.addDocument(pdf, actor: "t"); try repo.addDocument(scan, actor: "t")
        let engine = RuleEngine()
        let first = try repo.saveExtraction(engine.extractSync(ExtractionInput(documentId: pdf.id, patientId: p.id, kind: .labReport, pages: pages, fields: []),
                                                               projectId: project.id), document: pdf, actor: "t")
        XCTAssertEqual(first.labsInserted, 4)
        let second = try repo.saveExtraction(engine.extractSync(ExtractionInput(documentId: scan.id, patientId: p.id, kind: .labReport, pages: pages, fields: []),
                                                                projectId: project.id), document: scan, actor: "t")
        XCTAssertEqual(second.labsInserted, 0)
        XCTAssertEqual(second.duplicatesSkipped, 4)
        let s = try repo.snapshot(projectId: project.id)
        XCTAssertEqual(s.labs.count, 4)
        XCTAssertEqual(s.specimens.count, 1)
        XCTAssertEqual(second.mergedIntoSpecimenId, s.specimens[0].id)
        XCTAssertTrue(s.labs.allSatisfy { $0.specimenId == s.specimens[0].id })
        XCTAssertEqual(s.documents.first { $0.id == pdf.id }?.documentDatePrecision, .minute)
        XCTAssertNotNil(s.documents.first { $0.id == pdf.id }?.signedAt)
        // Re-running extraction on the same document keeps one specimen and the same rows.
        _ = try repo.saveExtraction(engine.extractSync(ExtractionInput(documentId: pdf.id, patientId: p.id, kind: .labReport, pages: pages, fields: []),
                                                       projectId: project.id), document: pdf, actor: "t")
        let s2 = try repo.snapshot(projectId: project.id)
        XCTAssertEqual(s2.labs.count, 4); XCTAssertEqual(s2.specimens.count, 1)
        XCTAssertTrue(try repo.audit(projectId: project.id).contains { $0.note.contains("4 duplicates skipped") })
    }

    func testRuleVersionsStampValuesAndReleases() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try repo.installDemo(actor: "t")
        var s = try repo.snapshot(projectId: p.id)
        XCTAssertFalse(s.observations.isEmpty); XCTAssertFalse(s.specimens.isEmpty)
        var rule = try XCTUnwrap(s.rules.first { $0.targetFieldKey == "serum_cea" })
        XCTAssertEqual(rule.ruleKey, "wang.serum_cea"); XCTAssertEqual(rule.version, 1)
        XCTAssertTrue(rule.reference.contains("EBioMedicine"))
        rule.definitionText = "edited methods text"
        XCTAssertEqual(try repo.saveRule(rule, actor: "t").version, 1, "text only: same version")
        rule.windowAfterDays = 1
        XCTAssertEqual(try repo.saveRule(rule, actor: "t").version, 2, "definition changed: version + 1")
        s = try repo.snapshot(projectId: p.id)
        XCTAssertEqual(s.rules.first { $0.id == rule.id }?.version, 2)
        let stale = repo.metadata(s, appVersion: "")
        XCTAssertGreaterThan(stale.staleDerivedValues, 0, "values still carry version 1")
        _ = try repo.runDerivations(projectId: p.id, actor: "rule")
        s = try repo.snapshot(projectId: p.id)
        XCTAssertTrue(s.values.filter { $0.fieldKey == "serum_cea" && $0.origin == .derived }.allSatisfy { $0.derivedByRuleVersion == 2 })
        let v = try repo.freeze(projectId: p.id, major: false, note: "", actor: "t", appVersion: "1.0 (7)")
        let m = try XCTUnwrap(v.metadata)
        XCTAssertEqual(m.appVersion, "1.0 (7)")
        XCTAssertEqual(m.dictionaryVersion, LabDictionary.version)
        XCTAssertEqual(m.schemaVersion, AppDatabase.schemaVersion)
        XCTAssertEqual(m.staleDerivedValues, 0)
        XCTAssertTrue(m.rules.contains { $0.ruleKey == "wang.serum_cea" && $0.version == 2 })
        XCTAssertTrue(m.modelVersions.contains("demo"))
        XCTAssertEqual(m.factCounts["observation"], s.observations.count)
        XCTAssertTrue(v.changelog.contains("wang.serum_cea v2"))
        XCTAssertTrue(try repo.audit(projectId: p.id).contains { $0.entity == "derivationRule" && $0.newValue.hasPrefix("wang.serum_cea v2") })
    }

    func testDocumentDateEditorOutcomesObservationsAndTransferImport() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = try repo.createProject(Project(name: "x"), actor: "t")
        let p = Patient(projectId: project.id, studyCode: "P1", sourceRecordId: "A1")
        try repo.addPatient(p, actor: "t")
        // Stays from a spreadsheet.
        let table = Table(name: "s", header: ["研究编号", "入院时间", "出院时间", "科室", "转入时间", "转出时间"], rows: [
            ["A1", "2025-01-10 08:00", "2025-01-20 08:00", "呼吸科", "2025-01-10 08:00", "2025-01-12 08:00"],
            ["A1", "2025-01-10 08:00", "2025-01-20 08:00", "重症医学科", "2025-01-12 08:00", "2025-01-15 08:00"],
            ["B2", "2025-02-01", "", "呼吸科", "2025-02-01", ""],
        ])
        let plan = try XCTUnwrap(TransferImporter.plan(table))
        let s0 = try repo.snapshot(projectId: project.id)
        let r = TransferImporter.run(plan, projectId: project.id, patients: s0.patients, encounters: s0.encounters, transfers: s0.transfers,
                                     studyCodePrefix: "C01", actor: "t", shiftSeed: { 1 })
        try repo.importTransfers(r, projectId: project.id, source: "stays.xlsx", actor: "t")
        var s = try repo.snapshot(projectId: project.id)
        XCTAssertEqual(s.transfers.count, 3); XCTAssertEqual(s.encounters.count, 2); XCTAssertEqual(s.patients.count, 2)
        XCTAssertTrue(try repo.audit(projectId: project.id).contains { $0.entity == "transfers" && $0.entityId == "stays.xlsx" })

        // Document date set by hand places the document in the ICU stay.
        let doc = Document(projectId: project.id, patientId: p.id, fileName: "note.pdf", storedPath: "n.pdf", kind: .progressNote, sha256: "n")
        try repo.addDocument(doc, actor: "t")
        try repo.setDocumentDate(documentId: doc.id, date: t(3), precision: .day, actor: "dr.y")
        s = try repo.snapshot(projectId: project.id)
        let placed = try XCTUnwrap(s.documents.first { $0.id == doc.id })
        XCTAssertEqual(placed.documentDatePrecision, .day)
        XCTAssertEqual(placed.transferId, s.transfers.first { $0.department == "重症医学科" }?.id)
        XCTAssertTrue(try repo.audit(projectId: project.id).contains { $0.field == "documentDate" && $0.newValue == "2025-01-13" })
        try repo.setDocumentDate(documentId: doc.id, date: nil, precision: nil, actor: "dr.y")
        XCTAssertNil(try repo.snapshot(projectId: project.id).documents.first { $0.id == doc.id }?.documentDatePrecision)

        // Observations: manual entry stamped with the reviewer, placed in its stay, reviewable.
        let drain = ClinicalObservation(patientId: p.id, itemId: 940001, observedAt: DayMath.utc.startOfDay(for: t(3)), timePrecision: .day,
                                value: 450, unit: "mL/d", method: .manual, reviewStatus: .accepted)
        try repo.saveObservation(drain, actor: "dr.y")
        s = try repo.snapshot(projectId: project.id)
        let o = try XCTUnwrap(s.observations.first)
        XCTAssertEqual(s.reviewerName(o.verifiedBy), "dr.y")
        XCTAssertNotNil(o.transferId)
        try repo.reviewObservation(id: o.id, accept: false, actor: "dr.z")
        XCTAssertEqual(try repo.snapshot(projectId: project.id).observations.first?.reviewStatus, .rejected)
        try repo.deleteObservation(id: o.id, actor: "dr.z")
        XCTAssertTrue(try repo.snapshot(projectId: project.id).observations.isEmpty)

        // Outcomes: an admission saved with a death time becomes "died"; the patient death date is set separately.
        var e = try XCTUnwrap(s.encounters.first { $0.patientId == p.id })
        e.deathAt = t(10)
        try repo.saveEncounter(e, actor: "t")
        s = try repo.snapshot(projectId: project.id)
        XCTAssertEqual(s.encounters.first { $0.id == e.id }?.dischargeDisposition, .died)
        XCTAssertEqual(s.encounters.first { $0.id == e.id }?.inHospitalDeath, true)
        var issues = QCEngine.outcomeIssues(patients: s.patients, encounters: s.encounters)
        XCTAssertTrue(issues.contains { $0.detail == "patient_death_missing" })
        try repo.savePatientOutcome(patientId: p.id, deathDate: DayMath.utc.startOfDay(for: t(10)), deathSource: .hospitalRecord,
                                    lastKnownAliveDate: nil, actor: "t")
        s = try repo.snapshot(projectId: project.id)
        XCTAssertEqual(s.patients.first { $0.id == p.id }?.deathSource, .hospitalRecord)
        issues = QCEngine.outcomeIssues(patients: s.patients, encounters: s.encounters)
        XCTAssertFalse(issues.contains { $0.patientId == p.id })
        XCTAssertThrowsError(try repo.savePatientOutcome(patientId: "nope", deathDate: nil, deathSource: nil, lastKnownAliveDate: nil, actor: "t"))
    }
}
