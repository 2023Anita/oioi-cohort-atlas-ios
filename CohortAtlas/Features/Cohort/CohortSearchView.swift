// OiOi Cohort Atlas · P3 队列检索 (b7): build a cohort from conditions on variables addressed by Field ID,
// see the attrition step by step, export the cohort's wide table, save the query (shared with the department
// space) or share it as a file. Reading only: works on viewer devices too, except saving.

import SwiftUI
import UniformTypeIdentifiers
import CohortCore
import CohortStore

struct CohortSearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = CohortQuery(projectId: "", name: "")
    @State private var saved: [CohortQuery] = []
    @State private var editing: CohortCondition?
    @State private var csvURL: URL?
    @State private var queryURL: URL?
    @State private var importing = false
    @State private var pendingDelete: PendingDelete?

    var body: some View {
        let s = model.snapshot
        let fields = s?.fields ?? []
        let result = CohortEngine.run(query, fields: fields, patients: s?.patients ?? [], values: s?.values ?? [])
        List {
            if !saved.isEmpty {
                Section {
                    ForEach(saved.filter { !model.isPendingDelete($0.id) }) { q in
                        Button { load(q) } label: {
                            HStack {
                                Text(q.name).font(Theme.body).foregroundStyle(Theme.textPrimary)
                                Spacer()
                                Text(LF("cohort.conditions", q.conditions.count)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            }
                        }
                        .swipeActions {
                            Button(L("common.delete"), role: .destructive) {
                                pendingDelete = PendingDelete(title: LF("confirm.deleteQuery.title", q.name), entity: "cohortQuery", entityId: q.id, label: q.name) { delete(q) }
                            }.editAction()
                        }
                    }
                } header: { Overline(text: L("cohort.saved")) }
            }
            Section {
                TextField(L("cohort.name"), text: $query.name).accessibilityIdentifier("cohort.name")
                Picker(L("cohort.match"), selection: $query.match) {
                    Text(L("cohort.match.all")).tag(CohortMatch.all)
                    Text(L("cohort.match.any")).tag(CohortMatch.any)
                }
                .adaptiveSegmented()
                ForEach(Array(query.conditions.enumerated()), id: \.element.id) { i, c in
                    Button { editing = c } label: { conditionRow(c, step: i < result.steps.count ? result.steps[i] : nil, fields: fields) }
                        .buttonStyle(.plain)
                        .swipeActions { Button(L("common.delete"), role: .destructive) { query.conditions.removeAll { $0.id == c.id } } }
                }
                Button { editing = newCondition(fields) } label: { Label(L("cohort.addCondition"), systemImage: "plus.circle") }
                    .disabled(fields.isEmpty)
                    .accessibilityIdentifier("cohort.addCondition")
            } header: { Overline(text: L("cohort.builder")) } footer: { Text(L("cohort.builder.footer")).font(Theme.caption) }
            issuesSection(result, fields: fields)
            Section {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(result.count)").font(Theme.mono(.title2, weight: .semibold)).accessibilityIdentifier("cohort.count")
                    Text(LF("cohort.ofTotal", result.total)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    Spacer()
                }
                if let s {
                    let codes = result.patientIds.prefix(60).compactMap { id in s.patients.first { $0.id == id }?.studyCode }
                    if !codes.isEmpty {
                        Text(codes.joined(separator: "  ") + (result.count > 60 ? " …" : "")).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                    }
                }
                Button { exportCSV(result) } label: { Label(L("cohort.exportCSV"), systemImage: "tablecells") }
                    .disabled(result.count == 0)
                    .accessibilityIdentifier("cohort.exportCSV")
                if let csvURL { ShareLink(item: csvURL) { Label(LF("export.share", csvURL.lastPathComponent), systemImage: "square.and.arrow.up") } }
            } header: { Overline(text: L("cohort.result")) }
            Section {
                Button { save() } label: { Label(L("cohort.save"), systemImage: "tray.and.arrow.down") }
                    .disabled(query.name.trimmingCharacters(in: .whitespaces).isEmpty || query.conditions.isEmpty)
                    .editAction()
                    .accessibilityIdentifier("cohort.save")
                Button { exportQuery() } label: { Label(L("cohort.exportQuery"), systemImage: "doc.badge.arrow.up") }
                    .disabled(query.conditions.isEmpty)
                if let queryURL { ShareLink(item: queryURL) { Label(LF("export.share", queryURL.lastPathComponent), systemImage: "square.and.arrow.up") } }
                Button { importing = true } label: { Label(L("cohort.importQuery"), systemImage: "doc.badge.plus") }
                Button(L("cohort.new")) { query = CohortQuery(projectId: model.project?.id ?? "", name: ""); csvURL = nil; queryURL = nil }
            } footer: { Text(L("cohort.save.footer")).font(Theme.caption) }
        }
        .listStyle(.insetGrouped)
        .confirmDelete($pendingDelete)
        .navigationTitle(L("section.cohort"))
        .onAppear(perform: reload)
        .onChange(of: model.selectedProjectId) { _, _ in query = CohortQuery(projectId: model.project?.id ?? "", name: ""); reload() }
        .onChange(of: model.syncRevision) { _, _ in reload() }
        .sheet(item: $editing) { c in
            ConditionEditor(condition: c, fields: fields.filter { !$0.isDeprecated }.sorted { $0.fieldNumber < $1.fieldNumber }) { done in
                if let i = query.conditions.firstIndex(where: { $0.id == done.id }) { query.conditions[i] = done } else { query.conditions.append(done) }
                editing = nil
            }
            .appLanguage()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data]) { r in
            if case .success(let url) = r { importQuery(url) }
        }
    }

    @ViewBuilder private func conditionRow(_ c: CohortCondition, step: CohortStep?, fields: [FieldDefinition]) -> some View {
        let f = CohortEngine.field(for: c, in: fields)
        VStack(alignment: .leading, spacing: 3) {
            Text(f?.displayLabel ?? c.fieldKey).font(Theme.body).foregroundStyle(Theme.textPrimary)
            HStack(spacing: 6) {
                Text(CohortEngine.describe(c, fields: fields)).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                if let i = c.instance { Pill(text: i == 0 ? L("cohort.instance.baseline") : LF("cohort.instance.n", i), tint: Theme.textSecondary) }
            }
            if let step {
                Text(LF("cohort.step", step.matched, step.remaining)).font(Theme.caption).foregroundStyle(Theme.accent)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func issuesSection(_ r: CohortResult, fields: [FieldDefinition]) -> some View {
        if !r.issues.isEmpty {
            Section {
                ForEach(Array(r.issues.enumerated()), id: \.offset) { _, i in
                    Label(issueText(i), systemImage: "exclamationmark.triangle").font(Theme.caption).foregroundStyle(Theme.caution)
                }
            } header: { Overline(text: L("cohort.issues")) }
        }
    }

    private func issueText(_ i: CohortQueryIssue) -> String {
        switch i {
        case .unknownField(_, let id): return LF("cohort.issue.unknownField", "F\(id)")
        case .keyChanged(_, let id, let old, let new): return LF("cohort.issue.keyChanged", "F\(id)", old, new)
        case .operatorNotAllowed: return L("cohort.issue.operator")
        case .operandCount: return L("cohort.issue.operands")
        case .notANumber(_, let o): return LF("cohort.issue.number", o)
        case .unknownCode(_, let c): return LF("cohort.issue.code", c)
        case .deprecatedField(_, let id): return LF("cohort.issue.deprecated", "F\(id)")
        }
    }

    private func newCondition(_ fields: [FieldDefinition]) -> CohortCondition {
        let f = fields.filter { !$0.isDeprecated }.min { $0.fieldNumber < $1.fieldNumber }
        return CohortCondition(fieldId: f?.fieldNumber ?? 0, fieldKey: f?.key ?? "", op: .present)
    }

    private func reload() {
        guard let pid = model.project?.id else { return }
        if query.projectId != pid { query.projectId = pid }
        saved = (try? model.repository?.cohortQueries(projectId: pid)) ?? []
    }

    private func load(_ q: CohortQuery) { query = q; csvURL = nil; queryURL = nil }

    private func save() {
        guard let repo = model.repository else { return }
        do {
            query = try repo.saveCohortQuery(query)
            model.toast = L("cohort.saved.toast")
            model.syncRevision += 1
            reload()
        } catch { model.errorMessage = AppErrorText.message(error) }
    }

    private func delete(_ q: CohortQuery) {
        guard let repo = model.repository else { return }
        do { try repo.deleteCohortQuery(id: q.id); reload() } catch { model.errorMessage = AppErrorText.message(error) }
    }

    private func exportCSV(_ r: CohortResult) {
        guard let s = model.snapshot else { return }
        let csv = CohortEngine.cohortCSV(r, fields: s.fields, patients: s.patients, values: s.values)
        let name = Exporter.safeFileName(s.project.name) + "_cohort_" + Exporter.safeFileName(query.name.isEmpty ? "query" : query.name) + ".csv"
        csvURL = try? ExportService.write(Data(("\u{FEFF}" + csv).utf8), name: name)
    }

    private func exportQuery() {
        guard let d = try? CohortEngine.exportJSON(query) else { return }
        queryURL = try? ExportService.write(d, name: Exporter.safeFileName(query.name.isEmpty ? "cohort-query" : query.name) + ".cohortquery.json")
    }

    private func importQuery(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let pid = model.project?.id, let d = try? Data(contentsOf: url) else { return }
        do { query = try CohortEngine.importJSON(d, projectId: pid) } catch { model.errorMessage = AppErrorText.message(error) }
    }
}

/// One condition: variable (by Field ID), operator allowed for its type, operands, instance.
struct ConditionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var condition: CohortCondition
    let fields: [FieldDefinition]
    let onDone: (CohortCondition) -> Void

    var body: some View {
        let f = fields.first { $0.fieldNumber == condition.fieldId } ?? fields.first { $0.key == condition.fieldKey }
        NavigationStack {
            Form {
                Section {
                    Picker(L("cohort.field"), selection: Binding(get: { condition.fieldId }, set: { id in
                        condition.fieldId = id
                        condition.fieldKey = fields.first { $0.fieldNumber == id }?.key ?? ""
                        if let nf = fields.first(where: { $0.fieldNumber == id }), !CohortOperator.allowed(for: nf.type).contains(condition.op) {
                            condition.op = .present; condition.operands = []
                        }
                    })) {
                        ForEach(fields, id: \.fieldNumber) { x in Text("\(x.displayId) \(x.displayLabel)").tag(x.fieldNumber) }
                    }
                    .accessibilityIdentifier("cohort.field")
                    if let f {
                        Picker(L("cohort.op"), selection: Binding(get: { condition.op }, set: { op in
                            condition.op = op
                            let n = op.operandCount
                            if n >= 0 { condition.operands = Array((condition.operands + ["", ""]).prefix(n)) }
                        })) {
                            ForEach(CohortOperator.allowed(for: f.type), id: \.self) { op in Text(L("cohort.op.\(op.rawValue)")).tag(op) }
                        }
                        .accessibilityIdentifier("cohort.op")
                    }
                }
                if let f { operandSection(f) }
                Section {
                    Picker(L("cohort.instance"), selection: $condition.instance) {
                        Text(L("cohort.instance.any")).tag(Int?.none)
                        Text(L("cohort.instance.baseline")).tag(Int?.some(0))
                        ForEach(1..<6) { i in Text(LF("cohort.instance.n", i)).tag(Int?.some(i)) }
                    }
                } footer: { Text(L("cohort.instance.footer")).font(Theme.caption) }
            }
            .navigationTitle(L("cohort.condition")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) {
                        condition.operands = condition.operands.map { $0.trimmingCharacters(in: .whitespaces) }
                        onDone(condition)
                    }
                    .accessibilityIdentifier("cohort.conditionSave")
                }
            }
        }
    }

    @ViewBuilder private func operandSection(_ f: FieldDefinition) -> some View {
        switch condition.op.operandCount {
        case 0:
            EmptyView()
        case -1:
            Section(L("cohort.codes")) {
                ForEach(f.codingTable?.codes ?? [], id: \.code) { c in
                    Toggle(isOn: Binding(get: { condition.operands.contains(c.code) }, set: { on in
                        if on { condition.operands.append(c.code) } else { condition.operands.removeAll { $0 == c.code } }
                    })) {
                        Text("\(c.code) · \(AppLanguage.shared.code.hasPrefix("zh") || c.labelEn.isEmpty ? c.label : c.labelEn)")
                    }
                }
            }
        default:
            Section {
                ForEach(0..<condition.op.operandCount, id: \.self) { i in
                    TextField(placeholder(f, i), text: Binding(get: { i < condition.operands.count ? condition.operands[i] : "" }, set: { v in
                        while condition.operands.count <= i { condition.operands.append("") }
                        condition.operands[i] = v
                    }))
                    .keyboardType(f.type == .integer || f.type == .number ? .decimalPad : .default)
                    .accessibilityIdentifier("cohort.operand\(i)")
                }
            } footer: {
                if !f.unit.isEmpty { Text(LF("cohort.unit", f.unit)).font(Theme.caption) }
            }
        }
    }

    private func placeholder(_ f: FieldDefinition, _ i: Int) -> String {
        switch f.type {
        case .date: return "yyyy-MM-dd"
        case .datetime: return "yyyy-MM-dd HH:mm"
        case .boolean: return "1 / 0"
        default: return condition.op == .between ? (i == 0 ? L("cohort.from") : L("cohort.to")) : L("cohort.value")
        }
    }
}
