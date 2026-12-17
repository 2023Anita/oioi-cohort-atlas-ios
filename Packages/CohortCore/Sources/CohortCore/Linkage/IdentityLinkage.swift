// OiOi Cohort Atlas · b12 identity linkage — 身份对照表 (patient-linkage-proposal.md §11).
//
//  • Fingerprint = HMAC-SHA256 under a key that belongs to one project / department space and lives only in the
//    Keychain of an identity-admin device. Domain-separated per kind ("nid", "mrn", "aux", "adm", "nam"); hex text.
//    No identity value is ever stored — only these fingerprints, inside the encrypted vault file (IdentityVaultStore).
//  • Primary: national ID (GB 11643 check must pass), optional lifelong medical record number (project setting).
//    Auxiliary: name (spaces removed, traditional → simplified) + sex + birth date. Per admission: admission number.
//  • Decision (LinkageMatcher): a primary hit on exactly one patient with nothing contradicting it → automatic;
//    an admission-number hit on exactly one patient → automatic too (user decision 2026-12-14, audit
//    "通过住院号指纹自动归档") when the record's name fingerprint matches the patient's (name check, 2026-12-14 18:13;
//    no name / no stored name / different name → suggestion), unless it disagrees with an ID-card / MRN hit or points to more than one
//    patient → inbox (待归档); a name + sex + birth date hit → suggestion a person must confirm; several candidates
//    or none → inbox. Never automatic on a name, on an ID that failed its check, or when the record contradicts
//    the patient.

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// MARK: - key and fingerprints

/// 256-bit linkage key of one project (HMAC) plus the key that seals the vault file. Kept in the Keychain of an
/// identity-admin device (this device only, not synchronisable) and inside a recovery package; nowhere else.
public struct IdentityKeys: Codable, Sendable, Equatable {
    public var hmacKey: Data
    public var fileKey: Data
    public init(hmacKey: Data, fileKey: Data) { self.hmacKey = hmacKey; self.fileKey = fileKey }
    public static func generate() -> IdentityKeys { IdentityKeys(hmacKey: SyncCrypto.randomKey(), fileKey: SyncCrypto.randomKey()) }
    public var isValid: Bool { hmacKey.count == 32 && fileKey.count == 32 }
}

public enum IdentityFingerprintKind: String, Codable, Sendable, CaseIterable {
    case nationalId = "nid", medicalRecordNumber = "mrn", auxiliary = "aux", admissionNumber = "adm"
    /// Name alone (normalised: spaces / middle dots removed, traditional → simplified). Only used to confirm an
    /// admission-number hit (name check, user decision 2026-12-14 18:13); never a basis for linking on its own.
    case name = "nam"
}

public struct IdentityFingerprinter: Sendable {
    let key: SymmetricKey
    public init(keys: IdentityKeys) { key = SymmetricKey(data: keys.hmacKey) }

    /// HMAC-SHA256(key, "oioi-ca/id/v1|kind|value") as 64 hex characters.
    public func fingerprint(_ kind: IdentityFingerprintKind, _ normalized: String) -> String {
        let mac = HMAC<SyncSHA256>.authenticationCode(for: Data("oioi-ca/id/v1|\(kind.rawValue)|\(normalized)".utf8), using: key)
        return Data(mac).map { String(format: "%02x", $0) }.joined()
    }

    /// Fingerprints of one record's identity fields. The caller clears `fields` right after.
    public func probe(_ f: IdentityFields, medicalRecordNumberEnabled: Bool) -> IdentityProbe {
        var p = IdentityProbe()
        if let id = f.nationalId {
            p.nationalId = fingerprint(.nationalId, id)
            let d = IdentityDemographics(nationalId: id)
            p.derivedSex = d?.sex
            p.derivedBirthYear = d?.birthYear
        }
        p.nationalIdUnreadable = f.nationalId == nil && f.nationalIdUnreadable
        if medicalRecordNumberEnabled, let m = f.medicalRecordNumber { p.medicalRecordNumber = fingerprint(.medicalRecordNumber, m) }
        if let n = f.name, let s = f.sex, let b = f.birthDate { p.auxiliary = fingerprint(.auxiliary, "\(n)|\(s)|\(b)") }
        if let a = f.admissionNumber { p.admissionNumber = fingerprint(.admissionNumber, a) }
        if let n = f.name { p.name = fingerprint(.name, n) }
        p.admitDay = f.admitDay
        p.dischargeDay = f.dischargeDay
        // b19 (proposal C): the name and hospital numbers as read, for the identity-admin device's own screens. They live
        // only inside the encrypted vault file of that device (like the original file names since b13) — never in the
        // research database, an export, a sync package or a backup of the database.
        let display = IdentityDisplay(name: f.name, admissionNumbers: f.admissionNumber.map { [$0] } ?? [],
                                      medicalRecordNumber: f.medicalRecordNumber)
        p.display = display.isEmpty ? nil : display
        return p
    }

