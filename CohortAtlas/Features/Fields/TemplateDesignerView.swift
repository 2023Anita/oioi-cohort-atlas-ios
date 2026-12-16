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

    static func ask(system: String, user: String, schema: [String: Any], maxTokens: Int) async throws -> String {
        if scripted {
            try? await Task.sleep(nanoseconds: 300_000_000)
            return ScriptedTemplateModel().respond(system: system, user: user)
        }
        guard let engine = ModelManager.shared.loadableEngine() else { throw TemplateDesignError.unreadable }
        return try await engine.complete(system: system, user: user, schemaJSON: TemplateDesignPrompt.json(schema), maxTokens: maxTokens)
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
        if let ws = workspace, !generating {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { workspace?.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!ws.canUndo).accessibilityLabel(L("designer.undo")).accessibilityIdentifier("designer.undo")
                Button { workspace?.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!ws.canRedo).accessibilityLabel(L("designer.redo")).accessibilityIdentifier("designer.redo")
                Button { showHistory = true } label: { Image(systemName: "clock.arrow.circlepath") }
                    .accessibilityLabel(L("designer.history")).accessibilityIdentifier("designer.history")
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
                Button(L("designer.fromLibrary")) { showLibrary = true }
                    .accessibilityIdentifier("designer.fromLibrary")
            } footer: {
                disclaimer
            }
            if let error { Section { Text(error).font(Theme.caption).foregroundStyle(Theme.critical) } }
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
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text(L("designer.generating")).font(Theme.headline)
            Text(L("designer.generating.detail")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("designer.generatingView")
    }

    // MARK: draft

    private func draftView(_ ws: TemplateWorkspace) -> some View {
        List {
            Section {
                HStack(alignment: .firstTextBaseline) {
                    Text(LF("designer.version.caption", ws.currentVersion.number, ws.current.count)).font(Theme.body.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(ws.currentVersion.note).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.tail)
                }
                .accessibilityIdentifier("designer.version")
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
            if let error { Section { Text(error).font(Theme.caption).foregroundStyle(Theme.critical) } }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom) { reviseBar }
        .accessibilityIdentifier("designer.draft")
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
                    Text(f.displayId).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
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
        parts.append(f.key)
        return parts.joined(separator: " · ")
    }

    private var changesSection: some View {
        Section {
            ForEach(changes) { c in changeRow(c) }
            HStack(spacing: 12) {
                Button(LF("designer.changes.apply", accepted.count)) { applyChanges() }
                    .buttonStyle(.primary)
                    .disabled(accepted.isEmpty)
                    .accessibilityIdentifier("designer.changes.apply")
                Button(L("designer.changes.discard")) { changes = []; accepted = [] }
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("designer.changes.discard")
            }
        } header: {
            Text(LF("designer.changes.header", changes.count))
        } footer: {
            Text(L("designer.changes.footer")).font(Theme.caption)
        }
    }

    private func changeRow(_ c: TemplateChange) -> some View {
        let on = Binding<Bool>(get: { accepted.contains(c.id) }, set: { v in if v { accepted.insert(c.id) } else { accepted.remove(c.id) } })
        let (symbol, color, title): (String, Color, String) = {
            switch c.op {
            case .add: return ("plus.circle.fill", Theme.success, LF("designer.change.add", c.after?.label ?? c.key))
            case .modify: return ("pencil.circle.fill", Theme.accent, LF("designer.change.modify", c.before?.label ?? c.key))
            case .remove: return ("minus.circle.fill", Theme.critical, LF("designer.change.remove", c.before?.label ?? c.key))
            }
        }()
        return Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: symbol).font(Theme.body).foregroundStyle(Theme.textPrimary)
                    .symbolRenderingMode(.palette).foregroundStyle(color, Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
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
        }
        .tint(Theme.accent)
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
        .barSurface()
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
        let p = TemplateDesignPrompt.design(req)
        generating = true; error = nil
        Task { @MainActor in
            defer { generating = false }
            do {
                let answer = try await TemplateDesignService.ask(system: p.system, user: p.user, schema: TemplateDesignPrompt.designSchema, maxTokens: 5_000)
                let r = try TemplateDraftParser.parseDesign(answer)
                workspace = TemplateWorkspace(fields: r.fields, note: L("designer.version.draft"))
                repairs = r.repairs
            } catch {
                self.error = L("designer.error.generate")
            }
        }
    }

    private func revise() {
        guard let ws = workspace else { return }
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = TemplateDesignPrompt.revise(fields: ws.current, instruction: text)
        generating = true; error = nil
        Task { @MainActor in
            defer { generating = false }
            do {
                let answer = try await TemplateDesignService.ask(system: p.system, user: p.user, schema: TemplateDesignPrompt.revisionSchema, maxTokens: 2_500)
                let r = try TemplateDraftParser.parseRevision(answer, current: ws.current)
                if r.changes.isEmpty { error = L("designer.error.noChanges"); return }
                changes = r.changes
                accepted = Set(r.changes.map(\.id))
                repairs = r.repairs
            } catch {
                self.error = L("designer.error.revise")
            }
        }
    }

    private func applyChanges() {
        guard workspace != nil else { return }
        let note = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        workspace?.apply(changes, accepted: accepted, note: note.isEmpty ? L("designer.version.changes") : note)
        changes = []; accepted = []; instruction = ""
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
