// OiOi Cohort Atlas · b10 guidance: the 上手清单 card on the overview, a one-time tip and a "?" help sheet per main
// screen, and Settings → 使用指南. Guidance only shows the way; it never confirms, edits or assigns data.

import SwiftUI
import CohortCore
import CohortStore

// MARK: - 上手清单

struct OnboardingCard: View {
    @Environment(AppModel.self) private var model
    @State private var expanded = true

    var body: some View {
        if let s = model.snapshot, !model.checklistHidden,
           let c = try? model.repository?.onboarding(projectId: s.project.id) {
            let _ = model.syncRevision
            VStack(alignment: .leading, spacing: 10) {
                Button { withAnimation { expanded.toggle() } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: c.isComplete ? "checkmark.seal.fill" : "flag.checkered")
                            .foregroundStyle(c.isComplete ? Theme.success : Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("checklist.title")).font(Theme.headline).foregroundStyle(Theme.textPrimary)
                            Text(LF("checklist.progress", c.completed, c.total)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(Theme.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("checklist.toggle")
                Meter(fraction: c.progress, tint: c.isComplete ? Theme.success : Theme.accent)
                if expanded {
                    ForEach(OnboardingStep.allCases, id: \.self) { step in
                        row(step, checklist: c)
                    }
                    if c.isComplete {
                        Text(L("checklist.allDone")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    }
                    Button(L("checklist.hide")) { model.checklistHidden = true }
                        .buttonStyle(.quiet)
                        .accessibilityIdentifier("checklist.hide")
                }
            }
            .card()
            // .contain keeps the children's own identifiers (checklist.toggle, checklist.step.*); without it the
            // container id replaced them all (run 49179122406, iPhone).
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("checklist.card")
        }
    }

    private func row(_ step: OnboardingStep, checklist c: OnboardingChecklist) -> some View {
        let done = c.isDone(step)
        let isNext = c.next == step
        let symbol: String = done ? "checkmark.circle.fill" : (isNext ? "arrow.right.circle.fill" : "circle")
        let tint: Color = done ? Theme.success : (isNext ? Theme.accent : Theme.textTertiary)
        return Button { go(step) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("checklist.step.\(step.rawValue)")).font(Theme.body.weight(isNext ? .semibold : .regular))
                        .foregroundStyle(done ? Theme.textSecondary : Theme.textPrimary)
                        .strikethrough(done, color: Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    if step == .review && !done {
                        Text(LF("checklist.review.count", c.reviewed, OnboardingChecklist.reviewTarget))
                            .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                Spacer(minLength: 4)
                if !done { Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textTertiary) }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("checklist.step.\(step.rawValue)")
        .accessibilityValue(done ? L("checklist.done") : "")
    }

    /// Each step opens the page where it is done; nothing is done for the user.
    private func go(_ step: OnboardingStep) {
        switch step {
        case .project: model.section = .overview
        case .patient: model.section = .patients
        case .document: model.addRecordsPatientId = nil; model.showAddRecords = true
        case .extraction: model.section = .documents
        case .review: model.openInbox(bucket: .review)
        case .export: model.section = .export
        }
    }
}

// MARK: - Tips and help per screen

struct ScreenGuideModifier: ViewModifier {
    let section: ProjectSection
    @State private var showHelp = false
    @State private var tipSeen = true
    /// Tips stay out of UI tests (they would cover elements the tests tap) unless asked for with -CA_TIPS.
    private static var tipsEnabled: Bool { !AppModel.isUITest || ProcessInfo.processInfo.arguments.contains("-CA_TIPS") }
    private var key: String { "ca.tip.\(section.rawValue)" }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if !tipSeen {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "lightbulb").foregroundStyle(Theme.accent)
                        Text(L("tip.\(section.rawValue)")).font(Theme.caption).foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button(L("tip.ok")) {
                            UserDefaults.standard.set(true, forKey: key)
                            withAnimation { tipSeen = true }
                        }
                        .font(Theme.caption.weight(.semibold))
                        .accessibilityIdentifier("tip.ok")
                    }
                    .padding(12)
                    .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 12).padding(.top, 6)
                    .accessibilityElement(children: .contain)   // keep tip.ok reachable under the container id
                    .accessibilityIdentifier("tip.\(section.rawValue)")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showHelp = true } label: { Image(systemName: "questionmark.circle") }
                        .accessibilityLabel(L("help.button"))
                        .accessibilityIdentifier("help.open")
                }
            }
            .sheet(isPresented: $showHelp) { ScreenHelpSheet(section: section).appLanguage().presentationDetents([.medium, .large]) }
            .onAppear { tipSeen = !Self.tipsEnabled || UserDefaults.standard.bool(forKey: key) }
            .onChange(of: section) { _, _ in tipSeen = !Self.tipsEnabled || UserDefaults.standard.bool(forKey: key) }
    }
}

extension View {
    /// b10: one-time tip (one line + 知道了) and a "?" help sheet for a main screen.
    func screenGuide(_ section: ProjectSection) -> some View { modifier(ScreenGuideModifier(section: section)) }
}

enum GuideTips {
    /// Settings → 使用指南 → show every screen tip again.
    static func resetAll() {
        for s in ProjectSection.allCases { UserDefaults.standard.removeObject(forKey: "ca.tip.\(s.rawValue)") }
    }
}

struct ScreenHelpSheet: View {
    @Environment(\.dismiss) private var dismiss
    let section: ProjectSection
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label(section.title, systemImage: section.symbol).font(Theme.title).foregroundStyle(Theme.textPrimary)
                    Text(L("help.\(section.rawValue)")).font(Theme.body).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("help.footer")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Theme.gutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .canvas()
            .navigationTitle(L("help.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() }.accessibilityIdentifier("help.done") } }
        }
        .accessibilityElement(children: .contain)   // keep help.done reachable under the container id
        .accessibilityIdentifier("help.sheet")
    }
}

// MARK: - Settings → 使用指南

struct GuideSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Section {
            Button(L("guide.showChecklist"), systemImage: "flag.checkered") {
                model.checklistHidden = false
                GuideTips.resetAll()
                model.section = .overview
                dismiss()
            }
            .accessibilityIdentifier("guide.showChecklist")
            Button(L("guide.replayWelcome"), systemImage: "play.rectangle") {
                dismiss()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(700))
                    model.introStartPage = 0
                    model.showIntro = true
                }
            }
            .accessibilityIdentifier("guide.replayWelcome")
        } header: {
            Text(L("guide.title"))
        } footer: {
            Text(L("guide.footer")).font(Theme.caption)
        }
    }
}
