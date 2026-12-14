// b12 identity linkage end to end on Linux (synthetic only): 60 synthetic patients with 2–3 admissions each
// (a new admission number every time), records with and without an ID card, ID cards with one OCR-misread digit,
// namesakes (same name + sex + birth date, different people), traditional characters / spaces in names. Every
// record is stored scrubbed and unassigned, then linked; a simulated reviewer answers what waits in 待归档.
// Metrics: wrong automatic links (must be 0), automatic rate, inbox rate. Then every export product, the frozen
// version, the audit log, the evaluation CSVs, the second-centre table and the whole research database are
// scanned for fingerprints and identity values. A two-device test checks that a member's upload is linked on the
// identity admin's device and only the link (no fingerprint) syncs back.

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

/// Synthetic GB 11643 IDs (copy of the core test helper; test targets do not share code).
enum SynthID12 {
    static func make(area: String = "320281", birth: String, seq: Int, male: Bool) -> String {
        var s = seq % 1000
        if (s % 2 == 1) != male { s = (s + 1) % 1000 }
        let body = area + birth + String(format: "%03d", s)
        let w = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let sum = zip(body, w).reduce(0) { $0 + Int(String($1.0))! * $1.1 }
        return body + String(Array("10X98765432")[sum % 11])
    }
    static func oneDigitError(_ id: String, at i: Int) -> String {
        var c = Array(id)
        c[i] = Character(String((Int(String(c[i]))! + 3) % 10))
        return String(c)
    }
}

final class B12LinkageStoreTests: XCTestCase {
    struct Person {
        var index: Int
        var name: String
        var nameAsWritten: String
        var male: Bool
        var birth: String          // yyyyMMdd
        var id: String
        var mrn: String
        var registeredByTable: Bool
    }

    struct Record {
        var person: Int
        var admission: Int          // 0-based admission of the person
        var kind: String
        var lines: [String]
        var hasValidId: Bool
        var ocrError: Bool
    }

    var dirs: [URL] = []
    override func tearDown() { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func tempDir(_ n: String) throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("b12-\(n)-\(NewID.make())")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        dirs.append(d)
        return d
    }

    static let surnames = Array("王李张刘陈杨黄赵吴周徐孙马朱胡郭何高林罗郑梁谢宋唐许韩冯邓曹彭曾萧田董袁潘于蒋蔡余杜叶程苏魏吕丁任沈姚卢姜崔钟谭陆汪范金石廖贾夏韦付方白邹孟熊秦邱江尹薛闫段雷侯龙史陶黎贺顾毛郝龚邵万钱严覃武戴莫孔向汤")
    static let given = ["沐辰", "子涵", "梓萱", "浩然", "雨桐", "若溪", "一诺", "思远", "明轩", "嘉怡", "欣妍", "宇航", "清扬", "书瑶",
                        "皓轩", "语桐", "晨曦", "俊熙", "安琪", "博文", "诗涵", "天佑", "瑾瑜", "睿哲", "梦琪", "泽宇", "可馨", "铭泽"]
    static let hant: [Character: Character] = ["张": "張", "陈": "陳", "刘": "劉", "杨": "楊", "黄": "黃", "赵": "趙", "吴": "吳", "孙": "孫",
                                               "马": "馬", "罗": "羅", "郑": "鄭", "谢": "謝", "许": "許", "韩": "韓", "冯": "馮", "邓": "鄧",
                                               "轩": "軒", "涵": "涵", "萱": "萱", "诺": "諾", "远": "遠", "怡": "怡", "妍": "妍", "航": "航",
                                               "扬": "揚", "书": "書", "瑶": "瑤", "语": "語", "熙": "熙", "琪": "琪", "博": "博", "诗": "詩",
                                               "睿": "睿", "梦": "夢", "泽": "澤", "铭": "銘", "馨": "馨", "桐": "桐"]

