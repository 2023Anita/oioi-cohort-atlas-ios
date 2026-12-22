// OiOi Cohort Atlas · admissions and ward stays on the patient page (MIMIC-IV admissions → transfers).
// One section per admission; each ward stay folds open to the labs, events and documents whose time falls in it.
// Facts outside every stay, hand-entered links that disagree with their time, and undated facts are listed apart.
// Times are entered and shown as stored (date-shifted wall clock, UTC), like everywhere else in the app.

import SwiftUI
import CohortCore

/// Sections for `PatientDetailView`'s list.
struct PatientStaySections: View {
    @Environment(AppModel.self) private var model
    let patient: Patient
    @State private var editingEncounter: Encounter?
    @State private var editingTransfer: Transfer?
    @State private var pendingDelete: PendingDelete?
    @State private var busyDelete = false

    var body: some View {
        let tl = model.timeline(patientId: patient.id)
        Group {
            if let tl {
                ForEach(tl.encounters) { node in encounterSection(node) }
                if !tl.unassigned.isEmpty || !tl.conflicts.isEmpty {
                    Section {
                        ForEach(tl.conflicts) { f in TimelineFactRow(fact: f, flag: L("stays.conflict.flag")).recordDeleteSwipe(recordOf(f), pending: $pendingDelete, busy: $busyDelete) }
                        ForEach(tl.unassigned) { f in TimelineFactRow(fact: f, flag: nil).recordDeleteSwipe(recordOf(f), pending: $pendingDelete, busy: $busyDelete) }
                    } header: {
                        Text(L("stays.unassigned"))
                    } footer: {
                        Text(L("stays.unassigned.footer")).font(Theme.caption)
                    }
                }
                if !tl.undated.isEmpty {
                    Section(L("stays.undated")) {
                        ForEach(tl.undated) { f in TimelineFactRow(fact: f, flag: nil).recordDeleteSwipe(recordOf(f), pending: $pendingDelete, busy: $busyDelete) }
                    }
                }
            }
            Section {
                if tl?.encounters.isEmpty ?? true {
                    Text(L("stays.empty")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                Button { editingEncounter = Encounter(patientId: patient.id, admitAt: DayMath.utc.startOfDay(for: Date())) } label: {
                    Label(L("stays.addEncounter"), systemImage: "plus.circle")
                }
                .editAction()
                if let last = tl?.encounters.last {
                    Button {
                        let start = last.stays.last?.stay.span.end ?? last.interval.start ?? Date()
                        editingTransfer = Transfer(encounterId: last.encounter.id, patientId: patient.id, department: "", inAt: start)
                    } label: {
                        Label(L("stays.addTransfer"), systemImage: "arrow.right.circle")
                    }
                    .editAction()
                }
            } header: {
                Text(L("stays.title"))
            }
        }
        .confirmDelete($pendingDelete)
        .recordBusyAlert($busyDelete)
        .sheet(item: $editingEncounter) { e in
            EncounterEditor(encounter: e, isNew: model.snapshot?.encounters.contains { $0.id == e.id } != true)
                .appLanguage().presentationDetents([.medium, .large])
        }
        .sheet(item: $editingTransfer) { t in
            TransferEditor(transfer: t, encounters: tl?.encounters.map(\.interval) ?? [],
                           isNew: model.snapshot?.transfers.contains { $0.id == t.id } != true)
                .appLanguage().presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder private func encounterSection(_ node: EncounterNode) -> some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    MonoText(text: span(node.interval.start, node.interval.end), style: .caption)
                    Text(L("encounterKind.\(node.encounter.kind.rawValue)")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                if let los = node.lengthOfStayDays {
                    Text(LF("stays.days", los)).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                }
                if node.icu.admitted { Pill(text: "\(L("careUnit.icu")) ×\(node.icu.stayCount)", tint: Theme.critical) }
                if node.encounter.dischargeDisposition != .unknown {
                    Pill(text: L("disposition.\(node.encounter.dischargeDisposition.rawValue)"),
                         tint: node.encounter.inHospitalDeath == true ? Theme.critical : node.encounter.dischargeDisposition == .againstAdvice ? Theme.caution : Theme.textSecondary)
                }
            }
            .contentShape(Rectangle())
            .contextMenu {
                Button(L("stays.edit")) { editingEncounter = node.encounter }.editAction()
                Button(L("stays.addTransfer")) {
                    editingTransfer = Transfer(encounterId: node.encounter.id, patientId: patient.id, department: "",
                                               inAt: node.stays.last?.stay.span.end ?? node.interval.start ?? Date())
                }
                .editAction()
                Button(L("common.delete"), role: .destructive) {
                    pendingDelete = PendingDelete(title: L("confirm.deleteEncounter.title"), message: L("confirm.deleteEncounter.message"),
                                                  entity: "encounter", entityId: node.encounter.id) {
                        model.perform({ try $0.deleteEncounter(id: node.encounter.id, actor: model.reviewer) })
                    }
                }
                .editAction()
            }
            ForEach(node.stays) { s in
                DisclosureGroup {
                    if s.facts.isEmpty {
                        Text(L("stays.noFacts")).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                    }
                    ForEach(s.facts) { f in TimelineFactRow(fact: f, flag: nil).recordDeleteSwipe(recordOf(f), pending: $pendingDelete, busy: $busyDelete) }
                } label: {
                    stayLabel(s)
                        .contextMenu {
                            Button(L("stays.edit")) { editingTransfer = s.transfer }.editAction()
                            Button(L("common.delete"), role: .destructive) {
                                pendingDelete = PendingDelete(title: L("confirm.deleteTransfer.title"), entity: "transfer", entityId: s.transfer.id) {
                                    model.perform({ try $0.deleteTransfer(id: s.transfer.id, actor: model.reviewer) })
                                }
                            }
                            .editAction()
                        }
                }
            }
            if !node.outsideStays.isEmpty {
                DisclosureGroup {
                    ForEach(node.outsideStays) { f in TimelineFactRow(fact: f, flag: nil).recordDeleteSwipe(recordOf(f), pending: $pendingDelete, busy: $busyDelete) }
                } label: {
                    HStack {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(node.stays.isEmpty ? Theme.textTertiary : Theme.caution)
                        Text(node.stays.isEmpty ? L("stays.admissionFacts") : L("stays.outsideStays")).font(Theme.body)
                        Spacer()
                        Text(LF("stays.factCount", node.outsideStays.count)).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            // b19 (v2 #4): the records filed under this admission and what is still missing.
            admissionRecordsRow(node)
        } header: {
            HStack(spacing: 6) {
                Text(LF("stays.encounter", node.interval.sequence,
                        node.encounter.department.isEmpty ? (node.stays.first?.transfer.department ?? "—") : node.encounter.department))
                // b19: 住院号 of this admission on the identity-admin device (masked in privacy mode).
                if let n = model.admissionNumber(patientId: patient.id, encounterId: node.encounter.id) {
                    Text("· " + LF("admission.number", n)).monospacedDigit().accessibilityIdentifier("admission.number")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("admission.\(node.interval.sequence)")
    }

    /// "资料 3 份 · 缺：出院小结" (or 都有) for one admission.
    private func admissionRecordsRow(_ node: EncounterNode) -> some View {
        let docs = (model.snapshot?.documents ?? []).filter { $0.patientId == patient.id && $0.encounterId == node.encounter.id }
        let kinds = Set(docs.map(\.kind))
        var need: [String] = []
        if !kinds.contains(.admissionNote) && !kinds.contains(.inpatientRecord) { need.append(L("admission.need.admission")) }
        if !kinds.contains(.labReport) && !kinds.contains(.inpatientRecord) { need.append(L("admission.need.lab")) }
        if !kinds.contains(.dischargeSummary) && !kinds.contains(.inpatientRecord) { need.append(L("admission.need.discharge")) }
        return HStack(spacing: 8) {
            Image(systemName: need.isEmpty ? "checkmark.circle" : "doc.badge.ellipsis")
                .foregroundStyle(need.isEmpty ? Theme.success : Theme.caution)
            Text(LF("admission.docs", docs.count)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            Text(need.isEmpty ? L("admission.complete") : LF("admission.missing", need.joined(separator: "、")))
                .font(Theme.caption).foregroundStyle(need.isEmpty ? Theme.textSecondary : Theme.caution)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("admission.records")
    }

    private func stayLabel(_ s: StayNode) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(tint(s.transfer.careUnitType)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(s.transfer.department.isEmpty ? "—" : s.transfer.department).font(Theme.body).foregroundStyle(Theme.textPrimary)
                    if s.transfer.careUnitType != .ward {
                        Pill(text: L("careUnit.\(s.transfer.careUnitType.rawValue)"), tint: tint(s.transfer.careUnitType))
                    }
                }
                MonoText(text: span(s.stay.span.start, s.stay.span.end), style: .caption)
                if !s.transfer.serviceDepartment.isEmpty && s.transfer.serviceDepartment != s.transfer.department {
                    Text(LF("stays.serviceDepartment.value", s.transfer.serviceDepartment)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                if let h = s.stay.span.hours {
                    Text(h >= 48 ? LF("stays.days", h / 24) : LF("stays.hours", h)).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                } else {
                    Text(L("stays.ongoing")).font(Theme.caption).foregroundStyle(Theme.caution)
                }
                Text(LF("stays.factCount", s.facts.count)).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// b28: a record row on the timeline can be deleted by swiping (labs / events / observations cannot).
    private func recordOf(_ f: TimelineFact) -> Document? { f.kind == .document ? model.document(f.factId) : nil }

    private func span(_ a: Date?, _ b: Date?) -> String {
        (a.map { DayMath.iso($0) } ?? "?") + " → " + (b.map { DayMath.iso($0) } ?? L("stays.ongoing"))
    }

    private func tint(_ c: CareUnitType) -> Color {
        switch c { case .icu: Theme.critical; case .ed: Theme.caution; case .or: Theme.accent; case .ward: Theme.success; case .other: Theme.textTertiary }
    }
}

/// One lab / event / document on the timeline.
struct TimelineFactRow: View {
    @Environment(AppModel.self) private var model
    let fact: TimelineFact
    let flag: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(fact.at.map { DayMath.iso($0) } ?? "—").font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                .frame(width: 118, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(2)
                if !subtitle.isEmpty { Text(subtitle).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary).lineLimit(1) }
                if let flag { Text(flag).font(Theme.caption).foregroundStyle(Theme.caution) }
            }
            Spacer()
            if let s = fact.reviewStatus { ReviewStatusPill(status: s) }
        }
    }

    private var title: String {
        switch fact.kind {
        case .lab:
            let item = fact.labItemId.flatMap { model.labDictionary.item(id: $0) }
            return item.map { AppLanguage.shared.code.hasPrefix("zh") ? $0.nameZh : $0.name } ?? fact.name
        case .event: return (fact.isIndexEvent ? "◆ " : "") + fact.name
        case .document: return fact.name
        case .observation:
            let item = fact.labItemId.flatMap { model.labDictionary.item(id: $0) }
            return "◇ " + (item.map { AppLanguage.shared.code.hasPrefix("zh") ? $0.nameZh : $0.name } ?? fact.name)
        }
    }

    private var subtitle: String {
        switch fact.kind {
        case .lab: return fact.detail
        case .event: return fact.eventKind.map { L("event.\($0.rawValue)") } ?? ""
        case .document: return fact.documentKind.map { L("docKind.\($0.rawValue)") } ?? ""
        case .observation: return fact.detail
        }
    }
}

/// Add or edit one admission.
struct EncounterEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var encounter: Encounter
    let isNew: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("stays.kind"), selection: $encounter.kind) {
                        ForEach(EncounterKind.allCases, id: \.self) { k in Text(L("encounterKind.\(k.rawValue)")).tag(k) }
                    }
                    TextField(L("stays.department"), text: $encounter.department)
                    UTCDatePicker(title: L("stays.admitAt"), date: Binding(get: { encounter.admitAt ?? Date() }, set: { encounter.admitAt = $0 }))
                    Toggle(L("stays.discharged"), isOn: Binding(get: { encounter.dischargeAt != nil },
                                                                set: { encounter.dischargeAt = $0 ? (encounter.admitAt ?? Date()).addingTimeInterval(86_400) : nil }))
                    PrecisionPicker(title: L("stays.admitPrecision"), precision: Binding(get: { encounter.admitPrecision ?? .minute }, set: { encounter.admitPrecision = $0 }))
                    if encounter.dischargeAt != nil {
                        UTCDatePicker(title: L("stays.dischargeAt"), date: Binding(get: { encounter.dischargeAt ?? Date() }, set: { encounter.dischargeAt = $0 }))
                        PrecisionPicker(title: L("stays.dischargePrecision"), precision: Binding(get: { encounter.dischargePrecision ?? .minute }, set: { encounter.dischargePrecision = $0 }))
                    }
                } footer: {
                    Text(L("stays.times.footer")).font(Theme.caption)
                }
                Section {
                    Picker(L("outcome.admitSource"), selection: $encounter.admitSource) {
                        ForEach(AdmitSource.allCases, id: \.self) { v in Text(L("admitSource.\(v.rawValue)")).tag(v) }
                    }
                    Picker(L("outcome.admitType"), selection: $encounter.admitType) {
                        ForEach(AdmitType.allCases, id: \.self) { v in Text(L("admitType.\(v.rawValue)")).tag(v) }
                    }
                    Picker(L("outcome.disposition"), selection: $encounter.dischargeDisposition) {
                        ForEach(DischargeDisposition.allCases, id: \.self) { v in Text(L("disposition.\(v.rawValue)")).tag(v) }
                    }
                    Toggle(L("outcome.diedInHospital"), isOn: Binding(get: { encounter.deathAt != nil }, set: {
                        encounter.deathAt = $0 ? (encounter.dischargeAt ?? encounter.admitAt ?? Date()) : nil
                        if $0 { encounter.dischargeDisposition = .died } else if encounter.dischargeDisposition == .died { encounter.dischargeDisposition = .unknown }
                    }))
                    if encounter.deathAt != nil {
                        UTCDatePicker(title: L("outcome.deathAt"), date: Binding(get: { encounter.deathAt ?? Date() }, set: { encounter.deathAt = $0 }))
                        PrecisionPicker(title: L("outcome.deathPrecision"), precision: Binding(get: { encounter.deathPrecision ?? .minute }, set: { encounter.deathPrecision = $0 }))
                    }
                    KeyValueRow(key: L("outcome.inHospitalDeath"), value: encounter.normalized().inHospitalDeath.map { $0 ? L("common.yes") : L("common.no") } ?? "—")
                } header: {
                    Text(L("outcome.title"))
                } footer: {
                    Text(L("outcome.footer")).font(Theme.caption)
                }
            }
            .canvas()
            .navigationTitle(L("stays.encounter.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) {
                        model.perform({ try $0.saveEncounter(encounter.normalized(), actor: model.reviewer) }, toast: L("stays.saved"))
                        dismiss()
                    }
                    .disabled(encounter.dischargeAt.map { $0 < (encounter.admitAt ?? .distantPast) } ?? false)
                }
            }
        }
    }
}

/// Add or edit one ward stay (transfer).
struct TransferEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var transfer: Transfer
    let encounters: [EncounterInterval]
    let isNew: Bool
    @State private var unitTouched = false
    @State private var pendingDelete: PendingDelete?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("stays.encounterPick"), selection: $transfer.encounterId) {
                        ForEach(encounters) { e in
                            Text(LF("stays.encounter", e.sequence, e.start.map { DayMath.iso($0, time: false) } ?? "—")).tag(e.encounter.id)
                        }
                    }
                    TextField(L("stays.department"), text: Binding(get: { transfer.department }, set: {
                        transfer.department = $0
                        if !unitTouched { transfer.careUnitType = CareUnitType.infer($0) }
                    }))
                    TextField(L("stays.serviceDepartment"), text: $transfer.serviceDepartment)
                    Picker(L("stays.careUnit"), selection: Binding(get: { transfer.careUnitType }, set: { transfer.careUnitType = $0; unitTouched = true })) {
                        ForEach(CareUnitType.allCases, id: \.self) { c in Text(L("careUnit.\(c.rawValue)")).tag(c) }
                    }
                    UTCDatePicker(title: L("stays.inAt"), date: $transfer.inAt)
                    PrecisionPicker(title: L("stays.inPrecision"), precision: Binding(get: { transfer.inPrecision ?? .minute }, set: { transfer.inPrecision = $0 }))
                    Toggle(L("stays.hasOut"), isOn: Binding(get: { transfer.outAt != nil },
                                                            set: { transfer.outAt = $0 ? transfer.inAt.addingTimeInterval(86_400) : nil }))
                    if transfer.outAt != nil {
                        UTCDatePicker(title: L("stays.outAt"), date: Binding(get: { transfer.outAt ?? transfer.inAt }, set: { transfer.outAt = $0 }))
                        PrecisionPicker(title: L("stays.outPrecision"), precision: Binding(get: { transfer.outPrecision ?? .minute }, set: { transfer.outPrecision = $0 }))
                    }
                } footer: {
                    Text(L("stays.transfer.footer")).font(Theme.caption)
                }
                if !isNew {
                    Section {
                        Button(L("common.delete"), role: .destructive) {
                            pendingDelete = PendingDelete(title: L("confirm.deleteTransfer.title"), entity: "transfer", entityId: transfer.id,
                                                          afterConfirm: { dismiss() }) {
                                model.perform({ try $0.deleteTransfer(id: transfer.id, actor: model.reviewer) }, toast: L("stays.deleted"))
                            }
                        }
                    }
                }
            }
            .canvas()
            .confirmDelete($pendingDelete)
            .navigationTitle(L("stays.transfer.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) {
                        model.perform({ try $0.saveTransfer(transfer, actor: model.reviewer) }, toast: L("stays.saved"))
                        dismiss()
                    }
                    .disabled(transfer.department.trimmingCharacters(in: .whitespaces).isEmpty
                              || (transfer.outAt.map { $0 < transfer.inAt } ?? false))
                }
            }
        }
    }
}

