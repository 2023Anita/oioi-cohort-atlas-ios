// OiOi Cohort Atlas · export. Step 1: choose indicators from the catalog (each with an optional time rule).
// Step 2: choose the shape the research question needs (wide per patient / per patient-instance / long) and
// the formats (CSV, XLSX, REDCap). Every export carries the codebook, version id, R / Python readers and the
// missing report, and can be saved as a recipe. The original Excel template can be refilled in place.

import SwiftUI
import CohortCore
import CohortStore

struct ExportView: View {
    @Environment(AppModel.self) private var model
    @State private var chosen: Set<String> = []
    @State private var shape: ExportShape = .widePerPatient
    @State private var formats: Set<ExportFormat> = [.csv, .xlsx]
    @State private var missingStyle: MissingStyle = .code
    /// b13 (P0-5): values waiting for review stay out unless the person turns this off.
    @State private var reviewedOnly = true
    @State private var labelRow = false
    @State private var useVersion = true
    @State private var recipeName = ""
    @State private var recipes: [ExportRecipe] = []
    @State private var pendingDelete: PendingDelete?
    @State private var shareURL: URL?
    @State private var ruleField: FieldDefinition?
    @State private var overrides: [String: DerivationRule] = [:]
    @State private var useCutoff = false
    @State private var cutoffAnchor = "admission"
    @State private var cutoffHours = 24

