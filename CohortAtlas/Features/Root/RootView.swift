// OiOi Cohort Atlas · navigation.
// iPad / Mac: NavigationSplitView with three columns — projects & sections → list for the section
// (patients, fields, documents, review queue …) → detail. iPhone collapses the same structure into a stack.

import SwiftUI
import UIKit
import CohortCore

extension Notification.Name {
    static let cohortJoinSpace = Notification.Name("cohortJoinSpace")
}

enum DetailSelection: Hashable {
    case patient(String)
    case field(String)
    case document(String)
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var detail: DetailSelection?
    @State private var columns: NavigationSplitViewVisibility = .all
    /// b11 fix: window width, and whether the sidebar was folded away by opening a detail (not by the user).
    @State private var windowWidth: CGFloat = 0
    @State private var autoCollapsed = false
    nonisolated static let narrowRegularWidth: CGFloat = 1100
    @State private var showJoin = false
    /// b15: the tab bar steps aside while the keyboard is up.
    @State private var keyboardUp = false
    @Environment(\.scenePhase) private var scenePhase
    /// b26: the app went to the background (coming back starts a new session for the 待处理 reminder).
    @State private var wasInBackground = false

    /// Kept in the model and presented from CohortAtlasApp, outside the `.id(language.code)` rebuild, so a
    /// language switch does not close Settings while the user is choosing a language.
    private var settingsShown: Binding<Bool> {
        Binding(get: { model.showSettings }, set: { model.showSettings = $0 })
    }

    @Environment(\.horizontalSizeClass) private var hSize

    private var showNewProject: Binding<Bool> {
        Binding(get: { model.showNewProject }, set: { model.showNewProject = $0 })
    }