/// Date + time picker on the stored wall clock (UTC), so what is typed is what the record says.
struct UTCDatePicker: View {
    let title: String
    @Binding var date: Date
    var dateOnly = false
    var body: some View {
        DatePicker(title, selection: $date, displayedComponents: dateOnly ? [.date] : [.date, .hourAndMinute])
            .environment(\.timeZone, TimeZone(identifier: "UTC")!)
    }
}

/// How exact a recorded time is (minute / hour / day / month / unknown). Window rules widen coarse times.
struct PrecisionPicker: View {
    let title: String
    @Binding var precision: TimePrecision
    var body: some View {
        Picker(title, selection: $precision) {
            ForEach(TimePrecision.allCases, id: \.self) { p in Text(L("precision.\(p.rawValue)")).tag(p) }
        }
    }
}

/// Death date (any source), its source and the last date the patient was known alive (MIMIC patients.dod).
struct PatientOutcomeSection: View {
    @Environment(AppModel.self) private var model
    let patient: Patient
    @State private var editing = false

    var body: some View {
        Section {
            KeyValueRow(key: L("outcome.deathDate"), value: patient.deathDate.map { DayMath.iso($0, time: false) } ?? "—", mono: true)
            if patient.deathDate != nil {
                KeyValueRow(key: L("outcome.deathSource"), value: L("deathSource.\((patient.deathSource ?? .unknown).rawValue)"))
            }
            KeyValueRow(key: L("outcome.lastKnownAlive"), value: patient.lastKnownAliveDate.map { DayMath.iso($0, time: false) } ?? "—", mono: true)
            Button(L("outcome.edit")) { editing = true }.editAction()
        } header: {
            Text(L("outcome.patient"))
        } footer: {
            Text(L("outcome.patient.footer")).font(Theme.caption)
        }
        .sheet(isPresented: $editing) {
            PatientOutcomeEditor(patient: patient, deathDate: patient.deathDate, deathSource: patient.deathSource ?? .hospitalRecord,
                                 lastKnownAlive: patient.lastKnownAliveDate)
                .appLanguage().presentationDetents([.medium])
        }
    }
}

