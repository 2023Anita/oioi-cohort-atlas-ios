// OiOi Cohort Atlas · b12 store: 同一患者多次住院自动归档 (patient-linkage-proposal.md §11).
// IdentityLinker joins the research database (CohortRepository) and the separate identity table
// (IdentityVaultStore) on an identity-admin device:
//   raw lines of a record (memory only) → IdentityExtractor → fingerprints → LinkageMatcher →
//   automatic link (audited without any identity value) | suggestion / inbox kept in the vault for a person.
// Only document → patient links, new patients and confirmed admissions reach the research database (and through
// it the department space's encrypted packages); fingerprints never do. Devices without the table do nothing here:
// their records wait in 待归档 until an identity-admin device has linked them and synced back.

import Foundation
import GRDB
import CohortCore

public enum LinkageAuditNote {
    /// Audit notes carry the basis only, never a value (审计只记方式).
    /// An admission-number hit says so in its own words (user decision 2026-12-14): "通过住院号指纹自动归档".
    public static func auto(_ b: LinkBasis) -> String {
        b == .admissionNumber ? "\(autoPrefix) (\(b.rawValue)) · 通过住院号指纹自动归档" : "\(autoPrefix) (\(b.rawValue)) · 通过身份指纹自动归档"
    }
    public static let autoPrefix = "identity-link auto"
    /// The basis written into an automatic link's note (nil for any other note).
    public static func autoBasis(_ note: String) -> LinkBasis? {
        guard note.hasPrefix(autoPrefix + " ("), let close = note.firstIndex(of: ")") else { return nil }
        return LinkBasis(rawValue: String(note[note.index(note.startIndex, offsetBy: autoPrefix.count + 2)..<close]))
    }
    public static let confirmed = "identity-link confirmed · 人工确认归档"
    public static let newPatient = "identity-link new patient · 新建患者并登记身份指纹"
    public static let newAdmission = "identity-link new admission · 确认新建住院"
}

public struct LinkOutcome: Sendable, Hashable {
    public var documentId: String
    public var decision: LinkDecision
    /// Linked to a patient now (automatic).
    public var linked: Bool
    public var stay: StayHint
    /// The record carried nothing to fingerprint (no ID, MRN, admission number or name + sex + birth date).
    public var noIdentity: Bool
}

public struct IdentityLinker: Sendable {
    public let repository: CohortRepository
    public let vaults: IdentityVaultStore
    public let projectId: String

    public init(repository: CohortRepository, vaults: IdentityVaultStore, projectId: String) {
        self.repository = repository; self.vaults = vaults; self.projectId = projectId
    }

    /// The identity table is on this device (this device is an identity admin for the project).
    public var isActive: Bool { vaults.exists(projectId: projectId) }

    public func vault() throws -> IdentityVault { try vaults.load(projectId: projectId) }

    func fingerprinter() throws -> IdentityFingerprinter { IdentityFingerprinter(keys: try vaults.keys(projectId: projectId)) }

    /// Read and fingerprint one record's identity from its raw lines; the values are dropped before returning.
    public func probe(lines: [String]) throws -> IdentityProbe {
        let v = try vault()
        var fields = IdentityExtractor.extract(lines: lines)
        defer { fields.clear() }
        return try fingerprinter().probe(fields, medicalRecordNumberEnabled: v.settings.medicalRecordNumberEnabled)
    }

    // MARK: link one record

    /// A record already stored without a patient (scrubbed text) and its fingerprints: link it automatically when
    /// the decision allows, otherwise keep the decision for 待归档. Idempotent per document.
    @discardableResult
    public func link(documentId: String, probe: IdentityProbe, actor: String, now: Date = Date()) throws -> LinkOutcome {
        var v = try vault()
        let decision = LinkageMatcher.decide(probe, vault: v)
        let noIdentity = !probe.hasAnyFingerprint
        var outcome = LinkOutcome(documentId: documentId, decision: decision, linked: false, stay: .none, noIdentity: noIdentity)
        guard let doc = try repository.writer.read({ try Document.fetchOne($0, key: documentId) }), doc.patientId == nil else {
            return outcome
        }
        if decision.kind == .automatic, let pid = decision.patientId, let basis = decision.basis,
           let patient = try repository.writer.read({ try Patient.fetchOne($0, key: pid) }) {
            let stay = try stayHint(probe, patient: patient, vault: v)
            let encounterId: String? = { if case .existing(let e, _) = stay { return e }; return nil }()
            try assign(documentId: documentId, patient: patient, encounterId: encounterId, actor: actor, note: LinkageAuditNote.auto(basis))
            v.register(probe, patientId: pid, studyCode: patient.studyCode, encounterId: encounterId, at: now)
            v.pending[documentId] = nil
            if case .createNew = stay { v.pending[documentId] = PendingLink(documentId: documentId, probe: probe, decision: decision, at: now) }
            v.processed[documentId] = "auto"
            try vaults.save(v)
            outcome.linked = true
            outcome.stay = stay
            return outcome
        }
        v.pending[documentId] = PendingLink(documentId: documentId, probe: probe, decision: decision, at: now)
        v.processed[documentId] = decision.kind.rawValue
        try vaults.save(v)
        return outcome
    }

