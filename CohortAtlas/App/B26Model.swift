// OiOi Cohort Atlas · b26 界面打磨 (build 21 feedback 2026-12-21 11:33):
//  • the floating bottom chrome on iPhone (tab bar + the reminder / toast / undo bars on it) no longer covers the last
//    rows of a page: it is drawn over the app and its height is kept in the model; every page root reserves that much
//    at its bottom (TabBarClearance), so a list scrolls its last row (分析 → 设置) above the bar;
//  • the 待处理 reminder bar (抽取完成，请到「待处理」确认 / 还有 N 条待处理): ×, swipe down or sideways closes it, a tap opens
//    待处理; shown at most once per session (launch, or back from the background) and only while values wait;
//  • id lookups by index (SnapshotLookup) and the review context, shown queue and batch list cached per reload, so a
//    segment switch on 待处理 no longer rebuilds them for every row.

import SwiftUI
import CohortCore
import CohortStore

/// What the 待处理 reminder says.
enum InboxNudgeKind: Equatable {
    /// An extraction finished (抽取完成，请到「待处理」确认).
    case extracted
    /// A session started with values waiting (还有 N 条待核对或冲突).
    case pending
}

/// Row index by id for the loaded snapshot (first match wins, as with `first(where:)`).
struct SnapshotLookup {
    let rev: Int
    let values: [String: Int]
    let labs: [String: Int]
    let observations: [String: Int]
    let patients: [String: Int]
    let fields: [String: Int]
    /// "patientId|labItemId" → indexes of that patient's rows of that item.
    let labsByPatientItem: [String: [Int]]

    init(rev: Int, snapshot s: ProjectSnapshot) {
        func index<T>(_ xs: [T], _ key: (T) -> String) -> [String: Int] {
            var d: [String: Int] = [:]
            d.reserveCapacity(xs.count)
            for (i, x) in xs.enumerated() where d[key(x)] == nil { d[key(x)] = i }
            return d
        }
        self.rev = rev
        values = index(s.values, \.id)
        labs = index(s.labs, \.id)
        observations = index(s.observations, \.id)
        patients = index(s.patients, \.id)
        fields = index(s.fields, \.key)
        var byItem: [String: [Int]] = [:]
        for (i, l) in s.labs.enumerated() { if let item = l.itemId { byItem[l.patientId + "|\(item)", default: []].append(i) } }
        labsByPatientItem = byItem
    }
}

extension AppModel {
    /// Index of the loaded snapshot, rebuilt after each reload.
    var lookup: SnapshotLookup? {
        guard let s = snapshot else { return nil }
        if let l = lookupCache, l.rev == dataRevision { return l }
        let l = SnapshotLookup(rev: dataRevision, snapshot: s)
        lookupCache = l
        return l
    }

    // MARK: 待处理 reminder

    /// The launch / back-from-background reminder is off in UI tests unless the test asks for it (-CA_NUDGE), so the
    /// suites written before b26 see the app as before.
    nonisolated static var launchNudgeAllowed: Bool { !isUITest || ProcessInfo.processInfo.arguments.contains("-CA_NUDGE") }

    /// Shows the reminder unless it was shown this session, nothing waits, or 待处理 is already on screen.
    @discardableResult
    func offerInboxNudge(_ kind: InboxNudgeKind) -> Bool {
        // Already on screen: say the newer thing in the same bar (no second pop-up).
        if inboxNudge != nil { inboxNudge = kind; return true }
        guard snapshot != nil, !nudgeShownThisSession, workQueue.badgeCount > 0, section != .inbox else { return false }
        nudgeShownThisSession = true
        withAnimation(.snappy) { inboxNudge = kind }
        return true
    }

    /// A new session (launch, or back from the background): the reminder may show once more.
    func startNudgeSession() {
        nudgeShownThisSession = false
        guard Self.launchNudgeAllowed, !showIntro else { return }
        offerInboxNudge(.pending)
    }

    func dismissInboxNudge() {
        withAnimation(.snappy) { inboxNudge = nil }
    }

    /// Tap on the reminder: 待处理 (the whole queue, as the tab opens it).
    func openInboxFromNudge() {
        withAnimation(.snappy) { inboxNudge = nil }
        section = .inbox
    }
}

