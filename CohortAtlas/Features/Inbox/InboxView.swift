// OiOi Cohort Atlas · b15 (v5 step 1) 待处理: the review queue, the missing dashboard and the QC findings in one
// list with one number. Segments 全部 / 待核对 / 缺失 / 冲突; 缺失 grouped by variable (how many patients lack it, how
// many documents may hold it) with 逐个补录; 冲突 shows both values and who wrote them. Every row opens the 修正卡.

import SwiftUI
import CohortCore
import CohortStore

/// A 修正卡 session to present: the list it walks and where it starts.
struct FixCardRequest: Identifiable {
    let id = UUID()
    let items: [WorkItem]
    let start: String?
    /// Subtitle under "第 n / N 条" (e.g. 缺失 · 按变量逐个补录).
    let context: String
    let bucket: WorkBucket?
}

struct InboxView: View {
    @Environment(AppModel.self) private var model
    @State private var bucket: WorkBucket?
    @State private var card: FixCardRequest?
    @State private var expanded: Set<String> = []

    var body: some View {
        let q = model.workQueue
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    ReadOnlyBanner()
                    Spacer()
                    Text(LF("inbox.total", q.total)).font(Theme.body).monospacedDigit().foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("inbox.total")
                }
                segments(q)
                if q.total == 0 {
                    EmptyStateView(symbol: "checkmark.seal", title: L("work.empty.title"), message: L("work.empty.message"))
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("inbox.empty")
                } else if q.items(bucket).isEmpty {
                    Text(L("inbox.bucketEmpty")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 30)
                }
                if bucket == nil || bucket == .conflict, !q.conflicts.isEmpty { conflictSection(q) }
                if bucket == nil || bucket == .missing, !q.missingGroups.isEmpty { missingSection(q) }
                if bucket == nil || bucket == .review, !q.review.isEmpty { reviewSection(q) }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 24)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas.ignoresSafeArea())
        .navigationTitle(L("section.inbox"))
        .sheet(item: $card) { r in
            FixCardView(request: r)
                .appLanguage()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .glassSheetBackground()
        }
        .onAppear { bucket = model.inboxBucket; openRequested() }
        .onChange(of: model.inboxOpenItem) { _, _ in openRequested() }
        .onChange(of: bucket) { _, b in model.inboxBucket = b }
    }

    /// 今天 → 开始处理 / 先处理, or 回到队列 from the patient page.
    private func openRequested() {
        guard let id = model.inboxOpenItem else { return }
        model.inboxOpenItem = nil
        let q = model.workQueue
        let list = q.items(bucket).contains { $0.id == id } ? q.items(bucket) : q.items(nil)
        guard list.contains(where: { $0.id == id }) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            card = FixCardRequest(items: list, start: id, context: context(for: bucket), bucket: list.count == q.total ? nil : bucket)
        }
    }

    private func context(for b: WorkBucket?) -> String { b.map { L("work.bucket.\($0.rawValue)") } ?? L("inbox.seg.all") }

    // MARK: segments

    private func segments(_ q: WorkQueue) -> some View {
        HStack(spacing: 4) {
            seg(nil, L("inbox.seg.all"), q.total, id: "all", tint: Theme.textPrimary)
            seg(.review, L("work.bucket.review"), q.count(.review), id: "review", tint: Theme.textPrimary)
            seg(.missing, L("work.bucket.missing"), q.count(.missing), id: "missing", tint: Theme.textPrimary)
            seg(.conflict, L("work.bucket.conflict"), q.count(.conflict), id: "conflict", tint: Theme.critical)
        }
        .padding(4)
        .background(Theme.well, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
    }

    private func seg(_ b: WorkBucket?, _ title: String, _ n: Int, id: String, tint: Color) -> some View {
        let on = bucket == b
        return Button { withAnimation(.snappy) { bucket = b } } label: {
            HStack(spacing: 4) {
                Text(title).font(.system(.subheadline, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                Text("\(n)").font(.system(.subheadline, weight: .medium)).monospacedDigit()
                    .foregroundStyle(n > 0 && b == .conflict ? Theme.critical : Theme.textSecondary)
            }
            .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(on ? Theme.surface : Color.clear, in: Capsule())
            .shadow(color: on ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("inbox.seg.\(id)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func header(_ title: String, _ n: Int, dot: Color, trailing: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(dot).frame(width: 8, height: 8)
            Text(title).font(Theme.title).foregroundStyle(Theme.textPrimary)
            Text("\(n)").font(Theme.title).monospacedDigit().foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 6)
            if let trailing { Text(trailing).font(Theme.caption).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.trailing) }
        }
        .padding(.top, 10).padding(.horizontal, 4)
    }

    // MARK: 冲突

    private func conflictSection(_ q: WorkQueue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header(L("work.bucket.conflict"), q.conflicts.count, dot: Theme.critical, trailing: L("inbox.conflict.anyone"))
            VStack(spacing: 0) {
                ForEach(Array(q.conflicts.enumerated()), id: \.element.id) { i, item in
                    if i > 0 { Divider().overlay(Theme.hairline).padding(.leading, 16) }
                    Button { open(item, in: q.conflicts, bucket: .conflict) } label: { conflictRow(item, q) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("inbox.row.conflict.\(i)")
                }
            }
            .card(padding: 0)
        }
    }

    private func conflictRow(_ item: WorkItem, _ q: WorkQueue) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(model.workTitle(item)).font(Theme.headline).foregroundStyle(Theme.textPrimary).lineLimit(2)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textTertiary)
            }
            if case .syncConflict(let cid) = item.subject, let c = q.conflictDetails[cid] {
                HStack(spacing: 8) {
                    ConflictValueBox(value: model.shownValue(c.localValue, field: item.fieldKey.flatMap { model.field($0) }),
                                     who: c.localAuthor.isEmpty ? L("space.thisDevice") : c.localAuthor, at: c.localAt)
                    ConflictValueBox(value: model.shownValue(c.incomingValue, field: item.fieldKey.flatMap { model.field($0) }),
                                     who: c.incomingAuthor.isEmpty ? L("conflict.theirs") : c.incomingAuthor, at: c.incomingAt)
                }
            } else {
                Text(model.workReason(item)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .contentShape(Rectangle())
    }

    // MARK: 缺失

    private func missingSection(_ q: WorkQueue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header(L("inbox.missing.byVariable"), q.missing.count, dot: Theme.textTertiary)
            VStack(spacing: 0) {
                ForEach(Array(q.missingGroups.enumerated()), id: \.element.id) { i, g in
                    if i > 0 { Divider().overlay(Theme.hairline).padding(.leading, 16) }
                    missingGroup(g, q)
                }
            }
            .card(padding: 0)
        }
    }

    private func missingGroup(_ g: WorkMissingGroup, _ q: WorkQueue) -> some View {
        let f = model.field(g.fieldKey)
        let isOpen = expanded.contains(g.fieldKey)
        let items = q.missing.filter { $0.fieldKey == g.fieldKey }
        return VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.snappy) { if isOpen { expanded.remove(g.fieldKey) } else { expanded.insert(g.fieldKey) } } } label: {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: f?.displayId ?? "F\(g.fieldNumber)").font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                            Text(f?.displayLabel ?? g.label).font(Theme.headline).foregroundStyle(Theme.textPrimary)
                            if let u = f?.unit, !u.isEmpty, f?.type != .categorical { Text(u).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                        }
                        HStack(spacing: 4) {
                            Text(LF("inbox.missing.lacking", g.patientIds.count)).foregroundStyle(Theme.textSecondary)
                            if g.fillable > 0 {
                                Text("·").foregroundStyle(Theme.textTertiary)
                                Text(LF("inbox.missing.fillable", g.fillable)).foregroundStyle(Theme.accent)
                            }
                        }
                        .font(Theme.caption.monospacedDigit())
                    }
                    Spacer(minLength: 6)
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(Theme.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("inbox.group.\(g.fieldKey)")
            if isOpen {
                FlowLayout(spacing: 8) {
                    ForEach(items) { item in
                        let code = item.patientId.flatMap { model.patient($0)?.studyCode } ?? "—"
                        let hasDoc = item.patientId.map { pid in f.map { model.candidateLab(patientId: pid, field: $0) != nil } ?? false } ?? false
                        Button { open(item, in: items, bucket: .missing, context: L("inbox.missing.oneByOne.context")) } label: {
                            HStack(spacing: 5) {
                                if hasDoc { Circle().fill(Theme.accent).frame(width: 6, height: 6) }
                                Text(code).font(.system(.subheadline, weight: .semibold)).monospacedDigit()
                            }
                            .foregroundStyle(hasDoc ? Theme.accent : Theme.textPrimary)
                            .padding(.horizontal, 12).frame(minHeight: 34)
                            .background(hasDoc ? Theme.accentSoft : Theme.well, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("inbox.chip.\(code)")
                    }
                }
                Button { open(items.first, in: items, bucket: .missing, context: L("inbox.missing.oneByOne.context")) } label: {
                    Label(L("inbox.missing.oneByOne"), systemImage: "rectangle.stack")
                }
                .buttonStyle(.secondary)
                .accessibilityIdentifier("inbox.oneByOne.\(g.fieldKey)")
            }
        }
        .padding(14)
    }

    // MARK: 待核对

    private func reviewSection(_ q: WorkQueue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header(L("work.bucket.review"), q.review.count, dot: Theme.cautionDot)
            VStack(spacing: 0) {
                ForEach(Array(q.review.prefix(400).enumerated()), id: \.element.id) { i, item in
                    if i > 0 { Divider().overlay(Theme.hairline).padding(.leading, 16) }
                    Button { open(item, in: q.review, bucket: .review) } label: { reviewRow(item) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("inbox.row.review.\(i)")
                }
            }
            .card(padding: 0)
        }
    }

    private func reviewRow(_ item: WorkItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(color(item.severity)).frame(width: 8, height: 8).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.workTitle(item)).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                Text(model.workReason(item)).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
            }
            Spacer(minLength: 6)
            if let v = shownValue(item) {
                Text(v).font(.system(.subheadline, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.textPrimary).lineLimit(1)
            }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textTertiary).padding(.top, 3)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private func shownValue(_ item: WorkItem) -> String? {
        switch item.subject {
        case .value(let id): return model.value(id).flatMap { v in v.value.map { model.shownValue($0, field: model.field(v.fieldKey)) } }
        case .lab(let id): return model.lab(id).map { $0.displayValue + ($0.unit.isEmpty ? "" : " " + $0.unit) }
        case .observation(let id): return model.observation(id).map { $0.valueRaw + ($0.unit.isEmpty ? "" : " " + $0.unit) }
        default: return nil
        }
    }

    private func color(_ s: QCSeverity?) -> Color {
        switch s { case .error?: Theme.critical; case .warning?: Theme.cautionDot; case .info?: Theme.textTertiary; case nil: Theme.cautionDot }
    }

    private func open(_ item: WorkItem?, in list: [WorkItem], bucket b: WorkBucket, context: String? = nil) {
        guard let item else { return }
        card = FixCardRequest(items: list, start: item.id, context: context ?? L("work.bucket.\(b.rawValue)"), bucket: b)
    }
}

/// One side of a conflict: value, who, when.
struct ConflictValueBox: View {
    let value: String
    let who: String
    let at: Date?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(.title3, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.textPrimary)
                .lineLimit(2).minimumScaleFactor(0.8)
            Text([who, at.map { $0.formatted(.dateTime.month().day().hour().minute().locale(AppLanguage.shared.locale)) }]
                    .compactMap { $0 }.joined(separator: " · "))
                .font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.smallRadius + 3, style: .continuous))
    }
}

/// Chips that wrap onto the next line.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height); maxX = max(maxX, x - spacing)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}
