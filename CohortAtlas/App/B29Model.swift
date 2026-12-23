// OiOi Cohort Atlas · b29 (user, 1.0.2 build 25 on the phone, 2026-12-22 22:42):
//   1. 患者页底部的搜索框被底栏挡住 — on iOS 26 an iPhone `.searchable` with no placement goes to the bottom of the
//      screen (the new bottom search toolbar). The app draws its own tab bar over the bottom (b26 overlay), so the
//      「编号、姓名或住院号」field sat behind it, showing through the glass and impossible to tap. Every list search
//      that lives under the tab bar is now pinned under the title instead (`pinnedSearchable`); the sidebar's own
//      search already was.
//   2. 患者删不掉 — there was no way to delete a patient at all (no swipe, no menu, no store call). Now a patient row
//      is deleted by swiping it, the same way as a record (b28): asks first (how many records and how many confirmed
//      or changed values go with them), hidden at once behind a 10-second undo, then deleted with everything stored
//      for them (CohortRepository.deletePatientWithData); their files and the identity row (name, 住院号) on this
//      device go too. Not while one of their records is being extracted. Department members delete them at their
//      next sync; a member who has not heard of it does not bring them back.

import SwiftUI
import CohortCore
import CohortStore

// MARK: 1 — search under the title, never under the tab bar

/// `.searchable` pinned under the navigation title on iPhone (compact width), where the app's own tab bar never
/// covers it. iPad keeps the system placement (its sidebar has no bottom bar).
struct PinnedSearchable: ViewModifier {
    @Binding var text: String
    let prompt: String
    @Environment(\.horizontalSizeClass) private var hSize

    func body(content: Content) -> some View {
        if hSize == .compact {
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
        } else {
            content.searchable(text: $text, prompt: Text(prompt))
        }
    }
}

extension View {
    func pinnedSearchable(text: Binding<String>, prompt: String) -> some View {
        modifier(PinnedSearchable(text: text, prompt: prompt))
    }
}

// MARK: 2 — delete a patient

extension AppModel {
    /// One of the patient's records is queued or being extracted (the patient cannot be deleted now).
    func patientIsBeingExtracted(_ patientId: String) -> Bool {
        let ids = (try? repository?.documentIds(patientId: patientId)) ?? []
        return ids.contains { extraction.isInWork($0) }
    }

    /// The confirmation for deleting one patient (nil when this device may not change the project).
    func patientDeleteRequest(_ p: Patient, afterConfirm: (() -> Void)? = nil) -> PendingDelete? {
        guard !readOnly, let repo = repository else { return nil }
        let impact = (try? repo.patientDeletionImpact(id: p.id)) ?? PatientDeletionImpact(patientId: p.id, studyCode: p.studyCode)
        var lines = [L("patientDelete.message.base")]
        lines.append(LF("patientDelete.message.counts", impact.documents, impact.decided))
        if impact.pending + impact.conflicts > 0 { lines.append(LF("patientDelete.message.pending", impact.pending + impact.conflicts)) }
        if isIdentityAdmin { lines.append(L("patientDelete.message.identity")) }
        if access.shared { lines.append(L("patientDelete.message.shared")) }
        return PendingDelete(title: LF("patientDelete.title", p.studyCode), message: lines.joined(separator: "\n"),
                             button: L("patientDelete.button"), entity: "patient", entityId: p.id, label: p.studyCode,
                             afterConfirm: { [weak self] in
                                 self?.reload()
                                 afterConfirm?()
                             },
                             onUndo: nil) { [weak self] in
            self?.deletePatientNow(p.id)
        }
    }

    /// The undo window closed: delete the patient with everything of theirs, their files and their identity row.
    func deletePatientNow(_ id: String) {
        guard let repo = repository, !readOnly else { return }
        // Never under a running extraction (it could not have started: the queue skips a patient being deleted).
        if patientIsBeingExtracted(id) { pendingDeleteIds.remove(id); reload(); errorMessage = L("patientDelete.busy.message"); return }
        do {
            guard let del = try repo.deletePatientWithData(id: id, actor: reviewer) else { reload(); return }
            let root = (try? StorageLocation.root()) ?? files.root
            _ = OrphanFiles.deleteProjectFiles(del.filePaths, root: root, hashes: del.fileHashes)
            // The name and 住院号 live only in this device's encrypted identity table: they go now.
            if let linker, linker.isActive {
                _ = try? linker.forgetDeleted()
                identityRevision += 1
            }
            pendingDeleteIds.remove(id)
            reload()
            reloadProjects()
            toast = LF("patientDelete.done", del.impact.studyCode, del.impact.documents, del.impact.values)
            B29Probe.shared.lastDeletion = del
        } catch {
            pendingDeleteIds.remove(id)
            reload()
            errorMessage = AppErrorText.message(error)
        }
    }
}

/// UI tests (-CA_UITEST_FIXTURE b29): the last patient delete.
@MainActor final class B29Probe {
    static let shared = B29Probe()
    var lastDeletion: PatientDeletion?
}

/// 左滑删除 on one patient row. The list owns the confirmation (`confirmDelete`) and the "being extracted" alert.
struct PatientDeleteSwipe: ViewModifier {
    @Environment(AppModel.self) private var model
    let patient: Patient
    @Binding var pending: PendingDelete?
    @Binding var busy: Bool
    var afterConfirm: (() -> Void)? = nil

    func body(content: Content) -> some View {
        if !model.readOnly {
            content
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // Not `role: .destructive` (b28: that removes the row before the person answered).
                    Button { ask() } label: { Label(L("common.delete"), systemImage: "trash") }
                        .accessibilityIdentifier("patients.swipeDelete")
                        .tint(Theme.critical)
                }
        } else {
            content
        }
    }

    private func ask() {
        if model.patientIsBeingExtracted(patient.id) { busy = true; return }
        pending = model.patientDeleteRequest(patient, afterConfirm: afterConfirm)
    }
}

struct PatientBusyAlert: ViewModifier {
    @Binding var busy: Bool
    func body(content: Content) -> some View {
        content.alert(L("patientDelete.busy.title"), isPresented: $busy) {
            Button(L("common.ok"), role: .cancel) {}
        } message: { Text(L("patientDelete.busy.message")) }
    }
}

extension View {
    func patientDeleteSwipe(_ p: Patient, pending: Binding<PendingDelete?>, busy: Binding<Bool>, afterConfirm: (() -> Void)? = nil) -> some View {
        modifier(PatientDeleteSwipe(patient: p, pending: pending, busy: busy, afterConfirm: afterConfirm))
    }
    func patientBusyAlert(_ busy: Binding<Bool>) -> some View { modifier(PatientBusyAlert(busy: busy)) }
}
