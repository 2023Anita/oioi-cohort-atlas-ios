// OiOi Cohort Atlas · variable catalog (UK Biobank style): every field has a stable Field ID and a page
// with its definition, unit, coding table, collection method, missing rate and — for derived fields —
// the time rule that computes it from the fact layer.

import SwiftUI
import CohortCore

struct FieldCatalogView: View {
    @Environment(AppModel.self) private var model
    @Binding var detail: DetailSelection?
    @State private var query = ""
    @State private var showDictionary = false

    var body: some View {
        let stats = Dictionary(uniqueKeysWithValues: model.missingStats.map { ($0.fieldKey, $0) })
        let fields = (model.snapshot?.fields ?? []).filter {
            query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) || $0.key.localizedCaseInsensitiveContains(query)
                || $0.displayId.localizedCaseInsensitiveContains(query) || $0.labelEn.localizedCaseInsensitiveContains(query)
        }
        List(selection: Binding<String?>(get: { if case .field(let k) = detail { k } else { nil } }, set: { detail = $0.map(DetailSelection.field) })) {
            ForEach(groupFields(fields)) { g in
                let group = g.name, fs = g.fields
                Section(group.isEmpty ? L("fields.ungrouped") : group) {
                    ForEach(fs) { f in
                        HStack(spacing: 12) {
                            Text(f.displayId).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary).frame(width: 52, alignment: .leading)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(f.displayLabel).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(2)
                                HStack(spacing: 6) {
                                    Text(L("fieldType.\(f.type.rawValue)")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                    if !f.unit.isEmpty && f.unit.count < 16 { Text(f.unit).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary) }
                                    if f.collection == .derived { Pill(text: L("collection.derived"), tint: Theme.accent) }
                                }
                            }
                            Spacer()
                            if let st = stats[f.key] {
                                Text("\(Int(((1 - st.missingRate) * 100).rounded()))%").font(Theme.mono(.caption))
                                    .foregroundStyle(st.missingRate > 0.3 ? Theme.caution : Theme.textSecondary)
                            }
                        }
                        .tag(f.key)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: L("fields.search"))
        .navigationTitle(L("section.fields"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showDictionary = true } label: { Image(systemName: "square.and.arrow.down") }
                    .accessibilityLabel(L("workflow.dictionary"))
            }
        }
        .sheet(isPresented: $showDictionary) { DictionaryImportView().appLanguage() }
        .overlay { if fields.isEmpty { EmptyStateView(symbol: "list.bullet.rectangle", title: L("fields.empty.title"), message: L("fields.empty.message")) } }
    }

}

struct FieldDetailView: View {
    @Environment(AppModel.self) private var model
    let fieldKey: String
    @State private var editingRule: DerivationRule?