struct PatientOutcomeEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let patient: Patient
    @State var deathDate: Date?
    @State var deathSource: DeathSource
    @State var lastKnownAlive: Date?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(L("outcome.died"), isOn: Binding(get: { deathDate != nil }, set: { deathDate = $0 ? (deathDate ?? DayMath.utc.startOfDay(for: Date())) : nil }))
                    if deathDate != nil {
                        UTCDatePicker(title: L("outcome.deathDate"), date: Binding(get: { deathDate ?? Date() }, set: { deathDate = $0 }), dateOnly: true)
                        Picker(L("outcome.deathSource"), selection: $deathSource) {
                            ForEach(DeathSource.allCases, id: \.self) { v in Text(L("deathSource.\(v.rawValue)")).tag(v) }
                        }
                    }
                }
                Section {
                    Toggle(L("outcome.hasLastKnownAlive"), isOn: Binding(get: { lastKnownAlive != nil }, set: { lastKnownAlive = $0 ? (lastKnownAlive ?? DayMath.utc.startOfDay(for: Date())) : nil }))
                    if lastKnownAlive != nil {
                        UTCDatePicker(title: L("outcome.lastKnownAlive"), date: Binding(get: { lastKnownAlive ?? Date() }, set: { lastKnownAlive = $0 }), dateOnly: true)
                    }
                } footer: {
                    Text(L("outcome.lastKnownAlive.footer")).font(Theme.caption)
                }
            }
            .canvas()
            .navigationTitle(L("outcome.patient"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) {
                        model.perform({ try $0.savePatientOutcome(patientId: patient.id, deathDate: deathDate,
                                                                  deathSource: deathDate == nil ? nil : deathSource,
                                                                  lastKnownAliveDate: lastKnownAlive, actor: model.reviewer) },
                                      toast: L("stays.saved"))
                        dismiss()
                    }
                    .disabled({ if let d = deathDate, let a = lastKnownAlive { return a > d }; return false }())
                }
            }
        }
    }
}

