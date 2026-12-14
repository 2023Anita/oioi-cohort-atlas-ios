// b12 identity linkage (core): GB 11643 check, normalisation (spaces, traditional/simplified), extraction from raw
// lines, keyed fingerprints, the matcher's decisions (automatic only on a primary fingerprint without
// contradiction, or on one admission number without an ID / MRN conflict), admission placement, the encrypted vault file, recovery file + code, destroy. Synthetic only.

import XCTest
@testable import CohortCore

/// Synthetic GB 11643 IDs (area code + birth date + sequence with sex parity + computed check character).
enum SynthID {
    static func make(area: String = "320281", birth: String, seq: Int, male: Bool) -> String {
        var s = seq % 1000
        if (s % 2 == 1) != male { s = (s + 1) % 1000 }
        let body = area + birth + String(format: "%03d", s)
        let w = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let sum = zip(body, w).reduce(0) { $0 + Int(String($1.0))! * $1.1 }
        return body + String(Array("10X98765432")[sum % 11])
    }

    /// The same ID with one digit (not the check character) misread.
    static func oneDigitError(_ id: String, at i: Int) -> String {
        var c = Array(id)
        let d = Int(String(c[i]))!
        c[i] = Character(String((d + 3) % 10))
        return String(c)
    }
}

final class B12LinkageTests: XCTestCase {
    func testNationalIdCheckDigitAndUppercaseX() {
        let id = SynthID.make(birth: "19680412", seq: 123, male: true)
        XCTAssertTrue(IdentityNormalize.isValidNationalId(id))
        XCTAssertEqual(IdentityNormalize.nationalId(" " + id.prefix(6) + " " + id.dropFirst(6) + " "), id)
        // Every single-digit misreading fails the check (MOD 11-2 detects all single substitutions).
        for i in 0..<17 { XCTAssertNil(IdentityNormalize.nationalId(SynthID.oneDigitError(id, at: i)), "position \(i)") }
        // An ID whose check character is X is accepted in either case and stored upper-case.
        var seq = 0, withX = ""
        while withX.isEmpty { let c = SynthID.make(birth: "19790101", seq: seq, male: false); if c.hasSuffix("X") { withX = c }; seq += 2 }
        XCTAssertEqual(IdentityNormalize.nationalId(withX.lowercased()), withX)
        XCTAssertNil(IdentityNormalize.nationalId("110105790101002"))            // 15-digit legacy: never primary
        XCTAssertNil(IdentityNormalize.nationalId(SynthID.make(birth: "19790231", seq: 1, male: true)))  // no 31 Feb
        XCTAssertEqual(IdentityNormalize.sex(fromNationalId: id), "M")
        XCTAssertEqual(IdentityNormalize.birthDate(fromNationalId: id), "19680412")
        // 新建患者: sex and birth year from a valid ID only (decision 4, 2026-12-14).
        XCTAssertEqual(IdentityDemographics(nationalId: id), IdentityDemographics(sex: .male, birthYear: 1968))
        XCTAssertEqual(IdentityDemographics(nationalId: withX.lowercased()), IdentityDemographics(sex: .female, birthYear: 1979))
        XCTAssertNil(IdentityDemographics(nationalId: SynthID.oneDigitError(id, at: 3)))
        XCTAssertNil(IdentityDemographics(nationalId: "110105790101002"))
        let fp = IdentityFingerprinter(keys: .generate())
        let pr = fp.probe(IdentityExtractor.extract(lines: ["身份证号：\(id)"]), medicalRecordNumberEnabled: false)
        XCTAssertEqual(pr.derivedSex, .male); XCTAssertEqual(pr.derivedBirthYear, 1968)
        let bad = fp.probe(IdentityExtractor.extract(lines: ["性别：女", "身份证号：\(SynthID.oneDigitError(id, at: 9))"]), medicalRecordNumberEnabled: false)
        XCTAssertNil(bad.derivedSex); XCTAssertNil(bad.derivedBirthYear)
    }