    var body: some View {
        Group {
            if hSize == .regular {
                // iPad / Mac: sidebar + one wide area. Pages (overview, versions, export, evaluation) use the whole
                // area; list sections show their list beside the detail. (A fixed 3-column split squeezed the pages
                // into the middle column next to an empty "Nothing selected" column.)
                NavigationSplitView(columnVisibility: $columns) {
                    Sidebar(showSettings: settingsShown, showNewProject: showNewProject)
                        .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 320)
                } detail: {
                    RegularSectionArea(detail: $detail, columns: $columns)
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationSplitView(columnVisibility: $columns) {
                    Sidebar(showSettings: settingsShown, showNewProject: showNewProject)
                        .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 320)
                } content: {
                    SectionContent(detail: $detail, columns: $columns)
                        .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 520)
                } detail: {
                    NavigationStack {
                        DetailRouter(selection: detail)
                    }
                }
                .navigationSplitViewStyle(.balanced)
                // b15: iPhone bottom tabs (今天 · 待处理 · 患者 · 收集 · 分析); the toast and the undo bar sit above them.
                // b26: drawn over the app instead of as a safe-area inset of the split view — that inset never reached
                // the collapsed sidebar list (分析 → 设置 stayed under the bar, 协作 under the toast). Its height goes to
                // the model and every page root keeps that much room at its bottom (TabBarClearance).
                .overlay(alignment: .bottom) {
                    VStack(spacing: 8) {
                        // b19 (v2 #6): extraction progress moved to the 收集 page + tab badge (no floating bar).
                        ToastView()
                        InboxNudgeBar()
                        UndoBar()
                        if model.snapshot != nil && !keyboardUp {
                            AppTabBar { t in selectTab(t) }
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        if abs(model.bottomChrome - h) > 0.5 { model.bottomChrome = h }
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        // b11 fix: on a narrow iPad (portrait) sidebar + list + detail left the detail ~180 pt wide (lab names two
        // characters a line, dates and research IDs broken). Opening a detail folds the sidebar away; it comes
        // back by itself when the detail closes, and the system sidebar button still shows it any time.
        .onChange(of: detail) { _, d in foldSidebar(for: d) }
        .onChange(of: model.section) { _, s in
            detail = nil
            // b26: 待处理 opened by any route → the reminder has done its job.
            if s == .inbox && model.inboxNudge != nil { model.dismissInboxNudge() }
        }
        // b11: global search opens an item after its section is shown.
        .onChange(of: model.pendingDetail) { _, d in
            if let d { detail = d; model.pendingDetail = nil }
        }
        .onChange(of: model.selectedProjectId) { _, _ in detail = nil }
        // b31: a locked install (paid model, trial over) sees the unlock screen in place of these two sheets; buying or
        // starting the trial there turns the same sheet into the form.
        .sheet(isPresented: showNewProject) {
            Group {
                if LicenceManager.shared.status.canCreate { NewProjectSheet().appLanguage() }
                else { PaywallView { model.showNewProject = false }.appLanguage().onAppear { LicenceManager.shared.reason = .newProject } }
            }
            .overlay(alignment: .bottomTrailing) { LicenceProbe() }
        }
        .sheet(isPresented: Binding(get: { model.showAddRecords }, set: { model.showAddRecords = $0 })) {
            Group {
                if LicenceManager.shared.status.canCreate { AddRecordsSheet().appLanguage() }
                else { PaywallView { model.showAddRecords = false }.appLanguage().onAppear { LicenceManager.shared.reason = .addRecords } }
            }
            .overlay(alignment: .bottomTrailing) { LicenceProbe() }
        }
        .sheet(isPresented: Binding(get: { model.extraction.showDetail }, set: { model.extraction.showDetail = $0 })) {
            ExtractionProgressView().appLanguage().presentationDetents([.large])
        }
        .sheet(isPresented: $showJoin) { JoinSpaceSheet(initialCode: model.pendingInviteCode ?? "").appLanguage() }
        .onChange(of: model.pendingInviteCode) { _, code in if code != nil { showJoin = true } }
        .onChange(of: showJoin) { _, open in if !open { model.pendingInviteCode = nil } }
        .onReceive(NotificationCenter.default.publisher(for: .cohortJoinSpace)) { _ in showJoin = true }
        // Nearby auto-sync runs while the app is in the foreground only.
        .onChange(of: scenePhase) { _, phase in
            // b11: a delete waiting in its undo window is carried out when the app leaves the foreground.
            if phase == .background { model.finishUndoWindow() }
            // b26: back from the background = a new session for the 待处理 reminder (once, only while values wait).
            if phase == .background { wasInBackground = true }
            if phase == .active && wasInBackground { wasInBackground = false; model.startNudgeSession() }
            // b18: no model call starts in the background; a call suspended there is retried once when the app is back.
            if phase == .background { model.extraction.appDidEnterBackground() } else if phase == .active { model.extraction.appDidBecomeActive() }
            if AppModel.isUITest { return }
            if phase == .active { model.nearby.refresh() } else if phase == .background { model.nearby.stop() }
        }
        .onOpenURL { url in model.open(url: url) }
        // b19 (C): the project owner's device becomes the identity admin of a real project (once per project).
        .task {
            model.autoEnableIdentityIfOwner()
            // b26: launch = a session for the 待处理 reminder (after the first frames, once the queue is loaded).
            try? await Task.sleep(for: .milliseconds(1200))
            model.startNudgeSession()
        }
        .alert(L("common.error"), isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(L("common.ok"), role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .overlay(alignment: .bottom) {
            // b11 fix: on iPad / Mac the undo bar sits at the bottom of the content area (RegularSectionArea), so it
            // no longer covers the sidebar's last row (导出). b15: on iPhone toast + undo bar sit above the tab bar.
            if hSize == .regular {
                VStack(spacing: 8) { ToastView(); InboxNudgeBar() }.padding(.bottom, 12)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(.easeOut(duration: 0.2)) { keyboardUp = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.2)) { keyboardUp = false }
        }
        .overlay(alignment: .top) {
            // UI tests only (-CA_UITEST), iPhone: back to the sidebar root by clearing the selection, the same as
            // the back button (XCUITest cannot always tell the back button from other bar buttons).
            // b15 fix: in the middle of the navigation bar, left of the title, with no text (at the bottom right it sat
            // on the 分析 tab and its label showed in screenshots). Not in the status bar: the system takes taps there.
            if (AppModel.isUITest || StoryMode.isOn) && hSize != .regular {
                Button { model.section = nil; detail = nil } label: {
                    Color.black.opacity(0.001).frame(width: 28, height: 28)   // invisible, still hit-testable
                }
                .buttonStyle(.plain)
                .accessibilityLabel("UI test: sidebar")
                .accessibilityIdentifier("uitest.sidebar")
                .padding(.top, 8).offset(x: -80)
            }
        }
        .overlay { if let busy = model.busy { BusyOverlay(text: busy) } }
        .overlay(alignment: .topLeading) {
            // b26 UI tests only (-CA_UITEST_FIXTURE b26): segment-switch timings, read by B26 tests.
            if B26Perf.enabled {
                Text(B26Perf.shared.summary.isEmpty ? "-" : B26Perf.shared.summary)
                    .font(.system(size: 1)).foregroundStyle(.clear).frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("b26.perf")
            }
            // b27 UI tests only (-CA_UITEST_FIXTURE b27): what 待处理 holds (before / after 全部重新抽取).
            if AppModel.b27Probe {
                Text(model.b27QueueProbe)
                    .font(.system(size: 1)).foregroundStyle(.clear).frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("b27.queue")
            }
            // b28 UI tests only (-CA_UITEST_FIXTURE b28): records, 待核对, 一键抽取 N, fixture files on disk.
            if AppModel.b28Probe {
                Text(model.b28StateProbe)
                    .font(.system(size: 1)).foregroundStyle(.clear).frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("b28.state")
            }
            // b29 UI tests only (-CA_UITEST_FIXTURE b29): patients, records, files, identity rows.
            if AppModel.b29Probe {
                Text(model.b29StateProbe)
                    .font(.system(size: 1)).foregroundStyle(.clear).frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("b29.state")
            }
        }
        .onAppear {
            B26Perf.shared.noteFirstFrame()
            if AppModel.isUITest { NearbySelfTest.start(model) }
            if !model.hasSeenIntro { model.showIntro = true }
        }
    }
}

extension RootView {
    /// b15: a tab opens its section; tapping the current tab again goes back to its list (closes the detail).
    fileprivate func selectTab(_ t: AppTab) {
        if model.section == t.section {
            detail = nil
        } else {
            model.section = t.section
        }
    }

    fileprivate func foldSidebar(for d: DetailSelection?) {
        guard hSize == .regular else { return }
        if d != nil {
            let narrow: Bool = windowWidth > 0 && windowWidth < Self.narrowRegularWidth
            if narrow && columns != .detailOnly {
                withAnimation { columns = .detailOnly }
                autoCollapsed = true
            }
        } else if autoCollapsed {
            autoCollapsed = false
            if !model.reviewFocus { withAnimation { columns = .all } }
        }
    }
}

/// Regular width: a page section fills the area (readable width, centred); a list section shows list | detail.
struct RegularSectionArea: View {
    @Environment(AppModel.self) private var model
    @Binding var detail: DetailSelection?
    @Binding var columns: NavigationSplitViewVisibility

    var body: some View {
        let section = model.section ?? .overview
        if model.snapshot == nil || section.isPage {
            NavigationStack {
                SectionContent(detail: $detail, columns: $columns)
                    .frame(maxWidth: section == .evaluation || section == .export ? 980 : 860)
                    .frame(maxWidth: .infinity)
                    .background(Theme.canvas.ignoresSafeArea())
            }
            .overlay(alignment: .bottom) { UndoBar() }
        } else {
            // Review focus mode hides the list too once a document is open (its own flag: the sidebar alone also
            // folds away when a detail opens on a narrow iPad).
            let hideList: Bool = section == .review && model.reviewFocus && detail != nil
            HStack(spacing: 0) {
                if !hideList {
                    NavigationStack {
                        SectionContent(detail: $detail, columns: $columns)
                    }
                    .frame(width: 380)
                    Divider()
                }
                NavigationStack {
                    DetailRouter(selection: detail)
                }
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) { UndoBar() }
            }
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var showSettings: Bool
    @Binding var showNewProject: Bool
    @State private var pendingDelete: PendingDelete?
    @State private var settingsFor: ProjectRef?
    /// b11: global search (research ID, variable, document name) over the selected project.
    @State private var query = ""
    @State private var searching = false

    static func searchSymbol(_ kind: SearchHit.Kind) -> String {
        switch kind {
        case .patient: return "person"
        case .variable: return "list.bullet.rectangle"
        case .document: return "doc.text"
        }
    }

    var body: some View {
        List(selection: Binding(get: { model.section }, set: { model.section = $0 })) {
            if model.snapshot != nil && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                searchResults
            } else {
                sidebarSections
            }
        }
        .listStyle(.sidebar)
        .tabBarClearance()
        .searchable(text: $query, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(L("search.prompt")))
        .confirmDelete($pendingDelete)
        .sheet(item: $settingsFor) { ref in ProjectSettingsSheet(projectId: ref.id).appLanguage() }
        .navigationTitle(L("app.name"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel(L("settings.title"))
                    .accessibilityIdentifier("settings.open")
            }
        }
    }

    @ViewBuilder private var searchResults: some View {
        let s = model.snapshot
        let hits = GlobalSearch.search(query, patients: s?.patients ?? [],
                                       fields: (s?.fields ?? []).filter { !model.isPendingDelete($0.id) },
                                       documents: (s?.documents ?? []).filter { !model.isPendingDelete($0.id) },
                                       language: AppLanguage.shared.code)
        if hits.isEmpty {
            Text(LF("search.none", query)).font(Theme.body).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("search.none")
        }
        ForEach(SearchHit.Kind.allCases, id: \.self) { kind in
            let rows = hits.filter { $0.kind == kind }
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { h in
                        Button {
                            model.jump(to: h)
                            query = ""
                            searching = false
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: Self.searchSymbol(kind))
                                    .foregroundStyle(Theme.accent).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(h.title).font(kind == .patient ? Theme.mono(.body) : Theme.body)
                                        .foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                                    if !h.subtitle.isEmpty {
                                        Text(h.subtitle).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("search.hit.\(h.kind.rawValue).\(h.title)")
                    }
                } header: {
                    Overline(text: L("search.kind.\(kind.rawValue)"))
                }
            }
        }
    }

    @ViewBuilder private var sidebarSections: some View {
            Section {
                ForEach(model.visibleProjects) { p in
                    let isSelected = p.id == model.selectedProjectId
                    Button {
                        model.select(p.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: p.isDemo ? "sparkles.rectangle.stack" : (isSelected ? "folder.fill" : "folder"))
                                .foregroundStyle(isSelected ? Theme.accent : Theme.textTertiary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(Theme.body.weight(isSelected ? .bold : .regular))
                                    .foregroundStyle(Theme.textPrimary).lineLimit(2)
                                if p.isDemo { Text(L("projects.demoBadge")).font(Theme.caption).foregroundStyle(Theme.textTertiary) }
                            }
                            Spacer(minLength: 4)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Theme.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // b9: the selected project reads at a glance — accent tint, checkmark, bold title (light / dark,
                    // iPhone list and iPad sidebar) — and VoiceOver hears "selected".
                    .selectedProjectRow(isSelected)
                    .contextMenu {
                        Button(L("projectSettings.title"), systemImage: "gearshape") { settingsFor = ProjectRef(id: p.id) }
                        Button(L("projects.delete"), systemImage: "trash", role: .destructive) {
                            let wasSelected = p.id == model.selectedProjectId
                            pendingDelete = PendingDelete(title: LF("confirm.deleteProject.title", p.name),
                                                          message: L("confirm.deleteProject.message"), button: L("projects.delete"),
                                                          entity: "project", entityId: p.id, label: p.name, auditProjectId: p.id,
                                                          afterConfirm: {
                                                              if wasSelected { model.select(model.visibleProjects.first?.id) }
                                                          }, onUndo: {
                                                              if wasSelected { model.select(p.id) }
                                                          }) {
                                // b13 (P0-6): rows + original files + identity table; a tombstone stays outside the project.
                                model.deleteProjectCompletely(id: p.id)
                                if model.selectedProjectId == p.id { model.select(model.visibleProjects.first?.id) }
                            }
                        }
                    }
                }
                Button { showNewProject = true } label: {
                    Label(L("projects.new"), systemImage: "plus").font(Theme.body)
                }
                .foregroundStyle(Theme.accent)
                .accessibilityIdentifier("projects.new")
                Button { NotificationCenter.default.post(name: .cohortJoinSpace, object: nil) } label: {
                    Label(L("projects.join"), systemImage: "person.2.badge.key").font(Theme.body)
                }
                .foregroundStyle(Theme.accent)
                .accessibilityIdentifier("projects.join")
            } header: {
                Overline(text: L("projects.title"))
            }

            if model.snapshot != nil {
                // b11: 概览, then the four work-order groups 收集 → 整理 → 分析 → 发布 (every section kept), then 设置.
                Section {
                    // b15: 今天 and 待处理 first, then 概览 (WorkflowLayout.top).
                    ForEach(WorkflowLayout.top.compactMap(ProjectSection.init(rawValue:))) { s in sectionLink(s) }
                } header: {
                    Overline(text: model.project?.name ?? "", uppercase: false)
                }
                ForEach(WorkflowGroup.allCases) { g in
                    Section {
                        ForEach(g.sections.compactMap(ProjectSection.init(rawValue:))) { s in sectionLink(s) }
                    } header: {
                        Overline(text: L("group.\(g.rawValue)"))
                            .accessibilityIdentifier("sidebar.group.\(g.rawValue)")
                    }
                }
            }
            Section {
                Button { showSettings = true } label: {
                    Label(L("settings.title"), systemImage: "gearshape").font(Theme.body).foregroundStyle(Theme.textPrimary)
                }
                .accessibilityIdentifier("sidebar.settings")
            }
    }

    private func sectionLink(_ s: ProjectSection) -> some View {
        NavigationLink(value: s) {
            HStack {
                Label(s.title, systemImage: s.symbol).font(Theme.body)
                Spacer()
                badge(for: s)
            }
        }
        .accessibilityIdentifier("section.\(s.rawValue)")
    }

    /// b15: one number — the 待处理 total (review + missing + conflicts, counted once). The separate review / QC counts
    /// that disagreed with it are gone.
    @ViewBuilder private func badge(for s: ProjectSection) -> some View {
        switch s {
        case .inbox:
            let n = model.workQueue.badgeCount
            if n > 0 {
                Text(WorkQueue.badgeText(n)).font(.system(.caption, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Theme.badge, in: Capsule())
                    .accessibilityIdentifier("sidebar.inbox.badge")
            }
        default:
            EmptyView()
        }
    }
}

/// A project id as a sheet item (project settings from the project list).
struct ProjectRef: Identifiable, Hashable { let id: String }

extension View {
    /// b9: selected project row — soft accent background (Theme.accentSoft adapts to light / dark), .isSelected trait.
    @ViewBuilder func selectedProjectRow(_ selected: Bool) -> some View {
        if selected {
            self.listRowBackground(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.accentSoft)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
                    .padding(.horizontal, 4).padding(.vertical, 1)
            )
            .accessibilityAddTraits(.isSelected)
        } else {
            self
        }
    }
}

/// b10: tip + "?" help for the shown section (none on the empty "no project" page).
struct GuideIfProject: ViewModifier {
    let section: ProjectSection?
    @ViewBuilder func body(content: Content) -> some View {
        if let section { content.screenGuide(section) } else { content }
    }
}

/// Middle column: the page or list of the chosen section.
struct SectionContent: View {
    @Environment(AppModel.self) private var model
    @Binding var detail: DetailSelection?
    @Binding var columns: NavigationSplitViewVisibility

    var body: some View {
        Group {
            if model.snapshot == nil {
                EmptyStateView(symbol: "folder.badge.plus", title: L("projects.empty.title"), message: L("projects.empty.message"),
                               actionTitle: L("projects.new"), actionId: "empty.newProject") { model.showNewProject = true }
                    // b20 (A14): the whole page, centred (it showed as a grey band in the middle of a white page).
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .canvas()
            } else {
                switch model.section ?? .overview {
                case .today: TodayView()
                case .inbox: InboxView()
                case .overview: OverviewView()
                case .patients: PatientListView(detail: $detail)
                case .fields: FieldCatalogView(detail: $detail)
                case .missing: MissingDashboardView(detail: $detail)
                case .documents: DocumentListView(detail: $detail)
                case .review: ReviewQueueView(detail: $detail, columns: $columns)
                case .qc: QCView(detail: $detail)
                case .cohort: CohortSearchView()
                case .versions: VersionsView()
                case .export: ExportView()
                case .evaluation: EvaluationView()
                case .sharing: SharingView()
                }
            }
        }
        .modifier(GuideIfProject(section: model.snapshot == nil ? nil : (model.section ?? .overview)))
        // b20 (A15): a tab's own page (今天 · 待处理 · 患者 · 收集 · 分析) is a root — no back arrow to the sidebar list
        // (every section stays reachable from 今天 → 全部功能).
        .navigationBarBackButtonHidden(model.snapshot != nil && AppTab.allCases.contains { $0.section == (model.section ?? .overview) })
        .canvas()
        .tabBarClearance()
    }
}

struct DetailRouter: View {
    let selection: DetailSelection?
    var body: some View {
        content.tabBarClearance()
    }

    @ViewBuilder private var content: some View {
        switch selection {
        case .patient(let id): PatientDetailView(patientId: id)
        case .field(let key): FieldDetailView(fieldKey: key)
        case .document(let id): ReviewWorkspace(documentId: id)
        case nil:
            EmptyStateView(symbol: "rectangle.on.rectangle", title: L("detail.empty.title"), message: L("detail.empty.message"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas.ignoresSafeArea())
        }
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let t = model.toast {
            Text(t)
                .font(Theme.body)
                .lineLimit(2)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .barSurface()
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("toast")
                .task(id: t) {
                    try? await Task.sleep(for: .seconds(2.4))
                    withAnimation { model.toast = nil }
                }
        }
    }
}

struct BusyOverlay: View {
    let text: String
    var body: some View {
        ZStack {
            Color.black.opacity(0.15).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                Text(text).font(Theme.body).foregroundStyle(Theme.textPrimary).multilineTextAlignment(.center)
            }
            .padding(24)
            .barSurface()
        }
    }
}
