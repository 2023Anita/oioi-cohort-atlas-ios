// OiOi Cohort Atlas · extraction evaluation: per-field accuracy (exact / corrected / missed / added) and
// per-document latency of the latest extraction run of each document, against the reviewer's confirmed values or an
// imported gold standard (JSON, e.g. a synthetic report set with answers). Exportable as CSV for the method paper.

import SwiftUI
import UniformTypeIdentifiers
import CohortCore
import CohortStore

struct EvaluationView: View {
    @Environment(AppModel.self) private var model
    @State private var useGold = false
    @State private var report: EvaluationReport?
    @State private var importingGold = false
    @State private var shareURL: URL?
    @State private var showRows = false

    var body: some View {
        let s = model.snapshot
        let hasGold = s?.settings.goldStandard != nil
        List {
            Section {
                Picker(L("eval.reference"), selection: $useGold) {
                    Text(L("eval.reference.confirmed")).tag(false)
                    Text(L("eval.reference.gold")).tag(true)
                }
                .adaptiveSegmented()
                .disabled(!hasGold)
                if let name = s?.settings.goldStandardName {
                    HStack {
                        Label(name, systemImage: "checkmark.seal").font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
                        Spacer()
                        Button(L("eval.gold.remove"), role: .destructive) { setGold(nil, name: nil) }.font(Theme.caption).buttonStyle(.borderless)
                    }
                }
                Button(hasGold ? L("eval.gold.replace") : L("eval.gold.import"), systemImage: "square.and.arrow.down") { importingGold = true }
                    .accessibilityIdentifier("eval.goldImport")
            } footer: {
                Text(useGold ? L("eval.reference.gold.footer") : L("eval.reference.confirmed.footer")).font(Theme.caption)
            }

            if let r = report {
                if r.runs.isEmpty {
                    EmptyStateView(symbol: "gauge.with.dots.needle.33percent", title: L("eval.empty.title"),
                                   message: useGold ? L("eval.empty.gold") : L("eval.empty.confirmed"))
                        .frame(maxWidth: .infinity).listRowBackground(Color.clear)
                } else {
                    summarySection(r)
                    fieldsSection(r)
                    latencySection(r)
                }
                if !r.pendingDocuments.isEmpty {
                    Section { Text(LF("eval.pendingDocs", r.pendingDocuments.count)).font(Theme.caption).foregroundStyle(Theme.caution) }
                }
                if !r.unmatchedGoldFiles.isEmpty {
                    Section { Text(LF("eval.unmatched", r.unmatchedGoldFiles.count, r.unmatchedGoldFiles.prefix(5).joined(separator: ", ")))
                        .font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                }
                Section {
                    Button(L("eval.exportCSV"), systemImage: "tablecells") { exportCSV(r) }.disabled(r.runs.isEmpty)
                    if let url = shareURL {
                        ShareLink(item: url) { Label(LF("export.share", url.lastPathComponent), systemImage: "square.and.arrow.up") }
                    }
                } footer: {
                    Text(L("eval.export.footer")).font(Theme.caption)
                }
            }
            Section { ResearchNotice(compact: true).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("section.evaluation"))
        .task(id: "\(useGold)|\(s?.labs.count ?? 0)|\(s?.events.count ?? 0)|\(s?.documents.count ?? 0)|\(s?.settings.goldStandardName ?? "")|\(model.reviewer)") { reload() }
        .onAppear { reload() }
        .storyFileImporter(isPresented: $importingGold, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            importGold(urls)
        }
    }

    // MARK: sections

    @ViewBuilder private func summarySection(_ r: EvaluationReport) -> some View {
        let all = r.summary.first ?? FieldAccuracy(key: "*")
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: Theme.gap)], spacing: Theme.gap) {
                StatTile(label: L("eval.outcome.exact"), value: "\(all.exact)", tint: Theme.success)
                StatTile(label: L("eval.outcome.corrected"), value: "\(all.corrected)", tint: Theme.caution)
                StatTile(label: L("eval.outcome.missed"), value: "\(all.missed)", tint: Theme.critical)
                StatTile(label: L("eval.outcome.added"), value: "\(all.added)", tint: Theme.textSecondary)
            }
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            KeyValueRow(key: L("eval.precision"), value: pct(all.precision), mono: true)
            KeyValueRow(key: L("eval.recall"), value: pct(all.recall), mono: true)
            KeyValueRow(key: L("eval.f1"), value: pct(all.f1), mono: true)
            KeyValueRow(key: L("eval.documents"), value: "\(r.evaluatedDocuments.count)", mono: true)
        } header: {
            Text(L("eval.summary"))
        } footer: {
            Text(L("eval.summary.footer")).font(Theme.caption)
        }
    }

    @ViewBuilder private func fieldsSection(_ r: EvaluationReport) -> some View {
        let rows = r.summary.dropFirst()
        Section {
            ForEach(Array(rows)) { f in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(label(f.key)).font(Theme.body).lineLimit(2)
                        Spacer()
                        Text(pct(f.accuracy)).font(Theme.mono(.subheadline, weight: .semibold))
                    }
                    Meter(fraction: f.accuracy ?? 0, tint: (f.accuracy ?? 0) >= 0.9 ? Theme.success : Theme.accent)
                    Text(LF("eval.counts", f.exact, f.corrected, f.missed, f.added)).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
                }
                .padding(.vertical, 2)
            }
            if showRows {
                ForEach(Array(r.rows.filter { $0.outcome != .exact }.prefix(200).enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Pill(text: L("eval.outcome.\(row.outcome.rawValue)"), tint: row.outcome == .missed ? Theme.critical : Theme.caution)
                            Text(label(row.key)).font(Theme.caption).lineLimit(2)
                        }
                        Text("\(row.extracted ?? "—") → \(row.reference ?? "—")").font(Theme.mono(.caption2)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                        Text(docName(row.documentId)).font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(1)
                    }
                }
            }
            Toggle(L("eval.showDifferences"), isOn: $showRows)
        } header: {
            Text(L("eval.byField"))
        }
    }

    @ViewBuilder private func latencySection(_ r: EvaluationReport) -> some View {
        Section {
            if let l = r.latency {
                KeyValueRow(key: L("eval.latency.mean"), value: secs(l.meanSeconds), mono: true)
                KeyValueRow(key: L("eval.latency.median"), value: secs(l.medianSeconds), mono: true)
                KeyValueRow(key: L("eval.latency.p90"), value: secs(l.p90Seconds), mono: true)
                KeyValueRow(key: L("eval.latency.perPage"), value: secs(l.secondsPerPage), mono: true)
                if let m = l.meanModelSeconds { KeyValueRow(key: L("eval.latency.model"), value: secs(m), mono: true) }
            }
            let metrics = r.runs.compactMap(\.modelMetrics)
            if !metrics.isEmpty {
                let loads = metrics.compactMap(\.loadSeconds)
                if let l = loads.max() { KeyValueRow(key: L("model.test.load"), value: LF("model.seconds", l), mono: true) }
                let dTok = metrics.reduce(0) { $0 + $1.decodeTokens }, dSec = metrics.reduce(0.0) { $0 + $1.decodeSeconds }
                let pTok = metrics.reduce(0) { $0 + $1.prefillTokens }, pSec = metrics.reduce(0.0) { $0 + $1.prefillSeconds }
                if pSec > 0 { KeyValueRow(key: L("model.test.prefill"), value: LF("model.tokPerSec", Double(pTok) / pSec), mono: true) }
                if dSec > 0 { KeyValueRow(key: L("model.test.decode"), value: LF("model.tokPerSec", Double(dTok) / dSec), mono: true) }
                if let p = metrics.compactMap(\.peakFootprintBytes).max() {
                    KeyValueRow(key: L("model.test.memPeak"), value: ByteCountFormatter.string(fromByteCount: p, countStyle: .memory), mono: true)
                }
                let failed = metrics.filter { $0.errorKind != nil }
                if let k = failed.first?.errorKind {
                    Text(LF("eval.model.failures", failed.count) + " " + L(k.messageKey)).font(Theme.caption).foregroundStyle(Theme.critical)
                }
            }
            ForEach(r.runs) { run in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(docName(run.documentId)).font(Theme.body).lineLimit(1)
                        Spacer()
                        Text(secs(run.totalSeconds)).font(Theme.mono(.subheadline, weight: .semibold))
                    }
                    Text([LF("documents.pages", run.pageCount), run.textSource, run.engine,
                          run.modelStatus.isEmpty ? nil : run.modelStatus].compactMap { $0 }.joined(separator: " · "))
                        .font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary).lineLimit(2)
                    if let m = run.modelMetrics { Text(metricsLine(m)).font(Theme.mono(.caption2)).foregroundStyle(Theme.textSecondary).lineLimit(2) }
                }
            }
        } header: {
            Text(L("eval.latency"))
        }
    }

    // MARK: helpers

    private func metricsLine(_ m: ModelRunMetrics) -> String {
        var parts: [String] = []
        if let l = m.loadSeconds { parts.append(L("model.test.load") + " " + LF("model.seconds", l)) }
        if let d = m.decodeTokensPerSecond { parts.append("decode " + LF("model.tokPerSec", d)) }
        if let p = m.prefillTokensPerSecond { parts.append("prefill " + LF("model.tokPerSec", p)) }
        if let f = m.peakFootprintBytes { parts.append(L("model.test.memPeak") + " " + ByteCountFormatter.string(fromByteCount: f, countStyle: .memory)) }
        if let k = m.errorKind { parts.append("⚠︎ " + k.rawValue) }
        return parts.joined(separator: " · ")
    }

    private func reload() {
        guard let repo = model.repository, let pid = model.project?.id else { report = nil; return }
        if model.snapshot?.settings.goldStandard == nil { useGold = false }
        report = try? repo.evaluation(projectId: pid, useGold: useGold, dictionary: model.labDictionary)
    }

    private func importGold(_ urls: [URL]) {
        var parts: [GoldStandard] = []
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { continue }
            if let g = try? GoldStandard.parse(data) { parts.append(g) }
        }
        guard !parts.isEmpty else { model.errorMessage = L("eval.gold.invalid"); return }
        let merged = GoldStandard.merge(parts)
        let name = urls.count == 1 ? urls[0].lastPathComponent : LF("eval.gold.files", urls.count)
        setGold(merged.json(), name: name)
        useGold = true
        model.toast = LF("eval.gold.imported", merged.documents.count)
    }

    private func setGold(_ data: Data?, name: String?) {
        guard let pid = model.project?.id else { return }
        model.perform({ try $0.setGoldStandard(projectId: pid, data: data, name: name) })
        if data == nil { useGold = false }
        reload()
    }

    private func exportCSV(_ r: EvaluationReport) {
        let base = Exporter.safeFileName(model.project?.name ?? "project") + "_evaluation_" + (useGold ? "gold" : "confirmed")
        let files = [
            ZipEntry(name: base + "/field_accuracy.csv", data: Data(ExtractionEvaluator.accuracyCSV(r.summary, label: label).utf8)),
            ZipEntry(name: base + "/comparisons.csv", data: Data(ExtractionEvaluator.rowsCSV(r.rows, documentName: docName, label: label).utf8)),
            ZipEntry(name: base + "/document_latency.csv", data: Data(ExtractionEvaluator.latencyCSV(r.runs, documentName: docName).utf8)),
        ] + (ModelManager.shared.lastTest.map { [ZipEntry(name: base + "/device_test.csv", data: Data(ModelDeviceTest.csv([$0]).utf8))] } ?? [])
        do { shareURL = try ExportService.write(Zip.write(files), name: base + ".zip") } catch { model.errorMessage = AppErrorText.message(error) }
    }

    private func docName(_ id: String) -> String { model.document(id)?.fileName ?? id }

    /// "lab:900001" → item name; "event:diagnosis" → 诊断; "field:x" → field label.
    private func label(_ key: String) -> String {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return key }
        let zh = AppLanguage.shared.code.hasPrefix("zh")
        switch parts[0] {
        case "lab", "obs":
            if let id = Int(parts[1]), let item = model.labDictionary.item(id: id) {
                return (zh ? item.nameZh : item.name) + (item.specimen == .serum || item.specimen == .unknown ? "" : " · " + L("specimen.\(item.specimen.rawValue)"))
            }
            return String(parts[1].drop { $0 == "?" })
        case "event": return L("event.\(parts[1])")
        case "field": return model.field(parts[1]).map { "\($0.displayId) \($0.displayLabel)" } ?? parts[1]
        default: return key
        }
    }

    private func pct(_ d: Double?) -> String { d.map { "\(Int(($0 * 100).rounded()))%" } ?? "—" }
    private func secs(_ s: Double) -> String { String(format: "%.2f s", s) }
}