    func testNameSexBirthNormalisation() {
        XCTAssertEqual(IdentityNormalize.name("張 三"), IdentityNormalize.name("张三"))
        XCTAssertEqual(IdentityNormalize.name("陳　曉東"), "陈晓东")
        XCTAssertEqual(IdentityNormalize.name("阿依古丽·买买提"), IdentityNormalize.name("阿依古丽买买提"))
        XCTAssertNil(IdentityNormalize.name("[已去标识]"))
        XCTAssertEqual(IdentityNormalize.sex("男"), "M"); XCTAssertEqual(IdentityNormalize.sex("Female"), "F"); XCTAssertNil(IdentityNormalize.sex("未知"))
        XCTAssertEqual(IdentityNormalize.birthDate("1985年3月2日"), "19850302")
        XCTAssertEqual(IdentityNormalize.birthDate("1985/03/02"), "19850302")
        XCTAssertNil(IdentityNormalize.birthDate("1985-02-30"))
        XCTAssertEqual(IdentityNormalize.hospitalNumber("ZY 0012-3456"), "ZY00123456")
        XCTAssertEqual(IdentityNormalize.hospitalNumber("000123456"), "123456")
    }

    func testExtractFromRawLines() {
        let id = SynthID.make(birth: "19680412", seq: 77, male: true)
        let f = IdentityExtractor.extract(lines: [
            "合成医院 入院记录", "姓名：王 沐辰  性别：男年龄：56岁", "出生日期：1968年4月12日",
            "身份证号：\(id)", "住院号：ZY2024001234  病案号：00881234", "入院日期：2024-03-02 09:30", "出院日期：2024/3/15",
        ])
        XCTAssertEqual(f.nationalId, id); XCTAssertFalse(f.nationalIdUnreadable)
        XCTAssertEqual(f.name, "王沐辰"); XCTAssertEqual(f.sex, "M"); XCTAssertEqual(f.birthDate, "19680412")
        XCTAssertEqual(f.admissionNumber, "ZY2024001234"); XCTAssertEqual(f.medicalRecordNumber, "881234")
        XCTAssertEqual(f.admitDay, "2024-03-02"); XCTAssertEqual(f.dischargeDay, "2024-03-15")
        // OCR misread one digit: unreadable, not primary; sex and birth date still read from the text.
        let bad = IdentityExtractor.extract(lines: ["姓名：王沐辰 性别：男", "身份证号：\(SynthID.oneDigitError(id, at: 9))"])
        XCTAssertNil(bad.nationalId); XCTAssertTrue(bad.nationalIdUnreadable)
        // Unlabelled valid ID in a table cell; birth date and sex taken from it when the text has none.
        let cell = IdentityExtractor.extract(lines: ["王沐辰 | \(id) | 呼吸科"])
        XCTAssertEqual(cell.nationalId, id); XCTAssertEqual(cell.birthDate, "19680412"); XCTAssertEqual(cell.sex, "M")
        XCTAssertTrue(IdentityExtractor.extract(lines: ["白细胞 6.5 10^9/L"]).isEmpty)
        var c = f; c.clear(); XCTAssertTrue(c.isEmpty)
    }

    func testFingerprintsAreKeyedAndCarryNoValue() {
        let id = SynthID.make(birth: "19680412", seq: 77, male: true)
        let k1 = IdentityKeys.generate(), k2 = IdentityKeys.generate()
        let a = IdentityFingerprinter(keys: k1), b = IdentityFingerprinter(keys: k2)
        XCTAssertEqual(a.nationalId(id), a.nationalId(id.lowercased()))
        XCTAssertNotEqual(a.nationalId(id), b.nationalId(id))                     // per-space key: no cross-space match
        XCTAssertNotEqual(a.fingerprint(.nationalId, id), a.fingerprint(.medicalRecordNumber, id))  // domain separated
        XCTAssertEqual(a.nationalId(id)?.count, 64)
        XCTAssertFalse(a.nationalId(id)!.contains(String(id.prefix(6))))
        XCTAssertEqual(a.auxiliary(name: "張三", sex: "男", birthDate: "1970-01-02"), a.auxiliary(name: "张 三", sex: "M", birthDate: "19700102"))
    }

