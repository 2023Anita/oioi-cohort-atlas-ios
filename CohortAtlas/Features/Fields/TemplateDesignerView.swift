// OiOi Cohort Atlas · b16 让本机大模型设计项目模板.
// New project: one sentence about the study (+ study type, outcomes) → the on-device model drafts a field dictionary
// (constrained JSON, checked and repaired in CohortCore) → preview by form → change it in plain words (the model
// answers with add / modify / remove changes, each accepted or rejected) or by hand (the field editor) → undo / redo,
// version history → 确定 creates the project. Nothing is saved before 确定.
// Existing project (项目设置 → 模板): the same, starting from its fields; 确定 applies the net changes, asking again
// for any that would touch stored values (a removed field with data is deprecated, never deleted).
// No network; the model only designs fields and never sees patient data. Without the model: one-tap download, or
// start from the template library and edit by hand.

import SwiftUI
import CohortCore
import CohortStore

@MainActor
enum TemplateDesignService {
    /// UI tests and screenshots answer with the deterministic stand-in (CohortCore.ScriptedTemplateModel).
    static var scripted: Bool { AppModel.isUITest }

    static var available: Bool {
        if scripted { return true }
        return ModelManager.shared.loadableEngine() != nil
    }

    /// b20: through the engine's gate with the designer's own ticket (取消设计 / the watchdog cancel exactly this call),
    /// streaming the answer into `onText` (已列出 n 条). The schema is passed as written (property order matters).
    static func ask(system: String, user: String, schemaJSON: String, maxTokens: Int, ticket: ModelCallTicket,
                    onText: @escaping @Sendable (String) -> Void) async throws -> String {
        if scripted {
            // b19 UI tests: a slow stand-in shows the phase / time / cancel view (-CA_B19_DESIGN_SLOW).
            let slow = ProcessInfo.processInfo.arguments.contains("-CA_B19_DESIGN_SLOW")
            let answer = ScriptedTemplateModel().respond(system: system, user: user)
            // Stream it in a few pieces so 已列出 n 条 can be seen.
            let steps = slow ? 8 : 3
            let chars = Array(answer)
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: (slow ? 8_000_000_000 : 300_000_000) / UInt64(steps))
                if ticket.isCancelled { throw CancellationError() }
                onText(String(chars.prefix(chars.count * i / steps)))
            }
            return answer
        }
        guard let engine = ModelManager.shared.loadableEngine() else { throw TemplateDesignError.unreadable }
        return try await engine.complete(system: system, user: user, schemaJSON: schemaJSON, maxTokens: maxTokens, ticket: ticket, onText: onText)
    }

    /// The designer's measured speeds of the last call (decode / prefill tokens per second), when the engine reported them.
    static func lastSpeeds() async -> (decode: Double?, prefill: Double?) {
        guard !scripted, let engine = ModelManager.shared.loadableEngine() else { return (nil, nil) }
        let m = await engine.runMetrics()
        return (m.decodeTokensPerSecond, m.prefillTokensPerSecond)
    }
}

/// b19 (D #1): why a designer call stopped before answering.
enum DesignStop: Error { case timeout, cancelled, looping }

/// The answer streamed so far (written from the engine's thread, read on the main actor).
final class StreamedText: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    func set(_ s: String) { lock.lock(); text = s; lock.unlock() }
    var value: String { lock.lock(); defer { lock.unlock() }; return text }
}

/// b19 (D #1): one designer call with a watchdog (3 min) and 取消设计. b20: the call has its own ticket — a timeout or
/// 取消设计 cancels the native call itself (sticky, through the engine's gate), so it no longer runs on in the background
/// and holds the engine while an extraction waits. What was listed before the stop is kept (用已列出的 n 条继续).
@MainActor
final class DesignCall {
    private var cont: CheckedContinuation<String, Error>?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    let ticket = ModelCallTicket(kind: .design)
    let streamed = StreamedText()

