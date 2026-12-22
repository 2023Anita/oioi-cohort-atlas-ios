// OiOi Cohort Atlas · b12 app services for the 身份对照表 (patient-linkage-proposal.md §11):
//  • keys in the Keychain (this device only, not synchronisable, only while unlocked);
//  • the table file in Application Support/CohortAtlas/Identity (its own file, Data Protection Complete, no backup);
//  • linking a just-imported record from its raw lines, and linking records that arrived by sync (the stored PDF is
//    read again, in memory) — only on an identity-admin device. Every other device leaves records in 待归档.

import Foundation
import Security
import CohortCore
import CohortStore

/// Linkage keys of each project in the Keychain: …WhenUnlockedThisDeviceOnly, never in iCloud Keychain.
struct KeychainIdentityKeyStore: IdentityKeyStore {
    static let service = "com.oioiacademy.cohortatlas.identity"

    func read(projectId: String) -> IdentityKeys? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                kSecAttrAccount as String: projectId, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(IdentityKeys.self, from: d)
    }

    func write(_ keys: IdentityKeys, projectId: String) throws {
        delete(projectId: projectId)
        let data = try JSONEncoder().encode(keys)
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                  kSecAttrAccount as String: projectId, kSecValueData as String: data,
                                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                  kSecAttrSynchronizable as String: false]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw IdentityVaultError.noKey }
    }

    func delete(projectId: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                kSecAttrAccount as String: projectId]
        SecItemDelete(q as CFDictionary)
    }
}

enum IdentityVaults {
    /// UI tests: a fresh folder and an in-memory key store per launch (nothing left in the simulator's Keychain).
    static let store: IdentityVaultStore = {
        if AppModel.isUITest {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("uitest-identity-\(NewID.make())")
            return IdentityVaultStore(directory: dir, keyStore: MemoryIdentityKeyStore())
        }
        let dir = ((try? StorageLocation.root()) ?? FileManager.default.temporaryDirectory).appendingPathComponent("Identity", isDirectory: true)
        try? StorageLocation.prepare(dir)
        return IdentityVaultStore(directory: dir, keyStore: KeychainIdentityKeyStore())
    }()
}

extension AppModel {
    /// The identity linker of the selected project, whether or not this device holds the table (`isActive`).
    var linker: IdentityLinker? {
        _ = identityRevision
        guard let repo = repository, let pid = selectedProjectId else { return nil }
        return IdentityLinker(repository: repo, vaults: IdentityVaults.store, projectId: pid)
    }

    /// This device holds the table of the selected project (it is an identity admin).
    var isIdentityAdmin: Bool { linker?.isActive == true }

    /// Who may turn the table on: the project owner (a project that is not shared belongs to this device).
    var canEnableIdentity: Bool { !readOnly && (access.role == nil || access.role == .owner) }

    var myAdminRecord: IdentityAdmin {
        IdentityAdmin(deviceId: device.deviceId, displayName: reviewer, isOwner: access.role == nil || access.role == .owner)
    }
}

@MainActor
enum LinkageService {
    /// After a record was stored without a patient: link it on an identity-admin device. The raw lines are dropped
    /// by the caller right after. Nil when this device has no table (the record simply waits in 待归档).
    static func link(documentId: String, rawLines: [String], model: AppModel) -> LinkOutcome? {
        guard let linker = model.linker, linker.isActive else { return nil }
        do {
            let probe = try linker.probe(lines: rawLines)
            let out = try linker.link(documentId: documentId, probe: probe, actor: model.reviewer)
            model.identityRevision += 1
            // b19 (C): say where it was filed — the import summary lets it be changed.
            if out.linked, let pid = out.decision.patientId, let code = model.patient(pid)?.studyCode {
                let who = model.identityName(pid) ?? "—"
                model.toast = LF("identity.autoFiled.named", code, who)
            }
            return out
        } catch {
            model.errorMessage = IdentityText.error(error)
            return nil
        }
    }

