// OiOi Cohort Atlas · b15 (v5 step 1) 今天: the home page. How much is waiting (one total, 待核对 / 缺失 / 冲突),
// what to do first, completeness, where the person stopped last time, 项目动态 from the department space (hidden
// without one) and four shortcuts. Content cards are opaque; glass is only on the bars.

import SwiftUI
import CohortCore
import CohortStore

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var hSize

    var body: some View {
        let q = model.workQueue
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(subtitle).font(Theme.body).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("today.subtitle")
                ReadOnlyBanner()
                LicenceBanner()   // b31: trial days left / locked (data stays viewable and exportable)
                PasscodeWarningBanner()
                pendingCard(q)
                // b27: 一键抽取 (records not extracted yet / 全部已抽取 · 全部重新抽取…, progress + 取消 while it runs).
                OneTapExtractCard(style: .today)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        completenessCard.frame(maxWidth: .infinity)
                        if model.lastWork != nil { continueCard.frame(maxWidth: .infinity) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 12) {
                        completenessCard
                        if model.lastWork != nil { continueCard }
                    }
                }
                if !model.activity.isEmpty { activityCard }
                shortcuts
                ResearchNotice(compact: true).padding(.top, 4)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 4)
            .padding(.bottom, 24)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas.ignoresSafeArea())
        .navigationTitle(L("section.today"))
        .navigationBarBackButtonHidden(hSize == .compact)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { ProjectSwitcher() }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { model.section = nil } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel(L("today.search"))
                    .accessibilityIdentifier("today.search")
                Button { model.showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel(L("settings.title"))
                    .accessibilityIdentifier("today.settings")
            }
        }
    }

    private var subtitle: String {
        let date = Date().formatted(.dateTime.month().day().weekday(.abbreviated).locale(AppLanguage.shared.locale))
        return LF("today.subtitle", date, model.snapshot?.patients.count ?? 0)
    }

    // MARK: pending

    private func pendingCard(_ q: WorkQueue) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(q.total)").font(.system(size: 44, weight: .bold)).monospacedDigit()
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityIdentifier("today.total")
                Text(L("today.pending")).font(.system(.title3, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 8)
                if q.total > 0 {
                    Button { model.openInbox(item: q.first?.id) } label: {
                        Label(L("today.start"), systemImage: "chevron.right").labelStyle(TrailingIconLabel())
                    }
                    .buttonStyle(CapsuleButtonStyle())
                    .accessibilityIdentifier("today.start")
                }
            }
            .accessibilityElement(children: .contain)
            HStack(spacing: 8) {
                tile(.review, q.count(.review), dot: Theme.cautionDot)
                tile(.missing, q.count(.missing), dot: Theme.textTertiary)
                tile(.conflict, q.count(.conflict), dot: Theme.critical)
            }
            if let f = q.first {
                Divider().overlay(Theme.hairline)
                Button { model.openInbox(item: f.id) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: f.bucket == .conflict ? "exclamationmark.triangle" : "arrow.right.circle")
                            .foregroundStyle(f.bucket == .conflict ? Theme.critical : Theme.accent)
                        Text(LF("today.first", model.workTitle(f) + " · " + model.workReason(f)))
                            .font(Theme.body).foregroundStyle(Theme.textSecondary)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("today.first")
            } else {
                Label(L("today.allDone"), systemImage: "checkmark.seal.fill").font(Theme.body).foregroundStyle(Theme.success)
                    .accessibilityIdentifier("today.allDone")
            }
        }
        .card(padding: 18)
    }

    private func tile(_ b: WorkBucket, _ n: Int, dot: Color) -> some View {
        Button { model.openInbox(bucket: b) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(n)").font(.system(.title2, weight: .bold)).monospacedDigit()
                    .foregroundStyle(b == .conflict && n > 0 ? Theme.critical : Theme.textPrimary)
                HStack(spacing: 5) {
                    Circle().fill(dot).frame(width: 7, height: 7)
                    Text(L("work.bucket.\(b.rawValue)")).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(b == .conflict && n > 0 ? Theme.criticalSoft : Theme.well,
                        in: RoundedRectangle(cornerRadius: Theme.smallRadius + 3, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("today.tile.\(b.rawValue)")
    }

    // MARK: completeness + continue

    private var completenessCard: some View {
        let c = model.completeness
        return VStack(alignment: .leading, spacing: 10) {
            Text(L("overview.completeness")).font(Theme.headline).foregroundStyle(Theme.textSecondary)
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(Theme.well, lineWidth: 7)
                    Circle().trim(from: 0, to: max(0, min(1, c)))
                        .stroke(c >= 0.9 ? Theme.success : Theme.accent, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int((c * 100).rounded()))%").font(.system(.subheadline, weight: .bold)).monospacedDigit()
                        .foregroundStyle(Theme.textPrimary)
                }
                .frame(width: 64, height: 64)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("overview.completeness"))
                .accessibilityValue("\(Int((c * 100).rounded())) %")
                .accessibilityIdentifier("today.completeness")
                Text(L("today.completeness.coded")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(L("overview.completeness.caption")).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(padding: 16)
    }

    @ViewBuilder private var continueCard: some View {
        if let w = model.lastWork, let p = model.patient(w.patientId) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("today.continue")).font(Theme.headline).foregroundStyle(Theme.textSecondary)
                Text(p.studyCode).font(.system(.title3, weight: .bold)).monospacedDigit().foregroundStyle(Theme.textPrimary)
                if let k = w.fieldKey, let f = model.field(k) {
                    Text(LF("today.continue.at", FieldCodes.label(f))).font(Theme.body).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text(w.at.formatted(.relative(presentation: .named).locale(AppLanguage.shared.locale)))
                        .font(Theme.caption).foregroundStyle(Theme.textTertiary)
                    Spacer(minLength: 4)
                    Button(L("today.continue.go")) {
                        model.openPatient(PatientFocus(patientId: p.id, fieldKey: w.fieldKey, origin: .resume))
                    }
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("today.continue")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .card(padding: 16)
        }
    }

    // MARK: 项目动态

    private var activityCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("today.activity")).font(Theme.title).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button(L("today.activity.all")) { model.section = .sharing }.font(Theme.body.weight(.semibold))
                    .accessibilityIdentifier("today.activity.all")
            }
            .padding(.bottom, 8)
            ForEach(Array(model.activity.enumerated()), id: \.element.id) { i, a in
                if i > 0 { Divider().overlay(Theme.hairline) }
                HStack(spacing: 10) {
                    avatar(a)
                    Text(activityText(a)).font(Theme.body).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Text(a.at.formatted(.relative(presentation: .named).locale(AppLanguage.shared.locale)))
                        .font(Theme.caption).foregroundStyle(Theme.textTertiary)
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
        }
        .card(padding: 16)
        .accessibilityIdentifier("today.activity")
    }

    private func avatar(_ a: ProjectActivity) -> some View {
        let conflict = a.kind == .conflicts
        return ZStack {
            Circle().fill(conflict ? Theme.critical : Theme.accentFill)
            if conflict {
                Image(systemName: "exclamationmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            } else {
                Text(String(a.who.prefix(1)).isEmpty ? "·" : String(a.who.prefix(1))).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            }
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }

    private func activityText(_ a: ProjectActivity) -> String {
        let who = a.who.isEmpty ? L("space.thisDevice") : a.who
        switch a.kind {
        case .received: return LF("activity.received", who, a.count, a.files)
        case .sent: return L("activity.sent")
        case .joined: return LF("activity.joined", who)
        case .resolved: return LF("activity.resolved", who)
        case .conflicts: return LF("activity.conflicts", a.count)
        }
    }

    // MARK: shortcuts

    private var shortcuts: some View {
        HStack(spacing: 10) {
            shortcut("doc.badge.plus", L("today.short.import"), id: "import") {
                model.addRecordsPatientId = nil; model.showAddRecords = true
            }
            shortcut("doc.viewfinder", L("today.short.scan"), id: "scan") {
                model.addRecordsPatientId = nil; model.showAddRecords = true
            }
            shortcut("line.3.horizontal.decrease.circle", L("section.cohort"), id: "cohort") { model.section = .cohort }
            shortcut("square.and.arrow.up", L("section.export"), id: "export") { model.section = .export }
        }
    }

    private func shortcut(_ symbol: String, _ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 20, weight: .regular)).foregroundStyle(Theme.accent)
                    // b15 polish: one icon box for all four, so the labels sit on one line (symbols differ in height).
                    .frame(height: 26)
                Text(title).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .padding(.vertical, 8)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("today.short.\(id)")
    }
}

/// Project switcher in the 今天 bar (glass on iOS 26 through the toolbar): projects, new project, all sections.
struct ProjectSwitcher: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Menu {
            ForEach(model.visibleProjects) { p in
                Button { model.select(p.id) } label: {
                    if p.id == model.selectedProjectId { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                }
            }
            Divider()
            Button(L("projects.new"), systemImage: "plus") { model.showNewProject = true }
            Button(L("today.allSections"), systemImage: "sidebar.left") { model.section = nil }
                .accessibilityIdentifier("today.allSections")
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Theme.success).frame(width: 7, height: 7)
                Text(model.project?.name ?? L("app.name")).font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: 220, alignment: .leading)
        }
        .accessibilityIdentifier("today.project")
    }
}

/// Filled capsule (开始处理 ›).
struct CapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.subheadline, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 16).frame(minHeight: 40)
            .foregroundStyle(Color.white)
            .background(Theme.accentFill, in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }
}

/// Title first, icon after ("开始处理 ›").
struct TrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon.font(.system(size: 12, weight: .bold)) }
    }
}