    func run(seconds: Double, _ op: @escaping @MainActor (ModelCallTicket, StreamedText) async throws -> String) async throws -> String {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            cont = c
            let ticket = self.ticket, streamed = self.streamed
            work = Task { @MainActor in
                do { let s = try await op(ticket, streamed); self.finish(.success(s)) } catch { self.finish(.failure(error)) }
            }
            let limit = AppModel.isUITest && ProcessInfo.processInfo.arguments.contains("-CA_B19_DESIGN_TIMEOUT") ? 0.2 : seconds
            timer = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                if !Task.isCancelled { self.finish(.failure(DesignStop.timeout)) }
            }
        }
    }

    func cancel() { finish(.failure(DesignStop.cancelled)) }
    /// b20: the answer started repeating itself — stop the native call; the caller keeps the items before the repeat.
    func stopLooping() { finish(.failure(DesignStop.looping)) }

    private func finish(_ r: Result<String, Error>) {
        guard let c = cont else { return }
        cont = nil
        timer?.cancel(); work?.cancel()
        if case .failure = r {
            // The native call stops too (decode stops within ~0.1 s; a prefill runs to its end).
            ticket.cancel()
            if let e = ModelManager.shared.loadableEngine(), !AppModel.isUITest { e.cancelCall(ticket) }   // b22: never waits for the engine
        }
        c.resume(with: r)
    }
}

/// UI tests: open the designer in a given state (-CA_B16_SCREEN designer-*).
struct TemplateDesignerPreset {
    var description = ""
    var studyType: StudyDesignType?
    var outcomes = ""
    var workspace: TemplateWorkspace?
    var instruction = ""
    var changes: [TemplateChange] = []
    var showHistory = false
}

struct TemplateDesignerView: View {
    enum Mode {
        case newProject(name: String, center: String, ethics: String, policy: DateShiftPolicy)
        case project(projectId: String)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    var preset: TemplateDesignerPreset? = nil
    var onCreated: () -> Void = {}

    @State private var description = ""
    @State private var studyType: StudyDesignType?
    @State private var outcomes = ""
    @State private var workspace: TemplateWorkspace?
    @State private var repairs: [TemplateRepair] = []
    /// b20: the answer was stopped at this item because it began repeating (the items before it were kept).
    @State private var loopStoppedAt: Int?
    @State private var generating = false
    @State private var error: String?
    @State private var instruction = ""
    @State private var changes: [TemplateChange] = []
    @State private var accepted: Set<String> = []
    @State private var editing: FieldDefinition?
    @State private var showHistory = false
    @State private var showModelSetup = false
    @State private var showLibrary = false
    @State private var risks: [TemplateRisk] = []
    @State private var confirmRisks = false
    @State private var loaded = false
    /// b19 (D #1): phase, start time and the running call (取消设计 / 3-minute watchdog / 重试).
    @State private var phase = ""
    @State private var startedAt = Date()
    @State private var call: DesignCall?
    @State private var lastRun: (@MainActor () -> Void)?
    @State private var estimate: Double?
    /// b20: complete items streamed so far (已列出 n 条) and what was listed when a call stopped (用已列出的 n 条继续).
    @State private var listed = 0
    @State private var partial: String?
    @State private var partialKind: PartialKind?
    @State private var measuredSpeed = false
    enum PartialKind { case draft([FieldDefinition]), revision([FieldDefinition]) }

    private var isNewProject: Bool { if case .newProject = mode { return true }; return false }
    private var projectId: String? { if case .project(let id) = mode { return id }; return nil }