/// The 待处理 reminder above the tab bar.
struct InboxNudgeBar: View {
    @Environment(AppModel.self) private var model
    @State private var drag: CGSize = .zero

    var body: some View {
        let waiting = model.workQueue.badgeCount
        if let kind = model.inboxNudge, waiting > 0 {
            HStack(spacing: 4) {
                Button { model.openInboxFromNudge() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "tray.full").font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
                            .accessibilityHidden(true)
                        Text(kind == .extracted ? L("documents.extracted") : LF("nudge.pending", waiting))
                            .font(Theme.body).foregroundStyle(Theme.textPrimary)
                            .lineLimit(3).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 10).padding(.leading, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(L("nudge.open.hint"))
                .accessibilityIdentifier("inbox.nudge.open")
                Button { model.dismissInboxNudge() } label: {
                    Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("nudge.close"))
                .accessibilityIdentifier("inbox.nudge.close")
            }
            .frame(maxWidth: 560)
            .barSurface()
            .padding(.horizontal, 16)
            .offset(x: drag.width, y: max(0, drag.height))
            .opacity(1 - min(0.6, Double(max(abs(drag.width) / 240, max(0, drag.height) / 120))))
            .simultaneousGesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { drag = $0.translation }
                    .onEnded { v in
                        if v.translation.height > 36 || abs(v.translation.width) > 90 {
                            model.dismissInboxNudge()
                            drag = .zero
                        } else {
                            withAnimation(.snappy) { drag = .zero }
                        }
                    }
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("inbox.nudge")
            .accessibilityAction(named: Text(L("nudge.close"))) { model.dismissInboxNudge() }
        }
    }
}

/// Room at the bottom of a page for the floating chrome (iPhone tab bar and the bars on it), so the page's last row
/// scrolls above it. Nothing on iPad / Mac (no tab bar there).
struct TabBarClearance: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var hSize

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if hSize != .regular && model.bottomChrome > 0 {
                Color.clear.frame(height: model.bottomChrome).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

extension View {
    func tabBarClearance() -> some View { modifier(TabBarClearance()) }

    /// b26: one row of a card drawn as separate rows (a lazy list): surface, rounded at the card's top / bottom, the
    /// hairline border on the outer edges only.
    func cardSlice(first: Bool, last: Bool) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: first ? Theme.radius : 0, bottomLeadingRadius: last ? Theme.radius : 0,
                                           bottomTrailingRadius: last ? Theme.radius : 0, topTrailingRadius: first ? Theme.radius : 0,
                                           style: .continuous)
        return self
            .background(Theme.surface, in: shape)
            .overlay(CardSliceEdges(top: first, bottom: last, radius: Theme.radius)
                        .stroke(Theme.hairline, lineWidth: Theme.hairlineWidth)
                        .allowsHitTesting(false))
            .clipShape(shape)
    }
}

/// The outer edges of one row of a card: both sides, plus the rounded top (first row) or bottom (last row).
struct CardSliceEdges: Shape {
    var top: Bool
    var bottom: Bool
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: 0.25, dy: 0.25)
        let rt = top ? min(radius, r.height / 2) : 0
        let rb = bottom ? min(radius, r.height / 2) : 0
        var p = Path()
        // Left side, from the bottom up.
        if bottom {
            p.move(to: CGPoint(x: r.minX + rb, y: r.maxY))
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - rb), radius: rb)
        } else {
            p.move(to: CGPoint(x: r.minX, y: rect.maxY))
        }
        if top {
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + rt))
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + rt, y: r.minY), radius: rt)
            p.addLine(to: CGPoint(x: r.maxX - rt, y: r.minY))
            p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + rt), radius: rt)
        } else {
            p.addLine(to: CGPoint(x: r.minX, y: rect.minY))
            p.move(to: CGPoint(x: r.maxX, y: rect.minY))
        }
        if bottom {
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - rb))
            p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - rb, y: r.maxY), radius: rb)
            p.addLine(to: CGPoint(x: r.minX + rb, y: r.maxY))
        } else {
            p.addLine(to: CGPoint(x: r.maxX, y: rect.maxY))
        }
        return p
    }
}
