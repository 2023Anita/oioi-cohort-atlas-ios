// OiOi Cohort Atlas · b16 用这份病历新建患者 (from the 添加病历 result page and from 待归档).
// The record is read again in memory: its ID card number and 住院号 become fingerprints in the identity table (never
// stored as values); the name, sex and birth date it shows are put in front of the person, who checks or corrects them
// before the patient is created (the research database gets only the sex and the birth year; the name and the full
// birth date are kept only as fingerprints). Then every waiting record is decided again: the other admissions cut
// from the same PDF follow, and a later admission with a new 住院号 is found by the ID fingerprint.
// On a device without the identity table the project owner turns it on here (one tap, shown in the sheet).

import SwiftUI
import CohortCore
import CohortStore

struct NewPatientFromRecordSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let documentId: String
    /// b20 (A16): other records of the same bound PDF / folder, filed to the new patient too (一键新建患者并全部归档).
    var alsoFile: [String] = []
    var onDone: () -> Void = {}

    enum Phase { case reading, ready, failed(String), alreadyFiled(String) }
    @State private var phase: Phase = .reading
    /// Memory only; cleared when the sheet goes away.
    @State private var name = ""
    @State private var sex: Sex = .unknown
    @State private var birthDate = ""
    @State private var maskedId: String?
    @State private var maskedAdmission: String?
    @State private var idUnreadable = false
    @State private var enabledTableNow = false
    @State private var siblings = 0
    @State private var working = false

    private var birthValid: Bool { birthDate.isEmpty || IdentityNormalize.birthDate(birthDate) != nil }

    var body: some View {
        NavigationStack {
            Form {
                switch phase {
                case .reading:
                    Section {
                        HStack(spacing: 12) { ProgressView(); Text(L("record.newPatient.reading")).font(Theme.body) }
                    }
                case .failed(let m):
                    Section { Text(m).font(Theme.body).foregroundStyle(Theme.critical).fixedSize(horizontal: false, vertical: true) }
                case .alreadyFiled(let code):
                    Section {
                        Label(LF("record.newPatient.alreadyFiled", code), systemImage: "person.badge.shield.checkmark")
                            .font(Theme.body).foregroundStyle(Theme.success).fixedSize(horizontal: false, vertical: true)
                    }
                case .ready:
                    readyContent
                }
            }
            .canvas()
            .navigationTitle(L("record.newPatient"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.cancel")) { clear(); dismiss() }.accessibilityIdentifier("record.newPatient.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("record.newPatient.confirm")) { create() }
                        .disabled(!isReady || !birthValid || working || model.readOnly)
                        .accessibilityIdentifier("record.newPatient.confirm")
                }
            }
            .task { await prepare() }
            .onDisappear { clear() }
        }
    }

    private var isReady: Bool { if case .ready = phase { return true }; return false }

    @ViewBuilder private var readyContent: some View {
        if enabledTableNow {
            Section {
                Label(L("record.newPatient.tableOn"), systemImage: "lock.shield")
                    .font(Theme.caption).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("record.newPatient.tableOn")
            }
        }
        Section {
            LabeledContent(L("record.newPatient.nationalId")) {
                Text(maskedId ?? (idUnreadable ? L("record.newPatient.idUnreadable") : L("record.newPatient.notFound")))
                    .font(Theme.mono(.body)).foregroundStyle(maskedId == nil ? Theme.caution : Theme.textPrimary)
            }
            .accessibilityIdentifier("record.newPatient.id")
            LabeledContent(L("record.newPatient.admission")) {
                Text(maskedAdmission ?? L("record.newPatient.notFound")).font(Theme.mono(.body))
                    .foregroundStyle(maskedAdmission == nil ? Theme.caution : Theme.textPrimary)
            }
        } header: {
            Text(L("record.newPatient.read.header"))
        } footer: {
            Text(L("record.newPatient.read.footer")).font(Theme.caption)
        }
        Section {
            // b20 (A32): the field says 姓名 beside it (it had no name once filled in).
            LabeledContent(L("patients.add.name")) {
                TextField(L("record.newPatient.name"), text: $name).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("record.newPatient.name")
            }
            Picker(L("patients.sex"), selection: $sex) {
                ForEach([Sex.male, .female, .other, .unknown], id: \.self) { s in Text(L("sex.\(s.rawValue)")).tag(s) }
            }
            .accessibilityIdentifier("record.newPatient.sex")
            LabeledContent(L("record.newPatient.birthDate")) {
                TextField("yyyy-MM-dd", text: $birthDate)
                    .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).font(Theme.mono(.body))
                    .accessibilityIdentifier("record.newPatient.birthDate")
            }
        } header: {
            Text(L("record.newPatient.confirm.header"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !birthValid { Text(L("record.newPatient.badDate")).font(Theme.caption).foregroundStyle(Theme.caution) }
                Text(L("record.newPatient.confirm.footer")).font(Theme.caption)
                if siblings > 0 {
                    Text(LF("record.newPatient.siblings", siblings)).font(Theme.caption).foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("record.newPatient.siblings")
                }
            }
        }
    }

    // MARK: work

    private func prepare() async {
        guard case .reading = phase else { return }
        guard let pid = model.project?.id, let repo = model.repository else { phase = .failed(L("record.newPatient.failed")); return }
        // 1. The identity table on this device (the owner turns it on here).
        if !model.isIdentityAdmin {
            guard model.canEnableIdentity else { phase = .failed(L("record.newPatient.ownerOnly")); return }
            do {
                try IdentityVaults.store.create(projectId: pid, owner: model.myAdminRecord)
                model.identityRevision += 1
                enabledTableNow = true
            } catch {
                phase = .failed(IdentityText.error(error)); return
            }
        }
        guard let linker = model.linker, linker.isActive else { phase = .failed(L("record.newPatient.failed")); return }
        // 2. Segments of bound PDFs imported before the table existed: their groups, from the stored origins.
        let inbox = (try? repo.inboxDocuments(projectId: pid)) ?? []
        var groups = Set<String>()
        for d in inbox { if let o = try? repo.origin(documentId: d.id) { groups.insert(o.groupId) } }
        for g in groups {
            let ids = ((try? repo.origins(groupId: g)) ?? []).map(\.documentId)
            try? linker.rememberSplitGroup(g, documentIds: ids)
        }
        // 3. Fingerprints of every waiting record that has none yet (this one included), then read this one for the sheet.
        LinkageService.resolveInbox(model: model)
        if let d = (try? repo.documents(ids: [documentId]))?.first, let p = d.patientId {
            phase = .alreadyFiled(model.patient(p)?.studyCode ?? "—"); onDone(); return
        }
        guard let doc = (try? repo.documents(ids: [documentId]))?.first, let url = DocumentPipeline.fileURL(doc) else {
            phase = .failed(L("record.newPatient.failed")); return
        }
        let raw: [String]
        do {
            raw = try await Task.detached(priority: .userInitiated) { try DocumentPipeline.readPagesKeepingRaw(pdfURL: url, words: false).2 }.value
        } catch {
            phase = .failed(L("record.newPatient.failed")); return
        }
        var f = IdentityExtractor.extract(lines: raw)
        defer { f.clear() }
        if linker.pending(documentId: documentId) == nil {
            _ = try? linker.link(documentId: documentId, probe: linker.probe(lines: raw), actor: model.reviewer)
        }
        name = f.name ?? ""
        sex = f.sex == "M" ? .male : f.sex == "F" ? .female : .unknown
        birthDate = f.birthDate.map(Self.dashed) ?? ""
        maskedId = f.nationalId.map(Self.mask)
        idUnreadable = f.nationalIdUnreadable
        maskedAdmission = f.admissionNumber.map(Self.mask)
        siblings = ((try? linker.vault())?.splitSiblings(of: documentId) ?? []).filter { id in inbox.contains { $0.id == id } }.count
        phase = .ready
    }

    private func create() {
        guard let linker = model.linker, linker.isActive else { return }
        working = true
        defer { working = false }
        do {
            let n = name.trimmingCharacters(in: .whitespaces)
            let r = try linker.createPatient(forDocument: documentId,
                                             confirmed: .init(name: n.isEmpty ? nil : n, sex: sex,
                                                              birthDate: birthDate.isEmpty ? nil : birthDate),
                                             actor: model.reviewer)
            // b20 (A16): the rest of the group that the identity table did not file by itself.
            var filed = Set(r.alsoFiled)
            if !alsoFile.isEmpty, let repo = model.repository {
                let docs = (try? repo.documents(ids: alsoFile)) ?? []
                for d in docs where d.patientId == nil && d.id != documentId {
                    if (try? linker.confirm(documentId: d.id, patientId: r.patient.id, actor: model.reviewer)) != nil { filed.insert(d.id) }
                }
            }
            model.identityRevision += 1
            model.reload(); model.reloadProjects()
            model.toast = filed.isEmpty ? LF("identity.newPatient.done", r.patient.studyCode)
                                        : LF("record.newPatient.done", r.patient.studyCode, filed.count)
            clear()
            onDone()
            dismiss()
        } catch {
            model.errorMessage = IdentityText.error(error)
        }
    }

    private func clear() { name = ""; birthDate = ""; maskedId = nil; maskedAdmission = nil }

    /// "999999196408170536" → "••••••••••••••0536"; "ZY0418726" → "••••••726".
    static func mask(_ v: String) -> String {
        let keep = v.count >= 12 ? 4 : 3
        return String(repeating: "•", count: max(v.count - keep, 0)) + String(v.suffix(keep))
    }

    /// "19640817" → "1964-08-17".
    static func dashed(_ v: String) -> String {
        let d = v.filter(\.isNumber)
        guard d.count == 8 else { return v }
        let c = Array(d)
        return String(c[0..<4]) + "-" + String(c[4..<6]) + "-" + String(c[6..<8])
    }
}
