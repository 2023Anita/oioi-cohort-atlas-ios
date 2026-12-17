// OiOi Cohort Atlas · review: original page on the left, extracted values on the right, lowest confidence
// first; one tap to accept, edit or mark missing / reject. Every decision is written to the audit log.

import SwiftUI
import CohortCore
import CohortStore

struct ReviewQueueView: View {
    @Environment(AppModel.self) private var model
    @Binding var detail: DetailSelection?
    @Binding var columns: NavigationSplitViewVisibility

    private var selectionBinding: Binding<String?> {
        Binding<String?>(get: {
            if case .document(let id) = detail { return id }
            return nil
        }, set: { (v: String?) in detail = v.map(DetailSelection.document) })
    }

    private func isSelected(_ id: String) -> Bool {
        if case .document(let d) = detail { return d == id }
        return false
    }

    private func toggleFocus() {
        let on: Bool = !model.reviewFocus
        withAnimation {
            model.reviewFocus = on
            columns = on ? .detailOnly : .all
        }
    }

    var body: some View {
        let docs: [Document] = model.snapshot?.documents ?? []
        let pendingByDoc = Dictionary(grouping: model.pendingLabs, by: { $0.sourceDocumentId ?? "" })
        let eventsByDoc = Dictionary(grouping: model.pendingEvents, by: { $0.sourceDocumentId ?? "" })
        let valuesByDoc = Dictionary(grouping: (model.snapshot?.values ?? []).filter { $0.reviewStatus == .pending }, by: { $0.sourceDocumentId ?? "" })
        let obsByDoc = Dictionary(grouping: (model.snapshot?.observations ?? []).filter { $0.reviewStatus == .pending }, by: { $0.sourceDocumentId ?? "" })
        let queue: [Document] = docs.filter { (d: Document) -> Bool in
            let a: Int = pendingByDoc[d.id]?.count ?? 0
            let b: Int = eventsByDoc[d.id]?.count ?? 0
            let c: Int = valuesByDoc[d.id]?.count ?? 0
            let e: Int = obsByDoc[d.id]?.count ?? 0
            return a + b + c + e > 0
        }
        // Pending values with no source document (imported tables, demo data) have no page to review against;
        // say so instead of "nothing to review" while the overview counts them (b8).
        let docIds = Set(docs.map(\.id))
        let orphanCount: Int = model.pendingLabs.filter { !docIds.contains($0.sourceDocumentId ?? "") }.count
            + model.pendingEvents.filter { !docIds.contains($0.sourceDocumentId ?? "") }.count
        List(selection: selectionBinding) {
            if orphanCount > 0 {
                Button { model.section = .qc } label: {
                    Label(LF("review.noSource", orphanCount), systemImage: "tablecells.badge.ellipsis")
                        .font(Theme.body).foregroundStyle(Theme.textPrimary)
                }
                .accessibilityIdentifier("review.noSource")
            }
            if queue.isEmpty && orphanCount == 0 {
                EmptyStateView(symbol: "checkmark.seal", title: L("review.empty.title"), message: L("review.empty.message"),
                               actionTitle: L("review.empty.action"), actionId: "empty.toDocuments") { model.section = .documents }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
            ForEach(queue) { d in
                let labs = pendingByDoc[d.id] ?? []
                let nEvents: Int = eventsByDoc[d.id]?.count ?? 0
                let nValues: Int = valuesByDoc[d.id]?.count ?? 0
                let nObs: Int = obsByDoc[d.id]?.count ?? 0
                let n: Int = labs.count + nEvents + nValues + nObs
                let threshold: Double = model.snapshot?.settings.qc.lowConfidence ?? 0.8
                let low: Int = labs.filter { $0.confidence < threshold }.count
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(d.fileName).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 6) {
                            if let p = d.patientId.flatMap({ model.patient($0) }) {
                                Text(p.studyCode).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                            }
                            Text(LF("review.items", n)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    Spacer()
                    if low > 0 { Pill(text: LF("review.lowCount", low), tint: Theme.caution) }
                }
                .tag(d.id)
                // b11 fix: iPad painted the selected row in the dark accent, so the research ID / item count line
                // could not be read. Own row background: soft accent when selected (same as the 待归档 inbox).
                .selectableRowBackground(isSelected(d.id))
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("section.review"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    toggleFocus()
                } label: { Image(systemName: model.reviewFocus ? "sidebar.left" : "arrow.up.left.and.arrow.down.right") }
                .accessibilityLabel(L("review.focus"))
            }
        }
    }
}

/// One document under review.
struct ReviewWorkspace: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.dynamicTypeSize) private var typeSize
    let documentId: String
    @State private var focused: Focus?
    @State private var editingLab: LabResult?
    @State private var showOriginal = false
    @State private var datingDocument: Document?
    @State private var narrowSide = false
    @State private var addingLab: LabResult?
    @State private var addingEvent = false
    nonisolated static let sideBySideWidth: CGFloat = 760

    enum Focus: Hashable {
        case lab(String), event(String), value(String), observation(String)
        var key: String {
            switch self {
            case .lab(let i): "lab:" + i
            case .event(let i): "event:" + i
            case .value(let i): "value:" + i
            case .observation(let i): "obs:" + i
            }
        }
    }

    /// The original opens as a sheet (iPhone, or an iPad column too narrow for side by side).
    private var usesSheet: Bool { hSize != .regular || narrowSide }

    var body: some View {
        if let doc = model.document(documentId), let url = DocumentPipeline.fileURL(doc) {
            let labs = (model.snapshot?.labs ?? []).filter { $0.sourceDocumentId == doc.id }
                .sorted { ($0.reviewStatus == .pending ? 0 : 1, $0.confidence) < ($1.reviewStatus == .pending ? 0 : 1, $1.confidence) }
            let events = (model.snapshot?.events ?? []).filter { $0.sourceDocumentId == doc.id }
            let values = (model.snapshot?.values ?? []).filter { $0.sourceDocumentId == doc.id && $0.origin == .extracted }
            let observations = (model.snapshot?.observations ?? []).filter { $0.sourceDocumentId == doc.id }
            let specimens = (model.snapshot?.specimens ?? []).filter { $0.sourceDocumentId == doc.id }
            let focusLab = labs.first { if case .lab(let id) = focused { $0.id == id } else { false } }
            let focusEvent = events.first { if case .event(let id) = focused { $0.id == id } else { false } }
            let focusPage = focusLab?.sourcePage ?? focusEvent?.sourcePage ?? 1
            let focusBox = focusLab?.sourceBox ?? focusEvent?.sourceBox
            // b16: a segment cut from a bound PDF shows where the page sits in the original file.
            let origin = try? model.repository?.origin(documentId: doc.id)
            // Side by side only when the column is wide enough for a readable page next to the 400 pt list
            // (iPad landscape with all three columns leaves ~550 pt: the page shrank to a thumbnail).
            GeometryReader { geo in
                if hSize == .regular && geo.size.width >= Self.sideBySideWidth {
                    HStack(spacing: 0) {
                        PDFPageView(url: url, page: focusPage, highlight: focusBox)
                            .frame(maxWidth: .infinity)
                            .overlay(alignment: .topLeading) { OriginalPageBadge(origin: origin, page: focusPage) }
                        Divider()
                        facts(doc: doc, specimens: specimens, labs: labs, observations: observations, events: events, values: values).frame(width: 400)
                    }
                } else {
                    facts(doc: doc, specimens: specimens, labs: labs, observations: observations, events: events, values: values)
                        .sheet(isPresented: $showOriginal) {
                            PDFPageView(url: url, page: focusPage, highlight: focusBox)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .overlay(alignment: .topLeading) { OriginalPageBadge(origin: origin, page: focusPage) }
                                .ignoresSafeArea(edges: .bottom)
                                .presentationDetents([.large, .medium])
                                .presentationDragIndicator(.visible)
                        }
                }
            }
            .onGeometryChange(for: Bool.self) { $0.size.width >= Self.sideBySideWidth } action: { narrowSide = !$0 }
            .navigationTitle(doc.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if usesSheet {
                    ToolbarItem(placement: .primaryAction) {
                        Button(L("review.showOriginal")) { showOriginal = true }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(L("review.addMissedLab"), systemImage: "testtube.2") {
                            addingLab = LabResult(patientId: doc.patientId ?? "", specimenId: specimens.first?.id, rawName: "",
                                                  sampledAt: specimens.first?.collectedAt, reportedAt: specimens.first?.reportedAt,
                                                  sourceDocumentId: doc.id, sourcePage: focusPage, method: .manual, reviewStatus: .accepted)
                        }
                        Button(L("review.addMissedEvent"), systemImage: "text.badge.plus") { addingEvent = true }
                    } label: { Label(L("review.addMissed"), systemImage: "plus.circle") }
                        .disabled(doc.patientId == nil)
                        .editAction()
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(L("review.acceptAllHigh")) { acceptAllHigh(labs) }
                        .disabled(!labs.contains { $0.reviewStatus == .pending && $0.confidence >= (model.snapshot?.settings.qc.lowConfidence ?? 0.8) })
                        .editAction()
                }
            }
            .sheet(item: $editingLab) { l in LabEditor(lab: l).appLanguage().presentationDetents([.medium, .large]) }
            .sheet(item: $addingLab) { l in LabEditor(lab: l, isNew: true).appLanguage().presentationDetents([.large]) }
            .sheet(isPresented: $addingEvent) { MissedEventEditor(document: doc).appLanguage().presentationDetents([.medium, .large]) }
            .sheet(item: $datingDocument) { d in DocumentDateEditor(document: d).appLanguage().presentationDetents([.medium]) }
        } else {
            EmptyStateView(symbol: "doc", title: L("detail.empty.title"), message: "")
        }
    }

    @ViewBuilder private func facts(doc: Document, specimens: [Specimen], labs: [LabResult], observations: [ClinicalObservation],
                                    events: [ClinicalEvent], values: [FieldValue]) -> some View {
        let order = Self.order(labs: labs, observations: observations, values: values, events: events)
        let pending = Self.pending(labs: labs, observations: observations, values: values, events: events)
        ScrollViewReader { proxy in
        List {
            // b19 (A): "N 项待核对 →" opens 待处理 narrowed to this record (the same 核对卡 with the original).
            if !pending.isEmpty {
                Section { PendingReviewBanner(filter: .document(doc.id), showNote: false) }
            }
            if pending.isEmpty && !order.isEmpty {
                // b11: this document is done — offer the next one in the queue (never opened by itself).
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(L("review.docDone"), systemImage: "checkmark.seal").font(Theme.body).foregroundStyle(Theme.success)
                            .fixedSize(horizontal: false, vertical: true)
                        if let next = nextDocumentId(after: doc.id) {
                            Button(L("review.nextDocument")) { model.pendingDetail = .document(next) }
                                .buttonStyle(.secondary)
                                .accessibilityIdentifier("review.nextDocument")
                        }
                    }
                    .accessibilityElement(children: .contain)   // keep review.nextDocument reachable under the container id
                    .accessibilityIdentifier("review.docDone")
                }
            }
            Section(L("review.document")) {
                DocumentProvenanceRows(doc: doc)
                Button { datingDocument = doc } label: {
                    KeyValueRow(key: L("documents.clinicalDate"),
                                value: doc.documentDate.map { DayMath.iso($0, precision: doc.documentDatePrecision) } ?? L("documents.clinicalDate.none"), mono: true)
                }
                .buttonStyle(.plain)
                if model.project?.dateShiftPolicy == .applyOnImport, let p = doc.patientId.flatMap({ model.patient($0) }), p.dateShiftDays != 0 {
                    KeyValueRow(key: L("review.dateShift"), value: LF("review.dateShift.days", p.dateShiftDays), mono: true,
                                note: L("review.dateShift.note"))
                }
                ForEach(specimens) { sp in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(L("specimen.\(sp.type.rawValue)")).font(Theme.body)
                            if sp.priority == .stat { Pill(text: L("priority.stat"), tint: Theme.critical) }
                            Spacer()
                            if !sp.reportNo.isEmpty { MonoText(text: sp.reportNo, style: .caption) }
                        }
                        Text([sp.collectedAt.map { LF("specimen.collected", DayMath.iso($0, precision: sp.collectedPrecision)) },
                              sp.reportedAt.map { LF("specimen.reported", DayMath.iso($0, precision: sp.reportedPrecision)) },
                              sp.orderDept.isEmpty ? nil : sp.orderDept].compactMap { $0 }.joined(separator: " · "))
                            .font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            if !labs.isEmpty {
                Section(L("review.labs")) {
                    ForEach(labs) { l in labRow(l) }
                }
            }
            if !observations.isEmpty {
                Section(L("review.observations")) {
                    ForEach(observations) { o in observationRow(o) }
                }
            }
            if !values.isEmpty {
                Section(L("review.fields")) {
                    ForEach(values) { v in valueRow(v) }
                }
            }
            if !events.isEmpty {
                Section(L("review.events")) {
                    ForEach(events) { e in eventRow(e) }
                }
            }
            Section { ResearchNotice(compact: true).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
        }
        .listStyle(.insetGrouped)
        .canvas()
        .onChange(of: focused) { _, f in
            if let f { withAnimation { proxy.scrollTo(f, anchor: .center) } }
        }
        .background { keyboardShortcuts(order: order, pending: pending, labs: labs, observations: observations, values: values, events: events) }
        }
    }

    // MARK: b11 — order, auto-advance, keyboard

    /// Items of this document in the order they are shown.
    /// (Built step by step: one long `+` chain of mapped arrays did not type-check in time, CI run 49188932542.)
    static func order(labs: [LabResult], observations: [ClinicalObservation], values: [FieldValue], events: [ClinicalEvent]) -> [Focus] {
        var out: [Focus] = []
        var capacity: Int = labs.count
        capacity += observations.count
        capacity += values.count
        capacity += events.count
        out.reserveCapacity(capacity)
        for l in labs { out.append(Focus.lab(l.id)) }
        for o in observations { out.append(Focus.observation(o.id)) }
        for v in values { out.append(Focus.value(v.id)) }
        for e in events { out.append(Focus.event(e.id)) }
        return out
    }

    static func pending(labs: [LabResult], observations: [ClinicalObservation], values: [FieldValue], events: [ClinicalEvent]) -> Set<Focus> {
        var out = Set<Focus>()
        for l in labs where l.reviewStatus == ReviewStatus.pending { out.insert(Focus.lab(l.id)) }
        for o in observations where o.reviewStatus == ReviewStatus.pending { out.insert(Focus.observation(o.id)) }
        for v in values where v.reviewStatus == ReviewStatus.pending { out.insert(Focus.value(v.id)) }
        for e in events where e.reviewStatus == ReviewStatus.pending { out.insert(Focus.event(e.id)) }
        return out
    }

    /// After a decision on `item`: focus the next item still waiting (ReviewNavigator), so the reviewer goes on
    /// without scrolling. Focus only moves; nothing is decided for the next item.
    private func advance(from item: Focus) {
        guard let s = model.snapshot else { return }
        let labs: [LabResult] = s.labs.filter { $0.sourceDocumentId == documentId }.sorted { (a: LabResult, b: LabResult) -> Bool in
            let ra: Int = a.reviewStatus == ReviewStatus.pending ? 0 : 1
            let rb: Int = b.reviewStatus == ReviewStatus.pending ? 0 : 1
            if ra != rb { return ra < rb }
            return a.confidence < b.confidence
        }
        let obs = s.observations.filter { $0.sourceDocumentId == documentId }
        let vals = s.values.filter { $0.sourceDocumentId == documentId && $0.origin == .extracted }
        let evs = s.events.filter { $0.sourceDocumentId == documentId }
        let order = Self.order(labs: labs, observations: obs, values: vals, events: evs)
        var waiting = Self.pending(labs: labs, observations: obs, values: vals, events: evs)
        waiting.remove(item)
        let keys = order.map(\.key)
        let next = ReviewNavigator.next(after: item.key, order: keys, pending: Set(waiting.map(\.key)))
        focused = next.flatMap { k in order.first { $0.key == k } }
    }

    private func nextDocumentId(after id: String) -> String? {
        guard let s = model.snapshot else { return nil }
        var pendingDocs = Set<String>()
        for l in s.labs where l.reviewStatus == ReviewStatus.pending { if let d = l.sourceDocumentId { pendingDocs.insert(d) } }
        for e in s.events where e.reviewStatus == ReviewStatus.pending { if let d = e.sourceDocumentId { pendingDocs.insert(d) } }
        for v in s.values where v.reviewStatus == ReviewStatus.pending { if let d = v.sourceDocumentId { pendingDocs.insert(d) } }
        for o in s.observations where o.reviewStatus == ReviewStatus.pending { if let d = o.sourceDocumentId { pendingDocs.insert(d) } }
        let docs = s.documents.filter { pendingDocs.contains($0.id) && $0.id != id && !model.isPendingDelete($0.id) }
        return docs.first?.id
    }

    /// iPad hardware keyboard: Return confirms the focused item (or the first waiting one), E edits a lab, ↓ moves
    /// to the next item. Hidden buttons; also listed in the ⌘ shortcut overlay.
    @ViewBuilder private func keyboardShortcuts(order: [Focus], pending: Set<Focus>, labs: [LabResult], observations: [ClinicalObservation],
                                                values: [FieldValue], events: [ClinicalEvent]) -> some View {
        let current = focused ?? order.first { pending.contains($0) }
        ZStack {
            Button(L("review.key.confirm")) {
                guard !model.readOnly, let c = current, pending.contains(c) else { return }
                confirm(c, labs: labs, observations: observations, values: values, events: events)
            }
            .keyboardShortcut(.return, modifiers: [])
            Button(L("review.key.edit")) {
                guard !model.readOnly, case .lab(let id) = current, let l = labs.first(where: { $0.id == id }) else { return }
                editingLab = l
            }
            .keyboardShortcut("e", modifiers: [])
            Button(L("review.key.next")) {
                let keys = order.map(\.key)
                if let k = ReviewNavigator.step(from: current?.key, order: keys) { focused = order.first { $0.key == k } }
            }
            .keyboardShortcut(.downArrow, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func confirm(_ f: Focus, labs: [LabResult], observations: [ClinicalObservation], values: [FieldValue], events: [ClinicalEvent]) {
        switch f {
        case .lab(let id): if let l = labs.first(where: { $0.id == id }) { decide(l, .accept) }
        case .observation(let id): if let o = observations.first(where: { $0.id == id }) { decideObservation(o, accept: true) }
        case .value(let id): if let v = values.first(where: { $0.id == id }) { acceptValue(v) }
        case .event(let id): if let e = events.first(where: { $0.id == id }) { decideEvent(e, accept: true) }
        }
    }

    private func decideObservation(_ o: ClinicalObservation, accept: Bool) {
        if model.decide([.observation(o)], message: L(accept ? "undo.accepted" : "undo.rejected"), {
            try $0.reviewObservation(id: o.id, accept: accept, actor: model.reviewer)
        }) { advance(from: .observation(o.id)) }
    }

    private func acceptValue(_ v: FieldValue) {
        if model.decide([.value(v)], message: L("undo.accepted"), {
            try $0.setValue(projectId: v.projectId, patientId: v.patientId, fieldKey: v.fieldKey, instance: v.instance,
                            arrayIndex: v.arrayIndex, value: v.value, missing: v.missing, actor: model.reviewer)
        }) { advance(from: .value(v.id)) }
    }

    private func markValueMissing(_ v: FieldValue, _ m: MissingCode) {
        if model.decide([.value(v)], message: L("undo.markedMissing"), {
            try $0.setValue(projectId: v.projectId, patientId: v.patientId, fieldKey: v.fieldKey, instance: v.instance,
                            arrayIndex: v.arrayIndex, value: nil, missing: m, actor: model.reviewer)
        }) { advance(from: .value(v.id)) }
    }

    private func decideEvent(_ e: ClinicalEvent, accept: Bool, isIndex: Bool = false) {
        let pid = model.project?.id ?? ""
        if model.decide([.event(e)], message: L(accept ? "undo.accepted" : "undo.rejected"), { repo in
            if isIndex {
                try repo.reviewEvent(id: e.id, accept: true, isIndex: true, actor: model.reviewer, projectId: pid)
                try repo.runDerivations(projectId: pid, actor: "rule")
            } else {
                try repo.reviewEvent(id: e.id, accept: accept, actor: model.reviewer, projectId: pid)
            }
        }) { advance(from: .event(e.id)) }
    }

    private func itemName(_ l: LabResult) -> String {
        // Unmapped: the printed name, with Japanese / Traditional glyphs folded for a zh-Hans display (単核細胞 → 单核细胞);
        // the caption line below keeps the original.
        guard let item = l.itemId.flatMap({ model.labDictionary.item(id: $0) }) else {
            return AppLanguage.shared.code == "zh-Hans" ? TextNorm.simplifiedGlyphs(l.rawName) : l.rawName
        }
        return AppLanguage.shared.code.hasPrefix("zh") ? item.nameZh : item.name
    }

    private func labRow(_ l: LabResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Name and value side by side; under each other at accessibility text sizes.
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    labNames(l)
                    labValue(l, alignment: .leading)
                }
            } else {
                // b11 fix: a narrow column stacks name and value instead of squeezing the name to 2-3 characters a line.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        labNames(l)
                        Spacer(minLength: 12)
                        labValue(l, alignment: .trailing)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        labNames(l)
                        labValue(l, alignment: .leading)
                    }
                }
            }
            if l.reviewStatus == .pending {
                LabReviewActions(confidence: l.confidence, threshold: model.snapshot?.settings.qc.lowConfidence ?? 0.8,
                                 unmapped: l.itemId == nil,
                                 onAccept: { decide(l, .accept) }, onEdit: { editingLab = l }, onReject: { decide(l, .reject) })
            } else {
                HStack(spacing: 8) {
                    ReviewStatusPill(status: l.reviewStatus)
                    if let by = model.reviewerName(l.verifiedBy) { Text(by).font(Theme.caption).foregroundStyle(Theme.textTertiary) }
                    Spacer()
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { focused = .lab(l.id); if usesSheet { showOriginal = true } }
        .listRowBackground(focused == .lab(l.id) ? Theme.accentSoft : Theme.surface)
        .id(Focus.lab(l.id))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lab.row.\(l.rawName).\(l.reviewStatus.rawValue)")
        // b11: swipe right = 确认, swipe left = 修改 (pending rows, devices that may edit).
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if l.reviewStatus == .pending && !model.readOnly {
                Button(L("review.accept")) { decide(l, .accept) }.tint(Theme.success)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if l.reviewStatus == .pending && !model.readOnly {
                Button(L("review.edit")) { focused = .lab(l.id); editingLab = l }.tint(Theme.accent)
            }
        }
    }

    private func labNames(_ l: LabResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(itemName(l)).font(Theme.body).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
            Text(l.rawName).font(Theme.caption).foregroundStyle(Theme.textTertiary).fixedSize(horizontal: false, vertical: true)
            Text(timeLine(l).noMidBreak).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(timeLine(l))
        }
    }

    private func labValue(_ l: LabResult, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            MonoText(text: "\(l.displayValue) \(l.unit)", weight: .semibold)
            if l.valueRaw != l.displayValue && !l.valueRaw.isEmpty {
                Text(LF("lab.literal", l.valueRaw)).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary).fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { labChips(l) }
                VStack(alignment: alignment, spacing: 4) { labChips(l) }
            }
        }
    }

    @ViewBuilder private func labChips(_ l: LabResult) -> some View {
        if l.method == .model { Pill(text: L("review.modelCorrected"), tint: Theme.accent) }
        if l.valueKind != .numeric { Pill(text: L("valueKind.\(l.valueKind.rawValue)"), tint: Theme.accent) }
        if let f = l.flag, f != .normal { Pill(text: f.rawValue, tint: Theme.caution) }
        if !l.refText.isEmpty { Text(l.refText).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary) }
    }

    /// Which time places this row (sample time, else report time) and how exact it is.
    private func timeLine(_ l: LabResult) -> String {
        switch l.timeBasis {
        case .sample: return LF("lab.time.sample", DayMath.iso(l.sampledAt!, precision: l.sampledPrecision))
        case .report: return LF("lab.time.report", DayMath.iso(l.reportedAt!, precision: l.reportedPrecision))
        default: return L("lab.time.none")
        }
    }

    private func observationRow(_ o: ClinicalObservation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ObservationRow(observation: o)
            if o.reviewStatus == .pending {
                AdaptiveActionRow {
                    ConfidenceBadge(confidence: o.confidence)
                } actions: {
                    Button(L("review.accept")) { decideObservation(o, accept: true) }.buttonStyle(.primary).editAction()
                    Button(L("review.reject")) { decideObservation(o, accept: false) }.buttonStyle(.quiet).editAction()
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { focused = .observation(o.id) }
        .listRowBackground(focused == .observation(o.id) ? Theme.accentSoft : Theme.surface)
        .id(Focus.observation(o.id))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if o.reviewStatus == .pending && !model.readOnly {
                Button(L("review.accept")) { decideObservation(o, accept: true) }.tint(Theme.success)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if o.reviewStatus == .pending && !model.readOnly {
                Button(L("review.reject")) { decideObservation(o, accept: false) }.tint(Theme.caution)
            }
        }
    }

    private func valueRow(_ v: FieldValue) -> some View {
        let f = model.field(v.fieldKey)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(f?.displayLabel ?? v.fieldKey).font(Theme.body)
                Spacer()
                if let m = v.missing { Pill(text: m.localized) } else { MonoText(text: v.value ?? "", weight: .semibold) }
            }
            if v.reviewStatus == .pending {
                AdaptiveActionRow {
                    ConfidenceBadge(confidence: v.confidence)
                } actions: {
                    Button(L("review.accept")) { acceptValue(v) }.buttonStyle(.primary).editAction()
                    Menu {
                        ForEach(MissingCode.allCases, id: \.self) { m in
                            Button(m.localized) { markValueMissing(v, m) }
                        }
                    } label: {
                        Text(L("review.markMissing"))
                            .font(.system(.subheadline, weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14).frame(minHeight: Theme.buttonHeight - 6)
                            .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                    }
                    .editAction()
                }
            } else {
                HStack { ReviewStatusPill(status: v.reviewStatus); Spacer() }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { focused = .value(v.id) }
        .listRowBackground(focused == .value(v.id) ? Theme.accentSoft : Theme.surface)
        .id(Focus.value(v.id))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if v.reviewStatus == .pending && !model.readOnly {
                Button(L("review.accept")) { acceptValue(v) }.tint(Theme.success)
            }
        }
    }

    private func eventRow(_ e: ClinicalEvent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Pill(text: L("event.\(e.kind.rawValue)"), tint: Theme.accent)
                Text(e.name).font(Theme.body).lineLimit(3)
                Spacer()
                if let d = e.startAt { Text(DayMath.iso(d, precision: e.startPrecision)).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary) }
            }
            if e.method == .model {
                let extra = [e.detail["dose"], e.detail["route"], e.detail["frequency"]].compactMap { $0 }.joined(separator: " · ")
                HStack(spacing: 6) {
                    Pill(text: L("review.model"), tint: Theme.accent)
                    if !extra.isEmpty { Text(extra).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                }
                if let ev = e.detail["evidence"] {
                    Text(LF("review.evidence", ev)).font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(2)
                }
            }
            if e.reviewStatus == .pending {
                AdaptiveActionRow {
                    ConfidenceBadge(confidence: e.confidence)
                } actions: {
                    if e.kind == .procedure {
                        Button(L("review.setIndex")) { decideEvent(e, accept: true, isIndex: true) }.buttonStyle(.secondary).editAction()
                    }
                    Button(L("review.accept")) { decideEvent(e, accept: true) }.buttonStyle(.primary).editAction()
                    Button(L("review.reject")) { decideEvent(e, accept: false) }.buttonStyle(.quiet).editAction()
                }
            } else {
                HStack { ReviewStatusPill(status: e.reviewStatus); if e.isIndexEvent { Pill(text: L("review.indexEvent"), tint: Theme.accent) } }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { focused = .event(e.id); if usesSheet && e.sourceBox != nil { showOriginal = true } }
        .listRowBackground(focused == .event(e.id) ? Theme.accentSoft : Theme.surface)
        .id(Focus.event(e.id))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if e.reviewStatus == .pending && !model.readOnly {
                Button(L("review.accept")) { decideEvent(e, accept: true) }.tint(Theme.success)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if e.reviewStatus == .pending && !model.readOnly {
                Button(L("review.reject")) { decideEvent(e, accept: false) }.tint(Theme.caution)
            }
        }
    }

    private func decide(_ l: LabResult, _ d: CohortRepository.ReviewDecision) {
        guard let pid = model.project?.id else { return }
        let message: String
        switch d {
        case .accept: message = L("undo.accepted")
        case .reject: message = L("undo.rejected")
        case .edit: message = L("undo.edited")
        }
        if model.decide([.lab(l)], message: message, { repo in
            try repo.review(labId: l.id, decision: d, actor: model.reviewer, projectId: pid)
            try repo.runDerivations(projectId: pid, actor: "rule")
        }) { advance(from: .lab(l.id)) }
    }

    private func acceptAllHigh(_ labs: [LabResult]) {
        guard let pid = model.project?.id else { return }
        let threshold = model.snapshot?.settings.qc.lowConfidence ?? 0.8
        let chosen = labs.filter { $0.reviewStatus == .pending && $0.confidence >= threshold && $0.itemId != nil }
        let ids = chosen.map(\.id)
        // b11: one undo for the whole batch (each row goes back to pending; the audit keeps both steps).
        model.decide(chosen.map { ReviewUndo.lab($0) }, message: LF("review.acceptedN", ids.count)) { repo in
            for id in ids { try repo.review(labId: id, decision: .accept, actor: model.reviewer, projectId: pid) }
            try repo.runDerivations(projectId: pid, actor: "rule")
        }
    }
}

/// Edit an extracted lab row: item mapping (learned as a synonym), value, comparator, unit, sample time.
struct LabEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var lab: LabResult
    /// A row the extraction missed, added by the reviewer (counts as "missed" in the evaluation).
    var isNew = false
    @State private var valueText = ""
    @State private var learnSynonym = true
    @State private var hasTime = false
    /// b11: the row as it was when the editor opened, for the undo after saving.
    @State private var original: LabResult?

    var body: some View {
        NavigationStack {
            Form {
                Section(L("lab.item")) {
                    if isNew {
                        TextField(L("lab.rawName"), text: $lab.rawName)
                    } else {
                        Text(lab.rawName).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    }
                    Picker(L("lab.mapTo"), selection: Binding(get: { lab.itemId ?? -1 }, set: { lab.itemId = $0 < 0 ? nil : $0 })) {
                        Text(L("lab.unmapped")).tag(-1)
                        ForEach(model.labDictionary.labItems, id: \.id) { it in Text("\(it.abbreviation) · \(it.nameZh) (\(L("specimen.\(it.specimen.rawValue)")))").tag(it.id) }
                    }
                    Toggle(L("lab.learnSynonym"), isOn: $learnSynonym)
                }
                Section {
                    TextField(L("lab.reportText"), text: $lab.valueRaw).font(Theme.mono())
                    Picker(L("lab.valueKind"), selection: $lab.valueKind) {
                        ForEach(ValueKind.allCases, id: \.self) { k in Text(L("valueKind.\(k.rawValue)")).tag(k) }
                    }
                    Picker(L("lab.comparator"), selection: $lab.comparator) {
                        ForEach(ValueComparator.allCases, id: \.self) { c in Text(c.rawValue).tag(c) }
                    }
                    .adaptiveSegmented()
                    TextField(L("lab.value"), text: $valueText).keyboardType(.decimalPad).font(Theme.mono())
                    TextField(L("lab.unit"), text: $lab.unit).font(Theme.mono()).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Toggle(L("lab.hasTime"), isOn: $hasTime)
                    if hasTime {
                        DatePicker(L("lab.sampledAt"), selection: Binding(get: { lab.sampledAt ?? Date() }, set: { lab.sampledAt = $0 }))
                            .environment(\.timeZone, TimeZone(identifier: "UTC")!)
                        PrecisionPicker(title: L("lab.sampledPrecision"), precision: Binding(get: { lab.sampledPrecision ?? .minute }, set: { lab.sampledPrecision = $0 }))
                    }
                    if let r = lab.reportedAt {
                        KeyValueRow(key: L("lab.reportedAt"), value: DayMath.iso(r, precision: lab.reportedPrecision), mono: true)
                    }
                    KeyValueRow(key: L("lab.timeUsed"), value: L("timeBasis.\((hasTime ? TimeBasis.sample : lab.reportedAt != nil ? .report : TimeBasis.none).rawValue)"))
                } header: {
                    Text(L("lab.result"))
                } footer: {
                    Text(shiftNote).font(Theme.caption)
                }
            }
            .canvas()
            .navigationTitle(isNew ? L("review.addMissedLab") : L("review.edit"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if original == nil { original = lab }
                valueText = lab.value.map(Num.text) ?? lab.valueText; hasTime = lab.sampledAt != nil
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) { save() }.disabled(isNew && (lab.rawName.trimmingCharacters(in: .whitespaces).isEmpty && lab.itemId == nil))
                }
            }
        }
    }

    private func save() {
        if let v = Num.parse(valueText) { lab.value = v; lab.valueText = "" } else { lab.value = nil; lab.valueText = valueText }
        lab.unit = Units.normalize(lab.unit)
        if !hasTime { lab.sampledAt = nil; lab.sampledPrecision = nil }
        else if lab.sampledPrecision == nil { lab.sampledPrecision = .minute }
        if lab.valueRaw.trimmingCharacters(in: .whitespaces).isEmpty {
            lab.valueRaw = ResultValueParser.literal(comparator: lab.comparator, value: lab.value, valueText: lab.valueText, kind: lab.valueKind)
        }
        if let item = lab.itemId.flatMap({ model.labDictionary.item(id: $0) }) { lab.specimen = item.specimen }
        guard let pid = model.project?.id else { return }
        if isNew {
            if lab.rawName.trimmingCharacters(in: .whitespaces).isEmpty, let item = lab.itemId.flatMap({ model.labDictionary.item(id: $0) }) {
                lab.rawName = item.nameZh
            }
            lab.valueKind = ResultValueParser.kind(comparator: lab.comparator, value: lab.value, valueText: lab.valueText)
            lab.valueRaw = ResultValueParser.literal(comparator: lab.comparator, value: lab.value, valueText: lab.valueText, kind: lab.valueKind)
            let added = lab
            model.perform({ repo in
                try repo.addMissedLab(added, projectId: pid, actor: model.reviewer)
                try repo.runDerivations(projectId: pid, actor: "rule")
            }, toast: L("review.missedAdded"))
            dismiss()
            return
        }
        let edited = lab
        // b11: undo puts the row back as extracted (the learned synonym, if any, stays in the synonym table).
        model.decide([.lab(original ?? edited)], message: L("undo.edited")) { repo in
            try repo.review(labId: edited.id, decision: .edit(edited), actor: model.reviewer, projectId: pid)
            if learnSynonym, let id = edited.itemId { try repo.learnSynonym(edited.rawName, itemId: id) }
            try repo.runDerivations(projectId: pid, actor: "rule")
        }
        dismiss()
    }
}

