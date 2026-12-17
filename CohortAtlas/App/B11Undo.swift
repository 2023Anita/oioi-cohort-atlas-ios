// OiOi Cohort Atlas · b11: 10-second undo for review decisions and confirmed deletes, the 下一步 board values and
// the global-search jump. A delete still asks first (confirmDelete); after the yes the item is hidden at once and
// removed when the undo window closes (or when the app leaves the foreground). Both the confirmed delete and an undo
// are written to the audit trail. An undo of a review decision puts the row back as it was (pending), never confirmed.

import SwiftUI
import CohortCore
import CohortStore

/// What the undo bar at the bottom offers right now.
struct UndoOffer: Identifiable {
    let id = UUID()
    let message: String
    let window: UndoWindow
    /// b15 polish: the 修正卡's short (~5 s) bar shows only 已保存 · 撤销 — a seconds count read wrong in UI-test
    /// screenshots (the tests lengthen the window to 45 s) and is noise for a 5-second window.
    var showsCountdown: Bool = true
    /// Puts things back (review: restore the row; delete: cancel and un-hide).
    let undo: @MainActor () -> Void
    /// Runs when the window closes without an undo (delete: carry it out). nil for review decisions.
    let commit: (@MainActor () -> Void)?
}

extension AppModel {
    var pendingReviewCount: Int {
        guard let s = snapshot else { return 0 }
        // Summed step by step (a single + chain of filtered counts is slow to type-check).
        var n = 0
        n += s.labs.filter { $0.reviewStatus == ReviewStatus.pending }.count
        n += s.events.filter { $0.reviewStatus == ReviewStatus.pending }.count
        n += s.values.filter { $0.reviewStatus == ReviewStatus.pending }.count
        n += s.observations.filter { $0.reviewStatus == ReviewStatus.pending }.count
        return n
    }

    var nextStepBoard: NextStepBoard {
        NextStepBoard(pendingReview: pendingReviewCount, missing: missingStats.map { st in
            var s = st; s.label = field(st.fieldKey)?.displayLabel ?? st.label; return s
        }, lastExportAt: lastExport?.at, changedSinceExport: lastExport?.changedSince ?? false)
    }

    func isPendingDelete(_ id: String?) -> Bool { id.map { pendingDeleteIds.contains($0) } ?? false }

    /// Show an undo bar. A delete still waiting from an earlier offer is carried out first (one bar at a time).
    /// b15: `seconds` shortens the window (the 修正卡's 已保存 · 撤销 bar runs ~5 s); UI tests may still lengthen it.
    func offerUndo(_ message: String, seconds: TimeInterval? = nil, undo: @escaping @MainActor () -> Void,
                   commit: (@MainActor () -> Void)? = nil) {
        finishUndoWindow()
        undoOffer = UndoOffer(message: message, window: UndoWindow(duration: AppModel.undoSeconds(default: seconds)),
                              showsCountdown: seconds == nil, undo: undo, commit: commit)
    }

    /// 10 seconds. UI tests only (-CA_UITEST plus -CA_UNDO_SECONDS n) may lengthen it: on the CI iPad simulator the
    /// checks and the screenshot between 确认 and 撤销 took longer than 10 s and the bar had closed (run 49197561314).
    nonisolated static var undoSeconds: TimeInterval { undoSeconds(default: nil) }

    nonisolated static func undoSeconds(default d: TimeInterval?) -> TimeInterval {
        let args = ProcessInfo.processInfo.arguments
        guard isUITest, let i = args.firstIndex(of: "-CA_UNDO_SECONDS"), i + 1 < args.count,
              let n = Double(args[i + 1]), n > 0 else { return d ?? UndoWindow.seconds }
        return n
    }

    /// The window closed (timer, a newer offer, or the app going to the background): carry out a pending delete.
    func finishUndoWindow(_ id: UUID? = nil) {
        guard let o = undoOffer, id == nil || o.id == id else { return }
        undoOffer = nil
        o.commit?()
    }

    func performUndo() {
        guard let o = undoOffer else { return }
        undoOffer = nil
        o.undo()
    }

