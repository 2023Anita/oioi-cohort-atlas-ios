// OiOi Cohort Atlas · b15 (v5 step 1): app-side glue for 今天 / 待处理 / 修正卡 / patient deep link.
//  • 继续上次: the last patient + variable worked on (per project, this device only, UserDefaults; no patient data
//    beyond the internal ids already in the database);
//  • opening the queue at an item, and the patient page focused on a variable (scroll + highlight + banner);
//  • saving from the 修正卡 with a ~5 s 已保存 · 撤销 bar that puts the value back exactly as it was;
//  • what a card shows: the evidence snippet (document text around the value) and the extraction candidate.

import SwiftUI
import CohortCore
import CohortStore

/// Where the person stopped last time (继续上次).
struct LastWork: Codable, Hashable {
    var patientId: String
    var fieldKey: String?
    var at: Date
}

/// An extraction candidate for a card (purple suggestion): the value, its unit, where it came from.
struct WorkSuggestion: Hashable {
    var value: String
    var unit: String
    var confidence: Double
    var byModel: Bool
    var documentName: String?
}

/// The source text shown on a card.
struct WorkEvidence: Hashable {
    var documentId: String
    var documentName: String
    var page: Int?
    var snippet: EvidenceSnippet
}

extension AppModel {
    /// UI tests only: a forced appearance for screenshots (-CA_SCHEME dark | light); nil = follow the system.
    nonisolated static var uiTestScheme: ColorScheme? {
        guard isUITest else { return nil }
        switch launchValue("-CA_SCHEME") {
        case "dark"?: return .dark
        case "light"?: return .light
        default: return nil
        }
    }

    /// The 修正卡 save window (the user asked for about five seconds).
    nonisolated static let fixUndoSeconds: TimeInterval = 5
    /// b20 (A27): a batch confirmation can be undone for 30 s.
    nonisolated static let batchUndoSeconds: TimeInterval = 30

    // MARK: 继续上次

    private func lastWorkKey(_ projectId: String) -> String { "ca.lastWork.\(projectId)" }

    var lastWork: LastWork? {
        _ = lastWorkRevision
        guard let pid = selectedProjectId, let d = UserDefaults.standard.data(forKey: lastWorkKey(pid)),
              let w = try? JSONDecoder().decode(LastWork.self, from: d), patient(w.patientId) != nil else { return nil }
        return w
    }

    func recordLastWork(patientId: String, fieldKey: String?) {
        guard let pid = selectedProjectId else { return }
        let w = LastWork(patientId: patientId, fieldKey: fieldKey, at: Date())
        if let d = try? JSONEncoder().encode(w) { UserDefaults.standard.set(d, forKey: lastWorkKey(pid)) }
        lastWorkRevision += 1
    }

    // MARK: navigation

    /// 待处理, optionally with one bucket selected and the 修正卡 opened at an item.
    func openInbox(item: String? = nil, bucket: WorkBucket? = nil) {
        inboxBucket = bucket
        inboxOpenItem = item
        section = .inbox
    }