extension LabEditor {
    /// Footer: which dates the editor shows (shifted, when the project shifts dates on import).
    var shiftNote: String {
        if model.project?.dateShiftPolicy == .applyOnImport, let p = model.patient(lab.patientId), p.dateShiftDays != 0 {
            return LF("lab.dateShiftNote.applied", p.dateShiftDays)
        }
        return L("lab.dateShiftNote")
    }
}

/// A diagnosis / procedure / medication / allergy the extraction missed, added by the reviewer for this document.
struct MissedEventEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let document: Document
    @State private var kind: ClinicalEventKind = .diagnosis
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("review.eventKind"), selection: $kind) {
                        ForEach([ClinicalEventKind.diagnosis, .procedure, .medication, .allergy, .pathology], id: \.self) { k in
                            Text(L("event.\(k.rawValue)")).tag(k)
                        }
                    }
                    TextField(L("review.eventName"), text: $name)
                } footer: {
                    Text(L("review.addMissed.footer")).font(Theme.caption)
                }
            }
            .canvas()
            .navigationTitle(L("review.addMissedEvent"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) {
                        guard let pid = model.project?.id, let patient = document.patientId else { return }
                        let e = ClinicalEvent(patientId: patient, kind: kind, rawText: name.trimmingCharacters(in: .whitespaces),
                                              sourceDocumentId: document.id, method: .manual, reviewStatus: .accepted, extractedAt: Date())
                        model.perform({ try $0.addEvent(e, projectId: pid, actor: model.reviewer) }, toast: L("review.missedAdded"))
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).count < 2)
                }
            }
        }
    }
}