    /// The synthetic cohort (fixed seed): 60 people, 5 namesake pairs, 2–3 admissions each.
    func cohort() -> (people: [Person], records: [Record]) {
        var rng = SeededRNG(seed: 20261214)
        var people: [Person] = []
        var usedNames = Set<String>()
        for i in 0..<60 {
            var name = ""
            repeat {
                name = String(Self.surnames[Int.random(in: 0..<Self.surnames.count, using: &rng)]) + Self.given[Int.random(in: 0..<Self.given.count, using: &rng)]
            } while usedNames.contains(name)
            usedNames.insert(name)
            let male = Bool.random(using: &rng)
            let y = Int.random(in: 1940...1985, using: &rng), m = Int.random(in: 1...12, using: &rng), d = Int.random(in: 1...28, using: &rng)
            let birth = String(format: "%04d%02d%02d", y, m, d)
            people.append(Person(index: i, name: name, nameAsWritten: name, male: male, birth: birth,
                                 id: SynthID12.make(area: ["320281", "320205", "321282"][i % 3], birth: birth, seq: 100 + i * 7, male: male),
                                 mrn: String(format: "88%05d", 1000 + i), registeredByTable: i % 2 == 0))
        }
        // Five namesake pairs: person 50+k has the name, sex and birth date of person 10+k but is someone else.
        for k in 0..<5 {
            let a = people[10 + k]
            people[50 + k].name = a.name; people[50 + k].nameAsWritten = a.name; people[50 + k].male = a.male; people[50 + k].birth = a.birth
            people[50 + k].id = SynthID12.make(area: "321088", birth: a.birth, seq: 500 + k * 9, male: a.male)
        }
        // A few people write their name in traditional characters or with a space on later records.
        var records: [Record] = []
        var admissionSerial = 0
        for p in people {
            let admissions = Int.random(in: 0..<10, using: &rng) < 4 ? 3 : 2
            var start = DayMath.parse("2023-01-05")!.addingTimeInterval(Double(Int.random(in: 0..<200, using: &rng)) * 86_400)
            for a in 0..<admissions {
                admissionSerial += 1
                let adm = String(format: "ZY%04d%05d", 2023 + a, 10_000 + admissionSerial * 37)   // new admission number every time
                let len = Int.random(in: 6...14, using: &rng)
                let admit = DayMath.iso(start, time: false), discharge = DayMath.iso(start.addingTimeInterval(Double(len) * 86_400), time: false)
                let sex = p.male ? "男" : "女"
                let birthText = "\(p.birth.prefix(4))-\(p.birth.dropFirst(4).prefix(2))-\(p.birth.suffix(2))"
                var writtenName = p.nameAsWritten
                if a > 0 && p.index % 7 == 3 { writtenName = String(writtenName.map { Self.hant[$0] ?? $0 }) }
                if a > 0 && p.index % 11 == 5 { writtenName = String(writtenName.prefix(1)) + " " + String(writtenName.dropFirst()) }
                // Admission note: ID present in most; one OCR-misread digit in some later ones; none in a few.
                let r = Int.random(in: 0..<100, using: &rng)
                let ocr = a > 0 && r < 25
                let noId = !ocr && r >= 88
                let idText = ocr ? SynthID12.oneDigitError(p.id, at: 6 + (p.index % 8)) : p.id
                var note = ["合成人民医院 入院记录（SYNTHETIC）", "姓名：\(writtenName)  性别：\(sex)  年龄：\(2023 - Int(p.birth.prefix(4))!)岁",
                            "出生日期：\(birthText)"]
                if !noId { note.append("身份证号：\(idText)") }
                note += ["住院号：\(adm)", "入院日期：\(admit) 09:30", "主诉：反复胸闷气促 \(len) 天", "初步诊断：胸腔积液（合成）"]
                records.append(Record(person: p.index, admission: a, kind: "admission", lines: note, hasValidId: !noId && !ocr, ocrError: ocr))
                // Lab report: name, sex, age, admission number — no ID, no birth date.
                records.append(Record(person: p.index, admission: a, kind: "lab", lines: [
                    "合成人民医院检验报告单", "姓名：\(writtenName)  性别：\(sex)  年龄：\(2023 - Int(p.birth.prefix(4))!)岁  住院号：\(adm)",
                    "标本：胸水  采样时间：\(admit) 11:00", "腺苷脱氨酶(ADA) 35 U/L", "乳酸脱氢酶(LDH) 420 U/L"], hasValidId: false, ocrError: false))
                // Discharge summary: ID in about half of them.
                let withId = Bool.random(using: &rng)
                var ds = ["合成人民医院 出院小结（SYNTHETIC）", "姓名：\(writtenName) 性别：\(sex) 出生日期：\(birthText)"]
                if withId { ds.append("身份证号：\(p.id)") }
                ds += ["住院号：\(adm)", "入院日期：\(admit)", "出院日期：\(discharge)", "出院诊断：胸腔积液（合成）"]
                records.append(Record(person: p.index, admission: a, kind: "discharge", lines: ds, hasValidId: withId, ocrError: false))
                start = start.addingTimeInterval(Double(len + Int.random(in: 30...180, using: &rng)) * 86_400)
            }
        }
        // Process admission by admission, people interleaved (as records arrive in a ward).
        records.sort { ($0.admission, $0.person, ["admission": 0, "lab": 1, "discharge": 2][$0.kind]!) < ($1.admission, $1.person, ["admission": 0, "lab": 1, "discharge": 2][$1.kind]!) }
        return (people, records)
    }