    var body: some View {
        NavigationStack {
            Group {
                if generating {
                    generatingView
                } else if let ws = workspace {
                    draftView(ws)
                } else {
                    inputView
                }
            }
            .canvas()
            .navigationTitle(L("designer.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .sheet(item: $editing) { f in
                FieldEditorView(field: f, isNew: f.fieldNumber == 0, draftSave: { saved in
                    workspace?.save(field: saved, note: LF("designer.version.manual", saved.label))
                })
                .appLanguage()
            }
            .sheet(isPresented: $showHistory) { historySheet.appLanguage().presentationDetents([.medium, .large]) }
            .sheet(isPresented: $showModelSetup) { ModelSetupView().appLanguage() }
            .sheet(isPresented: $showLibrary) { librarySheet.appLanguage().presentationDetents([.medium, .large]) }
            .confirmationDialog(L("designer.risk.title"), isPresented: $confirmRisks, titleVisibility: .visible) {
                Button(L("designer.risk.apply"), role: .destructive) { applyToProject(confirmed: true) }
                    .accessibilityIdentifier("designer.risk.apply")
                Button(L("common.cancel"), role: .cancel) {}
            } message: {
                Text(risks.map { r in
                    r.kind == .removeWithData ? LF("designer.risk.remove", r.label, r.valueCount) : LF("designer.risk.type", r.label, r.valueCount)
                }.joined(separator: "\n"))
            }
            .onAppear(perform: load)
        }
    }

    // MARK: toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(L("common.cancel")) { dismiss() }.accessibilityIdentifier("designer.cancel")
        }
        // b16 fix: undo / redo / history moved into the version row (four toolbar items hid the title on iPhone).
        if let ws = workspace, !generating {
            ToolbarItem(placement: .confirmationAction) {
                Button(isNewProject ? L("designer.confirm.create") : L("designer.confirm.apply")) { confirm() }
                    .fontWeight(.semibold)
                    .disabled(ws.current.isEmpty || model.readOnly || !changes.isEmpty)
                    .accessibilityIdentifier("designer.confirm")
            }
        }
    }

    // MARK: input

