// OiOi Cohort Atlas · P3 patient timeline (b7): every dated fact of one patient by day, labelled relative to the
// index event (D0 = index operation / thoracentesis), filters and search, the admission / ward of each fact, and
// lab trends (Swift Charts) with the reference range band. Reading only.

import SwiftUI
import Charts
import CohortCore

struct PatientChronologyView: View {
    @Environment(AppModel.self) private var model
    let patientId: String
    @State private var filter: ChronologyFilter = .all
    @State private var search = ""
    @State private var trendItem: Int?

    var body: some View {
        if let tl = model.timeline(patientId: patientId), let s = model.snapshot {
            let chrono = PatientChronology.build(tl, filter: filter, search: search, itemName: { model.itemName($0) })
            let items = LabTrend.chartableItems(labs: s.labs, patientId: patientId)
            List {
                Section {
                    Picker(L("chrono.filter"), selection: $filter) {
                        ForEach(ChronologyFilter.allCases, id: \.self) { f in Text(L("chrono.filter.\(f.rawValue)")).tag(f) }
                    }
                    .accessibilityIdentifier("chrono.filter")
                    if let at = chrono.indexAt {
                        LabeledContent(L("chrono.index"), value: DayMath.iso(at))
                    } else {
                        Text(L("chrono.noIndex")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    }
                    Text(LF("chrono.shown", chrono.shownFacts, chrono.totalFacts)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("chrono.shown")
                }
                if !items.isEmpty {
                    Section {
                        Picker(L("chrono.trend.item"), selection: Binding(get: { trendItem ?? items.first!.itemId }, set: { trendItem = $0 })) {
                            ForEach(items, id: \.itemId) { i in Text("\(model.itemName(i.itemId)) · \(i.count)").tag(i.itemId) }
                        }
                        trendChart(s.labs, itemId: trendItem ?? items.first!.itemId, index: chrono.indexAt)
                    } header: { Overline(text: L("chrono.trend")) }
                }
                ForEach(chrono.days) { d in
                    Section {
                        ForEach(d.facts) { f in
                            VStack(alignment: .leading, spacing: 2) {
                                TimelineFactRow(fact: f, flag: nil)
                                if !f.place.isEmpty { Text(f.place).font(Theme.caption2Font).foregroundStyle(Theme.textTertiary).padding(.leading, 130) }
                            }
                        }
                    } header: {
                        HStack {
                            if !d.label.isEmpty { Text(d.label).font(Theme.mono(.caption, weight: .semibold)).foregroundStyle(d.relativeDay == 0 ? Theme.accent : Theme.textPrimary) }
                            Text(d.day).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                        }
                        .accessibilityIdentifier("chrono.day.\(d.day)")
                    }
                }
                if !chrono.undated.isEmpty {
                    Section(L("stays.undated")) { ForEach(chrono.undated) { f in TimelineFactRow(fact: f, flag: nil) } }
                }
                if chrono.days.isEmpty && chrono.undated.isEmpty {
                    Section { Text(L("chrono.empty")).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                }
            }
            .listStyle(.insetGrouped)
            .pinnedSearchable(text: $search, prompt: L("chrono.search"))   // b29: not under the tab bar
            .navigationTitle(LF("chrono.title", model.patient(patientId)?.studyCode ?? ""))
            .navigationBarTitleDisplayMode(.inline)
        } else {
            EmptyStateView(symbol: "calendar", title: L("detail.empty.title"), message: "")
        }
    }

    @ViewBuilder private func trendChart(_ labs: [LabResult], itemId: Int, index: Date?) -> some View {
        let t = LabTrend.series(labs: labs.filter { $0.patientId == patientId }, itemId: itemId, index: index)
        let lo = t.points.compactMap(\.refLow).first, hi = t.points.compactMap(\.refHigh).first
        Chart {
            if let lo, let hi, let first = t.points.first?.at, let last = t.points.last?.at {
                RectangleMark(xStart: .value("t", first), xEnd: .value("t", last), yStart: .value("lo", lo), yEnd: .value("hi", hi))
                    .foregroundStyle(Theme.success.opacity(0.12))
            }
            if let index {
                RuleMark(x: .value("D0", index)).foregroundStyle(Theme.accent.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            ForEach(t.points) { p in
                LineMark(x: .value("t", p.at), y: .value(t.unit, p.value)).foregroundStyle(Theme.accent)
                PointMark(x: .value("t", p.at), y: .value(t.unit, p.value))
                    .foregroundStyle(p.flag.map { $0 != .normal } ?? false ? Theme.critical : Theme.accent)
                    .annotation(position: .top) {
                        if let d = p.relativeDay { Text(PatientChronology.relativeLabel(d)).font(.system(size: 9)).foregroundStyle(Theme.textTertiary) }
                    }
            }
        }
        .chartYAxisLabel(t.unit)
        .frame(height: 180)
        .accessibilityIdentifier("chrono.chart")
    }
}
