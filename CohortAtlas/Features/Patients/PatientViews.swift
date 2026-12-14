// OiOi Cohort Atlas · patients: list by study code with completeness; detail page with research values
// (editable, with missing codes) and the fact layer as admissions → ward stays → labs / events / documents
// (StayViews.swift).

import SwiftUI
import CohortCore

struct PatientListView: View {
    @Environment(AppModel.self) private var model
    @Binding var detail: DetailSelection?
    @State private var query = ""
    @State private var adding = false
    /// b12: ID typed when creating a patient on an identity-admin device (only its fingerprint is kept).
    @State private var typedId = ""

    var body: some View {
        let s = model.snapshot
        let completeness = Dictionary(uniqueKeysWithValues: MissingAnalysis.patientCompleteness(
            fields: s?.fields.filter { $0.requirement != .optional } ?? [], patients: s?.patients ?? [], values: s?.values ?? [])
            .map { ($0.patientId, $0.completeness) })
        let patients = (s?.patients ?? []).filter { query.isEmpty || $0.studyCode.localizedCaseInsensitiveContains(query) || $0.sourceRecordId == query }
        List(selection: Binding<String?>(get: { if case .patient(let id) = detail { id } else { nil } }, set: { detail = $0.map(DetailSelection.patient) })) {
            if model.readOnly { ReadOnlyBanner() }
            ForEach(patients) { p in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        MonoText(text: p.studyCode, weight: .medium)
                        Text(patientSubtitle(p)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    let c = completeness[p.id] ?? 0
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("\(Int((c * 100).rounded()))%").font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                        Meter(fraction: c, tint: c >= 0.9 ? Theme.success : Theme.accent).frame(width: 64)
                    }
                }
                .padding(.vertical, 4)
                .tag(p.id)
                .selectableRowBackground(detail == DetailSelection.patient(p.id))
                .recordDrop(model: model, patientId: p.id)   // b10 iPad: drop files onto a patient
            }
        }
        .listStyle(.insetGrouped)
        .recordDrop(model: model)
        .searchable(text: $query, prompt: L("patients.search"))
        .navigationTitle(L("section.patients"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel(L("patients.add"))
                    .accessibilityIdentifier("patients.add").editAction()
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.addRecordsPatientId = nil; model.showAddRecords = true } label: { Image(systemName: "doc.badge.plus") }
                    .accessibilityLabel(L("addRecords.title"))
                    .accessibilityIdentifier("patients.addRecords").editAction()
            }
        }
        .overlay {
            if patients.isEmpty {
                EmptyStateView(symbol: "person.2", title: L("patients.empty.title"), message: L("patients.empty.message"),
                               actionTitle: model.readOnly || !query.isEmpty ? nil : L("patients.add"), actionId: "empty.addPatient") { adding = true }
            }
        }
        .alert(L("patients.add"), isPresented: $adding) {
            if model.isIdentityAdmin {
                TextField(L("identity.typedId.placeholder"), text: $typedId)
                    .keyboardType(.asciiCapable).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .accessibilityIdentifier("patients.add.nationalId")
            }
            Button(L("common.create")) { addPatient() }
            Button(L("common.cancel"), role: .cancel) { typedId = "" }
        } message: {
            Text(model.isIdentityAdmin ? L("patients.add.message") + "\n" + L("identity.typedId.message") : L("patients.add.message"))
        }
    }

    private func patientSubtitle(_ p: Patient) -> String {
        var parts: [String] = [L("sex.\(p.sex.rawValue)")]
        if let y = p.birthYear { parts.append(LF("patients.birthYear", String(y))) }  // String: no grouping separator ("1,941")
        if !p.sourceRecordId.isEmpty { parts.append(LF("patients.recordId", p.sourceRecordId)) }
        return parts.joined(separator: " · ")
    }

    private func addPatient() {
        guard let s = model.snapshot else { return }
        // b12: identity-admin device — the typed ID (optional) is checked (GB 11643) and stored only as a fingerprint.
        if let linker = model.linker, linker.isActive {
            let raw = typedId
            typedId = ""
            do {
                let p = try linker.createPatient(typedNationalId: raw, actor: model.reviewer)
                model.identityRevision += 1
                model.reload(); model.reloadProjects()
                detail = .patient(p.id)
            } catch {
                model.errorMessage = IdentityText.error(error)
            }
            return
        }
        let prefix = s.project.centerCode.isEmpty ? "P" : s.project.centerCode
        // b7: in a department space each member numbers inside its own block (A01-M2-0001), so codes never collide.
        let code = (try? model.repository?.nextStudyCode(projectId: s.project.id)) ?? Deidentifier.studyCode(prefix: prefix, index: s.patients.count + 1)
        let p = Patient(projectId: s.project.id, studyCode: code,
                        dateShiftDays: Deidentifier.dateShift(seed: Deidentifier.randomSeed()))
        model.perform({ try $0.addPatient(p, actor: model.reviewer) })
        detail = .patient(p.id)
    }
}

struct PatientDetailView: View {
    @Environment(AppModel.self) private var model
    let patientId: String
    @State private var editingField: FieldDefinition?