    /// Records of the project that have no patient and have not been looked at on this device yet.
    public func unprocessedInbox() throws -> [Document] {
        let v = try vault()
        return try repository.inboxDocuments(projectId: projectId).filter { v.processed[$0.id] == nil }
    }

    /// The suggestion / candidates kept for an inbox record (nil when none or not an identity admin).
    public func pending(documentId: String) -> PendingLink? { (try? vault())?.pending[documentId] }

    public func pendingAll() -> [String: PendingLink] { (try? vault())?.pending ?? [:] }

    // MARK: a person decides

    /// Link an inbox record to a patient a person chose (confirming the suggestion or choosing someone else) and
    /// register the record's fingerprints for that patient.
    public func confirm(documentId: String, patientId: String, actor: String, now: Date = Date()) throws -> StayHint {
        guard let patient = try repository.writer.read({ try Patient.fetchOne($0, key: patientId) }) else { throw RepositoryError.patientNotFound }
        var v = try vault()
        let probe = v.pending[documentId]?.probe ?? IdentityProbe()
        let stay = try stayHint(probe, patient: patient, vault: v)
        let encounterId: String? = { if case .existing(let e, _) = stay { return e }; return nil }()
        try assign(documentId: documentId, patient: patient, encounterId: encounterId, actor: actor, note: LinkageAuditNote.confirmed)
        v.register(probe, patientId: patientId, studyCode: patient.studyCode, encounterId: encounterId, at: now)
        if case .createNew = stay {
            v.pending[documentId] = PendingLink(documentId: documentId, probe: probe,
                                                decision: LinkDecision(kind: .automatic, basis: nil, candidates: [patientId], contradiction: false), at: now)
        } else {
            v.pending[documentId] = nil
        }
        v.processed[documentId] = "confirmed"
        try vaults.save(v)
        return stay
    }

    /// 新建患者: a new research ID for an inbox record nobody matches; its fingerprints are registered.
    /// Sex and birth year come from the record's ID when it had a valid one (`IdentityProbe.derived…`), unless the
    /// person set them (the new-patient sheet lets them edit both). Only these two derived values are stored.
    @discardableResult
    public func createPatient(forDocument documentId: String, sex: Sex? = nil, birthYear: Int?? = nil, actor: String,
                              now: Date = Date()) throws -> Patient {
        let probe = try vault().pending[documentId]?.probe
        let p = try newPatient(actor: actor, note: LinkageAuditNote.newPatient, sex: sex ?? probe?.derivedSex ?? .unknown,
                               birthYear: birthYear ?? probe?.derivedBirthYear)
        _ = try confirm(documentId: documentId, patientId: p.id, actor: actor, now: now)
        return p
    }

    /// New patient typed by a person, with an optional ID (only its fingerprint is kept). Throws when the ID
    /// fails its check or already belongs to another patient — the patient is then not created.
    public enum TypedIdError: Error, Equatable, Sendable { case invalidNationalId, nationalIdTaken(studyCode: String) }