    func vault(_ fp: IdentityFingerprinter) -> IdentityVault {
        IdentityVault(projectId: "P", owner: IdentityAdmin(deviceId: "owner", displayName: "负责人", isOwner: true))
    }

    func probe(_ fp: IdentityFingerprinter, id: String? = nil, unreadable: Bool = false, name: String? = nil, sex: String = "M",
               birth: String? = nil, adm: String? = nil, mrn: String? = nil) -> IdentityProbe {
        var f = IdentityFields()
        f.nationalId = id.flatMap(IdentityNormalize.nationalId); f.nationalIdUnreadable = unreadable
        f.name = name.flatMap(IdentityNormalize.name); f.sex = sex; f.birthDate = birth
        f.admissionNumber = adm.flatMap(IdentityNormalize.hospitalNumber); f.medicalRecordNumber = mrn.flatMap(IdentityNormalize.hospitalNumber)
        return fp.probe(f, medicalRecordNumberEnabled: true)
    }

    func testMatcherDecisions() {
        let fp = IdentityFingerprinter(keys: .generate())
        var v = vault(fp)
        let idA = SynthID.make(birth: "19680412", seq: 11, male: true), idB = SynthID.make(birth: "19680412", seq: 13, male: true)
        v.register(probe(fp, id: idA, name: "王沐辰", birth: "19680412", adm: "ZY1"), patientId: "A", studyCode: "CS-0001")
        // ID hit, nothing contradicting → automatic.
        var d = LinkageMatcher.decide(probe(fp, id: idA, name: "王沐辰", birth: "19680412", adm: "ZY2"), vault: v)
        XCTAssertEqual(d.kind, .automatic); XCTAssertEqual(d.patientId, "A"); XCTAssertEqual(d.basis, .nationalId)
        // ID hit but name / birth date disagree → only a suggestion with a warning.
        d = LinkageMatcher.decide(probe(fp, id: idA, name: "李子涵", birth: "19700101"), vault: v)
        XCTAssertEqual(d.kind, .suggestion); XCTAssertTrue(d.contradiction)
        // Unreadable ID + name/sex/birth → suggestion, never automatic.
        d = LinkageMatcher.decide(probe(fp, unreadable: true, name: "王沐辰", birth: "19680412"), vault: v)
        XCTAssertEqual(d.kind, .suggestion); XCTAssertEqual(d.basis, .nameSexBirth)
        // Same name + sex + birth date but a different valid ID → a different person: no suggestion at all.
        d = LinkageMatcher.decide(probe(fp, id: idB, name: "王沐辰", birth: "19680412"), vault: v)
        XCTAssertEqual(d.kind, .inbox); XCTAssertTrue(d.candidates.isEmpty)
        // Admission number of a known admission, one patient, nothing disagreeing → automatic (user decision 2026-12-14).
        d = LinkageMatcher.decide(probe(fp, name: "王沐辰", adm: "ZY1"), vault: v)
        XCTAssertEqual(d.kind, .automatic); XCTAssertEqual(d.basis, .admissionNumber); XCTAssertEqual(d.patientId, "A")
        // Admission number + a name / sex / birth date that disagree with the patient → only a warned suggestion.
        d = LinkageMatcher.decide(probe(fp, name: "李子涵", birth: "19700101", adm: "ZY1"), vault: v)
        XCTAssertEqual(d.kind, .suggestion); XCTAssertTrue(d.contradiction)
        // Admission number of A but a valid ID that is not A's → 待归档 (conflict), never automatic.
        let idC = SynthID.make(birth: "19750505", seq: 21, male: true)
        d = LinkageMatcher.decide(probe(fp, id: idC, adm: "ZY1"), vault: v)
        XCTAssertEqual(d.kind, .inbox); XCTAssertTrue(d.contradiction); XCTAssertEqual(d.candidates, ["A"])
        // Two registered namesakes, record without ID → inbox with both candidates.
        v.register(probe(fp, id: idB, name: "王沐辰", birth: "19680412"), patientId: "B", studyCode: "CS-0002")
        // ID of B but the admission number of A: ID and admission number disagree → 待归档 with both.
        d = LinkageMatcher.decide(probe(fp, id: idB, adm: "ZY1"), vault: v)
        XCTAssertEqual(d.kind, .inbox); XCTAssertTrue(d.contradiction); XCTAssertEqual(d.candidates, ["A", "B"])
        // The same admission number on two patients → 待归档 with both, never automatic.
        var v2 = v
        v2.register(probe(fp, adm: "ZY1"), patientId: "B", studyCode: "CS-0002")
        d = LinkageMatcher.decide(probe(fp, adm: "ZY1"), vault: v2)
        XCTAssertEqual(d.kind, .inbox); XCTAssertEqual(d.candidates, ["A", "B"]); XCTAssertEqual(d.basis, .admissionNumber)
        d = LinkageMatcher.decide(probe(fp, name: "王沐辰", birth: "19680412"), vault: v)
        XCTAssertEqual(d.kind, .inbox); XCTAssertEqual(Set(d.candidates), ["A", "B"])
        // MRN counts only when the project setting is on.
        v.register(probe(fp, mrn: "881234"), patientId: "A", studyCode: "CS-0001")
        XCTAssertEqual(LinkageMatcher.decide(probe(fp, mrn: "881234"), vault: v).kind, .inbox)
        v.settings.medicalRecordNumberEnabled = true
        d = LinkageMatcher.decide(probe(fp, mrn: "881234"), vault: v)
        XCTAssertEqual(d.kind, .automatic); XCTAssertEqual(d.basis, .medicalRecordNumber)
        // Nothing at all → inbox.
        XCTAssertEqual(LinkageMatcher.decide(IdentityProbe(), vault: v).kind, .inbox)
        // A conflicting ID is never written over the registered one.
        XCTAssertTrue(v.register(probe(fp, id: idB), patientId: "A", studyCode: "CS-0001").nationalIdConflict)
        XCTAssertEqual(v.patients["A"]?.nationalId, fp.nationalId(idA))
    }

