// OiOi Cohort Atlas · b28: delete an uploaded record by swiping it (病历页, and the record rows on a patient's page).
// Like 模板删除 (b27): asks first — the confirmation says how many pending / conflict items and how many confirmed or
// changed values go with it — then the record is hidden for 10 s behind the undo bar and deleted when the window
// closes (CohortRepository.deleteDocumentWithData): the facts and values read from it, the stored original and the
// cached redacted PDF on this device. While it is hidden, 待处理, the badge and 一键抽取's N already leave it out.
// A record still being extracted (queued or running) cannot be deleted: the person waits or cancels first (the
// queue would otherwise save a result for a record that is gone).

import SwiftUI
import CohortCore
import CohortStore

extension AppModel {
    /// Records hidden by a delete waiting in its undo window.
    var pendingDeleteRecordIds: Set<String> {
        guard !pendingDeleteIds.isEmpty else { return [] }
        return Set((snapshot?.documents ?? []).map(\.id).filter { pendingDeleteIds.contains($0) })
    }

    /// Values and facts read from records hidden by a pending delete: 待处理 and its counts leave them out at once.
    func rowsOfPendingRecordDeletes(_ s: ProjectSnapshot) -> Set<String> {
        guard !pendingDeleteIds.isEmpty else { return [] }
        let docs = Set(s.documents.map(\.id).filter { pendingDeleteIds.contains($0) })
        return RecordDeletion.hiddenRows(documentIds: docs, labs: s.labs, events: s.events, observations: s.observations, values: s.values)
    }

    /// The record is queued or being extracted (it cannot be deleted now).
    func recordIsBeingExtracted(_ id: String) -> Bool { extraction.isInWork(id) }

    /// The confirmation for deleting one record (nil when it is gone or this device may not change the project).
    func recordDeleteRequest(_ d: Document, afterConfirm: (() -> Void)? = nil) -> PendingDelete? {
        guard !readOnly, let repo = repository else { return nil }
        let impact = (try? repo.documentDeletionImpact(id: d.id)) ?? DocumentDeletionImpact(documentId: d.id)
        var lines = [L("recordDelete.message.base")]
        if impact.pending + impact.conflicts > 0 { lines.append(LF("recordDelete.message.pending", impact.pending + impact.conflicts)) }
        if impact.decided > 0 { lines.append(LF("recordDelete.message.decided", impact.decided)) }
        if access.shared { lines.append(L("recordDelete.message.shared")) }
        return PendingDelete(title: LF("recordDelete.title", d.fileName), message: lines.joined(separator: "\n"),
                             button: L("recordDelete.button"), entity: "document", entityId: d.id, label: d.fileName,
                             afterConfirm: { [weak self] in
                                 self?.reload()
                                 afterConfirm?()
                             },
                             onUndo: nil) { [weak self] in
            self?.deleteRecordNow(d.id)
        }
    }

    /// The undo window closed: delete the record with its data and its files on this device.
    func deleteRecordNow(_ id: String) {
        guard let repo = repository, !readOnly else { return }
        // Never under a running extraction (it could not have started: the queue skips hidden records).
        if extraction.isInWork(id) { pendingDeleteIds.remove(id); reload(); errorMessage = L("recordDelete.busy.message"); return }
        do {
            guard let del = try repo.deleteDocumentWithData(id: id, actor: reviewer) else { reload(); return }
            let root = (try? StorageLocation.root()) ?? files.root
            _ = OrphanFiles.deleteProjectFiles(del.filePaths, root: root, hashes: del.fileHashes)
            reload()
            reloadProjects()
            toast = LF("recordDelete.done", del.impact.facts, del.impact.values)
            B28Probe.shared.lastDeletion = del
        } catch {
            reload()
            errorMessage = AppErrorText.message(error)
        }
    }
}

/// UI tests (-CA_UITEST_FIXTURE b28): the last delete's numbers and whether the files are gone.
@MainActor final class B28Probe {
    static let shared = B28Probe()
    var lastDeletion: DocumentDeletion?
}

/// 左滑删除 on one record row (病历页 and the patient page). The list owns the confirmation (`confirmDelete`) and the
/// "being extracted" alert, as with 模板删除 (a dialog presented from the list, not from the swiped row).
struct RecordDeleteSwipe: ViewModifier {
    @Environment(AppModel.self) private var model
    let document: Document?
    @Binding var pending: PendingDelete?
    @Binding var busy: Bool
    var afterConfirm: (() -> Void)? = nil

    func body(content: Content) -> some View {
        if let d = document, !model.readOnly {
            content
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // Not `role: .destructive`: that removes the row at once, before the person answered the
                    // confirmation, and the list then lost track of it when the record was hidden (the app quit in
                    // demo-video 51010259108). The button is red by its tint; the row goes only after 删除病历.
                    Button { ask(d) } label: { Label(L("common.delete"), systemImage: "trash") }
                        .accessibilityIdentifier("records.swipeDelete")
                        .tint(Theme.critical)
                }
        } else {
            content
        }
    }

    private func ask(_ d: Document) {
        if model.recordIsBeingExtracted(d.id) { busy = true; return }
        pending = model.recordDeleteRequest(d, afterConfirm: afterConfirm)
    }
}

/// The alert shown when a record still being extracted is swiped.
struct RecordBusyAlert: ViewModifier {
    @Binding var busy: Bool
    func body(content: Content) -> some View {
        content.alert(L("recordDelete.busy.title"), isPresented: $busy) {
            Button(L("common.ok"), role: .cancel) {}
        } message: { Text(L("recordDelete.busy.message")) }
    }
}

extension View {
    func recordDeleteSwipe(_ d: Document?, pending: Binding<PendingDelete?>, busy: Binding<Bool>, afterConfirm: (() -> Void)? = nil) -> some View {
        modifier(RecordDeleteSwipe(document: d, pending: pending, busy: busy, afterConfirm: afterConfirm))
    }
    func recordBusyAlert(_ busy: Binding<Bool>) -> some View { modifier(RecordBusyAlert(busy: busy)) }
}
