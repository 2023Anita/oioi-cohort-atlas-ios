// OiOi Cohort Atlas · b15 (v5 step 1) 修正卡: fix one queue item in place, then the next — no page jumps.
// 第 n / N 条 with 上一条 / 下一条; patient + variable (definition, unit); the original text around the value with the
// line highlighted (when the item has a source document with text); the input; the four missing reasons
// 未查 ND · 未记录 NR · 不适用 NA · 无法核实 UV; the purple suggestion when an extracted candidate exists; 保存并下一条,
// 打开原文, 去患者页. After a save the 已保存 · 撤销 bar runs ~5 s and puts the value back exactly as it was.
// Lab / event / observation items are confirmed or rejected (with the same undo); sync conflicts are decided
// (保留我的 / 采用对方); QC findings without a variable lead to the patient page.

import SwiftUI
import CohortCore
import CohortStore

// b19 (proposal B): the card shows the original first — the part of the page around the value with its place framed
// (pinch to zoom, 看整页 keeps the highlight) — then the extracted value, its unit and where it came from (规则 /
// 大模型 + confidence / 导入 / 手动 / 派生), "来自化验项：癌胚抗原 1.04 ng/mL" when a lab row was folded into the value
// (confirming the value confirms it), and a yellow block with both values when the page and the value differ (no
// one-tap 采用 then). iPhone: stacked; iPad: original left, value right. The text excerpt is a folded 识别文字.
// Confirming keeps the value's provenance and writes a trace row (original shown or not).