    /// Fingerprint of an ID typed by a person (new patient sheet, master table cell). Nil when the check fails.
    public func nationalId(_ raw: String) -> String? { IdentityNormalize.nationalId(raw).map { fingerprint(.nationalId, $0) } }
    public func medicalRecordNumber(_ raw: String) -> String? { IdentityNormalize.hospitalNumber(raw).map { fingerprint(.medicalRecordNumber, $0) } }
    public func admissionNumber(_ raw: String) -> String? { IdentityNormalize.hospitalNumber(raw).map { fingerprint(.admissionNumber, $0) } }
    public func name(_ raw: String) -> String? { IdentityNormalize.name(raw).map { fingerprint(.name, $0) } }
    public func auxiliary(name: String, sex: String, birthDate: String) -> String? {
        guard let n = IdentityNormalize.name(name), let s = IdentityNormalize.sex(sex), let b = IdentityNormalize.birthDate(birthDate) else { return nil }
        return fingerprint(.auxiliary, "\(n)|\(s)|\(b)")
    }
}

/// Fingerprints of one record (no identity values). Admission / discharge days are real dates: they stay inside
/// the vault and are shifted by the patient's offset before they touch the research database.
public struct IdentityProbe: Codable, Sendable, Hashable {
    public var nationalId: String?
    public var nationalIdUnreadable = false
    public var medicalRecordNumber: String?
    public var auxiliary: String?
    public var admissionNumber: String?
    /// Name fingerprint (kind "nam") — confirms an admission-number hit; never links by itself.
    public var name: String?
    public var admitDay: String?
    public var dischargeDay: String?
    /// Sex and birth year read from a valid ID (GB 11643 check passed) — offered when 新建患者 is made from this
    /// record. Never the ID itself.
    public var derivedSex: Sex?
    public var derivedBirthYear: Int?
    /// b19: name / 住院号 / 病案号 as read (vault only; see IdentityDisplay).
    public var display: IdentityDisplay?
    public init() {}
    public var hasAnyFingerprint: Bool { nationalId != nil || medicalRecordNumber != nil || auxiliary != nil || admissionNumber != nil }
    public var fingerprints: [String] { [nationalId, medicalRecordNumber, auxiliary, admissionNumber, name].compactMap { $0 } }
}

/// Sex and birth year encoded in an 18-character resident ID (17th digit odd = male; positions 7–10 = year). Only
/// for an ID whose check character is right; the ID itself is not kept.
public struct IdentityDemographics: Sendable, Hashable {
    public var sex: Sex
    public var birthYear: Int
    public init(sex: Sex, birthYear: Int) { self.sex = sex; self.birthYear = birthYear }

    /// Nil unless `raw` is a valid 18-character ID (check character and birth date).
    public init?(nationalId raw: String) {
        guard let id = IdentityNormalize.nationalId(raw), let b = IdentityNormalize.birthDate(fromNationalId: id),
              let y = Int(b.prefix(4)), let s = IdentityNormalize.sex(fromNationalId: id) else { return nil }
        self.init(sex: s == "M" ? .male : .female, birthYear: y)
    }
}

// MARK: - vault (the 身份对照表 itself)

public struct LinkageSettings: Codable, Sendable, Hashable {
    /// Use the hospital's lifelong medical record number / patient ID as a second primary fingerprint.
    public var medicalRecordNumberEnabled = false
    public init(medicalRecordNumberEnabled: Bool = false) { self.medicalRecordNumberEnabled = medicalRecordNumberEnabled }
}

