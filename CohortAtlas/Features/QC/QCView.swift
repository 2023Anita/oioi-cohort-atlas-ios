// OiOi Cohort Atlas · quality control: range, coding, logic and temporal conflicts, duplicated results,
// unreviewed low-confidence values. Each issue opens the patient it concerns.

import SwiftUI
import CohortCore

struct QCView: View {
    @Environment(AppModel.self) private var model
    @Binding var detail: DetailSelection?
    @State private var severity: QCSeverity? = nil

    var body: some View {
        let issues = model.qcIssues.filter { severity == nil || $0.severity == severity }
        List {
            Section {
                Picker(L("qc.filter"), selection: $severity) {
                    Text(L("qc.all")).tag(QCSeverity?.none)
                    ForEach(QCSeverity.allCases, id: \.self) { s in Text(L("qc.severity.\(s.rawValue)")).tag(QCSeverity?.some(s)) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if issues.isEmpty {
                EmptyStateView(symbol: "checkmark.shield", title: L("qc.empty.title"), message: L("qc.empty.message"))
                    .frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            ForEach(QCKind.allCases, id: \.self) { kind in
                let group = issues.filter { $0.kind == kind }
                if !group.isEmpty {
                    Section(LF("qc.kind.\(kind.rawValue)", group.count)) {
                        ForEach(group.prefix(300)) { issue in
                            Button { detail = .patient(issue.patientId) } label: { row(issue) }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("section.qc"))
    }

    private func row(_ i: QCIssue) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(color(i.severity)).frame(width: 7, height: 7).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    MonoText(text: model.patient(i.patientId)?.studyCode ?? "—", style: .caption, weight: .medium)
                    if let k = i.fieldKey, let f = model.field(k) { Text("\(f.displayId) \(f.displayLabel)").font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1) }
                }
                Text(i.detail.replacingOccurrences(of: ";", with: " · ")).font(Theme.mono(.caption)).foregroundStyle(Theme.textPrimary).lineLimit(3)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    private func color(_ s: QCSeverity) -> Color {
        switch s { case .error: Theme.critical; case .warning: Theme.caution; case .info: Theme.textTertiary }
    }
}
