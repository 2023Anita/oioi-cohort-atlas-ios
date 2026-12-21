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
    /// b19 (2026-12-17 18:15): the cards are the spot check of a batch (抽检 n/N); all taken as extracted → the whole
    /// batch is confirmed; one changed or not taken → the batch goes back to one-by-one review.
    var audit: BatchAudit? = nil
}

struct BatchAudit {
    let all: [WorkItem]
    let sample: [WorkItem]
}

struct InboxView: View {
    @Environment(AppModel.self) private var model
    @State private var bucket: WorkBucket?
    @State private var card: FixCardRequest?
    @State private var expanded: Set<String> = []
    /// b15 fix: the newest open request (an older retry loop stops when a newer one starts).
    @State private var openToken = 0
    /// b26: the row at the top of the list; kept per segment in the model, so a tab switch comes back to the same place.
    @State private var anchor: String?
    @Namespace private var segSpace

    /// b26: the very top of the list (above the pinned segments).
    static let topId = "inbox.top"

    var body: some View {
        // b19: narrowed to one patient / record when opened from its page (InboxFilterBar shows it, 显示全部 clears it).
        let q = model.shownQueue
        // b26 (待处理切换卡顿): every row is its own lazy item (the rows used to sit in one VStack per section, so a
        // switch to 全部 / 待核对 built all of them at once, each asking for its evidence); the gaps are grouped once
        // per render instead of once per variable; the list swaps without an animation (only the segment pill moves).
        let gapsByField = Dictionary(grouping: q.missing, by: { $0.fieldKey ?? "" })
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
              Color.clear.frame(height: 1).id(Self.topId)
              Section {
                // b15 fix: the header's 共 N 条 repeated 全部 N — the segments carry the one number. They stay pinned on
                // an opaque canvas band while the list scrolls, so no see-through copy slides under the status bar.
                VStack(alignment: .leading, spacing: 12) {
                    ReadOnlyBanner()
                    InboxFilterBar()
                }
                if q.total == 0 {
                    EmptyStateView(symbol: "checkmark.seal", title: L("work.empty.title"), message: L("work.empty.message"))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)
                        .accessibilityIdentifier("inbox.empty")
                } else if q.items(bucket).isEmpty {
                    Text(L("inbox.bucketEmpty")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 30)
                }
                if bucket == nil || bucket == .conflict, !q.conflicts.isEmpty { conflictSection(q) }
                if bucket == nil || bucket == .missing, !q.missingGroups.isEmpty { missingSection(q, gapsByField) }
                if bucket == nil || bucket == .review, !q.review.isEmpty { reviewSection(q) }
                // b19 (A, v2 #5): lab items and observations no variable uses, and excluded observations (恢复).
                if bucket == nil || bucket == .review {
                    OtherFactsSection { item, list in open(item, in: list, bucket: .review, context: L("inbox.otherLabs")) }
                        .padding(.top, 12)
                }
              } header: {
                segments(q)
                    .padding(.vertical, 8)
                    .padding(.horizontal, Theme.gutter)
                    .frame(maxWidth: .infinity)
                    // The band also reaches up under the navigation bar, so rows scrolled past the segments do not
                    // show through the bar's edge blur.
                    .background(alignment: .bottom) { Theme.canvas.frame(height: 400).allowsHitTesting(false) }
                    .padding(.horizontal, -Theme.gutter)
              }
            }
            .scrollTargetLayout()
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 24)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $anchor, anchor: .top)
        .scrollContentBackground(.hidden)
        .background(Theme.canvas.ignoresSafeArea())
        .navigationTitle(L("section.inbox"))
        // b20 (A15): the pinned segment band covered the large title (a blank band with no title): inline title.
        .navigationBarTitleDisplayMode(.inline)
        // b15 polish: an opaque canvas bar — scrolled rows (缺失 · 按变量 N) ghosted through the bar's glass edge blur
        // behind the inline title, and showed above the 修正卡 sheet in the status bar.
        .toolbarBackground(Theme.canvas, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        .hardTopScrollEdge()
        .sheet(item: $card) { r in
            FixCardView(request: r)
                .onAppear { model.inboxCardShown = true }
                .onDisappear { model.inboxCardShown = false }
                .appLanguage()
                .presentationDetents([.large])
                // b15 fix: on iPad the card is page-sized (the form sheet cut the suggestion under the buttons).
                .presentationSizing(.page)
                .presentationDragIndicator(.visible)
                .glassSheetBackground()
        }
        .onAppear {
            bucket = model.inboxBucket
            // b26: back on 待处理 (tab switch, deep link) at the row it was left on.
            if let a = model.inboxAnchors[Self.key(bucket)] { anchor = a }
            openRequested()
        }
        .onChange(of: model.inboxOpenItem) { _, _ in openRequested() }
        .onChange(of: bucket) { _, b in model.inboxBucket = b }
        // b26: a segment asked for while the page is already on screen (deep link, 回到队列) is shown too.
        .onChange(of: model.inboxBucket) { _, b in if bucket != b { bucket = b } }
        .onChange(of: anchor) { _, a in if let a { model.inboxAnchors[Self.key(bucket)] = a } }
    }

    static func key(_ b: WorkBucket?) -> String { b?.rawValue ?? "all" }

    /// 今天 → 开始处理 / 先处理, or 回到队列 from the patient page.
    ///
    /// b15 fix (CI 49447051793, iPad): coming back from the patient page the split view unfolds the sidebar and
    /// rebuilds this page, so a card set on the first instance never showed (or was taken down with it). The request
    /// now stays in the model until the card has been on screen for two checks in a row, and is offered again until
    /// then (each new instance of the page picks it up too; only the newest loop of an instance acts).
    private func openRequested() {
        guard let id = model.inboxOpenItem else { return }
        openToken += 1
        let token = openToken
        Task { @MainActor in
            var seen = false
            for attempt in 0..<10 {
                try? await Task.sleep(for: .milliseconds(attempt == 0 ? 300 : 700))
                guard token == openToken, model.inboxOpenItem == id else { return }
                if model.inboxCardShown {
                    if seen { model.inboxOpenItem = nil; return }
                    seen = true
                    continue
                }
                seen = false
                let q = model.workQueue
                let list = q.items(bucket).contains { $0.id == id } ? q.items(bucket) : q.items(nil)
                guard list.contains(where: { $0.id == id }) else { model.inboxOpenItem = nil; return }
                if card != nil {
                    // Set before but not on screen (the page was being rebuilt): clear it so the next value presents.
                    card = nil
                    try? await Task.sleep(for: .milliseconds(250))
                    guard token == openToken, model.inboxOpenItem == id, !model.inboxCardShown else { continue }
                }
                card = FixCardRequest(items: list, start: id, context: context(for: bucket), bucket: list.count == q.total ? nil : bucket)
            }
            if token == openToken, model.inboxOpenItem == id { model.inboxOpenItem = nil }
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
        // b26: only the pill slides; the list below swaps at once.
        .animation(.snappy(duration: 0.22), value: bucket)
    }

    /// b26: a segment tap swaps the list without an animation (animating hundreds of rows in and out stuttered and
    /// flashed) and starts the new segment from its top; the same segment again also goes back to the top.
    private func select(_ b: WorkBucket?, id: String) {
        B26Perf.shared.mark("seg.\(id)")
        withTransaction(Transaction(animation: nil)) {
            if bucket != b { bucket = b }
            anchor = Self.topId
        }
        model.inboxAnchors[Self.key(b)] = Self.topId
    }

    private func seg(_ b: WorkBucket?, _ title: String, _ n: Int, id: String, tint: Color) -> some View {
        let on = bucket == b
        return Button { select(b, id: id) } label: {
            HStack(spacing: 4) {
                Text(title).font(.system(.subheadline, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                Text("\(n)").font(.system(.subheadline, weight: .medium)).monospacedDigit()
                    .foregroundStyle(n > 0 && b == .conflict ? Theme.critical : Theme.textSecondary)
            }
            .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background {
                if on {
                    Capsule().fill(Theme.surface)
                        .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "inbox.seg.pill", in: segSpace)
                }
            }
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
        .padding(.top, 22).padding(.bottom, 8).padding(.horizontal, 4)
    }

    // MARK: 冲突

    @ViewBuilder private func conflictSection(_ q: WorkQueue) -> some View {
        header(L("work.bucket.conflict"), q.conflicts.count, dot: Theme.critical, trailing: L("inbox.conflict.anyone"))
        let n = q.conflicts.count
        ForEach(Array(q.conflicts.enumerated()), id: \.element.id) { i, item in
            VStack(spacing: 0) {
                if i > 0 { Divider().overlay(Theme.hairline).padding(.leading, 16) }
                // b26: in 全部 the card walks the whole page (冲突 → 缺失 → 待核对); in 冲突 only the conflicts.
                Button { openInList(item, q, bucket: .conflict) } label: { conflictRow(item, q) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("inbox.row.conflict.\(i)")
            }
            .cardSlice(first: i == 0, last: i == n - 1)
            .id(item.id)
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

    @ViewBuilder private func missingSection(_ q: WorkQueue, _ gapsByField: [String: [WorkItem]]) -> some View {
        header(L("inbox.missing.byVariable"), q.missing.count, dot: Theme.textTertiary)
        let n = q.missingGroups.count
        ForEach(Array(q.missingGroups.enumerated()), id: \.element.id) { i, g in
            VStack(spacing: 0) {
                if i > 0 { Divider().overlay(Theme.hairline).padding(.leading, 16) }
                missingGroup(g, gapsByField[g.fieldKey] ?? [])
            }
            .cardSlice(first: i == 0, last: i == n - 1)
            .id("group." + g.fieldKey)
        }
    }

    private func missingGroup(_ g: WorkMissingGroup, _ items: [WorkItem]) -> some View {
        let f = model.field(g.fieldKey)
        let isOpen = expanded.contains(g.fieldKey)
        return VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.snappy) { if isOpen { expanded.remove(g.fieldKey) } else { expanded.insert(g.fieldKey) } } } label: {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if FieldCodes.on { Text(verbatim: f?.displayId ?? "F\(g.fieldNumber)").font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary) }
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

    @ViewBuilder private func reviewSection(_ q: WorkQueue) -> some View {
        header(L("work.bucket.review"), q.review.count, dot: Theme.cautionDot)
        // b19 (v2 #1): rule-read, located, agreeing items confirmed together after a look at their highlights.
        // 抽检 first: 10 % of the batch (3–5 cards) on the usual card; all taken as extracted → the batch is confirmed.
        BatchConfirmRow { card = model.batchAuditRequest() }
            .padding(.bottom, 8)
        let n = q.review.count
        // b26: every row (the list stopped at 400 while all rows were built at once; lazy rows need no cap).
        ForEach(Array(q.review.enumerated()), id: \.element.id) { i, item in
            VStack(spacing: 0) {
                if i > 0 { Divider().overlay(Theme.hairline).padding(.leading, 16) }
                Button { openInList(item, q, bucket: .review) } label: { reviewRow(item) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("inbox.row.review.\(i)")
            }
            .cardSlice(first: i == 0, last: i == n - 1)
            .id(item.id)
        }
    }

    private func reviewRow(_ item: WorkItem) -> some View {
        // b19 (v2 #2): the page and the value differ → the row is marked yellow (decided on the card, never in one tap).
        let differs = model.reviewEvidence(item)?.consistency.state == .differs
        return HStack(alignment: .top, spacing: 10) {
            if differs {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.caution).padding(.top, 3)
                    .accessibilityIdentifier("inbox.row.mismatch")
            } else {
                Circle().fill(color(item.severity)).frame(width: 8, height: 8).padding(.top, 6)
            }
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
        .background(differs ? Theme.cautionSoft : Color.clear)
        .contentShape(Rectangle())
    }

    private func shownValue(_ item: WorkItem) -> String? {
        switch item.subject {
        case .value(let id): return model.value(id).flatMap { v in v.value.map { model.shownValue($0, field: model.field(v.fieldKey)) } }
        case .lab(let id): return model.lab(id).map { $0.displayValue + ($0.unit.isEmpty ? "" : " " + $0.unit) }
        case .observation(let id): return model.observation(id).map { $0.shownWithUnit }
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

    /// b26 (确认并下一条的顺序): a row tapped in 全部 opens the card on the page's own order (冲突 → 缺失 → 待核对, as
    /// listed), so 下一条 goes on past the end of a section; in a segment it walks that segment only (as before).
    private func openInList(_ item: WorkItem, _ q: WorkQueue, bucket b: WorkBucket) {
        if bucket == nil {
            card = FixCardRequest(items: q.items(nil), start: item.id, context: L("inbox.seg.all"), bucket: nil)
        } else {
            open(item, in: q.items(b), bucket: b)
        }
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
