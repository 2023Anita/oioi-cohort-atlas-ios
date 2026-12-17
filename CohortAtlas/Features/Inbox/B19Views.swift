// OiOi Cohort Atlas · b19 views around the one review queue (proposal-b14-fixes.md A, 优化建议 v2 #1 #2 #5):
//  • PendingReviewBanner: "N 项待核对 →" on the read-only patient page / record page — opens 待处理 narrowed to it;
//  • InboxFilterBar: 只看 DEMO-004 · 显示全部 on 待处理 while it is narrowed;
//  • BatchConfirmSheet: rule-read, located, agreeing items with their highlighted original, confirmed together;
//  • OtherFactsSection: 其他化验 / 未用的观察记录 (not in the main count, each reviewable with the same card) and
//    已排除 observations with who excluded them and 恢复.

import SwiftUI
import CohortCore
import CohortStore

extension AppModel {
    /// Where to look on the original for an item (stored place; nil when the record file is not on this device).
    func sourceTarget(_ item: WorkItem) -> SourceTarget? {
        var docId: String?, page: Int?, box: SourceBox?
        if case .gap(let pid, let key) = item.subject {
            guard let f = field(key), let l = candidateLab(patientId: pid, field: f) else { return nil }
            docId = l.sourceDocumentId; page = l.sourcePage; box = l.sourceBox
        } else if let e = reviewEvidence(item) {
            docId = e.documentId ?? item.documentId; page = e.page; box = e.box
        } else {
            docId = item.documentId
        }
        guard let d = document(docId), let url = DocumentPipeline.fileURL(d), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return SourceTarget(documentId: d.id, url: url, page: page ?? 1, box: box, located: box != nil)
    }
}

/// "N 项待核对 →" (or 本页的值都已核对) with the note that review happens in 待处理.
struct PendingReviewBanner: View {
    @Environment(AppModel.self) private var model
    let filter: WorkFilter
    var showNote = true

    var body: some View {
        let n = model.pendingCount(filter)
        VStack(alignment: .leading, spacing: 6) {
            if n > 0 {
                Button { model.openInbox(filter: filter) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "tray.full").foregroundStyle(Theme.caution)
                        Text(LF("detail.pending", n)).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("detail.pending")
            } else {
                Label(L("detail.pending.none"), systemImage: "checkmark.seal").font(Theme.body).foregroundStyle(Theme.success)
                    .accessibilityIdentifier("detail.pending.none")
            }
            if showNote {
                Text(L("detail.readOnly.note")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}

/// 只看 DEMO-004 · 显示全部 (待处理 narrowed from a patient / record page).
struct InboxFilterBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let f = model.inboxFilter {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(Theme.accent)
                Text(title(f)).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Spacer(minLength: 4)
                Button(L("inbox.filter.clear")) { withAnimation(.snappy) { model.inboxFilter = nil } }
                    .font(Theme.body.weight(.semibold))
                    .accessibilityIdentifier("inbox.filter.clear")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("inbox.filter")
        }
    }

    private func title(_ f: WorkFilter) -> String {
        switch f {
        case .patient(let id):
            let code = model.patient(id)?.studyCode ?? "—"
            let who = model.identityName(id).map { " · " + $0 } ?? ""
            return LF("inbox.filter.patient", code + who)
        case .document:
            return L("inbox.filter.document")
        }
    }
}

/// 一键确认 N 项: entry row on 待处理 (rule-read + located + agreeing items of the shown list).
struct BatchConfirmRow: View {
    @Environment(AppModel.self) private var model
    let open: () -> Void

    var body: some View {
        let n = model.batchItems.count
        if n > 0 {
            Button(action: open) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.rectangle.stack").font(.title3).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(LF("batch.title", n)).font(Theme.headline).foregroundStyle(Theme.textPrimary)
                        Text(L("batch.subtitle")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        let rest = model.shownQueue.review.count - n
                        if rest > 0 {
                            Text(LF("batch.oneByOne", rest)).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textTertiary).padding(.top, 4)
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
            .accessibilityIdentifier("batch.open")
        }
    }
}

/// The batch: each item with its highlighted original (thumbnail), value and source; untick to leave it for one-by-one.
struct BatchConfirmSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let items: [WorkItem]
    @State private var chosen: Set<String> = []
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        row(item).accessibilityIdentifier("batch.item.\(i)")
                    }
                } footer: {
                    Text(L("batch.sheet.footer"))
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L("batch.sheet.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() }.accessibilityIdentifier("batch.cancel") }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    let pick = items.filter { chosen.contains($0.id) }
                    if model.confirmBatch(pick) { dismiss() }
                } label: { Text(LF("batch.confirm", chosen.count)).frame(maxWidth: .infinity) }
                    .buttonStyle(.primary)
                    .disabled(chosen.isEmpty)
                    .editAction()
                    .accessibilityIdentifier("batch.confirm")
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.bar)
            }
            .onAppear { if !loaded { chosen = Set(items.map(\.id)); loaded = true } }
        }
    }

    private func row(_ item: WorkItem) -> some View {
        let on = chosen.contains(item.id)
        let e = model.reviewEvidence(item)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if on { chosen.remove(item.id) } else { chosen.insert(item.id) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Theme.accent : Theme.textTertiary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.workTitle(item)).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                        if let e {
                            Text(e.value + (e.unit.isEmpty ? "" : " " + e.unit)).font(.system(.subheadline, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(Theme.textPrimary)
                        }
                    }
                    Spacer(minLength: 4)
                    if let e { SourceTagPill(tag: e.tag, confidence: e.confidence) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
            if let t = model.sourceTarget(item) {
                SourceCropView(target: t, compact: true)
            }
        }
        .padding(.vertical, 4)
    }
}

