// OiOi Cohort Atlas · navigation.
// iPad / Mac: NavigationSplitView with three columns — projects & sections → list for the section
// (patients, fields, documents, review queue …) → detail. iPhone collapses the same structure into a stack.

import SwiftUI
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
    @State private var showJoin = false
    @Environment(\.scenePhase) private var scenePhase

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
            }
        }
        .onChange(of: model.section) { _, _ in detail = nil }
        .onChange(of: model.selectedProjectId) { _, _ in detail = nil }
        .sheet(isPresented: showNewProject) { NewProjectSheet().appLanguage() }
        .sheet(isPresented: Binding(get: { model.showAddRecords }, set: { model.showAddRecords = $0 })) {
            AddRecordsSheet().appLanguage()
        }
        .sheet(isPresented: $showJoin) { JoinSpaceSheet(initialCode: model.pendingInviteCode ?? "").appLanguage() }
        .onChange(of: model.pendingInviteCode) { _, code in if code != nil { showJoin = true } }
        .onChange(of: showJoin) { _, open in if !open { model.pendingInviteCode = nil } }
        .onReceive(NotificationCenter.default.publisher(for: .cohortJoinSpace)) { _ in showJoin = true }
        // Nearby auto-sync runs while the app is in the foreground only.
        .onChange(of: scenePhase) { _, phase in
            if AppModel.isUITest { return }
            if phase == .active { model.nearby.refresh() } else if phase == .background { model.nearby.stop() }
        }
        .onOpenURL { url in model.open(url: url) }
        .alert(L("common.error"), isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(L("common.ok"), role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .overlay(alignment: .bottom) { ToastView() }
        .overlay(alignment: .bottomTrailing) {
            // UI tests only (-CA_UITEST), iPhone: back to the sidebar root by clearing the selection, the same as
            // the back button (XCUITest cannot always tell the back button from other bar buttons).
            if (AppModel.isUITest || StoryMode.isOn) && hSize != .regular {
                Button("UI test: sidebar") { model.section = nil; detail = nil }
                    .font(.system(size: 8)).frame(width: 28, height: 28).opacity(0.05)
                    .accessibilityIdentifier("uitest.sidebar")
            }
        }
        .overlay { if let busy = model.busy { BusyOverlay(text: busy) } }
        .onAppear {
            if AppModel.isUITest { NearbySelfTest.start(model) }
            if !model.hasSeenIntro { model.showIntro = true }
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
        } else {
            // Review focus mode hides the list too once a document is open.
            let hideList = section == .review && columns == .detailOnly && detail != nil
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

    var body: some View {
        List(selection: Binding(get: { model.section }, set: { model.section = $0 })) {
            Section {
                ForEach(model.projects) { p in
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
                            pendingDelete = PendingDelete(title: LF("confirm.deleteProject.title", p.name),
                                                          message: L("confirm.deleteProject.message"), button: L("projects.delete")) {
                                model.perform({ try $0.deleteProject(id: p.id) })
                                if model.selectedProjectId == p.id { model.select(model.projects.first?.id) }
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
                Section {
                    ForEach(ProjectSection.allCases) { s in
                        NavigationLink(value: s) {
                            HStack {
                                Label(s.title, systemImage: s.symbol).font(Theme.body)
                                Spacer()
                                badge(for: s)
                            }
                        }
                        .accessibilityIdentifier("section.\(s.rawValue)")
                    }
                } header: {
                    Overline(text: model.project?.name ?? "")
                }
            }
        }
        .listStyle(.sidebar)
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

    @ViewBuilder private func badge(for s: ProjectSection) -> some View {
        switch s {
        case .review:
            let n = model.pendingLabs.count + model.pendingEvents.count
            if n > 0 { Text("\(n)").font(Theme.mono(.caption)).foregroundStyle(Theme.caution) }
        case .qc:
            let n = model.qcIssues.filter { $0.severity == .error }.count
            if n > 0 { Text("\(n)").font(Theme.mono(.caption)).foregroundStyle(Theme.critical) }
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
            } else {
                switch model.section ?? .overview {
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
        .canvas()
    }
}

struct DetailRouter: View {
    let selection: DetailSelection?
    var body: some View {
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
