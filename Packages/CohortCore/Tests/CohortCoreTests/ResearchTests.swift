import XCTest
@testable import CohortCore

final class ResearchTests: XCTestCase {
    // MARK: field dictionary

    func testLoadsTemplateFieldDictionary() throws {
        let d = try FieldDictionaryLoader.load(json: fixture("pleural_field_dictionary.json"), projectId: "p")
        XCTAssertEqual(d.fields.count, 55)
        XCTAssertEqual(d.groups.map(\.label), ["病例索引", "评分检验", "诊断与随访"])
        XCTAssertEqual(Set(d.fields.map(\.key)).count, 55, "keys unique after qualifying repeated columns")
        XCTAssertNotNil(d.fields.first { $0.key == "score_tests_center_code" })
        let item = try XCTUnwrap(d.fields.first { $0.key == "test_item" })
        XCTAssertEqual(item.type, .categorical)
        XCTAssertEqual(item.codingTable?.codes.map(\.code), ["体温", "血沉", "胸水 ADA", "胸水 CEA", "血清 CEA"])
        XCTAssertEqual(d.fields.first { $0.key == "reported_value" }?.type, .number)
        XCTAssertEqual(d.fields.first { $0.key == "center_code" }?.requirement, .required)
        XCTAssertEqual(d.fields.map(\.fieldNumber), Array(1001...1055))
        XCTAssertFalse(d.conventions.isEmpty)
    }

    func testReimportKeepsFieldNumbers() throws {
        let data = try fixture("pleural_field_dictionary.json")
        let first = try FieldDictionaryLoader.load(json: data, projectId: "p")
        var existing = first.fields
        existing[3].fieldNumber = 4242
        let again = try FieldDictionaryLoader.load(json: data, projectId: "p", existing: existing)
        XCTAssertEqual(again.fields[3].fieldNumber, 4242)
    }

    func testGenericAndREDCapDictionaries() throws {
        let generic = """
        [{"name":"Serum CEA","label":"血清CEA","type":"float","unit":"ng/mL"},
         {"name":"sex","label":"性别","choices":"1, 男 | 2, 女","required":"required"}]
        """
        let g = try FieldDictionaryLoader.load(json: Data(generic.utf8), projectId: "p")
        XCTAssertEqual(g.fields.map(\.key), ["serum_cea", "sex"])
        XCTAssertEqual(g.fields[0].type, .number)
        XCTAssertEqual(g.fields[1].codingTable?.codes.map(\.label), ["男", "女"])

        let fields = StudyTemplates.pleuralWang(projectId: "p")
        let rc = REDCap.export(fields: fields, patients: [], values: [])
        let back = try FieldDictionaryLoader.load(redcapCSV: rc.dictionaryCSV, projectId: "p")
        XCTAssertEqual(back.fields.dropFirst().map(\.key), fields.map(\.key))
        XCTAssertEqual(back.fields.first { $0.key == "sex" }?.codingTable?.codes.map(\.label), ["男", "女"])
        XCTAssertEqual(back.fields.first { $0.key == "esr" }?.type, .number)
        XCTAssertEqual(FieldDictionaryLoader.sanitizeKey("1st 胸水"), "v_1st_u80f8u6c34")
    }

    // MARK: import