    /// Name check on admission-number-only hits (user decision 2026-12-14 18:13): a record with no ID and no birth
    /// date that matches a patient only by 住院号指纹 is filed automatically only when its name fingerprint is one of
    /// the patient's; a different name, no name, or no name stored → suggestion with the reason.
    func testAdmissionNumberHitNeedsTheNameToMatch() {
        let fp = IdentityFingerprinter(keys: .generate())
        var v = vault(fp)
        let idA = SynthID.make(birth: "19680412", seq: 11, male: true), idB = SynthID.make(birth: "19750505", seq: 21, male: false)
        v.register(probe(fp, id: idA, name: "王沐辰", birth: "19680412", adm: "ZY2024001"), patientId: "A", studyCode: "CS-0001")
        v.register(probe(fp, id: idB, name: "林若溪", sex: "F", birth: "19750505", adm: "ZY2024002"), patientId: "B", studyCode: "CS-0002")
        // Only the name fingerprint is stored, never the name.
        let names = v.patients["A"]?.names ?? []
        XCTAssertEqual(names, [fp.name("王沐辰")!]); XCTAssertEqual(names.first?.count, 64)
        XCTAssertFalse(names.contains("王沐辰"))
        // Han characters with a numeric value are name characters, digits are not.
        XCTAssertEqual(IdentityNormalize.name("金一诺"), "金一诺"); XCTAssertEqual(IdentityNormalize.name("陸瑾瑜"), "陆瑾瑜")
        XCTAssertEqual(IdentityNormalize.name("伍万里"), "伍万里"); XCTAssertNil(IdentityNormalize.name("王3")); XCTAssertNil(IdentityNormalize.name("王３"))
        XCTAssertEqual(fp.name("王 沐辰"), fp.name("王沐辰")); XCTAssertNotEqual(fp.name("王沐辰"), fp.auxiliary(name: "王沐辰", sex: "M", birthDate: "19680412"))

        // Lab report: 住院号 + the same name (traditional characters / a space allowed) → automatic.
        var d = LinkageMatcher.decide(probe(fp, name: "王 沐辰", adm: "ZY2024001"), vault: v)
        XCTAssertEqual(d.kind, .automatic); XCTAssertEqual(d.basis, .admissionNumber); XCTAssertEqual(d.patientId, "A"); XCTAssertNil(d.nameCheck)
        d = LinkageMatcher.decide(probe(fp, name: "林若溪", adm: "ZY2024002"), vault: v)
        XCTAssertEqual(d.kind, .automatic); XCTAssertEqual(d.patientId, "B")
        // 住院号 + a different name → suggestion (待归档), mismatch, warned.
        d = LinkageMatcher.decide(probe(fp, name: "李子涵", adm: "ZY2024001"), vault: v)
        XCTAssertEqual(d.kind, .suggestion); XCTAssertEqual(d.basis, .admissionNumber); XCTAssertEqual(d.patientId, "A")
        XCTAssertEqual(d.nameCheck, .mismatch); XCTAssertTrue(d.contradiction)
        // 住院号 and no name on the record → suggestion, missing on record.
        d = LinkageMatcher.decide(probe(fp, adm: "ZY2024001"), vault: v)
        XCTAssertEqual(d.kind, .suggestion); XCTAssertEqual(d.nameCheck, .missingOnRecord); XCTAssertFalse(d.contradiction)
        // Residual misfile case: OCR misread the 住院号 of patient B's record into A's admission number → the name is
        // B's, not A's → not filed to A.
        d = LinkageMatcher.decide(probe(fp, name: "林若溪", sex: "F", adm: "ZY2024001"), vault: v)
        XCTAssertNotEqual(d.kind, .automatic); XCTAssertEqual(d.nameCheck, .mismatch); XCTAssertEqual(d.candidates, ["A"])
        // A valid ID on the record that the patient does not have yet confirms nothing: name check still applies.
        let idNew = SynthID.make(birth: "19800101", seq: 31, male: true)
        var c = vault(fp)
        c.register(probe(fp, name: "王沐辰", adm: "ZY2024001"), patientId: "A", studyCode: "CS-0001")
        d = LinkageMatcher.decide(probe(fp, id: idNew, name: "赵一诺", adm: "ZY2024001"), vault: c)
        XCTAssertNotEqual(d.kind, .automatic)
        // Patient with no stored name fingerprint (e.g. a table written before the name check) → suggestion.
        var old = vault(fp)
        var row = PatientIdentity(patientId: "A", studyCode: "CS-0001")
        row.admissions = [AdmissionPrint(fingerprint: fp.admissionNumber("ZY2024001")!, encounterId: nil)]
        old.patients["A"] = row
        d = LinkageMatcher.decide(probe(fp, name: "王沐辰", adm: "ZY2024001"), vault: old)
        XCTAssertEqual(d.kind, .suggestion); XCTAssertEqual(d.nameCheck, .missingOnPatient)
        // Name + sex + birth date matching the patient confirm the admission number on their own (they include the name).
        d = LinkageMatcher.decide(probe(fp, name: "王沐辰", birth: "19680412", adm: "ZY2024001"), vault: v)
        XCTAssertEqual(d.kind, .automatic)
        // Existing rules unchanged: ID conflict → 待归档; two patients with the number → 待归档.
        d = LinkageMatcher.decide(probe(fp, id: idB, name: "王沐辰", adm: "ZY2024001"), vault: v)
        XCTAssertEqual(d.kind, .inbox); XCTAssertTrue(d.contradiction)
        var two = v
        two.register(probe(fp, adm: "ZY2024001"), patientId: "B", studyCode: "CS-0002")
        d = LinkageMatcher.decide(probe(fp, name: "王沐辰", adm: "ZY2024001"), vault: two)
        XCTAssertEqual(d.kind, .inbox); XCTAssertEqual(d.candidates, ["A", "B"])
        // A decision from a table written before the name check still decodes (nameCheck absent → nil).
        let legacy = Data(#"{"kind":"automatic","basis":"admissionNumber","candidates":["A"],"contradiction":false}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(LinkDecision.self, from: legacy).nameCheck)
        let legacyRow = Data(#"{"patientId":"A","studyCode":"CS-0001","medicalRecordNumbers":[],"auxiliary":[],"admissions":[],"registeredAt":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(PatientIdentity.self, from: legacyRow).names)
    }

    func testStayHintShiftsTheAdmissionDay() {
        let fp = IdentityFingerprinter(keys: .generate())
        let v = vault(fp)
        let e1 = Encounter(patientId: "A", admitAt: DayMath.parse("2024-01-10"), dischargeAt: DayMath.parse("2024-01-20"))
        let iv = StayResolver(encounters: [e1], transfers: []).encounters(patientId: "A")
        var p = IdentityProbe(); p.admitDay = "2023-12-12"; p.dischargeDay = "2023-12-20"
        // shift +30 → 2024-01-11, inside the first admission
        XCTAssertEqual(StayHint.place(p, patientId: "A", vault: v, encounters: iv, shiftDays: 30), .existing(encounterId: e1.id, sequence: 1))
        p.admitDay = "2024-05-01"; p.dischargeDay = "2024-05-09"
        XCTAssertEqual(StayHint.place(p, patientId: "A", vault: v, encounters: iv, shiftDays: 30),
                       .createNew(admitAt: DayMath.parse("2024-05-31")!, dischargeAt: DayMath.parse("2024-06-08"), sequence: 2))
        XCTAssertEqual(StayHint.place(IdentityProbe(), patientId: "A", vault: v, encounters: iv, shiftDays: 30), .none)
        // The first admission is still open (no discharge) but carries another admission number: a later record with a
        // new admission number opens admission no. 2 — it is not swallowed by no. 1, and it is numbered after it.
        let open1 = Encounter(patientId: "B", admitAt: DayMath.parse("2024-01-10"))
        let ivB = StayResolver(encounters: [open1], transfers: []).encounters(patientId: "B")
        var vb = v
        var first = IdentityProbe(); first.admissionNumber = "fp-adm-1"
        vb.register(first, patientId: "B", studyCode: "CS-0002", encounterId: open1.id)
        var later = IdentityProbe(); later.admissionNumber = "fp-adm-2"; later.admitDay = "2024-06-01"
        XCTAssertEqual(StayHint.place(later, patientId: "B", vault: vb, encounters: ivB, shiftDays: 0),
                       .createNew(admitAt: DayMath.parse("2024-06-01")!, dischargeAt: nil, sequence: 2))
        later.admissionNumber = "fp-adm-1"
        XCTAssertEqual(StayHint.place(later, patientId: "B", vault: vb, encounters: ivB, shiftDays: 0), .existing(encounterId: open1.id, sequence: 1))
    }

    func testVaultFileIsSealedAndRecoveryNeedsTheCode() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("b12-\(NewID.make())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let keys = MemoryIdentityKeyStore()
        let store = IdentityVaultStore(directory: dir, keyStore: keys)
        let owner = IdentityAdmin(deviceId: "owner", displayName: "负责人", isOwner: true)
        try store.create(projectId: "P1", owner: owner)
        let id = SynthID.make(birth: "19680412", seq: 11, male: true)
        let fp = IdentityFingerprinter(keys: try store.keys(projectId: "P1")).nationalId(id)!
        try store.update(projectId: "P1") { _ = $0.registerNationalId(fp, patientId: "A", studyCode: "CS-0001") }
        let raw = try Data(contentsOf: store.url(projectId: "P1"))
        XCTAssertNil(raw.range(of: Data(fp.utf8))); XCTAssertNil(raw.range(of: Data("CS-0001".utf8)))
        XCTAssertTrue(try store.load(projectId: "P1").isRegistered("A"))

        // Admins: owner + at most two more; the owner cannot be removed.
        try store.update(projectId: "P1") { v in
            try v.addAdmin(IdentityAdmin(deviceId: "m1", displayName: "医生甲", isOwner: false))
            try v.addAdmin(IdentityAdmin(deviceId: "m2", displayName: "医生乙", isOwner: false))
            XCTAssertThrowsError(try v.addAdmin(IdentityAdmin(deviceId: "m3", displayName: "医生丙", isOwner: false)))
            XCTAssertThrowsError(try v.removeAdmin(deviceId: "owner"))
            try v.removeAdmin(deviceId: "m2")
        }

        // Recovery on a new device: file + code.
        let code = IdentityRecovery.makeCode()
        XCTAssertNotNil(IdentityRecovery.normalize(code.lowercased().replacingOccurrences(of: "-", with: " ")))
        let file = try store.makeRecoveryFile(projectId: "P1", code: code)
        XCTAssertNil(file.range(of: Data(fp.utf8)))
        let dir2 = dir.appendingPathComponent("new-phone")
        let store2 = IdentityVaultStore(directory: dir2, keyStore: MemoryIdentityKeyStore())
        XCTAssertThrowsError(try store2.restore(file: file, code: IdentityRecovery.makeCode(), projectId: "P1", me: nil)) {
            XCTAssertEqual($0 as? IdentityVaultError, .badRecoveryCode)
        }
        XCTAssertThrowsError(try store2.restore(file: file, code: code, projectId: "P2", me: nil))
        let restored = try store2.restore(file: file, code: code, projectId: "P1", me: IdentityAdmin(deviceId: "m1", displayName: "医生甲", isOwner: false))
        XCTAssertTrue(restored.isRegistered("A")); XCTAssertEqual(restored.admins.map(\.deviceId), ["owner", "m1"])
        XCTAssertEqual(IdentityFingerprinter(keys: try store2.keys(projectId: "P1")).nationalId(id), fp)
        XCTAssertNotNil(restored.recoveryCodeCreatedAt)

        // Destroy: file and key gone, cannot be loaded.
        store.destroy(projectId: "P1")
        XCTAssertFalse(store.exists(projectId: "P1"))
        XCTAssertThrowsError(try store.load(projectId: "P1"))
        // Another project's key cannot open the file.
        try store.create(projectId: "P3", owner: owner)
        try FileManager.default.copyItem(at: store2.url(projectId: "P1"), to: store.url(projectId: "P1"))
        try keys.write(try store.keys(projectId: "P3"), projectId: "P1")
        XCTAssertThrowsError(try store.load(projectId: "P1")) { XCTAssertEqual($0 as? IdentityVaultError, .damaged) }
    }

    func testMasterTableFingerprintsUseTheDroppedIdColumn() {
        let fp = IdentityFingerprinter(keys: .generate())
        let id = SynthID.make(birth: "19700102", seq: 21, male: false)
        let t = Table(name: "总表", header: ["记录编号", "姓名", "身份证号", "性别", "出生日期", "胸水ADA"],
                      rows: [["R1", "李 子涵", id, "女", "1970-01-02", "35"], ["R2", "赵沐辰", "", "男", "1966-05-06", "12"]])
        let plan = TableImporter.plan(t, fields: [])
        XCTAssertTrue(plan.droppedIdentifierColumns.contains { $0.kind == .nationalId })
        let pts = [Patient(projectId: "P", studyCode: "CS-0001", sourceRecordId: "R1"), Patient(projectId: "P", studyCode: "CS-0002", sourceRecordId: "R2")]
        let probes = IdentityTableLink.probes(plan: plan, patients: pts, fingerprinter: fp, medicalRecordNumberEnabled: false)
        XCTAssertEqual(probes.count, 2)
        XCTAssertEqual(probes[0].1.nationalId, fp.nationalId(id))
        XCTAssertEqual(probes[0].1.auxiliary, fp.auxiliary(name: "李子涵", sex: "女", birthDate: "19700102"))
        XCTAssertNil(probes[1].1.nationalId); XCTAssertNotNil(probes[1].1.auxiliary)
    }
}
