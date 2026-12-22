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
    /// b29: 左滑删除 asks first (confirmDelete), and says so when one of the patient's records is being extracted.
    @State private var pendingDelete: PendingDelete?
    @State private var deleteBusy = false
    @Environment(\.horizontalSizeClass) private var hSize

    private var isPatientOpen: Bool { if case .patient? = detail { return true } else { return false } }

    var body: some View {
        let s = model.snapshot
        let completeness = Dictionary(uniqueKeysWithValues: MissingAnalysis.patientCompleteness(
            fields: s?.fields.filter { $0.requirement != .optional } ?? [], patients: s?.patients ?? [], values: s?.values ?? [])
            .map { ($0.patientId, $0.completeness) })
        // b19 (C): on the identity-admin device the list also finds a patient by name / 住院号.
        let byIdentity = model.identitySearch(query)
        let patients = (s?.patients ?? []).filter { query.isEmpty || $0.studyCode.localizedCaseInsensitiveContains(query) || $0.sourceRecordId == query
            || byIdentity.contains($0.id) }
        let names = model.identityDisplays
        List(selection: Binding<String?>(get: { if case .patient(let id) = detail { id } else { nil } }, set: { detail = $0.map(DetailSelection.patient) })) {
            if model.readOnly { ReadOnlyBanner() }
            Section {
            ForEach(patients) { p in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        MonoText(text: p.studyCode, weight: .medium)
                        // b20 (A31): name · 住院号 on its own line (it was cut to "住院号 ZY202611…" beside the code).
                        if let d = names[p.id], let who = model.identityLine(p.id, display: d) {
                            Text(who).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("patients.identity")
                        }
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
                // b29: swipe left to delete the patient (asks first, 10 s undo).
                .patientDeleteSwipe(p, pending: $pendingDelete, busy: $deleteBusy) {
                    if detail == .patient(p.id) { detail = nil }
                }
            }
            } footer: {
                if !patients.isEmpty && !model.readOnly {
                    Text(L("patientDelete.swipeHint")).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                        .accessibilityIdentifier("patients.swipeHint")
                }
            }
        }
        .listStyle(.insetGrouped)
        .recordDrop(model: model)
        // b29: under the title on iPhone — iOS 26 put it at the bottom, behind the app's tab bar (build 25 report).
        .pinnedSearchable(text: $query, prompt: model.isIdentityAdmin ? L("patients.search.identity") : L("patients.search"))
        .confirmDelete($pendingDelete)
        .patientBusyAlert($deleteBusy)
        .navigationTitle(L("section.patients"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel(L("patients.add"))
                    .accessibilityIdentifier("patients.add").editAction()
            }
            // b15 fix: on iPad the list and the open patient share the top bar, and both showed a 添加病历 icon. With a
            // patient open only the patient's own one stays (it adds to that patient); with none open, this one.
            if !(hSize == .regular && isPatientOpen) {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.addRecordsPatientId = nil; model.showAddRecords = true } label: { Image(systemName: "doc.badge.plus") }
                        .accessibilityLabel(L("addRecords.title"))
                        .accessibilityIdentifier("patients.addRecords").editAction()
                }
            }
        }
        .overlay {
            if patients.isEmpty {
                EmptyStateView(symbol: "person.2", title: L("patients.empty.title"), message: L("patients.empty.message"),
                               actionTitle: model.readOnly || !query.isEmpty ? nil : L("patients.add"), actionId: "empty.addPatient") { adding = true }
            }
        }
        .sheet(isPresented: $adding) {
            // b12 (decision 4): a typed ID with a valid check digit fills 性别 and 出生年; both stay editable.
            NewPatientSheet(documentId: nil) { p in detail = .patient(p.id) }
                .appLanguage()
                .presentationDetents([.medium, .large])
        }
    }

    private func patientSubtitle(_ p: Patient) -> String {
        var parts: [String] = [L("sex.\(p.sex.rawValue)")]
        if let y = p.birthYear { parts.append(LF("patients.birthYear", String(y))) }  // String: no grouping separator ("1,941")
        if !p.sourceRecordId.isEmpty { parts.append(LF("patients.recordId", p.sourceRecordId)) }
        return parts.joined(separator: " · ")
    }
}

struct PatientDetailView: View {
    @Environment(AppModel.self) private var model
    let patientId: String
    @State private var editingField: FieldDefinition?
    /// b19 (A): a value is changed on the same 核对卡 as in 待处理.
    @State private var card: FixCardRequest?
    /// b15: one pulse of the focused row's highlight after the scroll.
    @State private var pulse = false