/// A device that holds the table. The project owner's device is the first; at most two more (§11).
public struct IdentityAdmin: Codable, Sendable, Hashable, Identifiable {
    public var deviceId: String
    public var displayName: String
    public var isOwner: Bool
    public var addedAt: Date
    public var id: String { deviceId }
    public init(deviceId: String, displayName: String, isOwner: Bool, addedAt: Date = Date()) {
        self.deviceId = deviceId; self.displayName = displayName; self.isOwner = isOwner; self.addedAt = addedAt
    }
}

public struct AdmissionPrint: Codable, Sendable, Hashable {
    public var fingerprint: String
    /// The admission (Encounter) it belongs to, once known.
    public var encounterId: String?
    /// b19: the 住院号 as read (vault only), shown on the identity-admin device's patient page per admission.
    public var number: String?
    public init(fingerprint: String, encounterId: String?, number: String? = nil) {
        self.fingerprint = fingerprint; self.encounterId = encounterId; self.number = number
    }
}

/// b19 (proposal C, 优化建议 v2 #3): who a patient is, as read from their records or the master table — kept only in the
/// encrypted 身份对照表 of an identity-admin device, shown there (full by default, masked in privacy mode), never stored in
/// the research database and never exported or synced.
public struct IdentityDisplay: Codable, Sendable, Hashable {
    public var name: String?
    public var admissionNumbers: [String]
    public var medicalRecordNumber: String?

    public init(name: String? = nil, admissionNumbers: [String] = [], medicalRecordNumber: String? = nil) {
        self.name = name; self.admissionNumbers = admissionNumbers; self.medicalRecordNumber = medicalRecordNumber
    }

    public var isEmpty: Bool { name == nil && admissionNumbers.isEmpty && medicalRecordNumber == nil }

    /// Merge what a further record showed (a newer name spelling wins; numbers accumulate in order).
    public func merged(_ o: IdentityDisplay?) -> IdentityDisplay {
        guard let o else { return self }
        var d = self
        if let n = o.name { d.name = n }
        for a in o.admissionNumbers where !d.admissionNumbers.contains(a) { d.admissionNumbers.append(a) }
        if let m = o.medicalRecordNumber { d.medicalRecordNumber = m }
        return d
    }

    /// 张三 → 张*, 欧阳娜娜 → 欧***; Latin names keep the first letter of each part.
    public static func maskName(_ n: String) -> String {
        let chars = Array(n)
        guard let first = chars.first else { return "" }
        if chars.allSatisfy({ $0.isASCII }) {
            return n.split(separator: " ").map { p in (p.first.map(String.init) ?? "") + String(repeating: "*", count: max(1, p.count - 1)) }.joined(separator: " ")
        }
        return String(first) + String(repeating: "*", count: max(1, chars.count - 1))
    }

    /// SY9000777 → ******777 (last three kept).
    public static func maskNumber(_ s: String) -> String {
        let c = Array(s)
        guard c.count > 3 else { return String(repeating: "*", count: c.count) }
        return String(repeating: "*", count: c.count - 3) + String(c.suffix(3))
    }

    /// Search by name or number (an identity-admin device's patient list): case-insensitive containment, spaces ignored.
    public func matches(_ query: String) -> Bool {
        let q = TextNorm.halfWidth(query).filter { !$0.isWhitespace }.lowercased()
        guard !q.isEmpty else { return false }
        let hay = ([name ?? "", medicalRecordNumber ?? ""] + admissionNumbers).map { TextNorm.halfWidth($0).filter { !$0.isWhitespace }.lowercased() }
        let traditional = q.map { String($0) }.joined()
        return hay.contains { $0.contains(q) || $0.contains(traditional) }
    }
}

/// One patient's row: research ID ↔ fingerprints.
public struct PatientIdentity: Codable, Sendable, Hashable {
    public var patientId: String
    public var studyCode: String
    public var nationalId: String?
    public var medicalRecordNumbers: [String] = []
    public var auxiliary: [String] = []
    public var admissions: [AdmissionPrint] = []
    /// Name fingerprints (kind "nam") seen for this patient. Optional so tables written before the name check
    /// still open; nil / empty = no stored name → an admission-number hit without other confirmation stays a suggestion.
    public var names: [String]?
    /// b19: name and numbers as read, for this device's screens (nil for rows registered before b19 or from a typed ID).
    public var display: IdentityDisplay?
    public var registeredAt: Date
    public init(patientId: String, studyCode: String, registeredAt: Date = Date()) {
        self.patientId = patientId; self.studyCode = studyCode; self.registeredAt = registeredAt
    }
    public var hasPrimary: Bool { nationalId != nil || !medicalRecordNumbers.isEmpty }
}