    var body: some View {
        if let p = model.patient(patientId), let s = model.snapshot {
            let values = model.values(patientId: p.id)
            List {
                Section {
                    ReadOnlyBanner()
                    KeyValueRow(key: L("patients.studyCode"), value: p.studyCode, mono: true)
                    KeyValueRow(key: L("patients.sex"), value: L("sex.\(p.sex.rawValue)"))
                    if let y = p.birthYear { KeyValueRow(key: L("patients.birthYearLabel"), value: String(y), mono: true) }
                    KeyValueRow(key: L("patients.dateShift"), value: L("patients.dateShift.value"))
                    // b7 (P3): the whole patient on one time line, days relative to the index event, lab trends.
                    NavigationLink { PatientChronologyView(patientId: p.id) } label: {
                        Label(L("chrono.open"), systemImage: "calendar.day.timeline.left")
                    }
                    .accessibilityIdentifier("patient.chronology")
                    // b12: 身份对照 status (never a value).
                    PatientIdentityStatusRow(patient: p)
                }
                PatientAdmissionsToConfirmSection(patient: p)
                ForEach(groupFields(s.fields)) { g in
                    let group = g.name, fields = g.fields
                    Section(group.isEmpty ? L("fields.ungrouped") : group) {
                        ForEach(fields) { f in
                            Button { editingField = f } label: { valueRow(f, values.filter { $0.fieldKey == f.key }) }
                                .buttonStyle(.plain)
                                .editAction()
                        }
                    }
                }
                PatientOutcomeSection(patient: p)
                PatientStaySections(patient: p)
                PatientObservationSection(patient: p)
            }
            .listStyle(.insetGrouped)
            .canvas()
            .navigationTitle(p.studyCode)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.addRecordsPatientId = p.id; model.showAddRecords = true } label: { Image(systemName: "doc.badge.plus") }
                        .accessibilityLabel(L("addRecords.forThisPatient"))
                        .accessibilityIdentifier("patient.addRecords").editAction()
                }
            }
            .recordDrop(model: model, patientId: p.id)
            .sheet(item: $editingField) { f in
                ValueEditor(patient: p, field: f, current: values.first { $0.fieldKey == f.key && $0.instance == 0 && $0.arrayIndex == 0 })
                    .appLanguage()
                    .presentationDetents([.medium, .large])
            }
        } else {
            EmptyStateView(symbol: "person", title: L("detail.empty.title"), message: "")
        }
    }


    @ViewBuilder private func valueRow(_ f: FieldDefinition, _ vs: [FieldValue]) -> some View {
        let v = vs.first { $0.instance == 0 && $0.arrayIndex == 0 } ?? vs.first
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(f.displayLabel).font(Theme.body).foregroundStyle(Theme.textPrimary)
                Text(f.displayId).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
            }
            Spacer()
            if let v, v.isPresent {
                VStack(alignment: .trailing, spacing: 2) {
                    MonoText(text: display(v.value ?? "", f) + (f.unit.isEmpty || f.type == .categorical ? "" : " " + f.unit))
                    HStack(spacing: 6) {
                        Text(L("origin.\(v.origin.rawValue)")).font(Theme.caption2Font).foregroundStyle(Theme.textTertiary)
                        if v.reviewStatus == .pending { ConfidenceBadge(confidence: v.confidence) }
                    }
                }
            } else if let m = v?.missing {
                Pill(text: m.localized, tint: Theme.textSecondary)
            } else {
                Text("—").font(Theme.mono()).foregroundStyle(Theme.textTertiary)
            }
            if vs.count > 1 { Pill(text: "×\(vs.count)", tint: Theme.accent) }
        }
        .contentShape(Rectangle())
    }

    private func display(_ raw: String, _ f: FieldDefinition) -> String {
        guard let code = f.codingTable?.codes.first(where: { $0.code == raw }) else { return raw }
        return AppLanguage.shared.code.hasPrefix("zh") || code.labelEn.isEmpty ? code.label : code.labelEn
    }
}

extension Theme {
    static let caption2Font = Font.system(.caption2)
}

/// Edit one value: typed value (by field type) or one of the four missing codes.
struct ValueEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let patient: Patient
    let field: FieldDefinition
    let current: FieldValue?
    @State private var text = ""
    @State private var code: String = ""
    @State private var missing: MissingCode?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let table = field.codingTable, !table.codes.isEmpty {
                        Picker(field.displayLabel, selection: $code) {
                            Text("—").tag("")
                            ForEach(table.codes, id: \.code) { c in Text(c.label + (c.labelEn.isEmpty ? "" : " · \(c.labelEn)")).tag(c.code) }
                        }
                        .pickerStyle(.inline)
                    } else {
                        TextField(field.unit.isEmpty ? L("value.placeholder") : field.unit, text: $text)
                            .keyboardType(field.type == .number || field.type == .integer ? .numbersAndPunctuation : .default)
                            .font(Theme.mono())
                    }
                } header: {
                    Text("\(field.displayId) · \(field.displayLabel)")
                } footer: {
                    if !field.condition.isEmpty { Text(field.condition).font(Theme.caption) }
                }
                Section(L("value.orMissing")) {
                    ForEach(MissingCode.allCases, id: \.self) { m in
                        Button {
                            missing = (missing == m) ? nil : m
                        } label: {
                            HStack {
                                Text(m.localized).foregroundStyle(Theme.textPrimary)
                                Spacer()
                                Text(m.rawValue).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                                if missing == m { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                }
            }
            .canvas()
            .navigationTitle(patient.studyCode)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L("common.save")) { save() }.editAction() }
            }
            .onAppear {
                text = current?.value ?? ""
                code = current?.value ?? ""
                missing = current?.missing
            }
        }
    }

    private func save() {
        let raw = field.codingTable?.codes.isEmpty == false ? code : text
        var value: String? = raw.isEmpty ? nil : raw
        if missing == nil, let r = value {
            let (v, _, issue) = TableImporter.normalize(r, for: field)
            if issue != nil { model.errorMessage = L("value.invalid"); return }
            value = v
        }
        model.perform({ try $0.setValue(projectId: patient.projectId, patientId: patient.id, fieldKey: field.key,
                                        value: value, missing: missing, actor: model.reviewer) })
        dismiss()
    }
}