/// Vitals, height / weight, ECOG and pleural drainage (MIMIC chartevents-style observations).
struct PatientObservationSection: View {
    @Environment(AppModel.self) private var model
    let patient: Patient
    @State private var editing: ClinicalObservation?

    var body: some View {
        let obs = (model.snapshot?.observations ?? []).filter { $0.patientId == patient.id }
            .sorted { ($0.observedAt ?? .distantFuture, $0.itemId) < ($1.observedAt ?? .distantFuture, $1.itemId) }
        Section {
            if obs.isEmpty { Text(L("observations.empty")).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
            ForEach(obs.prefix(200)) { o in
                Button { editing = o } label: { ObservationRow(observation: o) }.buttonStyle(.plain).editAction()
            }
            Button {
                editing = ClinicalObservation(patientId: patient.id, itemId: model.labDictionary.observationItems.first?.id ?? ItemIDs.temperature,
                                      observedAt: Date(), method: .manual, reviewStatus: .accepted)
            } label: { Label(L("observations.add"), systemImage: "plus.circle") }
            .editAction()
        } header: {
            Text(LF("observations.title", obs.count))
        }
        .sheet(item: $editing) { o in
            ObservationEditor(observation: o, isNew: model.snapshot?.observations.contains { $0.id == o.id } != true)
                .appLanguage().presentationDetents([.medium, .large])
        }
    }
}

struct ObservationRow: View {
    @Environment(AppModel.self) private var model
    let observation: ClinicalObservation
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(observation.observedAt.map { DayMath.iso($0, time: observation.timePrecision <= .hour) } ?? "—")
                .font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary).frame(width: 118, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.itemName(observation.itemId)).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(2)
                if observation.timePrecision != .minute {
                    Text(L("precision.\(observation.timePrecision.rawValue)")).font(Theme.caption2Font).foregroundStyle(Theme.textTertiary)
                }
            }
            Spacer()
            MonoText(text: observation.displayValue + (observation.unit.isEmpty ? "" : " " + observation.unit))
            ReviewStatusPill(status: observation.reviewStatus)
        }
        .contentShape(Rectangle())
    }
}