/// What the matcher concluded for a record waiting in the inbox (kept so the inbox can show it and a confirmation
/// can register the record's fingerprints).
public struct PendingLink: Codable, Sendable, Hashable {
    public var documentId: String
    public var probe: IdentityProbe
    public var decision: LinkDecision
    public var at: Date
    public init(documentId: String, probe: IdentityProbe, decision: LinkDecision, at: Date = Date()) {
        self.documentId = documentId; self.probe = probe; self.decision = decision; self.at = at
    }
}

public struct IdentityVault: Codable, Sendable, Hashable {
    public static let currentVersion = 1
    public var version: Int
    public var projectId: String
    public var createdAt: Date
    public var settings: LinkageSettings
    public var admins: [IdentityAdmin]
    public var patients: [String: PatientIdentity]
    public var pending: [String: PendingLink]
    /// Documents already looked at (document id → outcome code), so a synced record is read only once.
    public var processed: [String: String]
    public var recoveryCodeCreatedAt: Date?
    /// b13 (P0-4): document id → the file's original name ("张三_入院记录.pdf"). The research database stores only
    /// 文档类型_日期_序号; the original name lives here, on identity-admin devices, and nowhere else.
    public var originalFileNames: [String: String]?

    public mutating func rememberOriginalName(documentId: String, name: String) {
        var m = originalFileNames ?? [:]
        m[documentId] = name
        originalFileNames = m
    }

    public func originalName(documentId: String) -> String? { originalFileNames?[documentId] }

    /// b16: documents cut out of one bound multi-admission PDF (group id → document ids, in page order). Kept only
    /// on identity-admin devices; once one segment has a patient, the others follow (`IdentityLinker.relinkPending`).
    public var splitGroups: [String: [String]]?

    public mutating func rememberSplitGroup(_ groupId: String, documentIds: [String]) {
        var m = splitGroups ?? [:]
        m[groupId] = documentIds
        splitGroups = m
    }

    /// The other segments of the PDF this document was cut from.
    public func splitSiblings(of documentId: String) -> [String] {
        guard let ids = splitGroups?.values.first(where: { $0.contains(documentId) }) else { return [] }
        return ids.filter { $0 != documentId }
    }

    public init(projectId: String, owner: IdentityAdmin, settings: LinkageSettings = LinkageSettings(), createdAt: Date = Date()) {
        version = Self.currentVersion; self.projectId = projectId; self.createdAt = createdAt; self.settings = settings
        admins = [owner]; patients = [:]; pending = [:]; processed = [:]; recoveryCodeCreatedAt = nil
    }

    public static let maxAdmins = 3

    public func isRegistered(_ patientId: String) -> Bool { patients[patientId]?.hasPrimary == true }
    public func isAdmin(deviceId: String) -> Bool { admins.contains { $0.deviceId == deviceId } }

    public enum AdminError: Error, Equatable, Sendable { case tooMany, ownerCannotBeRemoved }

    public mutating func addAdmin(_ a: IdentityAdmin) throws {
        guard !isAdmin(deviceId: a.deviceId) else { return }
        guard admins.count < Self.maxAdmins else { throw AdminError.tooMany }
        admins.append(a)
    }

    public mutating func removeAdmin(deviceId: String) throws {
        if admins.first(where: { $0.deviceId == deviceId })?.isOwner == true { throw AdminError.ownerCannotBeRemoved }
        admins.removeAll { $0.deviceId == deviceId }
    }

    public struct RegisterResult: Sendable, Hashable {
        /// The record's ID fingerprint differs from the one already registered for this patient (kept as it was).
        public var nationalIdConflict = false
    }

