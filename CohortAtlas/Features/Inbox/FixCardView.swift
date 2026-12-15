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

struct FixCardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: FixCardRequest
    @State private var session: WorkSession
    @State private var text = ""
    @State private var code = ""
    @State private var missing: MissingCode?
    @State private var invalid = false
    @FocusState private var inputFocused: Bool

    init(request: FixCardRequest) {
        self.request = request
        _session = State(initialValue: WorkSession(items: request.items, startAt: request.start))
    }

    private var openIds: Set<String> { Set(model.workQueue.items(nil).map(\.id)) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if let item = session.current {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        subjectCard(item)
                        if let e = model.evidence(for: item) { evidenceCard(e) }
                        content(item)
                    }
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)
                actions(item)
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
                Text(LF("fix.position", session.n, session.total)).font(Theme.headline).monospacedDigit().foregroundStyle(Theme.textPrimary)
                    .accessibilityIdentifier("fix.position")
                Text(request.context).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                Button { go(-1) } label: { Image(systemName: "chevron.up").frame(width: 44, height: 44) }
                    .disabled(session.step(-1, open: openIds) == nil)
                    .accessibilityLabel(L("fix.prev")).accessibilityIdentifier("fix.prev")
                Button { go(1) } label: { Image(systemName: "chevron.down").frame(width: 44, height: 44) }
                    .disabled(session.step(1, open: openIds) == nil)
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
                }
                Spacer(minLength: 4)
                statusPill(item)
            }
            if let f {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(f.displayId).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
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
                ForEach(item.findings.prefix(3), id: \.id) { i in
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

    // MARK: evidence

    private func evidenceCard(_ e: WorkEvidence) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text").foregroundStyle(Theme.textSecondary)
                Text(e.documentName + (e.page.map { " · " + LF("fix.page", $0) } ?? ""))
                    .font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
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
            .padding(12)
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
        }
        .card(padding: 14)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fix.evidence")
    }

    // MARK: content by kind

    @ViewBuilder private func content(_ item: WorkItem) -> some View {
        switch item.subject {
        case .syncConflict(let id):
            if let c = model.workQueue.conflictDetails[id] { conflictContent(c, item) }
        case .lab, .event, .observation:
            factContent(item)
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
            if let s = model.suggestion(for: item) { suggestionCard(s, f) }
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
                }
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

    private func factContent(_ item: WorkItem) -> some View {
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
            return o.valueRaw + (o.unit.isEmpty ? "" : " " + o.unit)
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
        case .lab, .event, .observation:
            HStack(spacing: 10) {
                Button { decideFact(item, accept: false) } label: { Text(L("fix.reject")).frame(maxWidth: .infinity) }
                    .buttonStyle(.secondary).accessibilityIdentifier("fix.reject")
                Button { decideFact(item, accept: true) } label: { Text(L("fix.acceptNext")).frame(maxWidth: .infinity) }
                    .buttonStyle(.primary).accessibilityIdentifier("fix.accept")
            }
            .editAction()
        default:
            if let k = item.fieldKey, let f = model.field(k), item.patientId != nil {
                Button { saveValue(f, item) } label: { Text(L("fix.saveNext")).frame(maxWidth: .infinity) }
                    .buttonStyle(.primary)
                    .disabled(!canSave(f))
                    .editAction()
                    .accessibilityIdentifier("fix.save")
            } else {
                Button { go(1) } label: { Text(L("fix.next")).frame(maxWidth: .infinity) }
                    .buttonStyle(.secondary)
                    .disabled(session.step(1, open: openIds) == nil)
            }
        }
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
        guard let item = session.current else { return }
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
        let ok = model.saveFix(patientId: pid, field: f, value: value, missing: missing) { [savedIndex] in
            // 撤销: back to the card that was saved, showing the value as it was.
            session.index = savedIndex
            loadState()
        }
        if ok { inputFocused = false; advance(from: item) }
    }

    private func decideFact(_ item: WorkItem, accept: Bool) {
        let pid = model.project?.id ?? ""
        let savedIndex = session.index
        let undo: @MainActor () -> Void = { session.index = savedIndex; loadState() }
        var ok = false
        switch item.subject {
        case .lab(let id):
            guard let l = model.lab(id) else { return }
            ok = model.decide([.lab(l)], message: L(accept ? "undo.accepted" : "undo.rejected"), seconds: AppModel.fixUndoSeconds, onUndo: undo) {
                try $0.review(labId: l.id, decision: accept ? .accept : .reject, actor: model.reviewer, projectId: pid)
            }
        case .event(let id):
            guard let e = model.event(id) else { return }
            ok = model.decide([.event(e)], message: L(accept ? "undo.accepted" : "undo.rejected"), seconds: AppModel.fixUndoSeconds, onUndo: undo) {
                try $0.reviewEvent(id: e.id, accept: accept, actor: model.reviewer, projectId: pid)
            }
        case .observation(let id):
            guard let o = model.observation(id) else { return }
            ok = model.decide([.observation(o)], message: L(accept ? "undo.accepted" : "undo.rejected"), seconds: AppModel.fixUndoSeconds, onUndo: undo) {
                try $0.reviewObservation(id: o.id, accept: accept, actor: model.reviewer)
            }
        default: return
        }
        if ok {
            if let p = item.patientId { model.recordLastWork(patientId: p, fieldKey: item.fieldKey) }
            advance(from: item)
        }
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
