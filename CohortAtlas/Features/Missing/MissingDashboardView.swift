// OiOi Cohort Atlas · missing-data dashboard: which variables are most worth filling (missing × importance ×
// chance a document can fill it) and which patients lack them. Coded absences (ND/NR/NA/UV) are answers and
// are shown apart from true gaps.

import SwiftUI
import CohortCore

struct MissingDashboardView: View {
    @Environment(AppModel.self) private var model
    @Binding var detail: DetailSelection?

    var body: some View {
        let stats = model.missingStats
        List {
            Section {
                HStack(spacing: Theme.gap) {
                    StatTile(label: L("missing.overall"), value: "\(Int((model.completeness * 100).rounded()))%", caption: L("overview.completeness.caption"))
                    StatTile(label: L("missing.gaps"), value: "\(stats.reduce(0) { $0 + $1.unexplained })",
                             caption: L("missing.gaps.caption"))
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach(stats.filter { $0.unexplained > 0 }) { st in
                    Button { detail = .field(st.fieldKey) } label: { row(st) }.buttonStyle(.plain)
                }
            } header: {
                Text(L("missing.worthFilling"))
            } footer: {
                Text(L("missing.worthFilling.footer")).font(Theme.caption)
            }
            let complete = stats.filter { $0.unexplained == 0 }
            if !complete.isEmpty {
                Section(L("missing.complete")) {
                    ForEach(complete) { st in
                        HStack {
                            Text(model.field(st.fieldKey)?.displayLabel ?? st.label).font(Theme.body)
                            Spacer()
                            Image(systemName: "checkmark").foregroundStyle(Theme.success)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("section.missing"))
    }

    private func row(_ st: FieldMissingStat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "F\(st.fieldNumber)").font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                Text(model.field(st.fieldKey)?.displayLabel ?? st.label).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(2)
                Spacer()
                Text(L("requirement.\(st.requirement.rawValue)")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
            Meter(fraction: 1 - st.missingRate, tint: st.missingRate > 0.3 ? Theme.caution : Theme.accent)
            HStack(spacing: 10) {
                Text(LF("missing.row.gaps", st.unexplained, st.patients)).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                if st.fillable > 0 { Text(LF("missing.row.fillable", st.fillable)).font(Theme.caption).foregroundStyle(Theme.accent) }
                let coded = st.coded.values.reduce(0, +)
                if coded > 0 { Text(LF("missing.row.coded", coded)).font(Theme.caption).foregroundStyle(Theme.textTertiary) }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