    func testImportDropsIdentifiersAndNormalises() throws {
        let t = try XLSX.table(fixture("synthetic_master_table.xlsx"))
        let fields = [
            FieldDefinition(projectId: "p", key: "sex", fieldNumber: 1001, label: "性别", type: .categorical,
                            codingTable: CodingTable(name: "sex", codes: [Code(code: "male", label: "男"), Code(code: "female", label: "女")])),
            FieldDefinition(projectId: "p", key: "age_years", fieldNumber: 1002, label: "年龄（岁）", type: .integer),
            FieldDefinition(projectId: "p", key: "pf_ada", fieldNumber: 1003, label: "胸水ADA", type: .number),
            FieldDefinition(projectId: "p", key: "serum_cea", fieldNumber: 1004, label: "血清CEA", type: .number),
            FieldDefinition(projectId: "p", key: "tap_date", fieldNumber: 1005, label: "胸穿日期", type: .date),
        ]
        let plan = TableImporter.plan(t, fields: fields)
        XCTAssertEqual(Set(plan.droppedIdentifierColumns.map(\.header)), ["姓名", "身份证号", "联系电话"])
        XCTAssertFalse(plan.mappings.contains { ["姓名", "身份证号", "联系电话"].contains($0.header) })
        XCTAssertEqual(plan.recordIdColumn, 0)
        var seeds: UInt64 = 0
        let r = TableImporter.run(plan, fields: fields, projectId: "p", existing: [], studyCodePrefix: "C01", actor: "t",
                                  shiftSeed: { seeds += 1; return seeds })
        XCTAssertEqual(r.newPatients.map(\.studyCode), ["C01-0001", "C01-0002", "C01-0003"])
        XCTAssertTrue(r.newPatients.allSatisfy { $0.dateShiftDays != 0 })
        XCTAssertEqual(r.newPatients[1].sex, .female)
        func v(_ p: Int, _ k: String) -> FieldValue? { r.values.first { $0.patientId == r.newPatients[p].id && $0.fieldKey == k } }
        XCTAssertEqual(v(0, "sex")?.value, "male")
        XCTAssertEqual(v(0, "serum_cea")?.value, "<0.5")
        XCTAssertEqual(v(1, "tap_date")?.value, "2024-05-10")
        XCTAssertEqual(v(2, "tap_date")?.value, "2023-03-15", "Excel serial date")
        XCTAssertEqual(v(2, "pf_ada")?.missing, .notDone)
        XCTAssertEqual(v(0, "age_years")?.value, "56")
        // No identifier text anywhere in the result.
        let all = r.values.compactMap(\.value).joined()
        XCTAssertFalse(all.contains("测试") || all.contains("1380000"))
    }