    private var inputView: some View {
        Form {
            if !TemplateDesignService.available { noModelSection }
            Section {
                TextField(L("designer.describe.placeholder"), text: $description, axis: .vertical)
                    .lineLimit(3...6)
                    .accessibilityIdentifier("designer.describe")
                Picker(L("designer.studyType"), selection: $studyType) {
                    Text(L("designer.studyType.none")).tag(StudyDesignType?.none)
                    ForEach(StudyDesignType.allCases, id: \.self) { t in Text(L("studyType.\(t.rawValue)")).tag(StudyDesignType?.some(t)) }
                }
                .accessibilityIdentifier("designer.studyType")
                TextField(L("designer.outcomes.placeholder"), text: $outcomes, axis: .vertical)
                    .lineLimit(1...3)
                    .accessibilityIdentifier("designer.outcomes")
            } header: {
                Text(L("designer.describe.header"))
            } footer: {
                Text(L("designer.describe.footer")).font(Theme.caption)
            }
            Section {
                Button { generate() } label: {
                    Label(L("designer.generate"), systemImage: "sparkles").frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
                .disabled(description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !TemplateDesignService.available)
                .accessibilityIdentifier("designer.generate")
                // b16 fix: the separator started under the centred label (only its right half showed).
                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                Button(L("designer.fromLibrary")) { showLibrary = true }
                    .accessibilityIdentifier("designer.fromLibrary")
                    .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
            } footer: {
                disclaimer
            }
            errorSection
        }
    }

    private var noModelSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label(L("designer.noModel.title"), systemImage: "cpu").font(Theme.body.weight(.semibold))
                Text(ModelManager.deviceSupported ? L("designer.noModel.detail") : L("designer.noModel.unsupported"))
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if ModelManager.deviceSupported {
                Button(L("designer.noModel.download")) { showModelSetup = true }.accessibilityIdentifier("designer.download")
            }
            Button(L("designer.fromLibrary")) { showLibrary = true }
        }
        .accessibilityIdentifier("designer.noModel")
    }

    private var disclaimer: some View {
        Label(L("designer.disclaimer"), systemImage: "exclamationmark.shield")
            .font(Theme.caption).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("designer.disclaimer")
    }

    private var generatingView: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(L("designer.generating")).font(Theme.headline)
            // b19: phase and time used (live), the estimate from this device's measured speed, the watchdog.
            TimelineView(.periodic(from: startedAt, by: 1)) { ctx in
                Text(LF("designer.phase", phase, ExtractionText.duration(ctx.date.timeIntervalSince(startedAt))))
                    .font(Theme.body.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.textPrimary)
                    .accessibilityIdentifier("designer.phase")
            }
            Text(estimate.map { e in
                    measuredSpeed ? LF("designer.estimate.b20", ExtractionText.duration(e)) : LF("designer.estimate.first", ExtractionText.duration(e))
                } ?? L("designer.estimate.measuring"))
                .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("designer.estimate")
            // b20: what the model has listed so far.
            Text(LF("designer.listed", listed))
                .font(Theme.body.weight(.semibold)).monospacedDigit().foregroundStyle(listed > 0 ? Theme.accent : Theme.textSecondary)
                .accessibilityIdentifier("designer.listed")
            Text(L("designer.generating.detail")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Text(LF("designer.limit", Int(TemplateDesignPrompt.watchdogSeconds / 60))).font(Theme.caption).foregroundStyle(Theme.textTertiary)
            Button(L("designer.cancel")) { call?.cancel() }
                .buttonStyle(.secondary)
                .accessibilityIdentifier("designer.cancelRun")
        }
        .padding(Theme.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("designer.generatingView")
    }

    /// Error line, with 重试 after a timeout / failure of the last call.
    @ViewBuilder private var errorSection: some View {
        if let error {
            Section {
                Text(error).font(Theme.caption).foregroundStyle(Theme.critical).accessibilityIdentifier("designer.error")
                // b20: keep what was listed before the stop.
                if let partial, CompactChanges.countListed(partial) > 0 {
                    Button(LF("designer.continuePartial", CompactChanges.countListed(partial))) { continueWithPartial() }
                        .accessibilityIdentifier("designer.continuePartial")
                }
                if let lastRun {
                    Button(L("designer.retry")) { lastRun() }.accessibilityIdentifier("designer.retry")
                }
            }
        }
    }

    /// Run one designer call: phase + clock + watchdog; the duration is kept for the estimate and P50 (D #1, v2 #8).
    /// b20: the estimate comes from the expected answer length and the designer's own measured writing speed; the
    /// answer streams in (已列出 n 条); after a stop what was listed is kept for 用已列出的 n 条继续.
    private func runCall(system: String, user: String, schemaJSON: String, maxTokens: Int,
                         included: [FieldDefinition] = []) async throws -> String {
        startedAt = Date()
        loopStoppedAt = nil
        phase = L("designer.phase.model")
        listed = 0
        partial = nil
        var timing = model.designTiming
        let speed = model.designSpeed
        measuredSpeed = speed.isMeasured
        estimate = speed.estimate(promptCharacters: system.count + user.count)
        let c = DesignCall()
        call = c
        defer { call = nil }
        // Count complete items while the answer streams in (main actor, twice a second).
        let counter = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                let text = c.streamed.value
                // b20: a repeated variable name or label means the answer loops — stop there, keep what came before.
                if let cut = CompactChanges.loopCut(text, included: included) {
                    loopStoppedAt = cut
                    c.stopLooping()
                    break
                }
                let n = CompactChanges.countListed(text)
                if n != listed { listed = n }
            }
        }
        defer { counter.cancel() }
        do {
            let answer = try await c.run(seconds: TemplateDesignPrompt.watchdogSeconds) { ticket, streamed in
                try await TemplateDesignService.ask(system: system, user: user, schemaJSON: schemaJSON, maxTokens: maxTokens, ticket: ticket,
                                                    onText: { streamed.set($0) })
            }
            timing.record(Date().timeIntervalSince(startedAt))
            model.designTiming = timing
            let sp = await TemplateDesignService.lastSpeeds()
            var ds = model.designSpeed
            ds.record(decodeTPS: sp.decode, prefillTPS: sp.prefill)
            model.designSpeed = ds
            phase = L("designer.phase.check")
            return answer
        } catch {
            let text = c.streamed.value
            if case .looping? = error as? DesignStop, let cut = loopStoppedAt {
                phase = L("designer.phase.check")
                return CompactChanges.firstItems(text, cut)
            }
            if CompactChanges.countListed(text) > 0 { partial = text }
            throw error
        }
    }

    private func stopMessage(_ e: Error, fallback: String) -> String {
        switch e as? DesignStop {
        case .timeout?: return L("designer.timeout")
        case .cancelled?: return L("designer.cancelled")
        default: return fallback
        }
    }

    // MARK: draft

    private func draftView(_ ws: TemplateWorkspace) -> some View {
        List {
            Section {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LF("designer.version.caption", ws.currentVersion.number, ws.current.count)).font(Theme.body.weight(.semibold))
                            .accessibilityIdentifier("designer.version")
                        Text(ws.currentVersion.note).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 8)
                    versionButtons(ws)
                }
                if let n = loopStoppedAt {
                    Label(LF("designer.loopStopped", n), systemImage: "repeat")
                        .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !repairs.isEmpty {
                    Label(LF("designer.repairs", repairs.count), systemImage: "wrench.and.screwdriver")
                        .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                disclaimer
            }
            if !changes.isEmpty { changesSection }
            ForEach(ws.grouped) { g in
                Section {
                    ForEach(g.fields) { f in fieldRow(f) }
                        .onDelete { idx in
                            for i in idx { workspace?.remove(key: g.fields[i].key, note: LF("designer.version.removed", g.fields[i].label)) }
                        }
                } header: {
                    Text("\(g.group) · \(g.fields.count)")
                }
            }
            Section {
                Button { editing = newField() } label: { Label(L("designer.addField"), systemImage: "plus") }
                    .accessibilityIdentifier("designer.addField")
            }
            errorSection
        }
        .listStyle(.insetGrouped)
        // On the List only: put after safeAreaInset it would also name the bar's buttons (应用所选 lost its identifier).
        .accessibilityIdentifier("designer.draft")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // b16 fix: while changes wait for a decision the bottom bar holds 应用所选 / 全部放弃 (the input bar
            // covered them on iPhone); the bar is opaque down to the screen edge (the list showed through below it).
            Group { if changes.isEmpty { reviseBar } else { decisionBar } }
                .frame(maxWidth: .infinity)
                .background { Theme.surface.ignoresSafeArea(edges: .bottom) }
                .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: Theme.hairlineWidth) }
        }
    }

    /// Undo / redo / history, in the version row.
    private func versionButtons(_ ws: TemplateWorkspace) -> some View {
        HStack(spacing: 4) {
            Button { workspace?.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 36, height: 36) }
                .disabled(!ws.canUndo).accessibilityLabel(L("designer.undo")).accessibilityIdentifier("designer.undo")
            Button { workspace?.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 36, height: 36) }
                .disabled(!ws.canRedo).accessibilityLabel(L("designer.redo")).accessibilityIdentifier("designer.redo")
            Button { showHistory = true } label: { Image(systemName: "clock.arrow.circlepath").frame(width: 36, height: 36) }
                .accessibilityLabel(L("designer.history")).accessibilityIdentifier("designer.history")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 17, weight: .medium))
        .tint(Theme.accent)
    }

    private var decisionBar: some View {
        HStack(spacing: 12) {
            Button(LF("designer.changes.apply", accepted.count)) { applyChanges() }
                .buttonStyle(.primary)
                .disabled(accepted.isEmpty)
                .accessibilityIdentifier("designer.changes.apply")
            Button(L("designer.changes.discard")) { changes = []; accepted = [] }
                .buttonStyle(.secondary)
                .accessibilityIdentifier("designer.changes.discard")
        }
        .padding(.horizontal, Theme.gutter).padding(.vertical, 10)
    }

    private func fieldRow(_ f: FieldDefinition) -> some View {
        Button { editing = f } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(f.label).font(Theme.body).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    if f.requirement == .required {
                        Text(L("designer.required")).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Theme.accentSoft, in: Capsule())
                    }
                    Spacer(minLength: 4)
                    if FieldCodes.on { Text(f.displayId).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary) }
                }
                Text(Self.summary(f)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("designer.field.\(f.key)")
    }

    /// "分类 · 19 外显子缺失 / L858R / 其他 / 未检出" / "数值 · 包年 · 0–200" / "日期".
    static func summary(_ f: FieldDefinition) -> String {
        var parts = [L("fieldType.\(f.type.rawValue)")]
        if !f.unit.isEmpty { parts.append(f.unit) }
        if f.minValue != nil || f.maxValue != nil {
            parts.append("\(f.minValue.map(Num.text) ?? "…")–\(f.maxValue.map(Num.text) ?? "…")")
        }
        if let c = f.codingTable?.codes, !c.isEmpty, f.type != .boolean {
            let labels = c.prefix(5).map(\.label).joined(separator: " / ")
            parts.append(c.count > 5 ? labels + " …" : labels)
        }
        // b20 (A22): the English key (age_years) only with 设置 → 显示变量编码.
        if FieldCodes.on { parts.append(f.key) }
        return parts.joined(separator: " · ")
    }

    private var changesSection: some View {
        Section {
            ForEach(changes) { c in changeRow(c) }
        } header: {
            Text(LF("designer.changes.header", changes.count))
        } footer: {
            Text(L("designer.changes.footer")).font(Theme.caption)
        }
    }

    /// One suggested change: coloured 新增 / 修改 / 删除 tag, what changes, and its own switch. Tapping the text flips the
    /// switch too. b16 fix: the Label icon rendered as a black ● on its own line; the UI test tapped the row's middle,
    /// which a SwiftUI Toggle ignores, so the removal stayed ticked — the switch now has its own identifier.
    private func changeRow(_ c: TemplateChange) -> some View {
        let on = Binding<Bool>(get: { accepted.contains(c.id) }, set: { v in if v { accepted.insert(c.id) } else { accepted.remove(c.id) } })
        let (tag, color, soft, name): (String, Color, Color, String) = {
            switch c.op {
            case .add: return (L("designer.change.tag.add"), Theme.success, Theme.successSoft, c.after?.label ?? c.key)
            case .modify: return (L("designer.change.tag.modify"), Theme.accent, Theme.accentSoft, c.before?.label ?? c.key)
            case .remove: return (L("designer.change.tag.remove"), Theme.critical, Theme.criticalSoft, c.before?.label ?? c.key)
            }
        }()
        let title: String = {
            switch c.op {
            case .add: return LF("designer.change.add", name)
            case .modify: return LF("designer.change.modify", name)
            case .remove: return LF("designer.change.remove", name)
            }
        }()
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(tag).font(Theme.caption.weight(.semibold)).foregroundStyle(color)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(soft, in: Capsule())
                    Text(name).strikethrough(c.op == .remove && on.wrappedValue, color: Theme.critical.opacity(0.6))
                        .font(Theme.body).foregroundStyle(on.wrappedValue ? Theme.textPrimary : Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if c.op == .modify, let a = c.before, let b = c.after {
                    Text(Self.summary(a) + "  →  " + Self.summary(b)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let f = c.after ?? c.before {
                    Text(Self.summary(f)).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if !c.reason.isEmpty {
                    Text(c.reason).font(Theme.caption).foregroundStyle(Theme.textTertiary).fixedSize(horizontal: false, vertical: true)
                }
                if let n = valueCounts[c.key], n > 0, c.op == .remove || (c.op == .modify && c.before?.type != c.after?.type) {
                    Text(LF("designer.change.hasData", n)).font(Theme.caption).foregroundStyle(Theme.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { on.wrappedValue.toggle() }
            .accessibilityElement(children: .combine)
            Toggle(title, isOn: on)
                .labelsHidden()
                .tint(Theme.accent)
                .accessibilityLabel(title)
                .accessibilityIdentifier("designer.change.\(c.op.rawValue).\(c.key).toggle")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("designer.change.\(c.op.rawValue).\(c.key)")
    }

    private var reviseBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                TextField(L("designer.revise.placeholder"), text: $instruction, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("designer.revise")
                Button { revise() } label: { Image(systemName: "paperplane.fill").font(.system(size: 18, weight: .semibold)) }
                    .disabled(instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !TemplateDesignService.available || generating)
                    .accessibilityLabel(L("designer.revise.send"))
                    .accessibilityIdentifier("designer.revise.send")
            }
            if !TemplateDesignService.available {
                Text(L("designer.revise.noModel")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, Theme.gutter).padding(.vertical, 10)
    }

    // MARK: history / library

    private var historySheet: some View {
        NavigationStack {
            List {
                if let ws = workspace {
                    ForEach(ws.versions.reversed()) { v in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(LF("designer.version.caption", v.number, v.fields.count)).font(Theme.body.weight(v.number == ws.currentVersion.number ? .semibold : .regular))
                                Text(v.note).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("designer.history.note.\(v.number)")
                                Text(DayMath.iso(v.at)).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                            }
                            Spacer(minLength: 8)
                            if v.number == ws.currentVersion.number {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            } else {
                                Button(L("designer.history.restore")) {
                                    workspace?.restore(version: v.number, note: LF("designer.version.restored", v.number))
                                    showHistory = false
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("designer.history.restore.\(v.number)")
                            }
                        }
                    }
                }
            }
            .navigationTitle(L("designer.history"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { showHistory = false } } }
        }
        .accessibilityIdentifier("designer.historySheet")
    }

    private var librarySheet: some View {
        NavigationStack {
            List {
                ForEach(TemplateLibrary.builtIn + ((try? model.repository?.storedTemplates()) ?? [])) { t in
                    Button {
                        workspace = TemplateWorkspace(fields: t.fields.map { var f = $0; f.projectId = ""; return f },
                                                      note: LF("designer.version.library", t.displayName(AppLanguage.shared.code)))
                        repairs = []
                        showLibrary = false
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.displayName(AppLanguage.shared.code)).font(Theme.body).foregroundStyle(Theme.textPrimary)
                            Text(LF("newProject.preview", t.fields.count)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            }
            .navigationTitle(L("designer.fromLibrary"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { showLibrary = false } } }
        }
    }

    // MARK: actions

    private var storedFields: [FieldDefinition] {
        guard let pid = projectId else { return [] }
        if pid == model.selectedProjectId { return model.snapshot?.fields ?? [] }
        let s: ProjectSnapshot? = (try? model.repository?.snapshot(projectId: pid)) ?? nil
        return s?.fields ?? []
    }

    /// Values (present or coded) per field of the project being edited.
    private var valueCounts: [String: Int] {
        guard let pid = projectId else { return [:] }
        let stored: ProjectSnapshot? = pid == model.selectedProjectId ? model.snapshot : ((try? model.repository?.snapshot(projectId: pid)) ?? nil)
        guard let s = stored else { return [:] }
        var out: [String: Int] = [:]
        for v in s.values where v.isPresent || v.missing != nil { out[v.fieldKey, default: 0] += 1 }
        return out
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let p = preset {
            description = p.description; studyType = p.studyType; outcomes = p.outcomes; workspace = p.workspace
            instruction = p.instruction; changes = p.changes; accepted = Set(p.changes.map(\.id)); showHistory = p.showHistory
            return
        }
        if projectId != nil {
            workspace = TemplateWorkspace(fields: storedFields.filter { $0.deprecatedAt == nil }, note: L("designer.version.current"))
        }
    }

    private func newField() -> FieldDefinition {
        let n = (workspace?.current.map(\.fieldNumber).max() ?? 1000) + 1
        return FieldDefinition(projectId: "", key: "", fieldNumber: 0, group: workspace?.grouped.last?.group ?? TemplateDraftParser.defaultGroup,
                               label: "", sortOrder: n)
    }

    private func generate() {
        let req = TemplateDesignRequest(description: description, studyType: studyType, outcomes: outcomes, language: AppLanguage.shared.code)
        // b19 (D #1): start from the closest base; b20: the respiratory base too, and the model only lists additions in
        // the compact format (≤ 900 tokens).
        let base = TemplateBase.pickB20(req)
        let p = TemplateDesignPrompt.designCompact(req, base: base.fields)
        generating = true; error = nil; lastRun = { generate() }; partialKind = .draft(base.fields)
        phase = L("designer.phase.base")
        Task { @MainActor in
            defer { generating = false }
            do {
                let answer = try await runCall(system: p.system, user: p.user, schemaJSON: TemplateDesignPrompt.compactDesignSchemaJSON,
                                               maxTokens: TemplateDesignPrompt.compactAnswerCap, included: base.fields)
                takeDraft(answer, base: base.fields)
            } catch {
                self.error = stopMessage(error, fallback: L("designer.error.generate"))
            }
        }
    }

    /// A draft from a whole or cut-off answer (b20: a cut-off answer keeps its complete items).
    private func takeDraft(_ answer: String, base: [FieldDefinition]) {
        do {
            let r = try TemplateBase.draftB20(base: base, answer: answer)
            workspace = TemplateWorkspace(fields: r.fields, note: L("designer.version.draft"))
            repairs = r.repairs
            lastRun = nil; partial = nil; partialKind = nil
        } catch {
            self.error = L("designer.error.generate")
        }
    }

    private func revise() {
        guard let ws = workspace else { return }
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = TemplateDesignPrompt.reviseCompact(fields: ws.current, instruction: text)
        generating = true; error = nil; lastRun = { revise() }; partialKind = .revision(ws.current)
        Task { @MainActor in
            defer { generating = false }
            do {
                let answer = try await runCall(system: p.system, user: p.user, schemaJSON: TemplateDesignPrompt.compactSchemaJSON,
                                               maxTokens: TemplateDesignPrompt.compactAnswerCap)
                takeRevision(answer, current: ws.current)
            } catch {
                self.error = stopMessage(error, fallback: L("designer.error.revise"))
            }
        }
    }

    private func takeRevision(_ answer: String, current: [FieldDefinition]) {
        do {
            let r = try TemplateDraftParser.parseChanges(answer, current: current, dropBaseDuplicates: false)
            lastRun = nil; partial = nil; partialKind = nil
            if r.changes.isEmpty { error = L("designer.error.noChanges"); return }
            changes = r.changes
            accepted = Set(r.changes.map(\.id))
            repairs = r.repairs
        } catch {
            self.error = L("designer.error.revise")
        }
    }

    /// b20: 用已列出的 n 条继续 — take the complete items of the stopped answer.
    private func continueWithPartial() {
        guard let text = partial, let kind = partialKind else { return }
        error = nil
        switch kind {
        case .draft(let base): takeDraft(text, base: base)
        case .revision(let current): takeRevision(text, current: current)
        }
    }

    private func applyChanges() {
        guard workspace != nil else { return }
        // The note lists the ticked changes only (not the request text, which may name a switched-off change).
        workspace?.apply(changes, accepted: accepted, words: Self.noteWords)
        changes = []; accepted = []; instruction = ""
    }

    /// Version-note pieces in the UI language.
    @MainActor static var noteWords: TemplateChangeNoteWords {
        let code = AppLanguage.shared.code
        return TemplateChangeNoteWords(added: LF("designer.version.note.added", "%@"), modified: LF("designer.version.note.modified", "%@"),
                                       removed: LF("designer.version.note.removed", "%@"), listSeparator: L("designer.version.note.list"),
                                       groupSeparator: L("designer.version.note.group"), fallback: L("designer.version.changes"),
                                       englishLabels: code.hasPrefix("en") || code.hasPrefix("de"))
    }

    private func confirm() {
        guard let ws = workspace else { return }
        switch mode {
        case .newProject(let name, let center, let ethics, let policy):
            model.createProject(from: ws.template(name: name.trimmingCharacters(in: .whitespaces)), name: name, centerCode: center,
                                ethics: ethics, policy: policy)
            onCreated()
            dismiss()
        case .project:
            applyToProject(confirmed: false)
        }
    }

    private func applyToProject(confirmed: Bool) {
        guard let ws = workspace, let pid = projectId, let repo = model.repository else { return }
        let net = TemplateDiff.between(old: storedFields, new: ws.current)
        guard !net.isEmpty else { dismiss(); return }
        let all = Set(net.map(\.id))
        if !confirmed {
            risks = TemplateChangeImpact.risks(net, accepted: all, valueCounts: valueCounts)
            if !risks.isEmpty { confirmRisks = true; return }
        }
        let inUse = Set(storedFields.map(\.key).filter { (try? repo.fieldHasData(projectId: pid, key: $0)) ?? true })
        model.perform({ r in
            for a in TemplateChangeImpact.actions(net, accepted: all, inUse: inUse) {
                switch a {
                case .save(var f):
                    f.projectId = pid
                    try r.saveField(f, actor: model.reviewer, note: L("designer.audit.note"))
                case .deprecate(let key):
                    try r.deprecateField(projectId: pid, key: key, note: L("designer.audit.note"), replacedBy: nil, actor: model.reviewer)
                case .delete(let key):
                    try r.deleteField(projectId: pid, key: key, actor: model.reviewer)
                }
            }
        }, toast: LF("designer.applied", net.count))
        model.reload()
        dismiss()
    }
}