    /// Records that reached this identity-admin device by sync (or were imported before the table existed): read each
    /// stored PDF again in memory and link it. Returns how many were linked automatically.
    @discardableResult
    static func resolveInbox(model: AppModel) -> Int {
        guard let linker = model.linker, linker.isActive, !model.readOnly else { return 0 }
        // b29: patients / records a member deleted (this exchange or earlier) lose their identity rows here too.
        _ = try? linker.forgetDeleted()
        var linked = 0
        do {
            for d in try linker.unprocessedInbox() {
                guard let url = DocumentPipeline.fileURL(d), FileManager.default.fileExists(atPath: url.path) else { continue }
                guard let read = try? DocumentPipeline.readPagesKeepingRaw(pdfURL: url, words: false) else { continue }
                let probe = try linker.probe(lines: read.2)
                if try linker.link(documentId: d.id, probe: probe, actor: model.reviewer).linked { linked += 1 }
            }
        } catch {
            model.errorMessage = IdentityText.error(error)
        }
        model.identityRevision += 1
        if linked > 0 {
            model.reload()
            model.toast = LF("identity.autoLinked", linked)
        }
        return linked
    }
}

@MainActor
enum IdentityText {
    static func basis(_ b: LinkBasis?) -> String {
        guard let b else { return L("identity.basis.none") }
        return L("identity.basis.\(b.rawValue)")
    }

    /// "可能是 CS-0012（姓名+性别+出生日期一致）" for a suggestion; candidates for an inbox decision.
    static func suggestion(_ d: LinkDecision, model: AppModel) -> String? {
        let codes = d.candidates.compactMap { model.patient($0)?.studyCode }
        switch d.kind {
        case .automatic: return codes.first.map { linked($0, d.basis) }
        case .suggestion: return codes.first.map { LF("identity.maybe", $0, basis(d.basis)) }
        case .inbox: return codes.isEmpty ? nil : LF("identity.candidates", codes.joined(separator: "、"))
        }
    }

    /// Why an admission-number hit waits for a person (name check, 2026-12-14): name differs / no name on the
    /// record / no name stored for the patient.
    static func nameCheck(_ d: LinkDecision) -> String? {
        switch d.nameCheck {
        case .mismatch: return L("identity.nameCheck.mismatch")
        case .missingOnRecord: return L("identity.nameCheck.missingOnRecord")
        case .missingOnPatient: return L("identity.nameCheck.missingOnPatient")
        case nil: return nil
        }
    }

    /// "已通过身份指纹自动归档到 CS-0001（身份证号一致）"; an admission-number hit says 住院号指纹 (decision 1).
    static func linked(_ code: String, _ b: LinkBasis?) -> String {
        b == .admissionNumber ? LF("identity.linked.admission", code, basis(b)) : LF("identity.linked", code, basis(b))
    }

    /// The audit wording of an automatic link: 通过住院号指纹自动归档 / 通过身份指纹自动归档.
    static func autoFiledBy(_ b: LinkBasis) -> String {
        b == .admissionNumber ? L("identity.autoFiled.admissionNumber") : L("identity.autoFiled.identity")
    }

    static func error(_ e: Error) -> String {
        if let t = e as? IdentityLinker.TypedIdError {
            switch t {
            case .invalidNationalId: return L("identity.error.invalidId")
            case .nationalIdTaken(let code): return LF("identity.error.idTaken", code)
            case .admissionNumberTaken(let code): return LF("identity.error.numberTaken", code)
            case .noIdentifier: return L("patients.add.needIdentifier")
            }
        }
        if let v = e as? IdentityVaultError {
            switch v {
            case .badRecoveryCode: return L("identity.error.badCode")
            case .badRecoveryFile, .wrongProject: return L("identity.error.badFile")
            case .noKey, .noVault: return L("identity.error.noVault")
            case .damaged: return L("identity.error.damaged")
            }
        }
        if let a = e as? IdentityVault.AdminError {
            switch a {
            case .tooMany: return L("identity.error.tooManyAdmins")
            case .ownerCannotBeRemoved: return L("identity.error.ownerAdmin")
            }
        }
        return AppErrorText.message(e)
    }
}