    func testLongTemplateTableUsesItemSlots() throws {
        let d = try FieldDictionaryLoader.load(json: fixture("pleural_field_dictionary.json"), projectId: "p")
        let t = Table(name: "评分检验", header: ["中心编码", "原表或筛查记录编号", "指标", "结果状态", "原报告比较符", "原报告数值", "原报告单位"],
                      rows: [["C01", "12", "胸水 ADA", "有报告", "=", "9.6", "U/L"],
                             ["C01", "12", "血清 CEA", "有报告", "<", "0.5", "ng/mL"],
                             ["C01", "12", "血沉", "未开检或未测", "", "", ""]])
        let plan = TableImporter.plan(t, fields: d.fields)
        XCTAssertEqual(plan.mappings.first { $0.header == "中心编码" }?.fieldKey, "score_tests_center_code", "sheet-specific field preferred")
        XCTAssertEqual(plan.itemColumn, 2)
        let r = TableImporter.run(plan, fields: d.fields, projectId: "p", existing: [], studyCodePrefix: "C01", actor: "t")
        XCTAssertEqual(r.newPatients.count, 1)
        let values = r.values.filter { $0.fieldKey == "reported_value" }
        XCTAssertEqual(Set(values.map(\.arrayIndex)), [2, 4], "胸水 ADA = slot 2, 血清 CEA = slot 4")
        XCTAssertEqual(r.values.first { $0.fieldKey == "result_status" && $0.arrayIndex == 1 }?.value, "未开检或未测",
                       "a code of the field's own table wins over the generic missing marker")

        let rows = TemplateRefill.rows(sheet: "评分检验", fields: d.fields, patients: r.newPatients, values: r.values, itemFieldKey: "test_item")
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first { $0["指标"] == "胸水 ADA" }?["原报告数值"], "9.6")
        XCTAssertEqual(rows.first { $0["指标"] == "胸水 ADA" }?["原表或筛查记录编号"], "12")
    }

    // MARK: de-identification

    func testNationalIdPhoneAndScrub() {
        XCTAssertTrue(Deidentifier.isChineseNationalId("999999194912310025"))
        XCTAssertFalse(Deidentifier.isChineseNationalId("999999194912310021"))
        XCTAssertTrue(Deidentifier.isMobilePhone("+86 138-0000-0001"))
        XCTAssertFalse(Deidentifier.isMobilePhone("12345678901"))
        let (s, n) = Deidentifier.scrub("姓名：张三  住院号: 123456 身份证 999999194912310025 电话13800000001 CEA 3.2")
        XCTAssertFalse(s.contains("张三")); XCTAssertFalse(s.contains("123456")); XCTAssertFalse(s.contains("1949"))
        XCTAssertFalse(s.contains("13800000001"))
        XCTAssertTrue(s.contains("CEA 3.2"))
        XCTAssertGreaterThanOrEqual(n, 4)
        XCTAssertEqual(Deidentifier.dateShift(seed: 7), Deidentifier.dateShift(seed: 7))
        XCTAssertNotEqual(Deidentifier.dateShift(seed: 7), 0)
        XCTAssertEqual(Deidentifier.ageText(93), "≥90")
    }

    // MARK: derivation

    func makeCtx() -> (DerivationContext, Patient) {
        let p = Patient(projectId: "p", studyCode: "T-1")
        let tap = DayMath.parse("2024-03-10 10:00")!
        let ev = ClinicalEvent(patientId: p.id, kind: .procedure, rawText: "胸穿", startAt: tap, isIndexEvent: true, reviewStatus: .accepted)
        func lab(_ item: Int, _ v: Double, _ when: String, unit: String = "ng/mL", cmp: ValueComparator = .eq, status: ReviewStatus = .accepted, sp: SpecimenType = .serum) -> LabResult {
            LabResult(patientId: p.id, specimen: sp, itemId: item, rawName: "x", comparator: cmp, value: v, unit: unit,
                      sampledAt: DayMath.parse(when), reviewStatus: status)
        }
        let labs = [
            lab(900001, 8.0, "2024-03-08 08:00"),                    // −2 d
            lab(900001, 9.0, "2024-03-12 08:00"),                    // +2 d (same distance, after)
            lab(900001, 30.0, "2024-03-20 08:00"),                   // outside window
            lab(900001, 0.5, "2024-03-10 06:00", cmp: .lt, status: .rejected),  // rejected
            lab(900002, 0.5, "2024-03-10 10:05", cmp: .lt, sp: .pleuralFluid),
        ]
        // Temperature is an observation (vital sign), read by the same rules.
        let obs = [
            ClinicalObservation(patientId: p.id, itemId: ItemIDs.temperature, observedAt: DayMath.parse("2024-03-09 08:00"), value: 37.2, unit: "°C", reviewStatus: .accepted),
            ClinicalObservation(patientId: p.id, itemId: ItemIDs.temperature, observedAt: DayMath.parse("2024-03-10 20:00"), value: 100.4, unit: "°F", reviewStatus: .accepted),
        ]
        return (DerivationContext(patients: [p], labs: labs, events: [ev], encounters: [], values: [], observations: obs), p)
    }

    func testNearestPrefersBeforeAnchorAndRespectsWindow() {
        let (ctx, _) = makeCtx()
        let r = DerivationRule(projectId: "p", targetFieldKey: "serum_cea", labItemIds: [900001], specimen: .serum)
        let out = DerivationEngine.run(r, ctx)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].value.value, "8")
        XCTAssertEqual(out[0].candidateIds.count, 2, "rejected and out-of-window results are not candidates")
        XCTAssertEqual(out[0].offsetDays ?? 0, -2.083, accuracy: 0.01)
        var after = r; after.preferBeforeAnchor = false; after.windowBeforeDays = 0
        XCTAssertEqual(DerivationEngine.run(after, ctx).first?.value.value, "9")
        var none = r; none.windowBeforeDays = 0; none.windowAfterDays = 0
        XCTAssertTrue(DerivationEngine.run(none, ctx).isEmpty)
    }

    func testMaxConvertsUnitsAndCensoredHandling() {
        let (ctx, _) = makeCtx()
        let t = DerivationRule(projectId: "p", targetFieldKey: "temp_max", labItemIds: [ItemIDs.temperature], selection: .max, decimals: 1)
        XCTAssertEqual(DerivationEngine.run(t, ctx).first?.value.value, "38", "100.4 °F = 38.0 °C beats 37.2")
        var c = DerivationRule(projectId: "p", targetFieldKey: "pf_cea", labItemIds: [900002], specimen: .pleuralFluid, windowBeforeDays: 0, windowAfterDays: 0)
        XCTAssertEqual(DerivationEngine.run(c, ctx).first?.value.value, "<0.5")
        c.censored = .halfLimit
        XCTAssertEqual(DerivationEngine.run(c, ctx).first?.value.value, "0.25")
        let all = DerivationRule(projectId: "p", targetFieldKey: "cea_all", labItemIds: [900001], anchor: .none, windowBeforeDays: nil, windowAfterDays: nil, selection: .all)
        XCTAssertEqual(DerivationEngine.run(all, ctx).map(\.value.arrayIndex), [0, 1, 2])
        XCTAssertTrue(DerivationRule(projectId: "p", targetFieldKey: "x", labItemIds: []).summaryZh.contains("最近一次"))
    }

    // MARK: missing & QC

    func testMissingRankingAndPatientsLacking() {
        let ps = (1...4).map { Patient(projectId: "p", studyCode: "P-\($0)") }
        let f = [FieldDefinition(projectId: "p", key: "a", fieldNumber: 1, label: "A", requirement: .required),
                 FieldDefinition(projectId: "p", key: "b", fieldNumber: 2, label: "B", requirement: .optional),
                 FieldDefinition(projectId: "p", key: "c", fieldNumber: 3, label: "C", requirement: .required)]
        let v = [FieldValue(projectId: "p", patientId: ps[0].id, fieldKey: "a", value: "1"),
                 FieldValue(projectId: "p", patientId: ps[1].id, fieldKey: "a", missing: .notDone),
                 FieldValue(projectId: "p", patientId: ps[0].id, fieldKey: "c", value: "1"),
                 FieldValue(projectId: "p", patientId: ps[1].id, fieldKey: "c", value: "1"),
                 FieldValue(projectId: "p", patientId: ps[2].id, fieldKey: "c", value: "1")]
        let s = MissingAnalysis.analyze(fields: f, patients: ps, values: v, fillableHints: [ps[2].id])
        XCTAssertEqual(s.first?.fieldKey, "a")
        let a = s.first { $0.fieldKey == "a" }!
        XCTAssertEqual(a.unexplained, 2); XCTAssertEqual(a.coded[.notDone], 1); XCTAssertEqual(a.fillable, 1)
        XCTAssertEqual(a.patientsLacking, [ps[2].id, ps[3].id])
        XCTAssertEqual(a.missingRate, 0.75)
        XCTAssertEqual(s.last?.fieldKey, "c", "required but 75 % complete and nothing to extract from ranks last")
        let comp = MissingAnalysis.patientCompleteness(fields: f, patients: ps, values: v)
        XCTAssertEqual(comp.first?.patientId, ps[3].id)
        XCTAssertEqual(MissingAnalysis.reportRows(s).count, 4)
    }

    func testQCFindsRangeCodingLogicTemporalAndConflicts() {
        let fields = StudyTemplates.pleuralWang(projectId: "p") + [
            FieldDefinition(projectId: "p", key: "sample_day", fieldNumber: 2001, label: "s", type: .integer),
            FieldDefinition(projectId: "p", key: "result_day", fieldNumber: 2002, label: "r", type: .integer)]
        let pid = "pt"
        let values = [
            FieldValue(projectId: "p", patientId: pid, fieldKey: "esr", value: "812"),
            FieldValue(projectId: "p", patientId: pid, fieldKey: "sex", value: "maybe"),
            FieldValue(projectId: "p", patientId: pid, fieldKey: "final_label", value: "malignant"),
            FieldValue(projectId: "p", patientId: pid, fieldKey: "sample_day", value: "3"),
            FieldValue(projectId: "p", patientId: pid, fieldKey: "result_day", value: "1"),
            FieldValue(projectId: "p", patientId: pid, fieldKey: "serum_cea", value: "<0.5", confidence: 0.4, reviewStatus: .pending),
        ]
        let t = DayMath.parse("2024-01-01 08:00")!
        let labs = [LabResult(patientId: pid, itemId: 900001, rawName: "CEA", value: 3, unit: "ng/mL", sampledAt: t, reviewStatus: .accepted),
                    LabResult(patientId: pid, itemId: 900001, rawName: "CEA", value: 4, unit: "ng/mL", sampledAt: t, reviewStatus: .accepted),
                    LabResult(patientId: pid, itemId: 900040, rawName: "ESR", value: 9, unit: "ng/mL", reviewStatus: .accepted)]
        var cfg = StudyTemplates.pleuralWangQC
        cfg.temporal = [TemporalRule(earlierField: "sample_day", laterField: "result_day")]
        let issues = QCEngine.run(fields: fields, values: values, labs: labs, config: cfg)
        let kinds = Set(issues.map(\.kind))
        XCTAssertTrue(kinds.isSuperset(of: [.outOfRange, .notInCodingTable, .logic, .temporal, .duplicateConflict, .unreviewedLowConfidence, .unitNotConvertible]))
        XCTAssertEqual(issues.first?.severity, .error)
        XCTAssertFalse(issues.contains { $0.kind == .wrongType && $0.fieldKey == "serum_cea" }, "censored text is numeric")
    }

    // MARK: export & versions

    func testExportShapesCodebookScriptsAndREDCap() throws {
        let demo = DemoData.make(patientCount: 6)
        let recipe = ExportRecipe(projectId: demo.project.id, name: "Wang",
                                  fields: ["age_years", "sex", "pf_ada", "serum_cea", "final_label"].map { RecipeField(fieldKey: $0) },
                                  formats: [.csv, .xlsx, .redcap], labelRow: true)
        let input = ExportInput(project: demo.project, fields: demo.fields, patients: demo.patients, values: demo.values, version: nil,
                                generatedAt: Date(timeIntervalSince1970: 0), appVersion: "1.0")
        let files = Exporter.bundle(recipe, input)
        let names = files.map(\.name)
        XCTAssertTrue(names.contains { $0.hasSuffix(".csv") && $0.contains("draft-") })
        for n in ["codebook.csv", "codebook.md", "missing_report.csv", "read_data.R", "read_data.py", "README.md", "recipe.json"] {
            XCTAssertTrue(names.contains(n), n)
        }
        let csv = String(decoding: files.first { $0.name.hasSuffix(".csv") && $0.name.contains("draft") && !$0.name.contains("redcap") }!.data, as: UTF8.self)
        let rows = CSV.parse(csv)
        XCTAssertEqual(rows[0], ["study_code", "age_years", "sex", "pf_ada", "serum_cea", "final_label"])
        XCTAssertEqual(rows[1][0], "研究编号 / Study code")
        XCTAssertEqual(rows.count, 2 + 6)
        let r = String(decoding: files.first { $0.name == "read_data.R" }!.data, as: UTF8.self)
        XCTAssertTrue(r.contains("factor(") && r.contains("^final_label") && r.contains("UTF-8-BOM"))
        let py = String(decoding: files.first { $0.name == "read_data.py" }!.data, as: UTF8.self)
        XCTAssertTrue(py.contains("\"sex\": {\"male\": \"男\""))
        let rc = String(decoding: files.first { $0.name.hasSuffix("_redcap_import.csv") }!.data, as: UTF8.self)
        let rcRows = CSV.parse(rc)
        let sexCol = try XCTUnwrap(rcRows[0].firstIndex(of: "sex"))
        XCTAssertTrue(rcRows.dropFirst().allSatisfy { ["1", "2", ""].contains($0[sexCol]) })
        XCTAssertFalse(rc.contains("<"), "REDCap numbers carry no comparator")

        let long = Exporter.dataTable(fields: demo.fields, patients: demo.patients, values: demo.values + [
            FieldValue(projectId: demo.project.id, patientId: demo.patients[1].id, fieldKey: "prior_malignancy", missing: .notRecorded)],
                                      shape: .long, missingStyle: .numeric)
        XCTAssertEqual(long.header.first, "study_code")
        XCTAssertTrue(long.rows.contains { $0[5] == "-92" })
        let perInstance = Exporter.dataTable(fields: demo.fields, patients: demo.patients, values: demo.values + [
            FieldValue(projectId: demo.project.id, patientId: demo.patients[0].id, fieldKey: "esr", instance: 1, value: "15")],
                                             shape: .widePerInstance, missingStyle: .code)
        XCTAssertEqual(perInstance.header[1], "instance")
        XCTAssertEqual(perInstance.rows.filter { $0[0] == demo.patients[0].studyCode }.count, 2)
    }

    func testVersionHashDiffAndLabels() {
        let demo = DemoData.make(patientCount: 5)
        let h1 = Versioning.contentHash(patients: demo.patients, values: demo.values)
        XCTAssertEqual(h1, Versioning.contentHash(patients: demo.patients, values: demo.values.reversed()), "order independent")
        let v1 = Versioning.freeze(projectId: "p", label: "v1.0", previous: nil, fields: demo.fields, patients: demo.patients,
                                   values: demo.values, actor: "t", note: "首次")
        XCTAssertTrue(v1.changelog.contains("First frozen release"))
        var changed = demo.values
        if let i = changed.firstIndex(where: { $0.fieldKey == "age_years" }) { changed[i].value = "99" }
        changed.append(FieldValue(projectId: "p", patientId: demo.patients[0].id, fieldKey: "followup_days", instance: 1, value: "30"))
        let v2 = Versioning.freeze(projectId: "p", label: Versioning.nextLabel(after: v1.label), previous: v1, fields: demo.fields,
                                   patients: demo.patients, values: changed, actor: "t", note: "")
        XCTAssertEqual(v2.label, "v1.1")
        XCTAssertNotEqual(v1.contentHash, v2.contentHash)
        let d = Versioning.diff(old: v1.snapshotCSV, new: v2.snapshotCSV)
        XCTAssertEqual(d.changed, 1); XCTAssertEqual(d.added, 1); XCTAssertEqual(d.removed, 0)
        XCTAssertTrue(v2.changelog.contains("F1001"))
        XCTAssertEqual(Versioning.nextLabel(after: "v1.3", major: true), "v2.0")
        XCTAssertTrue(v2.versionId.hasPrefix("v1.1-"))
    }

    func testExportPreparationUsesFrozenSnapshotAndTimeRuleOverrides() {
        let demo = DemoData.make(patientCount: 6)
        let v1 = Versioning.freeze(projectId: demo.project.id, label: "v1.0", previous: nil, fields: demo.fields,
                                   patients: demo.patients, values: demo.values, actor: "t", note: "")
        // A value changed after freezing is not exported when the version is used.
        var current = demo.values
        let i = current.firstIndex { $0.fieldKey == "age_years" }!
        current[i].value = "101"
        let ctx = DerivationContext(patients: demo.patients, labs: demo.labs, events: demo.events, encounters: demo.encounters, values: current)
        let plain = ExportRecipe(projectId: demo.project.id, name: "r", fields: [RecipeField(fieldKey: "age_years"), RecipeField(fieldKey: "serum_cea")])
        let frozen = ExportPreparation.values(recipe: plain, patients: demo.patients, current: current, context: ctx, version: v1, projectId: demo.project.id)
        XCTAssertFalse(frozen.contains { $0.fieldKey == "age_years" && $0.value == "101" })
        let draft = ExportPreparation.values(recipe: plain, patients: demo.patients, current: current, context: ctx, version: nil, projectId: demo.project.id)
        XCTAssertTrue(draft.contains { $0.fieldKey == "age_years" && $0.value == "101" })
        // Time-rule override: serum CEA = maximum over the whole record.
        let rule = DerivationRule(projectId: demo.project.id, targetFieldKey: "serum_cea", labItemIds: [900001], anchor: .none,
                                  windowBeforeDays: nil, windowAfterDays: nil, selection: .max)
        let withRule = ExportRecipe(projectId: demo.project.id, name: "r", fields: [RecipeField(fieldKey: "serum_cea", rule: rule)])
        let out = ExportPreparation.values(recipe: withRule, patients: demo.patients, current: current, context: ctx, version: v1, projectId: demo.project.id)
        let maxCEA = DerivationEngine.run(rule, ctx).map(\.value)
        XCTAssertEqual(Set(out.filter { $0.fieldKey == "serum_cea" }.compactMap(\.value)), Set(maxCEA.compactMap(\.value)))
    }

    // MARK: LLM output validation

    func testLLMPromptAndGroundedParsing() {
        let fields = StudyTemplates.pleuralWang(projectId: "p")
        let page = PageText.plain("出院诊断：肺腺癌。胸水细胞学找到癌细胞。既往乳腺癌术后5年。")
        let prompt = LLMExtraction.prompt(fields: fields, pages: [page])
        XCTAssertTrue(prompt.user.contains("final_label (categorical)") && prompt.user.contains("malignant | nonmalignant | indeterminate"))
        XCTAssertTrue(prompt.system.contains("not diagnosis"))
        let response = """
        Sure! ```json
        {"fields":[
          {"key":"final_label","value":"malignant","evidence":"胸水细胞学找到癌细胞","page":1,"confidence":0.9},
          {"key":"prior_malignancy","value":"1","evidence":"既往乳腺癌术后5年","confidence":0.8},
          {"key":"esr","value":"40","evidence":"血沉 40","confidence":0.9},
          {"key":"sex","value":"unknown-code","evidence":"出院诊断","confidence":0.9},
          {"key":"not_a_field","value":"x","evidence":"","confidence":1},
          {"key":"followup_days","missing":"NR","evidence":"","confidence":0.6}
        ]}
        ```
        """
        let c = LLMExtraction.parse(response, fields: fields, sourceText: page.text)
        XCTAssertEqual(c.map(\.fieldKey), ["final_label", "prior_malignancy", "esr", "sex", "followup_days"])
        XCTAssertEqual(c[0].confidence, 0.9)
        XCTAssertEqual(c[2].confidence, 0.3, "evidence not found in the source")
        XCTAssertEqual(c[3].confidence, 0.2, "code not in coding table")
        XCTAssertEqual(c[4].missing, .notRecorded)
        XCTAssertEqual(LLMExtraction.firstJSONObject(in: "x {\"a\":\"}\"} y"), "{\"a\":\"}\"}")
    }

    func testDemoIsDeterministicAndSynthetic() {
        let a = DemoData.make(), b = DemoData.make()
        XCTAssertEqual(a.patients.map(\.studyCode), b.patients.map(\.studyCode))
        XCTAssertEqual(a.labs.map(\.value), b.labs.map(\.value))
        XCTAssertTrue(a.project.isDemo)
        XCTAssertTrue(a.patients.allSatisfy { $0.studyCode.hasPrefix("DEMO-") })
        XCTAssertTrue(a.values.contains { $0.fieldKey == "pf_ada" && $0.origin == .derived })
        XCTAssertEqual(a.reports.count, 3)
        XCTAssertTrue(a.reports.allSatisfy { $0.lines[0].contains("SYNTHETIC") })
    }
}
