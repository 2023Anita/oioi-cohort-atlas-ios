// OiOi Cohort Atlas · b12 identity linkage — fingerprints from an imported master table (导入总表).
// The importer drops identifier columns before anything is stored (Deidentifier.identifierColumns); this reads
// the same table in memory first and turns each row's ID card / MRN / admission number / name + sex + birth date
// into fingerprints for the patient that row became. Cell values are not kept.

import Foundation

public enum IdentityTableLink {
    /// (patient, fingerprints) for each table row that maps to a patient and carries anything to fingerprint.
    public static func probes(plan: ImportPlan, patients: [Patient], fingerprinter: IdentityFingerprinter,
                              medicalRecordNumberEnabled: Bool) -> [(Patient, IdentityProbe)] {
        let t = plan.table
        let keys = t.header.map { TextNorm.key($0) }
        func col(_ hints: [String]) -> Int? {
            keys.firstIndex { k in hints.contains { h in let hk = TextNorm.key(h); return hk.unicodeScalars.allSatisfy(\.isASCII) ? k == hk : k.contains(hk) } }
        }
        let idCol = plan.droppedIdentifierColumns.firstIndex { $0.kind == .nationalId }
            .flatMap { i in t.header.firstIndex(of: plan.droppedIdentifierColumns[i].header) }
        let nameCol = col(["患者姓名", "病人姓名", "姓名", "name", "patientname"])
        let sexCol = col(["性别", "性別", "sex", "gender"])
        let birthCol = col(["出生日期", "出生年月日", "birthdate", "dob"])
        let mrnCol = col(["病案号", "病案號", "患者id", "病人id", "登记号", "mrn"])
        let admCol = col(["住院号", "住院號", "admissionno"])
        let byRecord = Dictionary(patients.map { ($0.sourceRecordId, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [(Patient, IdentityProbe)] = []
        for (r, row) in t.rows.enumerated() {
            func cell(_ c: Int?) -> String? {
                guard let c, c < row.count else { return nil }
                let v = row[c].trimmingCharacters(in: .whitespacesAndNewlines)
                return v.isEmpty ? nil : v
            }
            let recordId = plan.recordIdColumn.map { cell($0) ?? "" } ?? String(r + 1)
            guard !recordId.isEmpty, let patient = byRecord[recordId] else { continue }
            var f = IdentityFields()
            if let raw = cell(idCol) {
                if let id = IdentityNormalize.nationalId(raw) { f.nationalId = id } else if IdentityNormalize.looksLikeNationalId(raw) { f.nationalIdUnreadable = true }
            }
            f.name = cell(nameCol).flatMap(IdentityNormalize.name)
            f.sex = cell(sexCol).flatMap { IdentityNormalize.sex($0) }
            f.birthDate = cell(birthCol).flatMap { IdentityNormalize.birthDate($0) }
            f.medicalRecordNumber = cell(mrnCol).flatMap(IdentityNormalize.hospitalNumber)
            f.admissionNumber = cell(admCol).flatMap(IdentityNormalize.hospitalNumber)
            if let id = f.nationalId {
                if f.birthDate == nil { f.birthDate = IdentityNormalize.birthDate(fromNationalId: id) }
                if f.sex == nil { f.sex = IdentityNormalize.sex(fromNationalId: id) }
            }
            var p = fingerprinter.probe(f, medicalRecordNumberEnabled: medicalRecordNumberEnabled)
            f.clear()
            p.admitDay = nil; p.dischargeDay = nil
            if p.hasAnyFingerprint { out.append((patient, p)) }
        }
        return out
    }
}