    struct Metrics: Codable {
        var records = 0, automatic = 0, wrongAutomatic = 0, suggestions = 0, wrongSuggestions = 0, inbox = 0, inboxWithCandidates = 0
        var noIdentity = 0, autoByNationalId = 0, autoByAdmissionNumber = 0, newPatients = 0, admissionNumberSuggestionsCorrect = 0
        var ocrErrorRecords = 0, ocrErrorAutomatic = 0, namesakeRecords = 0, namesakeAutomaticWrong = 0
        var newAdmissionsConfirmed = 0, recordsInWrongAdmission = 0, recordsWithoutAdmission = 0
        var firstContactRecords = 0
        var automaticRate: Double { Double(automatic) / Double(max(records, 1)) }
        var inboxRate: Double { Double(suggestions + inbox) / Double(max(records, 1)) }
    }

    func testSixtyPatientsLinkWithoutAWrongAutomaticLinkAndNothingLeaks() throws {
        let dir = try tempDir("sim")
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = Project(name: "合成胸腔积液关联测试", centerCode: "CS", dateShiftPolicy: .applyOnImport)
        let t = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
        let inst = t.instantiate(projectId: project.id)
        try repo.createProject(project, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "负责人")
        let vaults = IdentityVaultStore(directory: dir.appendingPathComponent("Identity"), keyStore: MemoryIdentityKeyStore())
        try vaults.create(projectId: project.id, owner: IdentityAdmin(deviceId: "owner", displayName: "负责人", isOwner: true))
        let linker = IdentityLinker(repository: repo, vaults: vaults, projectId: project.id)
        let (people, records) = cohort()

        // Half the people come from the master table (ID, name, sex, birth date columns; identifier columns dropped).
        let tableRows = people.filter(\.registeredByTable).map { p in
            ["R\(p.index)", p.name, p.id, p.male ? "男" : "女", "\(p.birth.prefix(4))-\(p.birth.dropFirst(4).prefix(2))-\(p.birth.suffix(2))"]
        }
        let table = Table(name: "总表", header: ["记录编号", "姓名", "身份证号", "性别", "出生日期"], rows: tableRows)
        let plan = TableImporter.plan(table, fields: inst.fields)
        let imported = TableImporter.run(plan, fields: inst.fields, projectId: project.id, existing: [], studyCodePrefix: "CS", actor: "负责人")
        try repo.importTable(imported, projectId: project.id, source: "总表.xlsx", actor: "负责人")
        XCTAssertEqual(try linker.registerTable(plan: plan, result: imported, existing: []), tableRows.count)
        var patientOf: [Int: String] = [:]           // person → research patient id
        for p in imported.newPatients { patientOf[Int(p.sourceRecordId.dropFirst())!] = p.id }
        var personOf: [String: Int] = Dictionary(uniqueKeysWithValues: patientOf.map { ($0.value, $0.key) })
        var encounterOf: [String: String] = [:]      // "person-admission" → encounter id
        var docAdmission: [String: String] = [:]     // document id → "person-admission"

        var m = Metrics()
        for (n, r) in records.enumerated() {
            m.records += 1
            if r.ocrError { m.ocrErrorRecords += 1 }
            let namesake = (10..<15).contains(r.person) || (50..<55).contains(r.person)
            if namesake { m.namesakeRecords += 1 }
            if patientOf[r.person] == nil { m.firstContactRecords += 1 }
            // Store the record the way the app does: scrubbed text, no patient.
            let scrubbed = r.lines.map { Deidentifier.scrub($0).text }.joined(separator: "\n")
            let doc = Document(projectId: project.id, fileName: "SYN-\(n)-\(r.kind).pdf", storedPath: "Files/syn-\(n).pdf",
                               kind: r.kind == "lab" ? .labReport : r.kind == "admission" ? .admissionNote : .dischargeSummary,
                               pageCount: 1, sha256: SyncCrypto.sha256Hex(Data("syn-\(n)".utf8)), ocrText: scrubbed, textSource: .pdfText)
            try repo.addDocument(doc, actor: "负责人")
            docAdmission[doc.id] = "\(r.person)-\(r.admission)"
            let probe = try linker.probe(lines: r.lines)
            if !probe.hasAnyFingerprint { m.noIdentity += 1 }
            let out = try linker.link(documentId: doc.id, probe: probe, actor: "负责人")
            switch out.decision.kind {
            case .automatic:
                m.automatic += 1
                if out.decision.basis == .nationalId { m.autoByNationalId += 1 }
                if out.decision.basis == .admissionNumber { m.autoByAdmissionNumber += 1 }
                if r.ocrError { m.ocrErrorAutomatic += 1 }
                let truth = patientOf[r.person]
                if out.decision.patientId != truth || truth == nil {
                    m.wrongAutomatic += 1
                    if namesake { m.namesakeAutomaticWrong += 1 }
                }
            case .suggestion:
                m.suggestions += 1
                if out.decision.patientId != patientOf[r.person] { m.wrongSuggestions += 1 }
                if out.decision.basis == .admissionNumber && out.decision.patientId == patientOf[r.person] { m.admissionNumberSuggestionsCorrect += 1 }
            case .inbox:
                m.inbox += 1
                if !out.decision.candidates.isEmpty { m.inboxWithCandidates += 1 }
            }
            // Simulated reviewer: confirm the right patient, or create a new one for a first record.
            if out.decision.kind != .automatic {
                if let truth = patientOf[r.person] {
                    _ = try linker.confirm(documentId: doc.id, patientId: truth, actor: "负责人")
                } else {
                    let p = try linker.createPatient(forDocument: doc.id, actor: "负责人")
                    patientOf[r.person] = p.id; personOf[p.id] = r.person
                    m.newPatients += 1
                }
            }
            // Admissions the record opens: a person confirms 新建第 N 次住院.
            for (docId, _, _) in try linker.admissionsToConfirm() {
                if let e = try linker.confirmNewAdmission(documentId: docId, actor: "负责人") {
                    m.newAdmissionsConfirmed += 1
                    encounterOf[docAdmission[docId]!] = e.id
                }
            }
        }

        // Every record ended on its own person, in its own admission.
        let s = try repo.snapshot(projectId: project.id)
        XCTAssertEqual(s.patients.count, 60)
        for d in s.documents {
            let pid = try XCTUnwrap(d.patientId, d.fileName)
            let key = docAdmission[d.id]!
            XCTAssertEqual(personOf[pid], Int(key.split(separator: "-")[0])!, d.fileName)
            if let e = d.encounterId { if e != encounterOf[key] { m.recordsInWrongAdmission += 1 } } else { m.recordsWithoutAdmission += 1 }
        }
        for p in people {
            let encs = s.encounters.filter { $0.patientId == patientOf[p.index] }
            XCTAssertEqual(encs.count, records.filter { $0.person == p.index && $0.kind == "admission" }.count, "person \(p.index)")
        }

        XCTAssertEqual(m.wrongAutomatic, 0, "错归数必须为 0")
        XCTAssertEqual(m.ocrErrorAutomatic, 0)
        XCTAssertEqual(m.namesakeAutomaticWrong, 0)
        XCTAssertEqual(m.recordsInWrongAdmission, 0)
        XCTAssertGreaterThan(m.ocrErrorRecords, 0); XCTAssertGreaterThan(m.automatic, 0)
        let report = """
        B12_METRICS records=\(m.records) automatic=\(m.automatic) (\(String(format: "%.1f", m.automaticRate * 100))%) \
        byId=\(m.autoByNationalId) byAdmissionNumber=\(m.autoByAdmissionNumber) wrongAutomatic=\(m.wrongAutomatic) \
        suggestions=\(m.suggestions) wrongSuggestions=\(m.wrongSuggestions) inbox=\(m.inbox) inboxWithCandidates=\(m.inboxWithCandidates) \
        waiting=\(String(format: "%.1f", m.inboxRate * 100))% noIdentity=\(m.noIdentity) firstContact=\(m.firstContactRecords) \
        newPatients=\(m.newPatients) ocrErrorRecords=\(m.ocrErrorRecords) namesakeRecords=\(m.namesakeRecords) \
        admissionNumberSuggestionsCorrect=\(m.admissionNumberSuggestionsCorrect) newAdmissions=\(m.newAdmissionsConfirmed) \
        wrongAdmission=\(m.recordsInWrongAdmission) withoutAdmission=\(m.recordsWithoutAdmission)
        """
        print(report)
        if let out = ProcessInfo.processInfo.environment["B12_METRICS_OUT"] {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(m).write(to: URL(fileURLWithPath: out))
        }

        // ---- leak scan: no fingerprint, no identity value anywhere outside the vault ----
        let vault = try linker.vault()
        var needles: [String] = []
        for row in vault.patients.values {
            needles += [row.nationalId].compactMap { $0 } + row.medicalRecordNumbers + row.auxiliary + row.admissions.map(\.fingerprint) + (row.names ?? [])
        }
        needles = needles.flatMap { [$0, String($0.prefix(16))] }
        for r in records { for l in r.lines { if let rg = l.range(of: "姓名：") { needles.append(String(l[rg.upperBound...].split(separator: "性")[0]).trimmingCharacters(in: .whitespaces)) } } }
        for p in people {
            needles += [p.id, String(p.id.prefix(14)), p.name, p.mrn, "\(p.birth.prefix(4))-\(p.birth.dropFirst(4).prefix(2))-\(p.birth.suffix(2))"]
        }
        for r in records { for l in r.lines where l.hasPrefix("住院号") { needles.append(String(l.dropFirst(4))) } }
        for r in records { for l in r.lines { if let rg = l.range(of: "住院号：") { needles.append(String(l[rg.upperBound...].prefix(11))) } } }
        needles = Array(Set(needles)).filter { $0.count >= 2 }

        var products: [(String, Data)] = []
        let fieldKeys = s.fields.map { RecipeField(fieldKey: $0.key) }
        for shape in ExportShape.allCases {
            let recipe = ExportRecipe(projectId: project.id, name: "scan-\(shape.rawValue)", fields: fieldKeys, shape: shape, formats: ExportFormat.allCases,
                                      labelRow: true)
            let input = ExportInput(project: s.project, fields: s.fields, patients: s.patients, values: s.values, version: nil,
                                    context: s.derivationContext(), rules: s.rules)
            for f in Exporter.bundle(recipe, input) {
                if f.name.hasSuffix(".xlsx"), let entries = try? Zip.read(f.data) {
                    for e in entries { products.append((f.name + "/" + e.name, e.data)) }
                } else {
                    products.append((f.name, f.data))
                }
            }
            try repo.logExport(projectId: project.id, recipe: recipe, versionId: "scan", actor: "负责人")
        }
        let version = try repo.freeze(projectId: project.id, major: true, note: "scan", actor: "负责人")
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        products.append(("frozen-version.json", try enc.encode(version)))
        let catalog = VariableCatalog.build(fields: s.fields, rules: s.rules, patients: s.patients, values: s.values)
        products.append(("variables.csv", Data(VariableCatalog.csv(catalog).utf8)))
        products.append(("variables.md", Data(VariableCatalog.markdown(catalog, projectName: s.project.name).utf8)))
        let eval = try repo.evaluation(projectId: project.id, useGold: false)
        products.append(("eval-accuracy.csv", Data(ExtractionEvaluator.accuracyCSV(eval.summary).utf8)))
        products.append(("eval-rows.csv", Data(ExtractionEvaluator.rowsCSV(eval.rows).utf8)))
        products.append(("eval-latency.csv", Data(ExtractionEvaluator.latencyCSV(try repo.extractionRuns(projectId: project.id)).utf8)))
        let audit = try repo.audit(projectId: project.id, limit: 100_000)
        products.append(("audit.txt", Data(audit.map { "\($0.action.rawValue)|\($0.entity)|\($0.field)|\($0.oldValue)|\($0.newValue)|\($0.note)" }.joined(separator: "\n").utf8)))
        XCTAssertTrue(audit.contains { $0.note.contains("通过身份指纹自动归档") })
        XCTAssertTrue(audit.contains { $0.note.contains("通过住院号指纹自动归档") })
        let recent = try linker.recentlyAutoFiled(limit: 50)
        XCTAssertFalse(recent.isEmpty); XCTAssertTrue(recent.contains { $0.basis == .admissionNumber })
        XCTAssertTrue(recent.allSatisfy { $0.studyCode.hasPrefix("CS-") })
        let center = try repo.exportCenterTable(projectId: project.id)
        for e in try Zip.read(center.zip) { products.append(("center/" + e.name, e.data)) }
        // The whole research database, every text cell of every table.
        let dbText: String = try repo.writer.read { db in
            var out = ""
            for tname in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'") {
                for row in try Row.fetchAll(db, sql: "SELECT * FROM \"\(tname)\"") {
                    for (_, v) in row { if let s = String.fromDatabaseValue(v) { out += s + "\n" } }
                }
            }
            return out
        }
        products.append(("research.sqlite (all text)", Data(dbText.utf8)))
        XCTAssertGreaterThan(products.count, 40)
        var leaks: [String] = []
        for (name, data) in products {
            let text = String(decoding: data, as: UTF8.self)
            for nd in needles where text.contains(nd) { leaks.append("\(name): …\(nd.prefix(4))…") }
        }
        XCTAssertEqual(leaks, [], "identity values or fingerprints in export products")
        print("B12_SCAN products=\(products.count) needles=\(needles.count) leaks=\(leaks.count)")
    }

    /// Identity admin = owner; a member uploads a record it cannot link; the owner's device links it on sync and only
    /// the link comes back. The member never holds a fingerprint.
    func testMemberUploadIsLinkedOnTheIdentityAdminDeviceAndOnlyTheLinkSyncsBack() throws {
        func device(_ name: String) throws -> (CohortRepository, DeviceIdentity, DirectoryFileStore) {
            let d = try tempDir(name)
            try FileManager.default.createDirectory(at: d.appendingPathComponent("Files"), withIntermediateDirectories: true)
            return (CohortRepository(try AppDatabase.inMemory()), DeviceIdentity(deviceId: "dev-\(name)"), DirectoryFileStore(root: d))
        }
        let (owner, ownerMe, ownerFiles) = try device("owner"), (member, memberMe, memberFiles) = try device("member")
        let p = Project(name: "合成关联", centerCode: "A01", dateShiftPolicy: .alreadyShifted)
        try owner.createProject(p, actor: "主任")
        let space = try owner.createSpace(projectId: p.id, hospital: "合成医院", department: "呼吸科", myName: "主任", me: ownerMe)
        let inv = try owner.makeInvite(spaceId: space.id, role: .editor, validDays: 7, maxUses: 2, me: ownerMe)
        try member.joinSpace(code: inv.code, myName: "住院医", me: memberMe)
        let vaults = IdentityVaultStore(directory: try tempDir("owner-id"), keyStore: MemoryIdentityKeyStore())
        try vaults.create(projectId: p.id, owner: IdentityAdmin(deviceId: ownerMe.deviceId, displayName: "主任", isOwner: true))
        let linker = IdentityLinker(repository: owner, vaults: vaults, projectId: p.id)
        let id = SynthID12.make(birth: "19690303", seq: 41, male: true)
        let patient = try linker.createPatient(typedNationalId: id, actor: "主任")
        XCTAssertTrue(linker.isRegistered(patientId: patient.id))
        // Decision 4: sex and birth year filled from the valid ID; the person may override them; no ID in the database.
        XCTAssertEqual(patient.sex, .male); XCTAssertEqual(patient.birthYear, 1969)
        let edited = try linker.createPatient(typedNationalId: SynthID12.make(birth: "19720808", seq: 52, male: false), sex: .other,
                                              birthYear: .some(nil), actor: "主任")
        XCTAssertEqual(edited.sex, .other); XCTAssertNil(edited.birthYear)
        XCTAssertThrowsError(try linker.createPatient(typedNationalId: SynthID12.oneDigitError(id, at: 8), actor: "主任"))
        XCTAssertThrowsError(try linker.createPatient(typedNationalId: id, actor: "主任"))
        func exchange(_ a: (CohortRepository, DeviceIdentity, DirectoryFileStore), _ b: (CohortRepository, DeviceIdentity, DirectoryFileStore)) throws {
            if let pk = try a.0.makePackage(spaceId: space.id, me: a.1, files: a.2) { _ = try b.0.importPackage(pk.data, me: b.1, files: b.2) }
        }
        try exchange((owner, ownerMe, ownerFiles), (member, memberMe, memberFiles))

        // Member device: no table → the upload waits in 待归档.
        let lines = ["合成医院 入院记录", "姓名：钱沐辰 性别：男", "身份证号：\(id)", "住院号：ZY202400777", "入院日期：2024-04-01"]
        let pdf = Data(("%PDF-1.4 " + lines.joined(separator: " ")).utf8)
        let stored = try memberFiles.write(pdf, sha256: SyncCrypto.sha256Hex(pdf))
        let doc = Document(projectId: p.id, fileName: "SYN-member.pdf", storedPath: stored, kind: .admissionNote, pageCount: 1,
                           sha256: SyncCrypto.sha256Hex(pdf), ocrText: lines.map { Deidentifier.scrub($0).text }.joined(separator: "\n"), textSource: .pdfText)
        try member.addDocument(doc, actor: "住院医")
        XCTAssertEqual(try member.inboxDocuments(projectId: p.id).count, 1)
        try exchange((member, memberMe, memberFiles), (owner, ownerMe, ownerFiles))

        // Owner device: the synced record is unprocessed; reading its PDF (here: the lines) links it automatically.
        let waiting = try linker.unprocessedInbox()
        XCTAssertEqual(waiting.map(\.id), [doc.id])
        let out = try linker.link(documentId: doc.id, probe: try linker.probe(lines: lines), actor: "主任")
        XCTAssertTrue(out.linked); XCTAssertEqual(out.decision.basis, .nationalId)
        XCTAssertEqual(try linker.unprocessedInbox().count, 0)
        try exchange((owner, ownerMe, ownerFiles), (member, memberMe, memberFiles))

        // Member: the record now belongs to the patient; nothing in its database is a fingerprint.
        XCTAssertEqual(try member.inboxDocuments(projectId: p.id).count, 0)
        XCTAssertEqual(try member.snapshot(projectId: p.id).documents.first?.patientId, patient.id)
        let fps = try linker.vault().patients.values.flatMap { [$0.nationalId].compactMap { $0 } + $0.admissions.map(\.fingerprint) }
        XCTAssertFalse(fps.isEmpty)
        for repo in [member, owner] {
            let all: String = try repo.writer.read { db in
                var out = ""
                for t in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'") {
                    for row in try Row.fetchAll(db, sql: "SELECT * FROM \"\(t)\"") { for (_, v) in row { if let s = String.fromDatabaseValue(v) { out += s } } }
                }
                return out
            }
            for f in fps { XCTAssertFalse(all.contains(f)) }
            XCTAssertFalse(all.contains(id))
        }
    }
}