    var body: some View {
        let fields = (model.snapshot?.fields ?? []).filter { !$0.isDeprecated }   // deprecated variables stay out of new exports
        let latest = model.snapshot?.versions.first
        Form {
            if !recipes.isEmpty {
                Section(L("export.recipes")) {
                    ForEach(recipes.filter { !model.isPendingDelete($0.id) }) { r in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name).font(Theme.body)
                                Text(LF("export.recipe.summary", r.fields.count, L("shape.\(r.shape.rawValue)"))).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Button(L("export.rerun")) { load(r); run() }.buttonStyle(.secondary)
                        }
                        .swipeActions { Button(L("common.delete"), role: .destructive) {
                            pendingDelete = PendingDelete(title: LF("confirm.deleteRecipe.title", r.name), message: L("confirm.deleteRecipe.message"),
                                                          entity: "exportRecipe", entityId: r.id, label: r.name) {
                                try? model.repository?.deleteRecipe(id: r.id); loadRecipes()
                            }
                        } }
                    }
                }
            }
            ExportReviewStateSection(chosen: chosen, reviewedOnly: reviewedOnly, useVersion: useVersion && latest != nil)
            // b19 (C, v2 #7): what an export never holds, and the review trace written into its README.
            Section {
                Label(L("export.noIdentity"), systemImage: "person.crop.circle.badge.xmark")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("export.noIdentity")
                if let t = model.project.flatMap({ try? model.repository?.reviewTrace(projectId: $0.id) }), t.confirmed > 0 {
                    Text(LF("export.reviewTrace", t.confirmed, t.withOriginal)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("export.reviewTrace")
                    if t.auditSamples > 0 {
                        Text(LF("export.audit", t.auditSessions, t.auditSamples, t.auditErrors,
                                String(format: "%.1f%%", (t.auditErrorRate ?? 0) * 100)))
                            .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            .accessibilityIdentifier("export.audit")
                    }
                }
            }
            Section {
                ForEach(fields) { f in
                    HStack {
                        Button {
                            if chosen.contains(f.key) { chosen.remove(f.key) } else { chosen.insert(f.key) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: chosen.contains(f.key) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(chosen.contains(f.key) ? Theme.accent : Theme.textTertiary)
                                Text(f.displayId).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                                Text(f.displayLabel).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        if f.labItemId != nil {
                            Button(overrides[f.key].map { ruleSummary($0) } ?? L("export.timeRule")) { ruleField = f }
                                .font(Theme.caption).lineLimit(2).multilineTextAlignment(.trailing).buttonStyle(.borderless)
                        }
                    }
                }
            } header: {
                HStack {
                    Text(LF("export.step1", chosen.count))
                    Spacer()
                    Button(chosen.count == fields.count ? L("export.none") : L("export.all")) {
                        chosen = chosen.count == fields.count ? [] : Set(fields.map(\.key))
                    }
                    .font(Theme.caption)
                }
            }
            Section(L("export.step2")) {
                Picker(L("export.shape"), selection: $shape) {
                    ForEach(ExportShape.allCases, id: \.self) { s in Text(L("shape.\(s.rawValue)")).tag(s) }
                }
                Text(L("shape.\(shape.rawValue).help")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                ForEach(ExportFormat.allCases, id: \.self) { f in
                    Toggle(L("format.\(f.rawValue)"), isOn: Binding(get: { formats.contains(f) }, set: { if $0 { formats.insert(f) } else { formats.remove(f) } }))
                }
                Picker(L("export.missingStyle"), selection: $missingStyle) {
                    ForEach(MissingStyle.allCases, id: \.self) { m in Text(L("missingStyle.\(m.rawValue)")).tag(m) }
                }
                Toggle(L("export.reviewedOnly"), isOn: $reviewedOnly).accessibilityIdentifier("export.reviewedOnly")
                if !reviewedOnly {
                    Text(L("export.reviewedOnly.offWarning")).font(Theme.caption).foregroundStyle(Theme.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle(L("export.cutoff"), isOn: $useCutoff)
                if useCutoff {
                    Picker(L("export.cutoff.anchor"), selection: $cutoffAnchor) {
                        Text(L("anchor.admission")).tag("admission")
                        Text(L("anchor.icuAdmission")).tag("icu")
                        Text(L("anchor.indexEvent")).tag("index")
                    }
                    Stepper(LF("export.cutoff.hours", cutoffHours), value: $cutoffHours, in: 0...720)
                    Text(L("export.cutoff.help")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                Toggle(L("export.labelRow"), isOn: $labelRow)
                if let v = latest {
                    Toggle(LF("export.useVersion", v.label), isOn: $useVersion)
                } else {
                    Text(L("export.draftNote")).font(Theme.caption).foregroundStyle(Theme.caution)
                }
            }
            Section {
                TextField(L("export.recipeName"), text: $recipeName)
                AdaptiveActionRow {
                    Button(L("export.saveRecipe")) { saveRecipe() }.buttonStyle(.secondary).disabled(chosen.isEmpty || recipeName.isEmpty)
                } actions: {
                    Button(L("export.run")) { run() }.buttonStyle(.primary).disabled(chosen.isEmpty || formats.isEmpty)
                }
                if model.snapshot?.settings.templateFile != nil {
                    Button(L("export.refillTemplate")) { refillTemplate() }.buttonStyle(.secondary)
                }
                if let url = shareURL {
                    ShareLink(item: url) { Label(LF("export.share", url.lastPathComponent), systemImage: "square.and.arrow.up") }
                }
            } footer: {
                Text(L("export.footer")).font(Theme.caption)
            }
        }
        .canvas()
        .navigationTitle(L("section.export"))
        .onAppear { loadRecipes(); if chosen.isEmpty { chosen = Set(fields.filter { $0.requirement == .required }.map(\.key)) } }
        .sheet(item: $ruleField) { f in
            ExportRuleSheet(field: f, rule: overrides[f.key] ?? model.snapshot?.rules.first { $0.targetFieldKey == f.key }
                            ?? DerivationRule(projectId: f.projectId, targetFieldKey: f.key, labItemIds: [f.labItemId!], specimen: f.specimen)) { r in
                overrides[f.key] = r
            }
            .appLanguage()
            .presentationDetents([.medium, .large])
        }
    }

    private var recipe: ExportRecipe {
        ExportRecipe(projectId: model.project?.id ?? "", name: recipeName.isEmpty ? L("export.adhoc") : recipeName,
                     fields: (model.snapshot?.fields ?? []).filter { chosen.contains($0.key) }.map { RecipeField(fieldKey: $0.key, rule: overrides[$0.key]) },
                     shape: shape, formats: ExportFormat.allCases.filter { formats.contains($0) }, missingStyle: missingStyle,
                     reviewedOnly: reviewedOnly, labelRow: labelRow, predictionCutoff: cutoff)
    }

    private var cutoff: PredictionCutoff? {
        guard useCutoff else { return nil }
        let anchor: TimeAnchor = cutoffAnchor == "icu" ? .icuAdmission : cutoffAnchor == "index" ? .indexEvent : .admission
        return PredictionCutoff(anchor: anchor, hours: cutoffHours)
    }

    private func load(_ r: ExportRecipe) {
        chosen = Set(r.fields.map(\.fieldKey))
        overrides = Dictionary(uniqueKeysWithValues: r.fields.compactMap { f in f.rule.map { (f.fieldKey, $0) } })
        shape = r.shape; formats = Set(r.formats); missingStyle = r.missingStyle; reviewedOnly = r.reviewedOnly; labelRow = r.labelRow
        recipeName = r.name
        useCutoff = r.predictionCutoff != nil
        if let c = r.predictionCutoff {
            cutoffHours = c.hours
            switch c.anchor { case .icuAdmission: cutoffAnchor = "icu"; case .indexEvent: cutoffAnchor = "index"; default: cutoffAnchor = "admission" }
        }
    }

    private func loadRecipes() {
        guard let pid = model.project?.id else { return }
        recipes = (try? model.repository?.recipes(projectId: pid)) ?? []
    }

    private func saveRecipe() {
        try? model.repository?.saveRecipe(recipe)
        loadRecipes()
        model.toast = L("export.recipeSaved")
    }

    private func run() {
        guard let s = model.snapshot else { return }
        do {
            let r = recipe
            let url = try ExportService.export(recipe: r, snapshot: s, useVersion: useVersion, dictionary: model.labDictionary,
                                               openQCIssues: model.qcIssues.count,
                                               reviewTrace: try? model.repository?.reviewTrace(projectId: s.project.id))
            shareURL = url
            try model.repository?.logExport(projectId: s.project.id, recipe: r, versionId: url.deletingPathExtension().lastPathComponent, actor: model.reviewer)
            model.toast = L("export.ready")
        } catch {
            model.errorMessage = AppErrorText.message(error)
        }
    }

    private func refillTemplate() {
        guard let s = model.snapshot, let t = s.settings.templateFile else { return }
        do {
            shareURL = try ExportService.refill(template: t, fileName: s.settings.templateFileName ?? "template.xlsx", snapshot: s, missingStyle: missingStyle)
            model.toast = L("export.ready")
        } catch {
            model.errorMessage = AppErrorText.message(error)
        }
    }
}

struct ExportRuleSheet: View {
    @Environment(\.dismiss) private var dismiss
    let field: FieldDefinition
    @State var rule: DerivationRule
    var onSave: (DerivationRule) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section(field.displayLabel) {
                    if rule.windowUnit == .hour {
                        Stepper(LF("rule.beforeHours", rule.windowBeforeHours ?? 0), value: Binding(get: { rule.windowBeforeHours ?? 0 }, set: { rule.windowBeforeHours = $0 }), in: 0...8760)
                        Stepper(LF("rule.afterHours", rule.windowAfterHours ?? 0), value: Binding(get: { rule.windowAfterHours ?? 0 }, set: { rule.windowAfterHours = $0 }), in: 0...8760)
                    } else {
                        Stepper(LF("rule.before", rule.windowBeforeDays ?? 0), value: Binding(get: { rule.windowBeforeDays ?? 0 }, set: { rule.windowBeforeDays = $0 }), in: 0...365)
                        Stepper(LF("rule.after", rule.windowAfterDays ?? 0), value: Binding(get: { rule.windowAfterDays ?? 0 }, set: { rule.windowAfterDays = $0 }), in: 0...365)
                    }
                    Picker(L("rule.selection"), selection: $rule.selection) {
                        ForEach(CohortCore.Selection.allCases, id: \.self) { s in Text(L("selection.\(s.rawValue)")).tag(s) }
                    }
                }
                Section { Text(ruleSummary(rule)).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
            }
            .canvas()
            .navigationTitle(L("export.timeRule"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L("common.save")) { onSave(rule); dismiss() } }
            }
        }
    }
}