/// 其他化验 · 未用的观察记录 · 已排除 (audit lists; the main count leaves them out).
struct OtherFactsSection: View {
    @Environment(AppModel.self) private var model
    let open: (WorkItem, [WorkItem]) -> Void
    @State private var labsOpen = false
    @State private var obsOpen = false
    @State private var excludedOpen = false

    var body: some View {
        let q = model.shownQueue
        let excluded = excludedObservations
        if !q.otherLabs.isEmpty || !q.unusedObservations.isEmpty || !excluded.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !q.otherLabs.isEmpty {
                    group(L("inbox.otherLabs"), footer: L("inbox.otherLabs.footer"), items: q.otherLabs, isOpen: $labsOpen, id: "otherLabs")
                }
                if !q.unusedObservations.isEmpty {
                    group(L("inbox.unusedObs"), footer: L("inbox.unusedObs.footer"), items: q.unusedObservations, isOpen: $obsOpen, id: "unusedObs")
                }
                if !excluded.isEmpty {
                    DisclosureGroup(isExpanded: $excludedOpen) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(excluded) { o in
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(observationTitle(o)).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(2)
                                        Text(model.exclusionText(o)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                    }
                                    Spacer(minLength: 4)
                                    Button(L("obs.restore")) { model.restoreObservation(o.id) }
                                        .font(Theme.caption.weight(.semibold))
                                        .buttonStyle(.borderless)
                                        .editAction()
                                        .accessibilityIdentifier("obs.restore.\(o.id)")
                                }
                                .padding(.vertical, 8)
                            }
                        }
                    } label: {
                        Text(LF("inbox.excludedObs", excluded.count)).font(Theme.headline).foregroundStyle(Theme.textSecondary)
                    }
                    .tint(Theme.textSecondary)
                    .padding(14)
                    .card(padding: 0)
                    .accessibilityIdentifier("inbox.excludedObs")
                }
            }
        }
    }

    private var excludedObservations: [ClinicalObservation] {
        let all = (model.snapshot?.observations ?? []).filter { $0.reviewStatus == .rejected }
        switch model.inboxFilter {
        case .patient(let p)?: return all.filter { $0.patientId == p }
        case .document(let d)?: return all.filter { $0.sourceDocumentId == d }
        case nil: return all
        }
    }

    private func observationTitle(_ o: ClinicalObservation) -> String {
        let code = model.patient(o.patientId)?.studyCode ?? ""
        let name = model.itemName(o.itemId)
        return [code, name, o.valueRaw + (o.unit.isEmpty ? "" : " " + o.unit)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func group(_ title: String, footer: String, items: [WorkItem], isOpen: Binding<Bool>, id: String) -> some View {
        DisclosureGroup(isExpanded: isOpen) {
            VStack(alignment: .leading, spacing: 0) {
                Text(footer).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
                ForEach(Array(items.prefix(200).enumerated()), id: \.element.id) { i, item in
                    Button { open(item, items) } label: {
                        HStack {
                            Text(model.workTitle(item)).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(2)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textTertiary)
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("inbox.\(id).\(i)")
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title).font(Theme.headline).foregroundStyle(Theme.textSecondary)
                Text("\(items.count)").font(Theme.headline).monospacedDigit().foregroundStyle(Theme.textTertiary)
            }
        }
        .tint(Theme.textSecondary)
        .padding(14)
        .card(padding: 0)
        .accessibilityIdentifier("inbox.\(id)")
    }
}