    var body: some View {
        if let f = model.field(fieldKey), let s = model.snapshot {
            let stat = model.missingStats.first { $0.fieldKey == f.key }
            let rule = s.rules.first { $0.targetFieldKey == f.key }
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(f.displayId).font(Theme.mono(.caption, weight: .semibold)).foregroundStyle(Theme.accent)
                        Text(f.displayLabel).font(Theme.title).foregroundStyle(Theme.textPrimary)
                        if !f.definition.isEmpty { Text(f.definition).font(Theme.body).foregroundStyle(Theme.textSecondary) }
                    }
                    .padding(.vertical, 4)
                }
                Section(L("field.properties")) {
                    KeyValueRow(key: L("field.key"), value: f.key, mono: true)
                    KeyValueRow(key: L("field.type"), value: L("fieldType.\(f.type.rawValue)"))
                    if !f.unit.isEmpty { KeyValueRow(key: L("field.unit"), value: f.unit) }
                    KeyValueRow(key: L("field.requirement"), value: L("requirement.\(f.requirement.rawValue)"))
                    if !f.condition.isEmpty { KeyValueRow(key: L("field.condition"), value: f.condition) }
                    KeyValueRow(key: L("field.collection"), value: L("collection.\(f.collection.rawValue)"))
                    if let lo = f.minValue { KeyValueRow(key: L("field.min"), value: Num.text(lo), mono: true) }
                    if let hi = f.maxValue { KeyValueRow(key: L("field.max"), value: Num.text(hi), mono: true) }
                    if let id = f.labItemId, let item = model.labDictionary.item(id: id) {
                        KeyValueRow(key: L("field.labItem"), value: "\(item.abbreviation) · \(item.nameZh)" + (item.loinc.map { " · LOINC \($0)" } ?? ""))
                        KeyValueRow(key: L("field.itemId"), value: "\(item.id)" + (item.mimicItemId.map { " · MIMIC \($0)" } ?? ""), mono: true)
                    }
                }
                if let table = f.codingTable, !table.codes.isEmpty {
                    Section(L("field.coding")) {
                        ForEach(table.codes, id: \.code) { c in
                            HStack {
                                Text(c.code).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary).frame(minWidth: 60, alignment: .leading)
                                Text(c.label + (c.labelEn.isEmpty ? "" : " · " + c.labelEn)).font(Theme.body)
                                Spacer()
                                Text("\(count(f.key, c.code))").font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }
                Section(L("field.missingCodes")) {
                    ForEach(MissingCode.allCases, id: \.self) { m in
                        HStack {
                            Text("\(m.rawValue) / \(m.numeric)").font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary).frame(minWidth: 72, alignment: .leading)
                            Text(m.localized).font(Theme.body)
                            Spacer()
                            Text("\(stat?.coded[m] ?? 0)").font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                if let st = stat {
                    Section(L("field.completeness")) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                MonoText(text: "\(st.present)/\(st.patients)", weight: .semibold)
                                Spacer()
                                Text(LF("field.missingRate", Int((st.missingRate * 100).rounded()))).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            }
                            Meter(fraction: 1 - st.missingRate)
                        }
                        .padding(.vertical, 4)
                        if !st.patientsLacking.isEmpty {
                            DisclosureGroup(LF("field.lacking", st.patientsLacking.count)) {
                                ForEach(st.patientsLacking.prefix(200), id: \.self) { pid in
                                    if let p = model.patient(pid) { NavigationLink(value: DetailSelection.patient(pid)) { MonoText(text: p.studyCode) } }
                                }
                            }
                        }
                    }
                }
                Section(L("field.derivation")) {
                    if let r = rule {
                        Text(ruleSummary(r)).font(Theme.body)
                        Text(LF("rule.versionLine", r.ruleKey, r.version)).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                        if !r.reference.isEmpty { Text(r.reference).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                        Button(L("rule.edit")) { editingRule = r }
                    } else if f.labItemId != nil {
                        Button(L("rule.add")) {
                            editingRule = DerivationRule(projectId: f.projectId, targetFieldKey: f.key, labItemIds: [f.labItemId!], specimen: f.specimen)
                        }
                    } else {
                        Text(L("rule.none")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        if f.type != .text && f.type != .date && f.type != .datetime {
                            Button(L("rule.addStay")) {
                                editingRule = DerivationRule(projectId: f.projectId, targetFieldKey: f.key, labItemIds: [], anchor: .none,
                                                             windowBeforeDays: nil, windowAfterDays: nil, stayMeasure: .icuAdmitted)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .canvas()
            .navigationTitle(f.displayId)
            .navigationDestination(for: DetailSelection.self) { sel in DetailRouter(selection: sel) }
            .sheet(item: $editingRule) { r in RuleEditor(rule: r).appLanguage().presentationDetents([.medium, .large]) }
        } else {
            EmptyStateView(symbol: "list.bullet.rectangle", title: L("detail.empty.title"), message: "")
        }
    }

    private func count(_ key: String, _ code: String) -> Int {
        model.snapshot?.values.filter { $0.fieldKey == key && $0.value == code }.count ?? 0
    }
}

/// Localised name of a rule's time anchor.
@MainActor func anchorName(_ a: TimeAnchor) -> String {
    switch a {
    case .indexEvent: L("anchor.indexEvent")
    case .admission: L("anchor.admission")
    case .icuAdmission: L("anchor.icuAdmission")
    case .transferIn(let c): LF("anchor.transferIn", L("careUnit.\(c.rawValue)"))
    case .encounterAdmit(let n): LF("anchor.encounterAdmit", n)
    case .encounterDischarge: L("anchor.encounterDischarge")
    case .field(let k): k
    case .none: L("anchor.none")
    }
}

/// Localised one-line description of a derivation rule.
@MainActor func ruleSummary(_ r: DerivationRule) -> String {
    let sel = L("selection.\(r.selection.rawValue)")
    let anchor = anchorName(r.anchor)
    let hourly = r.windowUnit == .hour
    if let m = r.stayMeasure {
        let name = L("stayMeasure.\(m.rawValue)")
        if case .none = r.anchor { return name }
        if hourly { return LF("rule.summary.stayMeasure.hours", name, anchor, r.windowBeforeHours ?? 999, r.windowAfterHours ?? 999) }
        return LF("rule.summary.stayMeasure", name, anchor, r.windowBeforeDays ?? 999, r.windowAfterDays ?? 999)
    }
    var base: String
    if case .none = r.anchor { base = LF("rule.summary.none", sel) }
    else if hourly { base = LF("rule.summary.hours", anchor, r.windowBeforeHours ?? 999, r.windowAfterHours ?? 999, sel) }
    else { base = LF("rule.summary", anchor, r.windowBeforeDays ?? 999, r.windowAfterDays ?? 999, sel) }
    if let sc = r.scope { base += " · " + scopeSummary(sc) }
    if r.excludeImpreciseTimes { base += " · " + L("rule.excludeImprecise.short") }
    return base
}

@MainActor func scopeSummary(_ s: StayScope) -> String {
    switch s {
    case .icuStay: L("scope.icuStay")
    case .firstHoursOfICU(let h): LF("scope.firstHoursOfICU.summary", h)
    case .department(let d): LF("scope.department.summary", d.isEmpty ? "—" : d)
    case .serviceDepartment(let d): LF("scope.serviceDepartment.summary", d.isEmpty ? "—" : d)
    }
}

struct RuleEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var rule: DerivationRule

    var body: some View {
        NavigationStack {
            Form {
                Section(L("rule.when")) {
                    Picker(L("rule.anchor"), selection: Binding(get: { anchorTag }, set: { setAnchor($0) })) {
                        Text(L("anchor.indexEvent")).tag("index")
                        Text(L("anchor.admission")).tag("admission")
                        Text(L("anchor.icuAdmission")).tag("icu")
                        Text(L("anchor.transferInPick")).tag("transferIn")
                        Text(L("anchor.encounterAdmitPick")).tag("encounterAdmit")
                        Text(L("anchor.encounterDischarge")).tag("discharge")
                        Text(L("anchor.none")).tag("none")
                    }
                    if case .transferIn(let c) = rule.anchor {
                        Picker(L("rule.careUnit"), selection: Binding(get: { c }, set: { rule.anchor = .transferIn($0) })) {
                            ForEach(CareUnitType.allCases, id: \.self) { u in Text(L("careUnit.\(u.rawValue)")).tag(u) }
                        }
                    }
                    if case .encounterAdmit(let n) = rule.anchor {
                        Stepper(LF("anchor.encounterAdmit", n), value: Binding(get: { n }, set: { rule.anchor = .encounterAdmit($0) }), in: 1...20)
                    }
                    if anchorTag != "none" {
                        Picker(L("rule.windowUnit"), selection: Binding(get: { rule.windowUnit }, set: { setUnit($0) })) {
                            ForEach(WindowUnit.allCases, id: \.self) { u in Text(L("windowUnit.\(u.rawValue)")).tag(u) }
                        }
                        .pickerStyle(.segmented)
                        if rule.windowUnit == .hour {
                            Stepper(LF("rule.beforeHours", rule.windowBeforeHours ?? 0), value: Binding(get: { rule.windowBeforeHours ?? 0 }, set: { rule.windowBeforeHours = $0 }), in: 0...8760)
                            Stepper(LF("rule.afterHours", rule.windowAfterHours ?? 0), value: Binding(get: { rule.windowAfterHours ?? 0 }, set: { rule.windowAfterHours = $0 }), in: 0...8760)
                            Toggle(L("rule.excludeImprecise"), isOn: $rule.excludeImpreciseTimes)
                        } else {
                            Stepper(LF("rule.before", rule.windowBeforeDays ?? 0), value: Binding(get: { rule.windowBeforeDays ?? 0 }, set: { rule.windowBeforeDays = $0 }), in: 0...365)
                            Stepper(LF("rule.after", rule.windowAfterDays ?? 0), value: Binding(get: { rule.windowAfterDays ?? 0 }, set: { rule.windowAfterDays = $0 }), in: 0...365)
                        }
                    }
                }
                if rule.stayMeasure != nil {
                    Section {
                        Picker(L("rule.stayMeasure"), selection: Binding(get: { rule.stayMeasure ?? .icuAdmitted }, set: { rule.stayMeasure = $0 })) {
                            ForEach(StayMeasure.allCases, id: \.self) { m in Text(L("stayMeasure.\(m.rawValue)")).tag(m) }
                        }
                    } footer: {
                        Text(L("rule.stayMeasure.footer")).font(Theme.caption)
                    }
                } else {
                Section {
                    Picker(L("rule.scope"), selection: Binding(get: { scopeTag }, set: { setScope($0) })) {
                        Text(L("scope.none")).tag("none")
                        Text(L("scope.icuStay")).tag("icu")
                        Text(L("scope.firstHoursOfICU")).tag("firstHours")
                        Text(L("scope.department")).tag("department")
                        Text(L("scope.serviceDepartment")).tag("service")
                    }
                    if case .firstHoursOfICU(let h)? = rule.scope {
                        Stepper(LF("scope.hours", h), value: Binding(get: { h }, set: { rule.scope = .firstHoursOfICU($0) }), in: 1...168)
                    }
                    if case .department(let d)? = rule.scope {
                        TextField(L("scope.departmentName"), text: Binding(get: { d }, set: { rule.scope = .department($0) }))
                    }
                    if case .serviceDepartment(let d)? = rule.scope {
                        TextField(L("scope.departmentName"), text: Binding(get: { d }, set: { rule.scope = .serviceDepartment($0) }))
                    }
                } header: {
                    Text(L("rule.scope.header"))
                } footer: {
                    Text(L("rule.scope.footer")).font(Theme.caption)
                }
                Section(L("rule.which")) {
                    Picker(L("rule.selection"), selection: $rule.selection) {
                        ForEach(CohortCore.Selection.allCases, id: \.self) { s in Text(L("selection.\(s.rawValue)")).tag(s) }
                    }
                    Toggle(L("rule.preferBefore"), isOn: $rule.preferBeforeAnchor)
                    Picker(L("rule.censored"), selection: $rule.censored) {
                        ForEach(CensoredHandling.allCases, id: \.self) { c in Text(L("censored.\(c.rawValue)")).tag(c) }
                    }
                    Toggle(L("rule.plausibleFilter"), isOn: $rule.plausibleFilter)
                }
                }
                if usesICU {
                    Section {
                        Stepper(LF("rule.icuMergeGap", rule.icuMergeGapHours), value: $rule.icuMergeGapHours, in: 0...72)
                    } footer: {
                        Text(L("rule.icuMergeGap.footer")).font(Theme.caption)
                    }
                }
                Section {
                    TextField(L("rule.key"), text: $rule.ruleKey).font(Theme.mono(.body)).textInputAutocapitalization(.never).autocorrectionDisabled()
                    KeyValueRow(key: L("rule.version"), value: "v\(rule.version)", mono: true)
                    TextField(L("rule.definition"), text: $rule.definitionText, axis: .vertical).lineLimit(2...5)
                    TextField(L("rule.reference"), text: $rule.reference, axis: .vertical).lineLimit(1...4)
                } header: {
                    Text(L("rule.versioning"))
                } footer: {
                    Text(L("rule.versioning.footer")).font(Theme.caption)
                }
                Section { Text(ruleSummary(rule)).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
            }
            .canvas()
            .navigationTitle(L("field.derivation"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("rule.saveAndRun")) {
                        model.perform({ repo in
                            _ = try repo.saveRule(rule, actor: model.reviewer)
                            _ = try repo.runDerivations(projectId: rule.projectId, actor: model.reviewer)
                        }, toast: L("rule.applied"))
                        dismiss()
                    }
                    .disabled(rule.ruleKey.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var usesICU: Bool {
        if case .icuAdmission = rule.anchor { return true }
        if case .transferIn(.icu) = rule.anchor { return true }
        switch rule.scope { case .icuStay?, .firstHoursOfICU?: return true; default: break }
        return rule.stayMeasure?.needsStays ?? false
    }
    private var anchorTag: String {
        switch rule.anchor {
        case .indexEvent: "index"; case .admission: "admission"; case .icuAdmission: "icu"
        case .transferIn: "transferIn"; case .encounterAdmit: "encounterAdmit"; case .encounterDischarge: "discharge"
        case .none, .field: "none"
        }
    }
    private var scopeTag: String {
        switch rule.scope {
        case nil: "none"; case .icuStay?: "icu"; case .firstHoursOfICU?: "firstHours"; case .department?: "department"
        case .serviceDepartment?: "service"
        }
    }
    private func setScope(_ t: String) {
        switch t {
        case "icu": rule.scope = .icuStay
        case "firstHours": rule.scope = .firstHoursOfICU(24)
        case "department": rule.scope = .department("")
        case "service": rule.scope = .serviceDepartment("")
        default: rule.scope = nil
        }
    }
    private func setUnit(_ u: WindowUnit) {
        rule.windowUnit = u
        if u == .hour {
            rule.windowBeforeHours = rule.windowBeforeHours ?? (rule.windowBeforeDays ?? 0) * 24
            rule.windowAfterHours = rule.windowAfterHours ?? (rule.windowAfterDays ?? 0) * 24
        }
    }
    private func setAnchor(_ t: String) {
        switch t {
        case "index": rule.anchor = .indexEvent
        case "admission": rule.anchor = .admission
        case "icu": rule.anchor = .icuAdmission
        case "transferIn": rule.anchor = .transferIn(.icu)
        case "encounterAdmit": rule.anchor = .encounterAdmit(1)
        case "discharge": rule.anchor = .encounterDischarge
        default: rule.anchor = .none
        }
        if t == "none" { rule.windowBeforeDays = nil; rule.windowAfterDays = nil; rule.windowBeforeHours = nil; rule.windowAfterHours = nil }
        else if rule.windowUnit == .hour { rule.windowBeforeHours = rule.windowBeforeHours ?? 6; rule.windowAfterHours = rule.windowAfterHours ?? 24 }
        else { rule.windowBeforeDays = rule.windowBeforeDays ?? 3; rule.windowAfterDays = rule.windowAfterDays ?? 3 }
    }
}