struct ObservationEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var observation: ClinicalObservation
    let isNew: Bool
    @State private var raw = ""
    @State private var pendingDelete: PendingDelete?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("observations.item"), selection: Binding(get: { observation.itemId }, set: {
                        observation.itemId = $0
                        observation.unit = model.labDictionary.item(id: $0)?.unit ?? observation.unit
                    })) {
                        ForEach(model.labDictionary.observationItems) { i in
                            Text((AppLanguage.shared.code.hasPrefix("zh") ? i.nameZh : i.name) + (i.unit.isEmpty ? "" : " (\(i.unit))")).tag(i.id)
                        }
                    }
                    TextField(L("observations.value"), text: $raw).font(Theme.mono(.body))
                    TextField(L("lab.unit"), text: $observation.unit)
                    UTCDatePicker(title: L("observations.time"), date: Binding(get: { observation.observedAt ?? Date() }, set: { observation.observedAt = $0 }))
                    PrecisionPicker(title: L("observations.precision"), precision: $observation.timePrecision)
                } footer: {
                    Text(L("observations.footer")).font(Theme.caption)
                }
                if !isNew {
                    Section {
                        if observation.reviewStatus == .pending {
                            Button(L("review.accept")) {
                                model.perform({ try $0.reviewObservation(id: observation.id, accept: true, actor: model.reviewer) })
                                dismiss()
                            }
                            Button(L("review.reject"), role: .destructive) {
                                model.perform({ try $0.reviewObservation(id: observation.id, accept: false, actor: model.reviewer) })
                                dismiss()
                            }
                        }
                        Button(L("common.delete"), role: .destructive) {
                            pendingDelete = PendingDelete(title: L("confirm.deleteObservation.title"), entity: "observation", entityId: observation.id,
                                                          afterConfirm: { dismiss() }) {
                                model.perform({ try $0.deleteObservation(id: observation.id, actor: model.reviewer) })
                            }
                        }
                    }
                }
            }
            .canvas()
            .confirmDelete($pendingDelete)
            .navigationTitle(L("observations.edit"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                raw = observation.valueRaw
                if observation.unit.isEmpty { observation.unit = model.labDictionary.item(id: observation.itemId)?.unit ?? "" }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) {
                        let p = ResultValueParser.parse(raw)
                        var o = observation
                        o.valueRaw = raw.trimmingCharacters(in: .whitespaces)
                        o.valueKind = p.kind; o.comparator = p.comparator; o.value = p.value; o.valueText = p.valueText
                        if o.method != .manual { o.reviewStatus = .edited } else { o.reviewStatus = .accepted }
                        model.perform({ try $0.saveObservation(o, actor: model.reviewer) }, toast: L("stays.saved"))
                        dismiss()
                    }
                    .disabled(raw.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
