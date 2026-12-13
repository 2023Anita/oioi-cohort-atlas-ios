// OiOi Cohort Atlas · P3 multi-centre merge (b7): one centre's match report with its mapping (variable names,
// category codes, unit factors — suggestions to accept, factors typed by a person), and the per-centre
// completeness summary of the merged table. Synthetic or de-identified analysis tables only.

import SwiftUI
import CohortCore
import CohortStore

struct CenterDetailView: View {
    @Environment(AppModel.self) private var model
    let importId: String
    @State private var item: CenterImport?
    @State private var mapping = CenterMapping()
    @State private var suggestion = CenterMapping()
    @State private var factorKey = ""
    @State private var factorText = ""

    var body: some View {
        List {
            if let item, let rep = item.matchReport {
                Section {
                    LabeledContent(L("center.code"), value: item.centerCode)
                    LabeledContent(L("center.report.rows"), value: "\(rep.rows)")
                    LabeledContent(L("center.report.matched"), value: "\(rep.matchedFields)")
                    LabeledContent(L("center.mapping.rules"), value: "\(mapping.ruleCount)").accessibilityIdentifier("center.mappingRules")
                }
                // Suggestions a person accepts.
                let pending = pendingSuggestions
                if pending.ruleCount > 0 {
                    Section {
                        ForEach(pending.fieldMap.sorted(by: { $0.key < $1.key }), id: \.key) { r, l in
                            LabeledContent(r, value: "→ " + l).font(Theme.mono(.caption))
                        }
                        ForEach(pending.codeMap.sorted(by: { $0.key < $1.key }), id: \.key) { k, codes in
                            LabeledContent(k, value: codes.sorted(by: { $0.key < $1.key }).map { "\($0.key)→\($0.value)" }.joined(separator: ", "))
                                .font(Theme.mono(.caption))
                        }
                        Button { save(mapping.merging(pending)) } label: { Label(L("center.mapping.accept"), systemImage: "checkmark.circle") }
                            .accessibilityIdentifier("center.acceptSuggestions")
                    } header: { Text(L("center.mapping.suggested")) } footer: { Text(L("center.mapping.suggested.footer")).font(Theme.caption) }
                }
                // Current mapping.
                Section {
                    if mapping.isEmpty { Text(L("center.mapping.none")).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                    ForEach(mapping.fieldMap.sorted(by: { $0.key < $1.key }), id: \.key) { r, l in
                        LabeledContent(r, value: "→ " + l).font(Theme.mono(.caption))
                    }
                    ForEach(mapping.codeMap.sorted(by: { $0.key < $1.key }), id: \.key) { k, codes in
                        LabeledContent(k, value: codes.sorted(by: { $0.key < $1.key }).map { "\($0.key)→\($0.value)" }.joined(separator: ", ")).font(Theme.mono(.caption))
                    }
                    ForEach(mapping.unitFactor.sorted(by: { $0.key < $1.key }), id: \.key) { k, f in
                        LabeledContent(k, value: "× " + String(f)).font(Theme.mono(.caption))
                    }
                    if !mapping.isEmpty {
                        Button(L("center.mapping.clear"), role: .destructive) { save(CenterMapping()) }
                    }
                } header: { Text(L("center.mapping.title")) }
                // Unit factor typed by a person (never guessed).
                Section {
                    Picker(L("center.mapping.factorField"), selection: $factorKey) {
                        Text("—").tag("")
                        ForEach(numericFields, id: \.key) { f in Text("F\(f.fieldNumber) \(f.key)").tag(f.key) }
                    }
                    TextField(L("center.mapping.factor"), text: $factorText).keyboardType(.decimalPad).accessibilityIdentifier("center.factor")
                    Button(L("center.mapping.addFactor")) {
                        guard !factorKey.isEmpty, let f = Num.parse(factorText), f > 0 else { return }
                        var m = mapping; m.unitFactor[factorKey] = f; save(m); factorText = ""
                    }
                    .disabled(factorKey.isEmpty || Num.parse(factorText) == nil)
                } header: { Text(L("center.mapping.units")) } footer: { Text(L("center.mapping.units.footer")).font(Theme.caption) }
                // What still differs after the mapping.
                ForEach(CenterMismatchKind.allCases, id: \.self) { k in
                    let items = rep.mismatches.filter { $0.kind == k }
                    if !items.isEmpty {
                        Section {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, m in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.key.isEmpty ? m.remoteKey : m.key).font(Theme.mono(.body))
                                    let d = [m.detail, m.count > 0 ? LF("center.report.count", m.count) : ""].filter { !$0.isEmpty && $0 != "-" }.joined(separator: " · ")
                                    if !d.isEmpty { Text(d).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                                }
                            }
                        } header: { Text(L("center.mismatch.\(k.rawValue)")) }
                    }
                }
                if rep.mismatches.isEmpty { Section { Label(L("center.report.clean"), systemImage: "checkmark.seal").foregroundStyle(Theme.success) } }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(item?.centerCode ?? L("center.title"))
        .onAppear(perform: reload)
    }

    private var numericFields: [FieldDefinition] {
        (model.snapshot?.fields ?? []).filter { !$0.isDeprecated && ($0.type == .number || $0.type == .integer) }.sorted { $0.fieldNumber < $1.fieldNumber }
    }

    /// Suggestions not yet in the mapping.
    private var pendingSuggestions: CenterMapping {
        var p = CenterMapping()
        p.fieldMap = suggestion.fieldMap.filter { mapping.fieldMap[$0.key] == nil }
        for (k, codes) in suggestion.codeMap {
            let left = codes.filter { mapping.codeMap[k]?[$0.key] == nil }
            if !left.isEmpty { p.codeMap[k] = left }
        }
        return p
    }

    private func reload() {
        guard let repo = model.repository, let pid = model.project?.id else { return }
        item = (try? repo.centerImports(projectId: pid))?.first { $0.id == importId }
        mapping = (try? repo.centerMapping(importId: importId)) ?? CenterMapping()
        suggestion = (try? repo.suggestCenterMapping(importId: importId)) ?? CenterMapping()
    }

    private func save(_ m: CenterMapping) {
        guard let repo = model.repository else { return }
        do { try repo.saveCenterMapping(importId: importId, m); model.syncRevision += 1; reload() }
        catch { model.errorMessage = AppErrorText.message(error) }
    }
}

struct CenterSummaryView: View {
    @Environment(AppModel.self) private var model
    @State private var summary: CenterSummary?
    @State private var url: URL?