    /// A confirmed delete: audited now, hidden now, carried out when the 10-second window closes.
    func scheduleDelete(_ p: PendingDelete) {
        let pid = selectedProjectId
        let entity = p.entity
        let label = p.label.isEmpty ? p.title : p.label
        if let id = p.entityId { pendingDeleteIds.insert(id) }
        if let pid, let id = p.entityId, !entity.isEmpty {
            try? repository?.logDeleteRequested(projectId: p.auditProjectId ?? pid, entity: entity, entityId: id, label: label, actor: reviewer)
        }
        p.afterConfirm?()
        offerUndo(L("undo.deleted"), undo: { [weak self] in
            guard let self else { return }
            if let id = p.entityId { self.pendingDeleteIds.remove(id) }
            if let pid, let id = p.entityId, !entity.isEmpty {
                try? self.repository?.logDeleteUndone(projectId: p.auditProjectId ?? pid, entity: entity, entityId: id, label: label, actor: self.reviewer)
            }
            p.onUndo?()
            self.reload()
            self.toast = L("undo.restored")
        }, commit: { [weak self] in
            p.action()
            if let id = p.entityId { self?.pendingDeleteIds.remove(id) }
        })
    }

    /// A review decision with undo: `previous` holds the rows as they were before (one, or several for 全部确认高置信度).
    /// Returns whether the decision was stored.
    @discardableResult
    func decide(_ previous: [ReviewUndo], message: String, seconds: TimeInterval? = nil,
                onUndo: (@MainActor () -> Void)? = nil, undoable: Bool = true, _ action: (CohortRepository) throws -> Void) -> Bool {
        let before = errorMessage
        perform(action)
        guard errorMessage == before, let pid = project?.id, !previous.isEmpty else { return false }
        // b19 抽检: a spot-check card offers no undo of its own (the batch gets one undo once the check has passed).
        guard undoable else { return true }
        offerUndo(message, seconds: seconds, undo: { [weak self] in
            guard let self else { return }
            self.perform({ repo in
                for p in previous { try repo.undoReview(p, projectId: pid, actor: self.reviewer) }
                try repo.runDerivations(projectId: pid, actor: "rule")
            }, toast: L("undo.restored"))
            onUndo?()
        })
        return true
    }

    /// Global search: open the section, then the item (after the section change has cleared the old selection).
    func jump(to hit: SearchHit) {
        let next: ProjectSection
        let item: DetailSelection
        switch hit.kind {
        case .patient: next = .patients; item = .patient(hit.targetId)
        case .variable: next = .fields; item = .field(hit.targetId)
        case .document: next = .documents; item = .document(hit.targetId)
        }
        section = next
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            self.pendingDetail = item
        }
    }
}

/// The undo bar: message, seconds left, 撤销. Sits above the toast; large text wraps instead of truncating.
struct UndoBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let o = model.undoOffer {
            TimelineView(.periodic(from: o.window.startedAt, by: 1)) { ctx in
                HStack(spacing: 12) {
                    Text(o.message).font(Theme.body).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if o.showsCountdown {
                        Text(LF("undo.secondsLeft", o.window.secondsLeft(at: ctx.date)))
                            .font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                            .accessibilityIdentifier("undo.countdown")
                    }
                    Button(L("undo.action")) { withAnimation { model.performUndo() } }
                        .font(Theme.body.weight(.semibold))
                        .accessibilityIdentifier("undo.button")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: 560)
            .barSurface()
            .padding(.horizontal, 16).padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("undo.bar")
            .task(id: o.id) {
                // Time left, not the full window: the bar is drawn by the content area on iPad, which can be rebuilt
                // (section change) while the window runs.
                let left: TimeInterval = max(0, o.window.deadline.timeIntervalSinceNow)
                try? await Task.sleep(for: .seconds(left))
                // Cancelled = this bar left the screen; the bar that replaces it keeps the window running.
                if Task.isCancelled { return }
                withAnimation { model.finishUndoWindow(o.id) }
            }
        }
    }
}