struct FixCardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var hSize
    let request: FixCardRequest
    @State private var session: WorkSession
    @State private var text = ""
    @State private var code = ""
    @State private var missing: MissingCode?
    @State private var invalid = false
    @FocusState private var inputFocused: Bool
    /// b19: the original was on screen for this card (crop rendered or 看整页 opened).
    @State private var sawOriginal = false
    @State private var fullPage: SourceTarget?
    /// b19: on-demand lookup result for a value with no stored place (nil = not looked up yet).
    @State private var looked: SourceTarget?
    @State private var looking = false
    /// b19: which of two differing values the person chose (printed / extracted).
    @State private var mismatchChoice: String?
    @State private var recognizedOpen = false
    /// b19 抽检: sample cards taken as extracted so far.
    @State private var auditPassed: Set<String> = []
    /// b19 抽检: the taken cards as they were before, undone together with the batch.
    @State private var auditUndo: [ReviewUndo] = []
    /// b24 修改化验行 / b25: the lab row's result is an input on the card itself (prefilled with the reading, its unit
    /// beside it) — as on a value card, no 修改 to press first. Changed → 已修改 with old → new in the audit.
    @State private var labText = ""
    @State private var labUnit = ""
    @State private var labInvalid = false
    @FocusState private var labFocused: Bool
    @FocusState private var labUnitFocused: Bool
    /// b25 冲突卡: the conflicting lab row opened for editing (its original is shown above, the input under the row).
    @State private var conflictPick: String?

    init(request: FixCardRequest) {
        self.request = request
        _session = State(initialValue: WorkSession(items: request.items, startAt: request.start))
    }

    private var openIds: Set<String> { Set(model.workQueue.items(nil).map(\.id)) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if let item = session.current {
                // b20 (A31, iPad CI shots I01–I07): side by side only when the sheet is wide enough (iPad landscape). In
                // portrait the flexible original took the width and squeezed the right column to ~140 pt (DEMO-007 one
                // letter per line, 原文/抽取 broken, 未查… cut). Portrait now uses the one-column card, as on iPhone.
                GeometryReader { geo in
                    if hSize == .regular && geo.size.width >= 960 {
                        let right = min(460, max(400, geo.size.width * 0.4))
                        HStack(alignment: .top, spacing: 16) {
                            ScrollView { originalCard(item).padding(.top, 4) }
                                .frame(width: geo.size.width - right - 48)
                            VStack(spacing: 0) {
                                ScrollViewReader { proxy in
                                    ScrollView {
                                        VStack(alignment: .leading, spacing: 12) {
                                            subjectCard(item)
                                            valueCard(item)
                                            content(item)
                                            recognizedCard(item)
                                        }
                                        .padding(.top, 4).padding(.bottom, 12)
                                    }
                                    .scrollDismissesKeyboard(.interactively)
                                    .scrollBounceBehavior(.basedOnSize)
                                    .onChange(of: anyFocus) { _, on in if on { revealInput(proxy) } }
                                }
                                actions(item).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                            }
                            .frame(width: right)
                        }
                        .padding(.horizontal, 16)
                    } else {
                        VStack(spacing: 0) {
                            ScrollViewReader { proxy in
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 12) {
                                        subjectCard(item)
                                        originalCard(item)
                                        valueCard(item)
                                        content(item)
                                        recognizedCard(item)
                                    }
                                    .frame(maxWidth: 760)
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
                                }
                                .scrollDismissesKeyboard(.interactively)
                                .scrollBounceBehavior(.basedOnSize)
                                // b25: with the keyboard up the input (lab or value) is scrolled into view above the buttons.
                                .onChange(of: anyFocus) { _, on in if on { revealInput(proxy) } }
                            }
                            actions(item)
                        }
                    }
                }
            } else {
                Spacer()
                EmptyStateView(symbol: "checkmark.seal", title: L("fix.done.title"), message: L("fix.done.message"))
                Spacer()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { UndoBar() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fix.card")
        .onAppear { loadState() }
        .onChange(of: session.index) { _, _ in loadState() }
        .sheet(item: $fullPage) { t in
            FullPageSheet(target: t).appLanguage().presentationDetents([.large]).onAppear { sawOriginal = true }
        }
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44) }
                .glassButtonSurface(cornerRadius: 22)
                .accessibilityLabel(L("common.done"))
                .accessibilityIdentifier("fix.close")
            Spacer(minLength: 4)
            VStack(spacing: 2) {
                // b19: a batch's spot check reads 抽检 1/3.
                Text(request.audit != nil ? LF("audit.position", session.n, session.total) : LF("fix.position", session.n, session.total))
                    .font(Theme.headline).monospacedDigit().foregroundStyle(request.audit != nil ? Theme.accent : Theme.textPrimary)
                    .accessibilityIdentifier("fix.position")
                Text(request.context).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                Button { go(-1) } label: { Image(systemName: "chevron.up").frame(width: 44, height: 44) }
                    .disabled(request.audit != nil || session.step(-1, open: openIds) == nil)
                    .accessibilityLabel(L("fix.prev")).accessibilityIdentifier("fix.prev")
                Button { go(1) } label: { Image(systemName: "chevron.down").frame(width: 44, height: 44) }
                    .disabled(request.audit != nil || session.step(1, open: openIds) == nil)
                    .accessibilityLabel(L("fix.next")).accessibilityIdentifier("fix.next")
            }
            .font(.system(size: 16, weight: .semibold))
            .glassButtonSurface(cornerRadius: 22)
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
    }

    // MARK: subject

    private func subjectCard(_ item: WorkItem) -> some View {
        let p = item.patientId.flatMap { model.patient($0) }
        let f = item.fieldKey.flatMap { model.field($0) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let p {
                    Text(p.studyCode).font(.system(.subheadline, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10).padding(.vertical, 4).background(Theme.accentSoft, in: Capsule())
                        .accessibilityIdentifier("fix.patient")
                    Text(patientLine(p)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    // b19: who it is, on an identity-admin device (masked in privacy mode).
                    if let who = model.identityName(p.id) {
                        Text(who).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                            .accessibilityIdentifier("fix.identity")
                    }
                }
                Spacer(minLength: 4)
                statusPill(item)
            }
            if let f {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if FieldCodes.on { Text(f.displayId).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary) }
                    Text(f.displayLabel).font(.system(.title3, weight: .bold)).foregroundStyle(Theme.textPrimary)
                    if !f.unit.isEmpty && f.type != .categorical { Text(f.unit).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                }
                .accessibilityIdentifier("fix.field")
                let def = !f.definition.isEmpty ? f.definition : f.condition
                if !def.isEmpty {
                    Text(def).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(model.workTitle(item)).font(.system(.title3, weight: .bold)).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !item.findings.isEmpty {
                // b25: a conflict group carries one finding per result, all reading the same — each sentence once.
                ForEach(DuplicateConflict.unique(item.findings).prefix(3), id: \.id) { i in
                    Label(model.qcMessage(i), systemImage: i.severity == .error ? "exclamationmark.triangle.fill" : "exclamationmark.circle")
                        .font(Theme.caption).foregroundStyle(i.severity == .error ? Theme.critical : Theme.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }

    private func patientLine(_ p: Patient) -> String {
        var parts = [L("sex.\(p.sex.rawValue)")]
        if let y = p.birthYear {
            let age = Calendar.current.component(.year, from: Date()) - y
            if age > 0 && age < 130 { parts.append(LF("fix.age", age)) }
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func statusPill(_ item: WorkItem) -> some View {
        switch item.bucket {
        case .missing: pill(L("fix.status.gap"), Theme.caution, Theme.cautionSoft)
        case .review: pill(L("work.bucket.review"), Theme.caution, Theme.cautionSoft)
        case .conflict: pill(L("work.bucket.conflict"), Theme.critical, Theme.criticalSoft)
        }
    }

    private func pill(_ t: String, _ fg: Color, _ bg: Color) -> some View {
        Text(t).font(.system(.caption, weight: .semibold)).foregroundStyle(fg)
            .padding(.horizontal, 8).padding(.vertical, 3).background(bg, in: Capsule())
    }

    // MARK: original (b19)

    /// Where to look on the original for this card: the stored place, else the on-demand lookup, else the whole page.
    private func storedTarget(_ item: WorkItem) -> SourceTarget? {
        var docId: String?, page: Int?, box: SourceBox?
        if case .gap(let pid, let key) = item.subject {
            guard let f = model.field(key), let l = model.candidateLab(patientId: pid, field: f) else { return nil }
            docId = l.sourceDocumentId; page = l.sourcePage; box = l.sourceBox
        } else if case .qcGroup = item.subject {
            // b25: the opened conflict row's original, else the first row that has one.
            let rows = conflictLabs(item)
            guard let l = rows.first(where: { $0.id == conflictPick && $0.sourceDocumentId != nil })
                    ?? rows.first(where: { $0.sourceDocumentId != nil }) else { return nil }
            docId = l.sourceDocumentId; page = l.sourcePage; box = l.sourceBox
        } else if let e = model.reviewEvidence(item) {
            docId = e.documentId ?? item.documentId; page = e.page; box = e.box
        } else {
            docId = item.documentId
        }
        guard let d = model.document(docId), let url = DocumentPipeline.fileURL(d), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return SourceTarget(documentId: d.id, url: url, page: page ?? 1, box: box, located: box != nil)
    }

    @ViewBuilder private func originalCard(_ item: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "doc.richtext").foregroundStyle(Theme.textSecondary)
                Text(L("review.original.title")).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                if let t = looked ?? storedTarget(item), let d = model.document(t.documentId) {
                    Text(d.fileName + " · " + LF("fix.page", t.page)).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            if let t = looked ?? storedTarget(item) {
                if !t.located && looking {
                    ProgressView(L("review.original.loading")).frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    SourceCropView(target: t, onShown: { sawOriginal = true }, onFullPage: { fullPage = t })
                }
            } else {
                Label(L("review.original.noFile"), systemImage: "doc.questionmark").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("fix.original.none")
            }
        }
        .card(padding: 14)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fix.original")
        .task(id: item.id) { await lookUp(item) }
        .id("fix.original.\(item.id).\(conflictPick ?? "")")
    }

    /// A value with no stored place is looked up once (text layer words / OCR of the page that holds it).
    private func lookUp(_ item: WorkItem) async {
        looked = nil
        guard let t = storedTarget(item), !t.located, let e = model.reviewEvidence(item), let d = model.document(t.documentId),
              let q = SourceLookup.query(for: item, evidence: e, model: model) else { return }
        looking = true
        let loc = await SourceLookup.locate(q, document: d)
        looking = false
        guard session.current?.id == item.id else { return }
        if let loc { looked = SourceTarget(documentId: t.documentId, url: t.url, page: loc.page, box: loc.box, located: true) }
        else { looked = SourceTarget(documentId: t.documentId, url: t.url, page: e.page ?? 1, box: nil, located: false) }
    }

    /// The extracted value, its unit and source; the fact it came from; both values when the page differs.
    @ViewBuilder private func valueCard(_ item: WorkItem) -> some View {
        if let e = model.reviewEvidence(item), !e.value.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(L("review.extractedValue")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 4)
                    SourceTagPill(tag: e.tag, confidence: e.confidence)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(shownValue(e, item)).font(.system(.title2, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.textPrimary)
                        .accessibilityIdentifier("fix.value")
                    if !e.unit.isEmpty { Text(e.unit).font(Theme.body).foregroundStyle(Theme.textSecondary) }
                }
                if let f = e.fromFact {
                    VStack(alignment: .leading, spacing: 2) {
                        // b20 (A7): the unit once ("36.8 °C", not "36.8°C °C"); an observation says 来自观察记录.
                        // b20 (tour 052): one L() per key — a key inside a ternary is missed by tools/extract_keys and dropped from the
                        // catalog (the card showed the raw review.fromFact / review.fromFact.note).
                        Label(e.fromObservation ? LF("review.fromObservation", f.name, ReviewUnitText.join(f.value, unit: f.unit))
                                                : LF("review.fromFact", f.name, ReviewUnitText.join(f.value, unit: f.unit)),
                              systemImage: e.fromObservation ? "waveform.path.ecg" : "testtube.2")
                            .font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                        if item.linked != nil {
                            Text(e.fromObservation ? L("review.fromObservation.note") : L("review.fromFact.note")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("fix.fromFact")
                }
                if e.consistency.state == .sameAfterConversion {
                    Label(L("review.mismatch.conversion"), systemImage: "arrow.left.arrow.right").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                if e.consistency.state == .differs { mismatchBlock(e, item) }
                modelFlagsBlock(item)
                candidatesBlock(item)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(e.consistency.state == .differs ? Theme.cautionSoft : Theme.surface,
                        in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .strokeBorder(e.consistency.state == .differs ? Theme.caution : Theme.hairline, lineWidth: e.consistency.state == .differs ? 1.5 : Theme.hairlineWidth))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(e.consistency.state == .differs ? "fix.valueCard.mismatch" : "fix.valueCard")
        }
    }

    /// b21: what the extraction noted about a model value — it also marked the field missing, or its evidence is under
    /// another specimen. One L() per key (tools/extract_keys).
    @ViewBuilder private func modelFlagsBlock(_ item: WorkItem) -> some View {
        if case .value(let id) = item.subject, let v = model.value(id), v.reviewStatus == .pending, !v.modelFlags.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if v.modelFlags.contains(.alsoMarkedMissing) {
                    Label(L("review.modelFlag.alsoMissing"), systemImage: "exclamationmark.triangle")
                        .accessibilityIdentifier("fix.modelFlag.alsoMissing")
                }
                if v.modelFlags.contains(.specimenMismatch) {
                    Label(L("review.modelFlag.specimen"), systemImage: "drop.triangle")
                        .accessibilityIdentifier("fix.modelFlag.specimen")
                }
            }
            .font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.caution)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func shownValue(_ e: ReviewEvidence, _ item: WorkItem) -> String {
        if case .value(let id) = item.subject, let v = model.value(id), let f = model.field(v.fieldKey), let raw = v.value {
            let s = model.shownValue(raw, field: f)
            return f.unit.isEmpty ? s : String(s.dropLast(f.unit.count + 1))
        }
        return e.value
    }

    /// b20 (A8): the same item read more than once on this page (体温 36.8 / 体温（复测）38.2) — every candidate listed,
    /// so the person picks knowingly (such an item is never confirmed in a batch).
    @ViewBuilder private func candidatesBlock(_ item: WorkItem) -> some View {
        let cands = ReviewBatch.candidates(item, in: model.reviewContext)
        if !cands.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Label(L("review.candidates.title"), systemImage: "list.bullet.rectangle").font(Theme.caption.weight(.bold)).foregroundStyle(Theme.caution)
                let isLab: Bool = { if case .lab = item.subject { return true } else { return false } }()
                ForEach(Array(cands.enumerated()), id: \.offset) { i, c in
                    // b25: on a lab card the readings are tappable — the one tapped goes into the input below.
                    let on = isLab ? labText.trimmingCharacters(in: .whitespaces) == ReviewUnitText.strip(c.value, unit: c.unit) : c.isOwn
                    let row = HStack(spacing: 6) {
                        Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.caption).foregroundStyle(on ? Theme.accent : Theme.textTertiary)
                        Text(c.name).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(ReviewUnitText.join(c.value, unit: c.unit)).font(Theme.mono(.caption, weight: on ? .semibold : .regular))
                            .foregroundStyle(c.excluded ? Theme.textTertiary : Theme.textPrimary)
                            .strikethrough(c.excluded)
                    }
                    if isLab {
                        Button { pickLabCandidate(c) } label: { row.frame(minHeight: 32).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("fix.lab.candidate.\(i)")
                            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    } else {
                        row
                    }
                }
                if isLab {
                    Text(L("fix.lab.pickCandidate")).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(L("review.candidates.note")).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .background(Theme.cautionSoft, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("fix.candidates")
        }
    }

    /// Page and value differ: both shown; the value is taken only after a choice (and the original was seen).
    private func mismatchBlock(_ e: ReviewEvidence, _ item: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L("review.mismatch.title"), systemImage: "exclamationmark.triangle.fill").font(Theme.caption.weight(.bold)).foregroundStyle(Theme.caution)
            HStack(spacing: 8) {
                choice(LF("review.mismatch.printed", e.consistency.printed + (e.consistency.printedUnit.isEmpty ? "" : " " + e.consistency.printedUnit)),
                       value: ResultValueParser.parse(e.consistency.printed).value.map(Num.text) ?? e.consistency.printed,
                       label: L("review.mismatch.usePrinted"), id: "printed")
                choice(LF("review.mismatch.extracted", e.value + (e.unit.isEmpty ? "" : " " + e.unit)), value: e.value,
                       label: L("review.mismatch.useExtracted"), id: "extracted")
            }
            if mismatchChoice == nil {
                Text(L("review.mismatch.blocked")).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fix.mismatch")
    }

    private func choice(_ title: String, value: String, label: String, id: String) -> some View {
        let on = mismatchChoice == id
        return Button {
            mismatchChoice = id
            if case .value = session.current?.subject { text = value; missing = nil }
            // b25: on a lab card the choice goes into the input (原文 → the printed value and unit; 抽取 → the reading).
            if let cur = session.current, case .lab(let lid) = cur.subject, let l = model.lab(lid), let e = model.reviewEvidence(cur) {
                if id == "printed" {
                    labText = e.consistency.printed.trimmingCharacters(in: .whitespaces)
                    if !e.consistency.printedUnit.isEmpty { labUnit = e.consistency.printedUnit }
                } else {
                    labText = LabHandEdit.prefill(l); labUnit = l.unit
                }
                labInvalid = false
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.subheadline, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.textPrimary)
                Text(label).font(Theme.caption).foregroundStyle(on ? Theme.accent : Theme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(on ? Theme.accentSoft : Theme.surface, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(on ? Theme.accent : Theme.hairline, lineWidth: on ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("fix.mismatch.\(id)")
    }

    /// The text excerpt read from the page (text layer / OCR), folded: it is the record's own text, not a model output.
    @ViewBuilder private func recognizedCard(_ item: WorkItem) -> some View {
        if let e = model.evidence(for: item) {
            DisclosureGroup(isExpanded: $recognizedOpen) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(e.snippet.lines.enumerated()), id: \.offset) { i, line in
                        Text(line).font(.system(.footnote, design: .monospaced)).foregroundStyle(Theme.paperText)
                            .lineLimit(2)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(i == e.snippet.highlight ? Theme.mark : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                            .accessibilityIdentifier(i == e.snippet.highlight ? "fix.evidence.highlight" : "fix.evidence.line")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Theme.paper, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            } label: {
                Text(L("review.recognized")).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tint(Theme.textSecondary)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("fix.evidence")
        }
    }

    // MARK: content by kind

    @ViewBuilder private func content(_ item: WorkItem) -> some View {
        switch item.subject {
        case .syncConflict(let id):
            if let c = model.workQueue.conflictDetails[id] { conflictContent(c, item) }
        case .lab(let id):
            factContent(item)
            if let l = model.lab(id) { labInputBox(l) { labPrimary(item) } }
        case .event, .observation:
            factContent(item)
        case .qcGroup:
            if conflictLabs(item).count > 1 { conflictRows(item) }
            else { Text(L("fix.qc.openPatient")).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true) }
        default:
            if let k = item.fieldKey, let f = model.field(k), item.patientId != nil {
                valueInput(f, item)
            } else {
                Text(L("fix.qc.openPatient")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func valueInput(_ f: FieldDefinition, _ item: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // b15 fix: the suggestion comes first (right under the original text it was read from), so it is on the
            // first screen and never hidden behind the buttons at the bottom (iPad sheet, small iPhones).
            if case .gap = item.subject, let s = model.suggestion(for: item) { suggestionCard(s, f) }
            if let table = f.codingTable, !table.codes.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(table.codes, id: \.code) { c in
                        let on = code == c.code && missing == nil
                        Button { code = on ? "" : c.code; missing = nil } label: {
                            Text(AppLanguage.shared.code.hasPrefix("zh") || c.labelEn.isEmpty ? c.label : c.labelEn)
                                .font(.system(.subheadline, weight: .semibold))
                                .foregroundStyle(on ? Color.white : Theme.textPrimary)
                                .padding(.horizontal, 14).frame(minHeight: 40)
                                .background(on ? Theme.accentFill : Theme.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(on ? Color.clear : Theme.hairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fix.code.\(c.code)")
                    }
                }
            } else {
                HStack {
                    TextField(L("value.placeholder"), text: $text)
                        .font(.system(.title2, weight: .semibold).monospacedDigit())
                        .keyboardType(f.type == .number || f.type == .integer ? .numbersAndPunctuation : .default)
                        .focused($inputFocused)
                        .submitLabel(.next)
                        .onSubmit { saveValue(f, item) }
                        .onChange(of: text) { _, t in if !t.isEmpty { missing = nil }; invalid = false }
                        .accessibilityIdentifier("fix.input")
                    if !f.unit.isEmpty { Text(f.unit).font(Theme.body).foregroundStyle(Theme.textSecondary) }
                    if inputFocused { hideKeyboardButton }
                }
                .id("fix.inputAnchor")
                .padding(.horizontal, 16).frame(minHeight: 56)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .strokeBorder(invalid ? Theme.critical : (inputFocused ? Theme.accent : Theme.hairline), lineWidth: inputFocused || invalid ? 2 : 1))
                if invalid { Text(L("value.invalid")).font(Theme.caption).foregroundStyle(Theme.critical) }
            }
            Text(L("fix.orMissing")).font(Theme.caption).foregroundStyle(Theme.textSecondary).padding(.top, 2)
            HStack(spacing: 8) {
                ForEach(MissingCode.allCases, id: \.self) { m in
                    let on = missing == m
                    Button {
                        missing = on ? nil : m
                        if missing != nil { text = ""; code = ""; inputFocused = false }
                    } label: {
                        VStack(spacing: 1) {
                            Text(m.localized).font(.system(.subheadline, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            Text(m.rawValue).font(.system(.caption2, weight: .medium)).foregroundStyle(on ? Color.white.opacity(0.85) : Theme.textSecondary)
                        }
                        .foregroundStyle(on ? Color.white : Theme.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(on ? Theme.accentFill : Theme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(on ? Color.clear : Theme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("fix.missing.\(m.rawValue)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    private func suggestionCard(_ s: WorkSuggestion, _ f: FieldDefinition) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(Theme.suggestion).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(L(s.byModel ? "fix.suggestion.ai" : "fix.suggestion.extracted")).font(Theme.caption.weight(.bold)).foregroundStyle(Theme.suggestion)
                Text(LF("fix.suggestion.text", model.shownValue(s.value, field: f), Int((s.confidence * 100).rounded())))
                    .font(Theme.body).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                if let d = s.documentName {
                    Text(d).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Button(L("fix.suggestion.use")) {
                if f.codingTable?.codes.isEmpty == false { code = s.value } else { text = s.value }
                missing = nil
            }
            .font(Theme.body.weight(.semibold)).foregroundStyle(Theme.suggestion)
            .accessibilityIdentifier("fix.suggestion.use")
        }
        .padding(12)
        .background(Theme.suggestionSoft, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fix.suggestion")
    }

    @ViewBuilder private func factContent(_ item: WorkItem) -> some View {
        if model.reviewEvidence(item) == nil { factFallback(item) }
    }

    private func factFallback(_ item: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("fix.extracted")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            Text(factValue(item)).font(.system(.title2, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let c = item.confidence {
                Text(LF("work.reason.confidence", Int((c * 100).rounded()))).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }

    private func factValue(_ item: WorkItem) -> String {
        switch item.subject {
        case .lab(let id):
            guard let l = model.lab(id) else { return "—" }
            return l.displayValue + (l.unit.isEmpty ? "" : " " + l.unit)
        case .observation(let id):
            guard let o = model.observation(id) else { return "—" }
            return o.shownWithUnit
        case .event(let id):
            guard let e = model.event(id) else { return "—" }
            return e.name.isEmpty ? e.rawText : e.name
        default: return "—"
        }
    }

    private func conflictContent(_ c: WorkConflict, _ item: WorkItem) -> some View {
        let f = item.fieldKey.flatMap { model.field($0) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ConflictValueBox(value: model.shownValue(c.localValue, field: f), who: c.localAuthor.isEmpty ? L("space.thisDevice") : c.localAuthor, at: c.localAt)
                    .accessibilityIdentifier("fix.conflict.local")
                ConflictValueBox(value: model.shownValue(c.incomingValue, field: f), who: c.incomingAuthor.isEmpty ? L("conflict.theirs") : c.incomingAuthor, at: c.incomingAt)
                    .accessibilityIdentifier("fix.conflict.incoming")
            }
            Text(L("conflict.footer")).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: actions

    @ViewBuilder private func actions(_ item: WorkItem) -> some View {
        VStack(spacing: 10) {
            primaryAction(item)
            // b25: while typing, only the main buttons stay above the keyboard (打开原文 / 去患者页 come back after).
            if !anyFocus {
            HStack(spacing: 10) {
                if let docId = sourceDocument(item) {
                    Button { leave { model.openDocument(docId) } } label: { Label(L("fix.openSource"), systemImage: "doc.text").frame(maxWidth: .infinity) }
                        .buttonStyle(.quiet)
                        .accessibilityIdentifier("fix.openSource")
                }
                if let pid = item.patientId {
                    Button {
                        let focus = PatientFocus(patientId: pid, fieldKey: item.fieldKey, itemId: item.id, origin: .inbox, n: session.n, total: session.total)
                        leave { model.openPatient(focus) }
                    } label: { Label(L("fix.openPatient"), systemImage: "person").frame(maxWidth: .infinity) }
                        .buttonStyle(.quiet)
                        .accessibilityIdentifier("fix.openPatient")
                }
            }
            }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
        .background(.bar)
    }

    @ViewBuilder private func primaryAction(_ item: WorkItem) -> some View {
        switch item.subject {
        case .syncConflict(let id):
            HStack(spacing: 10) {
                Button { model.resolveWorkConflict(id, takeTheirs: false); advance(from: item) } label: { Text(L("conflict.keepMine")).frame(maxWidth: .infinity) }
                    .buttonStyle(.secondary).accessibilityIdentifier("fix.conflict.keepMine")
                Button { model.resolveWorkConflict(id, takeTheirs: true); advance(from: item) } label: { Text(L("conflict.takeTheirs")).frame(maxWidth: .infinity) }
                    .buttonStyle(.primary).accessibilityIdentifier("fix.conflict.takeTheirs")
            }
            .editAction()
        case .lab:
            // b25: 不采用 · 确认并下一条, as on a value card — the input above is already editable (no 修改 button).
            HStack(spacing: 10) {
                Button { decideFact(item, accept: false) } label: { Text(L("fix.reject")).frame(maxWidth: .infinity) }
                    .buttonStyle(.secondary).frame(maxWidth: 130).accessibilityIdentifier("fix.reject")
                Button { labPrimary(item) } label: {
                    Text(labPrimaryTitle(item)).lineLimit(2).minimumScaleFactor(0.85).frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary).accessibilityIdentifier("fix.accept")
                .disabled(labText.trimmingCharacters(in: .whitespaces).isEmpty
                          || (isMismatch(item) && mismatchChoice == nil && !labChanged(item)))
            }
            .editAction()
        case .event, .observation:
            HStack(spacing: 10) {
                Button { decideFact(item, accept: false) } label: { Text(L("fix.reject")).frame(maxWidth: .infinity) }
                    .buttonStyle(.secondary).accessibilityIdentifier("fix.reject")
                if isMismatch(item) && mismatchChoice == "printed" {
                    // b20 (A20): 原文 chosen — other facts cannot be rewritten here, so the button says to reject it.
                    Button {} label: { Text(L("fix.printedReject")).frame(maxWidth: .infinity) }
                        .buttonStyle(.primary).disabled(true).accessibilityIdentifier("fix.accept")
                } else {
                    Button { decideFact(item, accept: true) } label: { Text(mustChoose(item) ?? L("fix.acceptNext")).frame(maxWidth: .infinity) }
                        .buttonStyle(.primary).accessibilityIdentifier("fix.accept")
                        // b19: page and value differ → no one-tap 采用 (choose after looking at the original).
                        .disabled(isMismatch(item) && mismatchChoice != "extracted")
                }
            }
            .editAction()
        default:
            if let k = item.fieldKey, let f = model.field(k), item.patientId != nil {
                Button { saveValue(f, item) } label: { Text(mustChoose(item) ?? (isPendingAsIs(item, f) ? L("fix.acceptNext") : L("fix.saveNext"))).frame(maxWidth: .infinity) }
                    .buttonStyle(.primary)
                    .disabled(!canSave(f) || (isMismatch(item) && mismatchChoice == nil))
                    .editAction()
                    .accessibilityIdentifier("fix.save")
            } else {
                Button { go(1) } label: { Text(L("fix.next")).frame(maxWidth: .infinity) }
                    .buttonStyle(.secondary)
                    .disabled(session.step(1, open: openIds) == nil)
            }
        }
    }

    /// b20 (A3): page and value differ and nothing is chosen yet → the disabled button says what to do first.
    private func mustChoose(_ item: WorkItem) -> String? {
        guard isMismatch(item), mismatchChoice == nil, let e = model.reviewEvidence(item) else { return nil }
        let printed = e.consistency.printed + (e.consistency.printedUnit.isEmpty ? "" : " " + e.consistency.printedUnit)
        return LF("fix.chooseFirst", printed, ReviewUnitText.join(e.value, unit: e.unit))
    }

    private func sourceDocument(_ item: WorkItem) -> String? {
        if let e = model.evidence(for: item) { return e.documentId }
        if let d = item.documentId, model.document(d) != nil { return d }
        return nil
    }

    private func canSave(_ f: FieldDefinition) -> Bool {
        if missing != nil { return true }
        if f.codingTable?.codes.isEmpty == false { return !code.isEmpty }
        return !text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: state

    private func loadState() {
        invalid = false
        sawOriginal = false; mismatchChoice = nil; recognizedOpen = false; looked = nil
        labInvalid = false; labFocused = false; labUnitFocused = false; labText = ""; labUnit = ""; conflictPick = nil
        guard let item = session.current else { return }
        if case .lab(let id) = item.subject, let l = model.lab(id) {
            labText = LabHandEdit.prefill(l)
            labUnit = l.unit
        }
        text = ""; code = ""; missing = nil
        if let pid = item.patientId, let k = item.fieldKey, let v = model.currentValue(patientId: pid, fieldKey: k) {
            text = v.value ?? ""
            code = v.value ?? ""
            missing = v.missing
        }
    }

    private func go(_ dir: Int) {
        if let i = session.step(dir, open: openIds) { withAnimation(.snappy) { session.index = i } }
    }

    /// After a save: the next open item; none left → close with a short note.
    private func advance(from item: WorkItem) {
        let saved = session.index
        if let i = session.step(1, open: openIds) {
            withAnimation(.snappy) { session.index = i }
        } else if let i = session.step(-1, open: openIds), i != saved {
            withAnimation(.snappy) { session.index = i }
        } else {
            model.toast = L("fix.done.title")
            dismiss()
        }
    }

    private func saveValue(_ f: FieldDefinition, _ item: WorkItem) {
        guard let pid = item.patientId, canSave(f) else { return }
        var value: String? = nil
        if missing == nil {
            let raw = f.codingTable?.codes.isEmpty == false ? code : text.trimmingCharacters(in: .whitespaces)
            let (v, m, issue) = TableImporter.normalize(raw, for: f)
            if issue != nil && m == nil { invalid = true; return }
            if let m { missing = m } else { value = v }
        }
        let savedIndex = session.index
        let undo: @MainActor () -> Void = { [savedIndex] in
            // 撤销: back to the card that was saved, showing the value as it was.
            session.index = savedIndex
            loadState()
        }
        // b19: the waiting value taken over as it is → confirmed with its provenance (and the folded lab row).
        if isPendingAsIs(item, f), missing == nil, value == model.currentValue(patientId: pid, fieldKey: f.key)?.value {
            if isLastAuditCard(item) { inputFocused = false; finishAudit(last: item); return }
            let before = request.audit != nil ? model.auditUndoSnapshot(item) : []
            if model.confirm(item, sawOriginal: sawOriginal, batch: request.audit != nil, undoable: request.audit == nil,
                             onUndo: request.audit != nil ? nil : undo) {
                auditUndo += before
                inputFocused = false
                if request.audit != nil { auditTaken(item) } else { advance(from: item) }
            }
            return
        }
        let ok = model.saveFix(patientId: pid, field: f, value: value, missing: missing, onUndo: undo)
        if ok {
            model.traceSave(patientId: pid, fieldKey: f.key, sawOriginal: sawOriginal)
            inputFocused = false
            // 抽检: a changed card sends the whole batch back to one-by-one review.
            if request.audit != nil { auditFailed() } else { advance(from: item) }
        }
    }

    /// The card's value waits for review and the input still shows it unchanged.
    private func isPendingAsIs(_ item: WorkItem, _ f: FieldDefinition) -> Bool {
        guard case .value(let id) = item.subject, let v = model.value(id), v.reviewStatus == .pending, missing == nil else { return false }
        let current = f.codingTable?.codes.isEmpty == false ? code : text.trimmingCharacters(in: .whitespaces)
        return current == (v.value ?? "")
    }

    private func isMismatch(_ item: WorkItem) -> Bool { model.reviewEvidence(item)?.consistency.state == .differs }

    /// b20 (A20): the lab row takes the value printed on the page (报告原文 77, not the model's 7.7).
    private func takePrinted(_ item: WorkItem) {
        guard case .lab(let id) = item.subject, var l = model.lab(id), let e = model.reviewEvidence(item), let pid = model.project?.id else { return }
        let original = l
        let parsed = ResultValueParser.parse(e.consistency.printed)
        if let v = parsed.value { l.value = v; l.valueText = "" } else { l.value = nil; l.valueText = e.consistency.printed }
        l.valueRaw = e.consistency.printed
        if !e.consistency.printedUnit.isEmpty { l.unit = Units.normalize(e.consistency.printedUnit) }
        _ = pid
        commitLabEdit(item, original: original, edited: l)
    }

    // MARK: 化验行直接修改 (b24 → b25)

    /// Some input on the card has the keyboard.
    private var anyFocus: Bool { labFocused || labUnitFocused || inputFocused }

    private func revealInput(_ proxy: ScrollViewProxy) {
        Task { @MainActor in
            // After the keyboard has moved the buttons up.
            try? await Task.sleep(for: .milliseconds(350))
            withAnimation(.snappy) { proxy.scrollTo("fix.inputAnchor", anchor: .bottom) }
        }
    }

    private func hideKeyboard() { labFocused = false; labUnitFocused = false; inputFocused = false }

    /// The input no longer shows the row's own reading and unit.
    private func labChanged(_ item: WorkItem) -> Bool {
        guard case .lab(let id) = item.subject, let l = model.lab(id) else { return false }
        return labChangedFor(l)
    }

    private func labChangedFor(_ l: LabResult) -> Bool {
        labText.trimmingCharacters(in: .whitespaces) != LabHandEdit.prefill(l)
            || Units.normalize(labUnit.trimmingCharacters(in: .whitespaces)) != Units.normalize(l.unit)
    }

    /// 确认并下一条 while the input shows the reading; 保存并下一条 once it was changed (as on a value card); 采用原文值
    /// when 原文 was chosen and the input holds the printed value.
    private func labPrimaryTitle(_ item: WorkItem) -> String {
        if isMismatch(item), mismatchChoice == "printed", labHoldsPrinted(item) { return L("fix.takePrinted") }
        if labChanged(item) { return L("fix.saveNext") }
        return mustChoose(item) ?? L("fix.acceptNext")
    }

    private func labHoldsPrinted(_ item: WorkItem) -> Bool {
        guard let e = model.reviewEvidence(item) else { return false }
        let t = labText.trimmingCharacters(in: .whitespaces)
        return t == e.consistency.printed.trimmingCharacters(in: .whitespaces)
            && (e.consistency.printedUnit.isEmpty || Units.normalize(labUnit) == Units.normalize(e.consistency.printedUnit))
    }

    /// The input read like a printed result: unchanged → confirmed as it is; changed → 已修改 (old → new in the audit).
    private func labPrimary(_ item: WorkItem) {
        guard case .lab(let id) = item.subject, let l = model.lab(id) else { return }
        if isMismatch(item), mismatchChoice == "printed", labHoldsPrinted(item) {
            labFocused = false; labUnitFocused = false
            takePrinted(item)
            return
        }
        switch LabHandEdit.apply(labText, unit: labUnit, to: l) {
        case .empty, .invalid:
            labInvalid = true
        case .unchanged:
            if isMismatch(item) && mismatchChoice == nil { return }
            labFocused = false; labUnitFocused = false
            decideFact(item, accept: true)
        case .edited(let r):
            labFocused = false; labUnitFocused = false
            commitLabEdit(item, original: l, edited: r)
        }
    }

    /// The same item read more than once on this page: tapping a reading puts it (and its unit) into the input.
    private func pickLabCandidate(_ c: ReviewCandidate) {
        labText = ReviewUnitText.strip(c.value, unit: c.unit)
        if !c.unit.isEmpty { labUnit = c.unit }
        labInvalid = false
    }

    /// A lab row edited by hand (typed, or 采用原文值): 已修改 with who and when, an audit row old → new, undo for ~5 s;
    /// in a spot check a changed card sends the whole batch back to one-by-one review.
    private func commitLabEdit(_ item: WorkItem, original: LabResult, edited: LabResult) {
        guard let pid = model.project?.id else { return }
        let savedIndex = session.index
        let ok = model.decide([.lab(original)], message: L("undo.edited"), seconds: AppModel.fixUndoSeconds,
                              onUndo: { session.index = savedIndex; loadState() }) { repo in
            try repo.review(labId: edited.id, decision: .edit(edited), actor: model.reviewer, projectId: pid)
            try repo.runDerivations(projectId: pid, actor: "rule")
        }
        if ok {
            if let p = item.patientId { model.recordLastWork(patientId: p, fieldKey: item.fieldKey) }
            if request.audit != nil { auditFailed(); return }
            advance(from: item)
        }
    }

    /// b25: closes the keyboard (the buttons under the card come back).
    private var hideKeyboardButton: some View {
        Button { hideKeyboard() } label: {
            Image(systemName: "keyboard.chevron.compact.down").font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.textSecondary).frame(width: 40, height: 40)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("fix.hideKeyboard"))
        .accessibilityIdentifier("fix.hideKeyboard")
    }

    /// b25: the lab row's result as an input, as on a value card — prefilled with the reading, the unit beside it (it
    /// can be changed too). Changed, it shows the reading it replaces; letters on a number row are refused in red.
    @ViewBuilder private func labInputBox(_ l: LabResult, onSubmit: @escaping () -> Void) -> some View {
        let changed = labChangedFor(l)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TextField(L("fix.lab.placeholder"), text: $labText)
                    .font(.system(.title2, weight: .semibold).monospacedDigit())
                    .keyboardType(l.value != nil ? .numbersAndPunctuation : .default)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($labFocused)
                    .submitLabel(.next)
                    .onSubmit(onSubmit)
                    .onChange(of: labText) { _, _ in labInvalid = false }
                    .accessibilityIdentifier("fix.lab.input")
                TextField(L("lab.unit"), text: $labUnit)
                    .font(Theme.body).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($labUnitFocused)
                    .frame(width: 84)
                    .onChange(of: labUnit) { _, _ in labInvalid = false }
                    .accessibilityIdentifier("fix.lab.unit")
                if labFocused || labUnitFocused { hideKeyboardButton }
            }
            .padding(.horizontal, 16).frame(minHeight: 56)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .strokeBorder(labInvalid ? Theme.critical : (labFocused || labUnitFocused ? Theme.accent : Theme.hairline),
                              lineWidth: labFocused || labUnitFocused || labInvalid ? 2 : 1))
            if labInvalid {
                Text(L("fix.lab.invalid")).font(Theme.caption).foregroundStyle(Theme.critical)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("fix.lab.invalid")
            }
            if changed {
                Label(LF("fix.lab.was", ReviewUnitText.join(l.displayValue, unit: l.unit)), systemImage: "pencil")
                    .font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("fix.lab.was")
                Text(L("fix.lab.hint")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L("fix.lab.inlineHint")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("fix.lab.inlineHint")
            }
        }
        // b25: the whole block (input + 原读数 line) is scrolled above the keyboard.
        .id("fix.inputAnchor")
    }

    // MARK: 冲突卡 (b25)

    /// The lab rows behind a 同一时间有不同结果 item (every row of the contradiction, also those waiting on their own card).
    private func conflictLabs(_ item: WorkItem) -> [LabResult] {
        DuplicateConflict.labIds(item.findings, all: model.qcIssues).compactMap { model.lab($0) }
    }

    private func statusText(_ s: ReviewStatus) -> String {
        switch s {
        case .pending: L("review.status.pending")
        case .accepted: L("review.status.accepted")
        case .edited: L("review.status.edited")
        case .rejected: L("review.status.rejected")
        }
    }

    /// Each conflicting result as a row (value + unit, status, source, day, record); tap → its original above and an
    /// input under it, with 保存修改 and 保留这个、其余不采用.
    @ViewBuilder private func conflictRows(_ item: WorkItem) -> some View {
        let rows = conflictLabs(item)
        VStack(alignment: .leading, spacing: 10) {
            Label(L("fix.dup.title"), systemImage: "arrow.triangle.branch").font(Theme.caption.weight(.bold)).foregroundStyle(Theme.critical)
            Text(L("fix.dup.tapHint")).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, l in
                let on = conflictPick == l.id
                VStack(alignment: .leading, spacing: 10) {
                    Button { pickConflict(l) } label: { conflictRow(l, on: on) }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("fix.dup.row.\(i)")
                        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    if on {
                        labInputBox(l) { saveConflictEdit(item, l) }
                        HStack(spacing: 10) {
                            Button { keepOnly(item, l) } label: {
                                Text(L("fix.dup.keepOnly")).lineLimit(2).minimumScaleFactor(0.85).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.secondary).accessibilityIdentifier("fix.dup.keepOnly")
                            Button { saveConflictEdit(item, l) } label: { Text(L("fix.dup.save")).frame(maxWidth: .infinity) }
                                .buttonStyle(.primary).accessibilityIdentifier("fix.dup.save")
                                .disabled(!labChangedFor(l))
                        }
                    }
                }
                .padding(12)
                .background(on ? Theme.accentSoft.opacity(0.5) : Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .strokeBorder(on ? Theme.accent : Theme.hairline, lineWidth: on ? 1.5 : 1))
            }
            Text(L("fix.dup.note")).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fix.dup")
    }

    private func conflictRow(_ l: LabResult, on: Bool) -> some View {
        let doc = model.document(l.sourceDocumentId)
        let day = (l.reportedAt ?? l.sampledAt).map { DayMath.iso($0, time: false) } ?? "—"
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Theme.accent : Theme.textTertiary)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(l.displayValue).font(.system(.title3, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(l.reviewStatus == .rejected ? Theme.textTertiary : Theme.textPrimary)
                        .strikethrough(l.reviewStatus == .rejected)
                    if !l.unit.isEmpty { Text(l.unit).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                    Text(statusText(l.reviewStatus)).font(.system(.caption2, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.hairline.opacity(0.5), in: Capsule())
                }
                Text(l.rawName + " · " + day).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                if let doc {
                    Text(doc.fileName + (l.sourcePage.map { " · " + LF("fix.page", $0) } ?? ""))
                        .font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(1).truncationMode(.middle)
                } else {
                    Text(L("review.original.noFile")).font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            SourceTagPill(tag: SourceTag.of(l.method), confidence: nil)
            Image(systemName: on ? "chevron.up" : "pencil").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func pickConflict(_ l: LabResult) {
        labFocused = false; labUnitFocused = false
        labInvalid = false
        withAnimation(.snappy) {
            if conflictPick == l.id {
                conflictPick = nil
            } else {
                conflictPick = l.id
                labText = LabHandEdit.prefill(l)
                labUnit = l.unit
            }
        }
    }

    /// After a write on a conflict card: the same contradiction may still be open under a new id (its values changed) —
    /// the card stays on it; resolved → on to the next item.
    private func afterConflictWrite(_ item: WorkItem, rows: Set<String>) {
        labFocused = false; labUnitFocused = false
        conflictPick = nil
        if openIds.contains(item.id) { return }
        if let again = model.workQueue.conflicts.first(where: { c in
            guard case .qcGroup = c.subject, c.patientId == item.patientId else { return false }
            return !Set(DuplicateConflict.labIds(c.findings, all: model.qcIssues)).isDisjoint(with: rows)
        }) {
            session.items[session.index] = again
            return
        }
        advance(from: item)
    }

    private func conflictUndo(_ item: WorkItem) -> @MainActor () -> Void {
        let savedIndex = session.index
        return { session.items[savedIndex] = item; session.index = savedIndex; loadState() }
    }

    /// 保存修改: the row as typed → 已修改 (old → new in the audit), like a lab card.
    private func saveConflictEdit(_ item: WorkItem, _ l: LabResult) {
        guard let pid = model.project?.id else { return }
        switch LabHandEdit.apply(labText, unit: labUnit, to: l) {
        case .empty, .invalid:
            labInvalid = true
        case .unchanged:
            labFocused = false; labUnitFocused = false
        case .edited(let r):
            let rows = Set(conflictLabs(item).map(\.id))
            let ok = model.decide([.lab(l)], message: L("undo.edited"), seconds: AppModel.fixUndoSeconds, onUndo: conflictUndo(item)) { repo in
                try repo.review(labId: r.id, decision: .edit(r), actor: model.reviewer, projectId: pid)
                try repo.runDerivations(projectId: pid, actor: "rule")
            }
            if ok {
                if let p = item.patientId { model.recordLastWork(patientId: p, fieldKey: item.fieldKey) }
                afterConflictWrite(item, rows: rows)
            }
        }
    }

    /// 保留这个、其余不采用: the row (as typed, when changed) kept, every other row of the contradiction 不采用 — one undo.
    private func keepOnly(_ item: WorkItem, _ l: LabResult) {
        guard let pid = model.project?.id else { return }
        let all = conflictLabs(item)
        var edited: LabResult?
        switch LabHandEdit.apply(labText, unit: labUnit, to: l) {
        case .empty, .invalid: labInvalid = true; return
        case .unchanged: break
        case .edited(let r): edited = r
        }
        let plan = DuplicateConflict.keepOnly(l.id, rows: all)
        let touched = all.filter { $0.id == l.id || plan.reject.contains($0.id) }
        let ok = model.decide(touched.map { ReviewUndo.lab($0) }, message: L("fix.dup.kept"), seconds: AppModel.fixUndoSeconds,
                              onUndo: conflictUndo(item)) { repo in
            if let r = edited {
                try repo.review(labId: r.id, decision: .edit(r), actor: model.reviewer, projectId: pid)
            } else if plan.accept.contains(l.id) {
                try repo.review(labId: l.id, decision: .accept, actor: model.reviewer, projectId: pid)
            }
            for id in plan.reject { try repo.review(labId: id, decision: .reject, actor: model.reviewer, projectId: pid) }
            try repo.runDerivations(projectId: pid, actor: "rule")
        }
        if ok {
            if let p = item.patientId { model.recordLastWork(patientId: p, fieldKey: item.fieldKey) }
            afterConflictWrite(item, rows: Set(all.map(\.id)))
        }
    }

    private func decideFact(_ item: WorkItem, accept: Bool) {
        let pid = model.project?.id ?? ""
        let savedIndex = session.index
        let undo: @MainActor () -> Void = { session.index = savedIndex; loadState() }
        var ok = false
        if accept {
            if isLastAuditCard(item) { finishAudit(last: item); return }
            // b19: confirmed with a trace row (original shown or not), together with the fact folded into it.
            let before = request.audit != nil ? model.auditUndoSnapshot(item) : []
            ok = model.confirm(item, sawOriginal: sawOriginal, batch: request.audit != nil, undoable: request.audit == nil,
                             onUndo: request.audit != nil ? nil : undo)
            if ok { auditUndo += before }
            if ok && request.audit != nil { auditTaken(item); return }
        } else {
            switch item.subject {
            case .lab(let id):
                guard let l = model.lab(id) else { return }
                ok = model.decide([.lab(l)], message: L("undo.rejected"), seconds: AppModel.fixUndoSeconds, onUndo: undo) {
                    try $0.review(labId: l.id, decision: .reject, actor: model.reviewer, projectId: pid)
                }
            case .event(let id):
                guard let e = model.event(id) else { return }
                ok = model.decide([.event(e)], message: L("undo.rejected"), seconds: AppModel.fixUndoSeconds, onUndo: undo) {
                    try $0.reviewEvent(id: e.id, accept: false, actor: model.reviewer, projectId: pid)
                }
            case .observation(let id):
                guard let o = model.observation(id) else { return }
                ok = model.decide([.observation(o)], message: L("undo.rejected"), seconds: AppModel.fixUndoSeconds, onUndo: undo) {
                    try $0.reviewObservation(id: o.id, accept: false, actor: model.reviewer)
                }
            default: return
            }
        }
        if ok {
            if let p = item.patientId { model.recordLastWork(patientId: p, fieldKey: item.fieldKey) }
            // 抽检: a card not taken sends the whole batch back to one-by-one review.
            if !accept && request.audit != nil { auditFailed(); return }
            advance(from: item)
        }
    }

    // MARK: 抽检 (2026-12-17 18:15)

    /// A spot-check card taken as extracted; after the last one the rest of the batch is confirmed together.
    private func auditTaken(_ item: WorkItem) {
        guard let a = request.audit else { return }
        auditPassed.insert(item.id)
        if auditPassed.count < a.sample.count, let i = session.items.firstIndex(where: { !auditPassed.contains($0.id) }) {
            withAnimation(.snappy) { session.index = i }
            return
        }
        let sampled = Set(a.sample.map(\.id))
        let rest = a.all.filter { !sampled.contains($0.id) }
        model.logBatchAudit(samples: a.sample.count, errors: 0, batch: a.all.count)
        _ = model.confirmBatch(rest, alsoUndo: auditUndo, total: a.all.count, samples: a.sample.count)
        dismiss()
    }

    /// The last spot-check card, every other one already taken as extracted.
    private func isLastAuditCard(_ item: WorkItem) -> Bool {
        guard let a = request.audit else { return false }
        return !auditPassed.contains(item.id) && auditPassed.count == a.sample.count - 1
    }

    /// b15 fix (CI 50051428274): the last spot-check card closes first, then it and the rest of the batch are confirmed —
    /// confirming it while the card was still up re-drew the card on the confirmed value (保存并下一条, an empty input)
    /// and on a slow device the card stayed on screen in that state. Same records, same trace (批量+抽检) as before.
    private func finishAudit(last item: WorkItem) {
        guard let a = request.audit else { return }
        let saw = sawOriginal
        let taken = auditUndo
        dismiss()
        Task { @MainActor in
            // Once the sheet is going (as leave() does), so the page underneath changes, not the card.
            try? await Task.sleep(for: .milliseconds(350))
            let before = model.auditUndoSnapshot(item)
            guard model.confirm(item, sawOriginal: saw, batch: true, undoable: false) else { return }
            let sampled = Set(a.sample.map(\.id))
            model.logBatchAudit(samples: a.sample.count, errors: 0, batch: a.all.count)
            _ = model.confirmBatch(a.all.filter { !sampled.contains($0.id) }, alsoUndo: taken + before, total: a.all.count,
                                   samples: a.sample.count)
        }
    }

    /// A spot-check card changed or not taken: nothing more is confirmed in one go.
    private func auditFailed() {
        guard let a = request.audit else { return }
        model.logBatchAudit(samples: auditPassed.count + 1, errors: 1, batch: a.all.count)
        model.toast = LF("audit.failed", a.all.count - auditPassed.count - 1)
        dismiss()
    }

    /// Close the card, then navigate (the sheet must be gone before the page changes underneath it).
    private func leave(_ then: @escaping @MainActor () -> Void) {
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            then()
        }
    }
}

extension AppModel {
    /// 打开原文: the document's review page.
    func openDocument(_ id: String) {
        section = .documents
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            self.pendingDetail = .document(id)
        }
    }
}
