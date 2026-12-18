// OiOi Cohort Atlas · b16 添加病历 pieces: the counts of a batch (共 / 已抽取 / 已归档 / 待归档 / 跳过) and 切分确认 for a
// bound PDF whose cut between admissions is doubtful (the person moves the cuts or keeps the file whole).

import SwiftUI
import CohortCore
import CohortStore

struct ImportCountsGrid: View {
    let run: ImportRun

    /// b20 (A17): two rows, each in one unit — 文件 (共 / 读取 / 跳过) and 病历 (已存入 / 已归档 / 待归档): a bound PDF is one
    /// file and several records, so one row mixing both read "共 6 · 已抽取 6 · 跳过 4" (and nothing was extracted yet).
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row(L("addRecords.row.files"), "doc.on.doc") {
                tile(L("addRecords.count.found"), run.foundCount, Theme.textPrimary, "addRecords.count.found")
                tile(L("addRecords.count.read"), run.tally.read, Theme.textPrimary, "addRecords.count.read")
                tile(L("addRecords.count.skipped"), run.skippedCount, Theme.textSecondary, "addRecords.count.skipped")
            }
            row(L("addRecords.row.records"), "doc.text") {
                tile(L("addRecords.count.stored"), run.storedCount, Theme.accent, "addRecords.count.stored")
                tile(L("addRecords.count.filed"), run.filedCount, Theme.success, "addRecords.count.filed")
                tile(L("addRecords.count.waiting"), run.waitingCount, Theme.caution, "addRecords.count.waiting")
            }
        }
    }

    private func row<Content: View>(_ title: String, _ symbol: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
            HStack(spacing: 8) { content() }
        }
    }

    private func tile(_ title: String, _ n: Int, _ color: Color, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)").font(Theme.mono(.title2).weight(.semibold)).foregroundStyle(color)
            Text(title).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(2).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

/// The skipped files of a running batch, by reason (the result page lists them in its own section).
struct ImportSkipList: View {
    let run: ImportRun

    var body: some View {
        let reasons = run.skipReasons
        if !reasons.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("addRecords.skipped.header")).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                ForEach(Array(reasons.enumerated()), id: \.offset) { _, r in
                    HStack(alignment: .firstTextBaseline) {
                        Text(r.reason).font(Theme.caption).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text("\(max(r.files.count, 1))").font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
            .accessibilityIdentifier("addRecords.progress.skipped")
        }
    }
}

/// "原 PDF 第 24 页（共 59 页）" over the page of a segment cut from a bound PDF.
struct OriginalPageBadge: View {
    let origin: DocumentOrigin?
    let page: Int
    var body: some View {
        if let o = origin {
            Label(LF("review.originalPage", o.originalPage(page), o.sourcePageCount), systemImage: "scissors")
                .font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
                .padding(10)
                .accessibilityIdentifier("review.originalPage")
        }
    }
}

/// 切分确认: one card per doubtful bound PDF.
struct SplitConfirmView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                Text(L("split.confirm.intro")).font(Theme.body).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.importRun?.splitQuestions ?? []) { q in
                SplitQuestionSection(question: q)
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("split.confirm")
    }
}

struct SplitQuestionSection: View {
    @Environment(AppModel.self) private var model
    let question: SplitQuestion

    private var starts: [Int] { model.importRun?.splitQuestions.first { $0.id == question.id }?.starts ?? question.starts }
    private var segments: [AdmissionSegment] { AdmissionSplitter.segments(pages: question.prepared.rawPages, starts: starts) }

    var body: some View {
        Section {
            ForEach(question.split.doubts, id: \.self) { d in
                Label(L("split.doubt.\(d.rawValue)"), systemImage: "exclamationmark.triangle")
                    .font(Theme.caption).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(segments) { s in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(LF("split.segment.title", s.index + 1, s.firstPage, s.lastPage)).font(Theme.body.weight(.semibold))
                        Spacer(minLength: 6)
                        Text(L("docKind.\(s.kind.rawValue)")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    }
                    if let a = s.admitDay {
                        Text(s.dischargeDay.map { LF("split.segment.dates", a, $0) } ?? LF("split.segment.admit", a))
                            .font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                    }
                    if !s.inheritedPages.isEmpty {
                        Text(LF("split.segment.inherited", s.inheritedPages.map(String.init).joined(separator: "、")))
                            .font(Theme.caption).foregroundStyle(Theme.textTertiary).fixedSize(horizontal: false, vertical: true)
                    }
                    if s.index > 0 {
                        Stepper(value: binding(for: s.index - 1), in: range(for: s.index - 1)) {
                            Text(LF("split.cut.at", s.firstPage)).font(Theme.caption)
                        }
                        .accessibilityIdentifier("split.cut.\(s.index)")
                    }
                }
                .padding(.vertical, 2)
                .accessibilityIdentifier("split.segment.\(s.index)")
            }
            HStack(spacing: 10) {
                Button(LF("split.apply", segments.count)) { RecordImport.resolveSplit(question.id, cut: true, model: model) }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("split.apply")
                Button(L("split.keepWhole")) { RecordImport.resolveSplit(question.id, cut: false, model: model) }
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("split.keepWhole")
            }
        } header: {
            Text(LF("split.header", question.fileName, question.prepared.pageCount))
        } footer: {
            Text(L("split.footer")).font(Theme.caption)
        }
    }

    private func binding(for i: Int) -> Binding<Int> {
        Binding(get: { starts.indices.contains(i) ? starts[i] : 2 }, set: { v in
            guard let qi = model.importRun?.splitQuestions.firstIndex(where: { $0.id == question.id }) else { return }
            model.importRun?.splitQuestions[qi].starts[i] = v
        })
    }

    /// A cut stays after the previous cut and before the next one.
    private func range(for i: Int) -> ClosedRange<Int> {
        let lo = (i > 0 ? starts[i - 1] : 1) + 1
        let hi = (i + 1 < starts.count ? starts[i + 1] : question.prepared.pageCount + 1) - 1
        return lo...max(lo, hi)
    }
}