    /// The patient page, scrolled to the focused variable (from 待处理, QC or 缺失).
    func openPatient(_ focus: PatientFocus) {
        patientFocus = focus
        recordLastWork(patientId: focus.patientId, fieldKey: focus.fieldKey)
        if section == .patients {
            pendingDetail = .patient(focus.patientId)
            return
        }
        section = .patients
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            self.pendingDetail = .patient(focus.patientId)
        }
    }

    /// 回到队列 from the patient page.
    func returnToQueue(from focus: PatientFocus) {
        patientFocus = nil
        switch focus.origin {
        case .inbox: openInbox(item: focus.itemId, bucket: inboxBucket)
        case .qc: section = .qc
        case .missing: openInbox(bucket: .missing)
        case .resume: openInbox()
        }
    }

    // MARK: saving from the card

    /// Save a value (or a missing code) for patient × variable; the 已保存 · 撤销 bar puts back exactly what was
    /// there before (or nothing). Returns whether it was stored.
    @discardableResult
    func saveFix(patientId: String, field: FieldDefinition, value: String?, missing: MissingCode?,
                 onUndo: (@MainActor () -> Void)? = nil) -> Bool {
        guard let pid = project?.id else { return false }
        let previous = snapshot?.values.first { $0.patientId == patientId && $0.fieldKey == field.key && $0.instance == 0 && $0.arrayIndex == 0 }
        let before = errorMessage
        perform({ try $0.setValue(projectId: pid, patientId: patientId, fieldKey: field.key, value: value, missing: missing, actor: reviewer) })
        guard errorMessage == before else { return false }
        recordLastWork(patientId: patientId, fieldKey: field.key)
        offerUndo(L("fix.saved"), seconds: Self.fixUndoSeconds, undo: { [weak self] in
            guard let self else { return }
            self.perform({ repo in
                try repo.undoValueEdit(previous: previous, projectId: pid, patientId: patientId, fieldKey: field.key, actor: self.reviewer)
            }, toast: L("undo.restored"))
            onUndo?()
        })
        return true
    }

    func resolveWorkConflict(_ id: String, takeTheirs: Bool) {
        guard let repo = repository else { return }
        do {
            try repo.resolveConflict(id: id, takeIncoming: takeTheirs, me: device, files: files)
            reload(); syncRevision += 1
            toast = L("fix.conflictResolved")
        } catch { errorMessage = SyncText.error(error) }
    }

    // MARK: what a card shows

    // b26: by index (SnapshotLookup, rebuilt with every reload); a stale index falls back to the scan.
    func value(_ id: String) -> FieldValue? {
        guard let s = snapshot else { return nil }
        if let i = lookup?.values[id], s.values.indices.contains(i), s.values[i].id == id { return s.values[i] }
        return s.values.first { $0.id == id }
    }
    func lab(_ id: String) -> LabResult? {
        guard let s = snapshot else { return nil }
        if let i = lookup?.labs[id], s.labs.indices.contains(i), s.labs[i].id == id { return s.labs[i] }
        return s.labs.first { $0.id == id }
    }
    func event(_ id: String) -> ClinicalEvent? { snapshot?.events.first { $0.id == id } }
    func observation(_ id: String) -> ClinicalObservation? {
        guard let s = snapshot else { return nil }
        if let i = lookup?.observations[id], s.observations.indices.contains(i), s.observations[i].id == id { return s.observations[i] }
        return s.observations.first { $0.id == id }
    }

    /// Current baseline value of patient × variable.
    func currentValue(patientId: String, fieldKey: String) -> FieldValue? {
        snapshot?.values.first { $0.patientId == patientId && $0.fieldKey == fieldKey && $0.instance == 0 && $0.arrayIndex == 0 }
    }

    /// The lab result a variable can be taken from for this patient (same lab item): one with a source document first
    /// (its original text can be shown), then confirmed before waiting, then the most confident. nil when the variable
    /// has no lab item or the patient has no such result.
    func candidateLab(patientId: String, field: FieldDefinition) -> LabResult? {
        guard let item = field.labItemId else { return nil }
        // b26: the patient's rows of this item by index (the 缺失 chips ask once per patient).
        let all = snapshot?.labs ?? []
        let rows: [LabResult] = lookup.map { l in (l.labsByPatientItem[patientId + "|\(item)"] ?? []).compactMap { all.indices.contains($0) ? all[$0] : nil } }
            ?? all
        let labs = rows.filter { $0.patientId == patientId && $0.itemId == item && $0.reviewStatus != .rejected }
        func hasText(_ l: LabResult) -> Int { (document(l.sourceDocumentId)?.ocrText.isEmpty == false) ? 1 : 0 }
        return labs.sorted { a, b in
            if hasText(a) != hasText(b) { return hasText(a) > hasText(b) }
            let ca = a.reviewStatus == .pending ? 0 : 1, cb = b.reviewStatus == .pending ? 0 : 1
            if ca != cb { return ca > cb }
            return a.confidence > b.confidence
        }.first
    }

    /// The suggestion for a gap or a waiting value: the extracted value (in the variable's unit when it converts).
    func suggestion(for item: WorkItem) -> WorkSuggestion? {
        switch item.subject {
        case .value(let id):
            guard let v = value(id), let raw = v.value, !raw.isEmpty else { return nil }
            let f = field(v.fieldKey)
            let lab = v.sourceFactId.flatMap { self.lab($0) }
            return WorkSuggestion(value: raw, unit: f?.type == .categorical ? "" : (f?.unit ?? ""), confidence: v.confidence,
                                  byModel: lab?.method == .model || v.origin == .extracted && lab == nil,
                                  documentName: document(v.sourceDocumentId)?.fileName)
        case .gap(let pid, let key):
            guard let f = field(key), let l = candidateLab(patientId: pid, field: f), let x = l.value else { return nil }
            var shown = x, unit = l.unit
            if !f.unit.isEmpty, !l.unit.isEmpty, f.unit != l.unit, let c = Units.convert(x, from: l.unit, to: f.unit, itemId: l.itemId) {
                shown = c; unit = f.unit
            }
            return WorkSuggestion(value: Num.text(shown), unit: unit, confidence: l.confidence, byModel: l.method == .model,
                                  documentName: document(l.sourceDocumentId)?.fileName)
        default:
            return nil
        }
    }

    /// The document text around the value (原文片段), when the item has a source document with text.
    func evidence(for item: WorkItem) -> WorkEvidence? {
        var docId: String?
        var page: Int?
        var needles: [[String]] = []
        switch item.subject {
        case .value(let id):
            guard let v = value(id) else { return nil }
            docId = v.sourceDocumentId
            if let l = v.sourceFactId.flatMap({ lab($0) }) {
                docId = docId ?? l.sourceDocumentId; page = l.sourcePage
                needles = [[l.rawName, l.valueRaw], [l.rawName]]
            }
            if let raw = v.value, !raw.isEmpty { needles.append([raw]) }
        case .lab(let id):
            guard let l = lab(id) else { return nil }
            docId = l.sourceDocumentId; page = l.sourcePage
            needles = [[l.rawName, l.valueRaw], [l.rawName]]
        case .event(let id):
            guard let e = event(id) else { return nil }
            docId = e.sourceDocumentId; page = e.sourcePage
            needles = [[e.rawText], [e.name]]
        case .observation(let id):
            guard let o = observation(id) else { return nil }
            docId = o.sourceDocumentId; page = o.sourcePage
            needles = [[o.valueRaw]]
        case .gap(let pid, let key):
            guard let f = field(key), let l = candidateLab(patientId: pid, field: f) else { return nil }
            docId = l.sourceDocumentId; page = l.sourcePage
            needles = [[l.rawName, l.valueRaw], [l.rawName]]
        default:
            return nil
        }
        guard let d = document(docId), !d.ocrText.isEmpty,
              let s = EvidenceSnippet.find(in: d.ocrText, needles: needles.map { $0.filter { !$0.isEmpty } }) else { return nil }
        return WorkEvidence(documentId: d.id, documentName: d.fileName, page: page, snippet: s)
    }

    /// One line naming a queue item ("DEMO-011 · F1006 胸水 ADA").
    func workTitle(_ item: WorkItem) -> String {
        var parts: [String] = []
        if let p = item.patientId.flatMap({ patient($0) }) { parts.append(p.studyCode) }
        if let k = item.fieldKey, let f = field(k) { parts.append(FieldCodes.label(f)) }
        else {
            switch item.subject {
            case .lab(let id): if let l = lab(id) { parts.append(itemName(l.itemId) == "—" ? l.rawName : itemName(l.itemId)) }
            case .observation(let id): if let o = observation(id) { parts.append(itemName(o.itemId)) }
            case .event(let id): if let e = event(id) { parts.append(e.name.isEmpty ? e.rawText : e.name) }
            // b25: a 同一时间有不同结果 conflict says which item (TEST-0001 · 胸水乳酸脱氢酶).
            case .qcGroup:
                if let l = item.findings.lazy.compactMap({ $0.factId }).compactMap({ self.lab($0) }).first {
                    parts.append(itemName(l.itemId) == "—" ? l.rawName : itemName(l.itemId))
                }
            default: break
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Why the item is in the queue, one short line.
    func workReason(_ item: WorkItem) -> String {
        if let first = item.findings.first { return qcMessage(first) }
        switch item.subject {
        case .value, .lab, .event, .observation:
            return item.confidence.map { LF("work.reason.confidence", Int(($0 * 100).rounded())) } ?? L("work.reason.review")
        case .gap: return L("work.reason.gap")
        case .syncConflict: return L("work.reason.sync")
        default: return L("work.reason.review")
        }
    }

    /// QC finding as a sentence in the in-app language (same as the QC page).
    func qcMessage(_ i: QCIssue) -> String {
        let m = QCExplain.message(i,
                                  fieldLabel: { key in self.field(key).map { FieldCodes.label($0) } ?? key },
                                  codeLabel: { key, code in
                                      guard let c = self.field(key)?.codingTable?.codes.first(where: { $0.code == code }) else { return code }
                                      return AppLanguage.shared.code.hasPrefix("zh") || c.labelEn.isEmpty ? c.label : c.labelEn
                                  },
                                  factKind: { L("qc.fact.\($0)") },
                                  fieldType: { self.field($0)?.type })
        return m.args.isEmpty ? L(m.key) : LFA(m.key, m.args)
    }

    /// A field value as shown (coded values by their label, numbers with the unit).
    func shownValue(_ raw: String, field f: FieldDefinition?) -> String {
        guard let f else { return raw }
        if let code = f.codingTable?.codes.first(where: { $0.code == raw }) {
            return AppLanguage.shared.code.hasPrefix("zh") || code.labelEn.isEmpty ? code.label : code.labelEn
        }
        return f.unit.isEmpty ? raw : raw + " " + f.unit
    }
}
