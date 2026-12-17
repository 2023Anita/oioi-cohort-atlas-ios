// OiOi Cohort Atlas · b15 (v5 step 1) bottom tab bar on iPhone: 今天 · 待处理 · 患者 · 收集 · 分析, a floating glass
// capsule (Liquid Glass on iOS 26, ultra-thin material before). It switches the same sections the sidebar lists, so
// nothing moved away: every section stays in the full list (the project menu on 今天 → 全部功能, or the back button).
// 待处理 carries the one queue total as its badge. iPad keeps the sidebar (今天 and 待处理 at its top).

import SwiftUI
import CohortCore

enum AppTab: String, CaseIterable, Identifiable {
    case today, inbox, patients, collect, analyze
    var id: String { rawValue }

    /// The section a tab opens.
    var section: ProjectSection {
        switch self {
        case .today: .today
        case .inbox: .inbox
        case .patients: .patients
        case .collect: .documents
        case .analyze: .cohort
        }
    }

    /// Which tab a section belongs to (the tab shown as selected).
    static func of(_ s: ProjectSection?) -> AppTab? {
        switch s {
        case .today?, .overview?: .today
        case .inbox?, .review?, .missing?, .qc?, .evaluation?: .inbox
        case .patients?: .patients
        case .documents?, .sharing?: .collect
        case .cohort?, .fields?, .versions?, .export?: .analyze
        case nil: nil
        }
    }

    var symbol: String {
        switch self {
        case .today: "sun.max"
        case .inbox: "tray"
        case .patients: "person.2"
        case .collect: "square.and.arrow.down"
        case .analyze: "chart.bar.xaxis"
        }
    }

    @MainActor var title: String {
        switch self {
        case .today: L("section.today")
        case .inbox: L("section.inbox")
        case .patients: L("section.patients")
        case .collect: L("group.collect")
        case .analyze: L("group.analyze")
        }
    }
}

struct AppTabBar: View {
    @Environment(AppModel.self) private var model
    var onSelect: (AppTab) -> Void

    var body: some View {
        let current = AppTab.of(model.section)
        let total = model.workQueue.total
        HStack(spacing: 2) {
            ForEach(AppTab.allCases) { t in
                let on = current == t
                Button { onSelect(t) } label: {
                    VStack(spacing: 2) {
                        Image(systemName: t.symbol).font(.system(size: 20, weight: on ? .semibold : .regular))
                            .frame(height: 24)
                            // b15 polish: the badge sits on the icon's top-right corner instead of covering the tray.
                            .overlay(alignment: .topLeading) {
                                if t == .inbox && total > 0 {
                                    Text(total > 999 ? "999+" : "\(total)")
                                        .font(.system(size: 11, weight: .bold)).monospacedDigit()
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5).frame(minWidth: 19, minHeight: 19)
                                        .background(Theme.badge, in: Capsule())
                                        .fixedSize()
                                        .alignmentGuide(.leading) { _ in -15 }
                                        .alignmentGuide(.top) { d in d.height * 0.6 }
                                        .accessibilityIdentifier("tab.inbox.badge")
                                }
                                // b19 (v2 #6): reading progress on 收集 instead of a floating bar.
                                if t == .collect {
                                    ExtractionTabBadge()
                                        .alignmentGuide(.leading) { _ in -15 }
                                        .alignmentGuide(.top) { d in d.height * 0.6 }
                                }
                            }
                        Text(t.title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(on ? Theme.accent : Theme.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(on ? Theme.accentSoft : Color.clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t == .inbox && total > 0 ? "\(t.title), \(total)" : t.title)
                .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
                .accessibilityIdentifier("tab.\(t.rawValue)")
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
        .glassSurface(cornerRadius: 32)
        .padding(.horizontal, 14)
        .padding(.bottom, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tabbar")
    }
}