    /// Add a record's fingerprints to a patient after a person or an automatic decision linked it.
    @discardableResult
    public mutating func register(_ probe: IdentityProbe, patientId: String, studyCode: String, encounterId: String? = nil,
                                  at: Date = Date()) -> RegisterResult {
        var r = RegisterResult()
        var row = patients[patientId] ?? PatientIdentity(patientId: patientId, studyCode: studyCode, registeredAt: at)
        row.studyCode = studyCode
        if let n = probe.nationalId {
            if row.nationalId == nil { row.nationalId = n } else if row.nationalId != n { r.nationalIdConflict = true }
        }
        if let m = probe.medicalRecordNumber, !row.medicalRecordNumbers.contains(m) { row.medicalRecordNumbers.append(m) }
        if let a = probe.auxiliary, !row.auxiliary.contains(a) { row.auxiliary.append(a) }
        if let n = probe.name, !(row.names ?? []).contains(n) { row.names = (row.names ?? []) + [n] }
        if let adm = probe.admissionNumber {
            let number = probe.display?.admissionNumbers.first
            if let i = row.admissions.firstIndex(where: { $0.fingerprint == adm }) {
                if row.admissions[i].encounterId == nil { row.admissions[i].encounterId = encounterId }
                if row.admissions[i].number == nil { row.admissions[i].number = number }
            } else {
                row.admissions.append(AdmissionPrint(fingerprint: adm, encounterId: encounterId, number: number))
            }
        }
        if let d = probe.display { row.display = (row.display ?? IdentityDisplay()).merged(d) }
        patients[patientId] = row
        return r
    }

    /// Attach an admission-number fingerprint to an admission (after a new admission was confirmed).
    public mutating func setEncounter(_ encounterId: String, forAdmission fingerprint: String, patientId: String) {
        guard var row = patients[patientId], let i = row.admissions.firstIndex(where: { $0.fingerprint == fingerprint }) else { return }
        row.admissions[i].encounterId = encounterId
        patients[patientId] = row
    }

    /// Register a typed ID for a patient (new patient sheet / master table). False when another patient has it.
    @discardableResult
    public mutating func registerNationalId(_ fingerprint: String, patientId: String, studyCode: String, at: Date = Date()) -> Bool {
        if patients.values.contains(where: { $0.patientId != patientId && $0.nationalId == fingerprint }) { return false }
        var p = IdentityProbe(); p.nationalId = fingerprint
        return !register(p, patientId: patientId, studyCode: studyCode, at: at).nationalIdConflict
    }

    /// A patient was deleted from the research database: drop the row (and its pending suggestions).
    public mutating func forget(patientId: String) {
        patients[patientId] = nil
        for (k, v) in pending where v.decision.candidates.contains(patientId) {
            var v = v
            v.decision = LinkDecision(kind: .inbox, basis: nil, candidates: v.decision.candidates.filter { $0 != patientId }, contradiction: false)
            pending[k] = v
        }
    }

    public var registeredCount: Int { patients.values.filter(\.hasPrimary).count }

    /// b19: who a patient is on this device (nil when nothing was read for them).
    public func display(patientId: String) -> IdentityDisplay? { patients[patientId]?.display }

    /// b19: the 住院号 read for one admission of a patient.
    public func admissionNumber(patientId: String, encounterId: String) -> String? {
        patients[patientId]?.admissions.first { $0.encounterId == encounterId }?.number
    }

    /// b19: patients whose name or number matches (identity-admin search).
    public func search(_ query: String) -> [String] {
        patients.values.filter { $0.display?.matches(query) == true }.map(\.patientId)
    }
}

// MARK: - decision

public enum LinkBasis: String, Codable, Sendable, CaseIterable {
    case nationalId, medicalRecordNumber, admissionNumber, nameSexBirth
    /// b16: another admission cut from the same bound PDF already belongs to the patient, and nothing on this
    /// segment contradicts it (no other ID, name + sex + birth date or admission number of someone else).
    case sameSourceFile
}

public struct LinkDecision: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        /// Link without asking (primary fingerprint, one patient, nothing contradicting).
        case automatic
        /// Show "可能是 CS-xxxx" and wait for a person.
        case suggestion
        /// Several candidates or none: stays in 待归档.
        case inbox
    }
    public var kind: Kind
    public var basis: LinkBasis?
    /// The patient for automatic / suggestion; every candidate for inbox (may be empty).
    public var candidates: [String]
    /// The record disagrees with the matched patient on another fingerprint (shown as a warning).
    public var contradiction: Bool
    /// Why an admission-number hit was not filed automatically by the name check (nil otherwise).
    public var nameCheck: NameCheck?

    /// Name check on an admission-number-only hit (user decision 2026-12-14 18:13).
    public enum NameCheck: String, Codable, Sendable {
        /// The record's name differs from every name stored for the patient (e.g. an OCR-misread 住院号).
        case mismatch
        /// The record carries no readable name.
        case missingOnRecord
        /// No name is stored for the patient yet.
        case missingOnPatient
    }

    public init(kind: Kind, basis: LinkBasis?, candidates: [String], contradiction: Bool, nameCheck: NameCheck? = nil) {
        self.kind = kind; self.basis = basis; self.candidates = candidates; self.contradiction = contradiction; self.nameCheck = nameCheck
    }

    public var patientId: String? { kind == .inbox ? nil : candidates.first }
}

