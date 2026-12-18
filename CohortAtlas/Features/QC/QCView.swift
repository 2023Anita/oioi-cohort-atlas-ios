// OiOi Cohort Atlas · quality control: range, coding, logic and temporal conflicts, duplicated results,
// unreviewed low-confidence values. Each issue opens the patient it concerns.

import SwiftUI
import CohortCore

struct QCView: View {
    @Environment(AppModel.self) private var model
    @Binding var detail: DetailSelection?
    @State private var severity: QCSeverity? = nil

    var body: some View {
        // b20 (A12/A21): low-confidence values are 待核对 (待处理), not QC findings — QC lists rule / logic errors only.
        let issues = model.qcIssues.filter { $0.kind != .unreviewedLowConfidence && (severity == nil || $0.severity == severity) }
        List {
            Section {
                Picker(L("qc.filter"), selection: $severity) {
                    Text(L("qc.all")).tag(QCSeverity?.none)
                    ForEach(QCSeverity.allCases, id: \.self) { s in Text(L("qc.severity.\(s.rawValue)")).tag(QCSeverity?.some(s)) }
                }
                .adaptiveSegmented()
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
                            Button {
                                // b15: the patient page scrolls to the variable and offers 回到队列.
                                let i = issues.firstIndex(of: issue) ?? 0
                                model.patientFocus = PatientFocus.inList(patientId: issue.patientId, fieldKey: issue.fieldKey, origin: .qc,
                                                                         index: i, count: issues.count)
                                detail = .patient(issue.patientId)
                            } label: { row(issue) }.buttonStyle(.plain)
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
                    if let k = i.fieldKey, let f = model.field(k) { Text(FieldCodes.label(f)).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(2) }
                }
                Text(message(i)).font(Theme.caption).foregroundStyle(Theme.textPrimary).lineLimit(3)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    /// Readable sentence in the in-app language (QCExplain → qc.msg.* keys), with field and code labels.
    private func message(_ i: QCIssue) -> String {
        let m = QCExplain.message(i,
                                  fieldLabel: { key in model.field(key).map { FieldCodes.label($0) } ?? key },
                                  codeLabel: { key, code in
                                      guard let c = model.field(key)?.codingTable?.codes.first(where: { $0.code == code }) else { return code }
                                      return AppLanguage.shared.code.hasPrefix("zh") || c.labelEn.isEmpty ? c.label : c.labelEn
                                  },
                                  factKind: { L("qc.fact.\($0)") },
                                  fieldType: { model.field($0)?.type })
        return m.args.isEmpty ? L(m.key) : LFA(m.key, m.args)
    }

    private func color(_ s: QCSeverity) -> Color {
        switch s { case .error: Theme.critical; case .warning: Theme.caution; case .info: Theme.textTertiary }
    }
}