    var body: some View {
        List {
            if let s = summary {
                Section {
                    ForEach(s.centres, id: \.code) { c in
                        LabeledContent(c.code, value: LF("center.summary.rows", c.rows, Int((average(c.completeness) * 100).rounded())))
                    }
                } header: { Text(L("center.summary.centres")) } footer: { Text(L("center.summary.footer")).font(Theme.caption) }
                if !s.flags.isEmpty {
                    Section {
                        ForEach(Array(s.flags.enumerated()), id: \.offset) { _, f in
                            LabeledContent(f.column, value: LF("center.summary.flag", f.centre, Int((f.centreRate * 100).rounded()), Int((f.pooledRate * 100).rounded())))
                                .font(Theme.mono(.caption))
                        }
                    } header: { Text(L("center.summary.flags")) }
                }
                Section {
                    ForEach(Array(s.columns.enumerated()), id: \.offset) { i, col in
                        HStack {
                            Text(col).font(Theme.mono(.caption)).lineLimit(1)
                            Spacer()
                            Text(s.centres.map { "\(Int(($0.completeness[i] * 100).rounded()))" }.joined(separator: " · "))
                                .font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                } header: { Text(LF("center.summary.columns", s.centres.map(\.code).joined(separator: " · "))) }
                Section {
                    Button { export(s) } label: { Label(L("center.summary.export"), systemImage: "tablecells") }
                    if let url { ShareLink(item: url) { Label(LF("export.share", url.lastPathComponent), systemImage: "square.and.arrow.up") } }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("center.summary"))
        .onAppear {
            guard let repo = model.repository, let pid = model.project?.id else { return }
            summary = try? repo.centerSummary(projectId: pid)
        }
    }

    private func average(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }

    private func export(_ s: CenterSummary) {
        guard let p = model.project else { return }
        url = try? ExportService.write(Data(("\u{FEFF}" + s.csv).utf8), name: Exporter.safeFileName(p.name) + "_centre_completeness.csv")
    }
}