public enum LinkageMatcher {
    /// Decide where one record belongs. Pure: the vault is not changed.
    public static func decide(_ p: IdentityProbe, vault: IdentityVault) -> LinkDecision {
        let rows = Array(vault.patients.values)
        let useMRN = vault.settings.medicalRecordNumberEnabled
        let byId = p.nationalId.map { n in rows.filter { $0.nationalId == n } } ?? []
        let byMRN = (useMRN ? p.medicalRecordNumber : nil).map { m in rows.filter { $0.medicalRecordNumbers.contains(m) } } ?? []
        let primary = Set((byId + byMRN).map(\.patientId))

        /// Another fingerprint of the record says this is not that patient.
        func contradicts(_ row: PatientIdentity) -> Bool {
            if let n = p.nationalId, let rn = row.nationalId, n != rn { return true }
            if useMRN, let m = p.medicalRecordNumber, !row.medicalRecordNumbers.isEmpty, !row.medicalRecordNumbers.contains(m) { return true }
            if let a = p.auxiliary, !row.auxiliary.isEmpty, !row.auxiliary.contains(a) { return true }
            return false
        }

        /// Every patient whose table row carries the record's admission number.
        let byAdmission: Set<String> = p.admissionNumber.map { adm in
            Set(rows.filter { r in r.admissions.contains { $0.fingerprint == adm } }.map(\.patientId))
        } ?? []

        if primary.count > 1 { return LinkDecision(kind: .inbox, basis: nil, candidates: primary.sorted(), contradiction: true) }
        if let pid = primary.first, let row = vault.patients[pid] {
            let basis: LinkBasis = byId.contains { $0.patientId == pid } ? .nationalId : .medicalRecordNumber
            // The admission number belongs to someone else: the ID / MRN and the admission number disagree → 待归档.
            if !byAdmission.isEmpty && byAdmission != [pid] {
                return LinkDecision(kind: .inbox, basis: basis, candidates: byAdmission.union([pid]).sorted(), contradiction: true)
            }
            if contradicts(row) { return LinkDecision(kind: .suggestion, basis: basis, candidates: [pid], contradiction: true) }
            return LinkDecision(kind: .automatic, basis: basis, candidates: [pid], contradiction: false)
        }

        /// Patients this record cannot be: a different valid ID (or MRN) is registered for them.
        func excluded(_ row: PatientIdentity) -> Bool {
            if let n = p.nationalId, let rn = row.nationalId, n != rn { return true }
            if useMRN, let m = p.medicalRecordNumber, !row.medicalRecordNumbers.isEmpty, !row.medicalRecordNumbers.contains(m) { return true }
            return false
        }

        if !byAdmission.isEmpty {
            // 住院号指纹 (user decision 2026-12-14): one patient, no ID-card / MRN disagreement → automatic. The record's
            // ID or MRN belongs to nobody yet but the matched patient has a different one, or several patients carry the
            // number → 待归档. A name + sex + birth date that disagrees with the patient keeps it a warned suggestion.
            let conflicting = byAdmission.contains { vault.patients[$0].map(excluded) ?? false }
            if conflicting {
                return LinkDecision(kind: .inbox, basis: .admissionNumber, candidates: byAdmission.sorted(), contradiction: true)
            }
            if byAdmission.count > 1 {
                return LinkDecision(kind: .inbox, basis: .admissionNumber, candidates: byAdmission.sorted(), contradiction: false)
            }
            if let pid = byAdmission.first, let row = vault.patients[pid] {
                if contradicts(row) { return LinkDecision(kind: .suggestion, basis: .admissionNumber, candidates: [pid], contradiction: true) }
                // Name check (user decision 2026-12-14 18:13): the admission number alone is not trusted. Unless the
                // record's name + sex + birth date match the patient, its name fingerprint must be one stored for the
                // patient; no name on the record, no name stored, or a different name → suggestion with the reason.
                // (An ID on the record that the patient does not have yet confirms nothing, so it does not skip this.)
                let confirmedByNameSexBirth = p.auxiliary.map { row.auxiliary.contains($0) } ?? false
                if !confirmedByNameSexBirth {
                    let stored = row.names ?? []
                    guard let n = p.name else {
                        return LinkDecision(kind: .suggestion, basis: .admissionNumber, candidates: [pid], contradiction: false, nameCheck: .missingOnRecord)
                    }
                    if stored.isEmpty {
                        return LinkDecision(kind: .suggestion, basis: .admissionNumber, candidates: [pid], contradiction: false, nameCheck: .missingOnPatient)
                    }
                    if !stored.contains(n) {
                        return LinkDecision(kind: .suggestion, basis: .admissionNumber, candidates: [pid], contradiction: true, nameCheck: .mismatch)
                    }
                }
                return LinkDecision(kind: .automatic, basis: .admissionNumber, candidates: [pid], contradiction: false)
            }
        }
        if let a = p.auxiliary {
            let hits = rows.filter { $0.auxiliary.contains(a) && !excluded($0) }.map(\.patientId).sorted()
            if hits.count == 1 { return LinkDecision(kind: .suggestion, basis: .nameSexBirth, candidates: hits, contradiction: false) }
            if hits.count > 1 { return LinkDecision(kind: .inbox, basis: .nameSexBirth, candidates: hits, contradiction: false) }
        }
        return LinkDecision(kind: .inbox, basis: nil, candidates: [], contradiction: false)
    }
}