    /// Sex and birth year: as given (the sheet fills them from the ID and lets the person change them), otherwise
    /// derived from a valid typed ID. The ID itself is kept only as a fingerprint in the table.
    @discardableResult
    public func createPatient(typedNationalId raw: String?, sex: Sex? = nil, birthYear: Int?? = nil, actor: String,
                              now: Date = Date()) throws -> Patient {
        var fp: String?
        var derived: IdentityDemographics?
        if let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let f = try fingerprinter().nationalId(raw) else { throw TypedIdError.invalidNationalId }
            let v = try vault()
            if let other = v.patients.values.first(where: { $0.nationalId == f }) { throw TypedIdError.nationalIdTaken(studyCode: other.studyCode) }
            fp = f
            derived = IdentityDemographics(nationalId: raw)
        }
        let p = try newPatient(actor: actor, note: LinkageAuditNote.newPatient, sex: sex ?? derived?.sex ?? .unknown,
                               birthYear: birthYear ?? derived?.birthYear)
        if let fp { try vaults.update(projectId: projectId) { _ = $0.registerNationalId(fp, patientId: p.id, studyCode: p.studyCode, at: now) } }
        return p
    }

    /// Register a typed ID for an existing patient (patient page). Same checks as above.
    public func registerNationalId(_ raw: String, patientId: String) throws {
        guard let f = try fingerprinter().nationalId(raw) else { throw TypedIdError.invalidNationalId }
        guard let patient = try repository.writer.read({ try Patient.fetchOne($0, key: patientId) }) else { throw RepositoryError.patientNotFound }
        let v = try vault()
        if let other = v.patients.values.first(where: { $0.nationalId == f && $0.patientId != patientId }) {
            throw TypedIdError.nationalIdTaken(studyCode: other.studyCode)
        }
        try vaults.update(projectId: projectId) { _ = $0.registerNationalId(f, patientId: patientId, studyCode: patient.studyCode) }
    }

    /// 身份对照：已登记 / 未登记 (an ID or medical record number fingerprint is registered).
    public func isRegistered(patientId: String) -> Bool { (try? vault())?.isRegistered(patientId) ?? false }

    /// Records filed automatically, newest first (from the audit log: document, research ID, basis — no value).
    /// Shown at the top of 待归档 so a person sees what went where without opening each patient.
    public struct AutoFiled: Sendable, Hashable {
        public var documentId: String
        public var studyCode: String
        public var basis: LinkBasis
        public var at: Date
    }

    public func recentlyAutoFiled(limit: Int = 5) throws -> [AutoFiled] {
        try repository.writer.read { db in
            try AuditEntry.filter(Column("projectId") == projectId && Column("entity") == "document" && Column("field") == "patientId")
                .filter(Column("note").like(LinkageAuditNote.autoPrefix + " (%"))
                .order(Column("at").desc, Column.rowID.desc).limit(limit).fetchAll(db)
        }.compactMap { e in
            LinkageAuditNote.autoBasis(e.note).map { AutoFiled(documentId: e.entityId, studyCode: e.newValue, basis: $0, at: e.at) }
        }
    }

    // MARK: admissions

    /// Records linked to a patient whose admission day is not covered by any admission yet (offer 新建住院).
    public func admissionsToConfirm(patientId: String? = nil) throws -> [(documentId: String, patientId: String, hint: StayHint)] {
        let v = try vault()
        var out: [(String, String, StayHint)] = []
        for (doc, p) in v.pending.sorted(by: { $0.key < $1.key }) where p.decision.kind == .automatic {
            guard let pid = p.decision.patientId, patientId == nil || patientId == pid,
                  let patient = try repository.writer.read({ try Patient.fetchOne($0, key: pid) }) else { continue }
            let h = try stayHint(p.probe, patient: patient, vault: v)
            if case .createNew = h { out.append((doc, pid, h)) }
        }
        return out.map { (documentId: $0.0, patientId: $0.1, hint: $0.2) }
    }

    /// A person confirmed 新建第 N 次住院 for a record: the admission is created with shifted dates (day
    /// precision), the record and its admission number are attached to it.
    @discardableResult
    public func confirmNewAdmission(documentId: String, actor: String) throws -> Encounter? {
        var v = try vault()
        guard let p = v.pending[documentId], let pid = p.decision.patientId,
              let patient = try repository.writer.read({ try Patient.fetchOne($0, key: pid) }) else { return nil }
        guard case .createNew(let admit, let discharge, _) = try stayHint(p.probe, patient: patient, vault: v) else {
            v.pending[documentId] = nil; try vaults.save(v); return nil
        }
        let e = Encounter(patientId: pid, kind: .inpatient, admitAt: admit, dischargeAt: discharge, admitPrecision: .day,
                          dischargePrecision: discharge == nil ? nil : .day, method: .manual)
        try repository.saveEncounter(e, actor: actor)
        try repository.writer.write { db in
            if var d = try Document.fetchOne(db, key: documentId), d.documentDate == nil {
                d.encounterId = e.id
                try d.update(db)
            }
            try AuditEntry(projectId: patient.projectId, actor: actor, action: .create, entity: "encounter", entityId: e.id,
                           note: LinkageAuditNote.newAdmission).insert(db)
            try self.repository.reassign(patientIds: [pid], db: db)
        }
        if let adm = p.probe.admissionNumber { v.setEncounter(e.id, forAdmission: adm, patientId: pid) }
        v.pending[documentId] = nil
        try vaults.save(v)
        return e
    }

    public func dismissAdmission(documentId: String) throws {
        try vaults.update(projectId: projectId) { v in if v.pending[documentId]?.decision.kind == .automatic { v.pending[documentId] = nil } }
    }

    // MARK: master table

    /// 导入总表: register the fingerprints of each imported row (ID column, optional MRN / admission number, name +
    /// sex + birth date) for the patient the row became. The identifier columns are still dropped by the import.
    @discardableResult
    public func registerTable(plan: ImportPlan, result: ImportResult, existing: [Patient], now: Date = Date()) throws -> Int {
        let v = try vault()
        let probes = IdentityTableLink.probes(plan: plan, patients: existing + result.newPatients, fingerprinter: try fingerprinter(),
                                              medicalRecordNumberEnabled: v.settings.medicalRecordNumberEnabled)
        var n = 0
        try vaults.update(projectId: projectId) { v in
            for (p, probe) in probes {
                if let id = probe.nationalId, v.patients.values.contains(where: { $0.nationalId == id && $0.patientId != p.id }) { continue }
                v.register(probe, patientId: p.id, studyCode: p.studyCode, at: now)
                n += 1
            }
        }
        return n
    }

    // MARK: helpers

    func stayHint(_ probe: IdentityProbe, patient: Patient, vault v: IdentityVault) throws -> StayHint {
        let (encs, trs) = try repository.writer.read { db in
            (try Encounter.filter(Column("patientId") == patient.id).fetchAll(db), try Transfer.filter(Column("patientId") == patient.id).fetchAll(db))
        }
        let policy = try repository.writer.read { try Project.fetchOne($0, key: patient.projectId)?.dateShiftPolicy } ?? .applyOnImport
        let resolver = StayResolver(encounters: encs, transfers: trs)
        return StayHint.place(probe, patientId: patient.id, vault: v, encounters: resolver.encounters(patientId: patient.id),
                              shiftDays: policy == .applyOnImport ? patient.dateShiftDays : 0)
    }

    func assign(documentId: String, patient: Patient, encounterId: String?, actor: String, note: String) throws {
        try repository.writer.write { db in
            try self.repository.ensureWritable(db, projectId: patient.projectId)
            guard var d = try Document.fetchOne(db, key: documentId), d.projectId == patient.projectId, d.patientId == nil else { return }
            d.patientId = patient.id
            if let encounterId, d.documentDate == nil { d.encounterId = encounterId }
            try d.update(db)
            try AuditEntry(projectId: d.projectId, actor: actor, action: .update, entity: "document", entityId: d.id,
                           field: "patientId", oldValue: "", newValue: patient.studyCode, note: note).insert(db)
            try self.repository.reassign(patientIds: [patient.id], db: db)
        }
    }

    func newPatient(actor: String, note: String, sex: Sex = .unknown, birthYear: Int? = nil) throws -> Patient {
        let project = try repository.writer.read { try Project.fetchOne($0, key: projectId) }
        let code = try repository.nextStudyCode(projectId: projectId)
        let shift = project?.dateShiftPolicy == .alreadyShifted ? 0 : Deidentifier.dateShift(seed: Deidentifier.randomSeed())
        let p = Patient(projectId: projectId, studyCode: code, sex: sex, birthYear: birthYear, dateShiftDays: shift)
        try repository.addPatient(p, actor: actor)
        return p
    }
}

extension CohortRepository {
    /// 销毁对照表 is recorded in the project's audit log (no value; the table itself is gone).
    public func logIdentityTableDestroyed(projectId: String, actor: String) throws {
        try writer.write { db in
            try AuditEntry(projectId: projectId, actor: actor, action: .delete, entity: "identityTable", entityId: projectId,
                           note: "identity table destroyed · 销毁身份对照表").insert(db)
        }
    }

    /// Patients deleted from the research database lose their identity row (called by the app after a delete).
    public func patientIds(projectId: String) throws -> Set<String> {
        try writer.read { Set(try String.fetchAll($0, sql: "SELECT id FROM patient WHERE projectId = ?", arguments: [projectId])) }
    }
}