    var body: some View {
        if let p = model.patient(patientId), let s = model.snapshot {
            let values = model.values(patientId: p.id)
            // b15: opened from 待处理 / QC / 缺失 → scroll to the variable, highlight it, banner back to the queue.
            let focus: PatientFocus? = model.patientFocus?.patientId == p.id ? model.patientFocus : nil
            ScrollViewReader { proxy in
            List {
                // b19 (A): the page is read-only — "N 项待核对 →" opens 待处理 narrowed to this patient.
                Section {
                    PendingReviewBanner(filter: .patient(p.id))
                }
                Section {
                    ReadOnlyBanner()
                    // b19 (C): who it is, on the identity-admin device (full by default, privacy mode masks it).
                    PatientIdentityHeader(patient: p)
                    KeyValueRow(key: L("patients.studyCode"), value: p.studyCode, mono: true)
                    KeyValueRow(key: L("patients.sex"), value: L("sex.\(p.sex.rawValue)"))
                    if let y = p.birthYear { KeyValueRow(key: L("patients.birthYearLabel"), value: String(y), mono: true) }
                    KeyValueRow(key: L("patients.dateShift"), value: L("patients.dateShift.value"))
                    // b7 (P3): the whole patient on one time line, days relative to the index event, lab trends.
                    NavigationLink { PatientChronologyView(patientId: p.id).tabBarClearance() } label: {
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
                            let focused = focus?.fieldKey == f.key
                            Button { openCard(p, f) } label: { valueRow(f, values.filter { $0.fieldKey == f.key }) }
                                .buttonStyle(.plain)
                                .editAction()
                                .id(PatientFocus.anchor(fieldKey: f.key))
                                .listRowBackground(focused ? FocusedRowBackground(pulse: pulse) : nil)
                                .accessibilityIdentifier(focused ? "patient.focus.row" : PatientFocus.anchor(fieldKey: f.key))
                        }
                    }
                }
                PatientOutcomeSection(patient: p)
                PatientStaySections(patient: p)
                PatientObservationSection(patient: p)
            }
            .listStyle(.insetGrouped)
            .canvas()
            .safeAreaInset(edge: .top, spacing: 0) {
                // b15 fix: the banner sits on a canvas band reaching up under the bar, so no half-cut row shows above it.
                if let focus, focus.origin != .resume {
                    FocusBanner(focus: focus)
                        .frame(maxWidth: .infinity)
                        .background(Theme.canvas.ignoresSafeArea(edges: .top))
                }
            }
            .onAppear { scrollToFocus(focus, proxy) }
            .onChange(of: model.patientFocus) { _, f in scrollToFocus(f?.patientId == p.id ? f : nil, proxy) }
            }
            .navigationTitle(p.studyCode)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.addRecordsPatientId = p.id; model.showAddRecords = true } label: { Image(systemName: "doc.badge.plus") }
                        .accessibilityLabel(L("addRecords.forThisPatient"))
                        .accessibilityIdentifier("patient.addRecords").editAction()
                }
            }
            .recordDrop(model: model, patientId: p.id)
            .sheet(item: $card) { r in
                FixCardView(request: r)
                    .appLanguage()
                    .presentationDetents([.large])
                    .presentationSizing(.page)
                    .presentationDragIndicator(.visible)
                    .glassSheetBackground()
            }
            .sheet(item: $editingField) { f in
                ValueEditor(patient: p, field: f, current: values.first { $0.fieldKey == f.key && $0.instance == 0 && $0.arrayIndex == 0 })
                    .appLanguage()
                    .presentationDetents([.medium, .large])
            }
            .onDisappear {
                // Leaving the patient ends the focus (the banner and the highlight belong to this visit).
                if model.patientFocus?.patientId == p.id { model.patientFocus = nil }
            }
        } else {
            EmptyStateView(symbol: "person", title: L("detail.empty.title"), message: "")
        }
    }

    /// b19 (A): 修改 on the patient page opens the same 核对卡 as 待处理 (the queue's item, or one on the stored value).
    private func openCard(_ p: Patient, _ f: FieldDefinition) {
        let item = model.cardItem(patientId: p.id, fieldKey: f.key)
        card = FixCardRequest(items: [item], start: item.id, context: p.studyCode, bucket: nil)
    }

    /// Scroll the focused variable into the middle, then pulse its highlight once.
    private func scrollToFocus(_ focus: PatientFocus?, _ proxy: ScrollViewProxy) {
        guard let anchor = focus?.anchor else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            // b15 fix: a little above the middle of the area under the banner (the inset already leaves the banner out),
            // so the row never lands against the banner's edge.
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(anchor, anchor: UnitPoint(x: 0.5, y: 0.4)) }
            try? await Task.sleep(for: .milliseconds(400))
            withAnimation(.easeInOut(duration: 0.6)) { pulse = true }
            try? await Task.sleep(for: .milliseconds(900))
            withAnimation(.easeInOut(duration: 0.6)) { pulse = false }
        }
    }

    @ViewBuilder private func valueRow(_ f: FieldDefinition, _ vs: [FieldValue]) -> some View {
        let v = vs.first { $0.instance == 0 && $0.arrayIndex == 0 } ?? vs.first
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(f.displayLabel).font(Theme.body).foregroundStyle(Theme.textPrimary)
                if FieldCodes.on { Text(f.displayId).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary) }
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

/// b15: the focused variable's row — soft accent with an accent edge (stronger while it pulses).
struct FocusedRowBackground: View {
    var pulse: Bool
    var body: some View {
        // b15 fix: inset from the row's edges so the outline is never clipped by the grouped card's corners.
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Theme.accentSoft.opacity(pulse ? 1 : 0.8))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.accent, lineWidth: pulse ? 2.5 : 1.5))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Theme.surface)
    }
}

/// b15: 来自待处理 · 第 n / N 条 · 回到队列 — a glass capsule over the top of the patient page.
struct FocusBanner: View {
    @Environment(AppModel.self) private var model
    let focus: PatientFocus
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: focus.origin == .inbox ? "tray" : (focus.origin == .qc ? "exclamationmark.shield" : "chart.bar.xaxis"))
                .foregroundStyle(Theme.accent)
            Text(text).font(.system(.subheadline, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.textPrimary)
                .lineLimit(2).minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            Button { model.returnToQueue(from: focus) } label: {
                Text(L("focus.back")).font(.system(.subheadline, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(minHeight: 34)
                    .background(Theme.accentFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("patient.focus.back")
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
        .glassSurface(cornerRadius: 24)
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("patient.focus.banner")
    }

    private var text: String {
        let from = L("focus.from.\(focus.origin.rawValue)")
        return focus.total > 0 ? LF("focus.position", from, focus.n, focus.total) : from
    }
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
                    Text(FieldCodes.label(field))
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