// MARK: - admission placement

/// Where a linked record goes among the patient's admissions.
public enum StayHint: Sendable, Hashable {
    /// The record's admission number belongs to this admission, or its admission day falls inside it.
    case existing(encounterId: String, sequence: Int)
    /// No admission covers the record's admission day: offer to create one (shifted dates), a person confirms.
    case createNew(admitAt: Date, dischargeAt: Date?, sequence: Int)
    /// Nothing to go by (no admission number, no admission day): placed later by the document's own date.
    case none

    /// `encounters` of the patient as stored (shifted); `shiftDays` = the patient's offset (0 when the project
    /// stores dates as read).
    public static func place(_ p: IdentityProbe, patientId: String, vault: IdentityVault, encounters: [EncounterInterval],
                             shiftDays: Int) -> StayHint {
        if let adm = p.admissionNumber, let e = vault.patients[patientId]?.admissions.first(where: { $0.fingerprint == adm })?.encounterId,
           let iv = encounters.first(where: { $0.encounter.id == e }) {
            return .existing(encounterId: e, sequence: iv.sequence)
        }
        guard let ad = p.admitDay.flatMap(DayMath.parse) else { return .none }
        // An admission that already carries another admission number cannot be this record's admission (its end may
        // still be open, which would otherwise swallow every later admission).
        let attached = vault.patients[patientId]?.admissions ?? []
        let candidates = encounters.filter { iv in
            guard let adm = p.admissionNumber else { return true }
            let mine = attached.filter { $0.encounterId == iv.encounter.id }.map(\.fingerprint)
            return mine.isEmpty || mine.contains(adm)
        }
        let admit = DateShift.shift(ad, shiftDays)
        let discharge = p.dischargeDay.flatMap(DayMath.parse).map { DateShift.shift($0, shiftDays) }
        if let iv = candidates.first(where: { iv in
            guard let s = iv.start else { return false }
            let sDay = DayMath.utc.startOfDay(for: s)
            let eDay = iv.end.map { DayMath.utc.startOfDay(for: $0) }
            return admit >= sDay && (eDay.map { admit <= $0 } ?? true)
        }) {
            return .existing(encounterId: iv.encounter.id, sequence: iv.sequence)
        }
        // Numbered among all admissions of the patient (including those that carry another admission number).
        let before = encounters.filter { ($0.start ?? .distantFuture) < admit }.count
        return .createNew(admitAt: admit, dischargeAt: discharge, sequence: before + 1)
    }
}
