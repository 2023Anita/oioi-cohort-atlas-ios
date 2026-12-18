// OiOi Cohort Atlas · first run: what the app is (and is not), the ethics-approval note, and a way in
// (synthetic demo project or an empty project). Must be acknowledged once.

import SwiftUI
import CohortCore

struct FirstRunView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppLanguage.self) private var language
    var onDone: () -> Void
    /// b10: three welcome pages — what it is (and is not) → the main line → notices, acknowledgement and the
    /// way in (demo or new project). The third page is the pre-b10 first-run screen, unchanged.
    @State private var page = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $page) {
                    pageScroll { whatItIs }.tag(0)
                    pageScroll { mainLine }.tag(1)
                    pageScroll { notices }.tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                pager
            }
            .canvas()
            .onAppear { page = model.introStartPage }
        }
    }

    private func pageScroll<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        ScrollView {
            content()
                .padding(Theme.gutter)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
        }
    }

    /// Page dots + 上一步 / 下一步 (the last page has its own start buttons).
    private var pager: some View {
        HStack(spacing: 12) {
            if page > 0 {
                Button(L("welcome.back")) { withAnimation { page -= 1 } }
                    .buttonStyle(.quiet)
                    .accessibilityIdentifier("welcome.back")
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(i == page ? Theme.accent : Theme.hairline).frame(width: 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LF("welcome.pageOf", page + 1, 3))
            Spacer(minLength: 0)
            if page < 2 {
                Button(L("welcome.next")) { withAnimation { page += 1 } }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("welcome.next")
            }
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, 12)
    }

    private var whatItIs: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("app.name")).font(Theme.largeTitle).foregroundStyle(Theme.textPrimary)
                Text(L("intro.tagline")).font(Theme.body).foregroundStyle(Theme.textSecondary)
            }
            VStack(alignment: .leading, spacing: 14) {
                point("doc.viewfinder", L("intro.point.extract"))
                point("checkmark.seal", L("intro.point.review"))
                point("tablecells", L("intro.point.export"))
                point("lock.iphone", L("intro.point.local"))
            }
            .card()
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "stethoscope").foregroundStyle(Theme.caution).frame(width: 22)
                Text(L("welcome.notDiagnosis")).font(Theme.body).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .card()
            LanguageMenu()
        }
        .accessibilityIdentifier("welcome.page1")
    }

    private var mainLine: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L("welcome.mainLine.title")).font(Theme.title).foregroundStyle(Theme.textPrimary)
            VStack(alignment: .leading, spacing: 0) {
                lineStep(1, "folder.badge.plus", L("welcome.step.project"), L("welcome.step.project.detail"), last: false)
                lineStep(2, "doc.badge.plus", L("welcome.step.records"), L("welcome.step.records.detail"), last: false)
                lineStep(3, "checkmark.seal", L("welcome.step.review"), L("welcome.step.review.detail"), last: false)
                lineStep(4, "square.and.arrow.up", L("welcome.step.export"), L("welcome.step.export.detail"), last: true)
            }
            .card()
            Text(L("welcome.mainLine.footer")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("welcome.page2")
    }

    private func lineStep(_ n: Int, _ symbol: String, _ title: String, _ detail: String, last: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                ZStack {
                    Circle().fill(Theme.accentSoft).frame(width: 34, height: 34)
                    Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accent)
                }
                if !last { Rectangle().fill(Theme.hairline).frame(width: 2).frame(minHeight: 24).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("\(n) · \(title)").font(Theme.headline).foregroundStyle(Theme.textPrimary)
                Text(detail).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, last ? 0 : 16)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// The pre-b10 first-run screen: notices, "I understand", demo or new project.
    private var notices: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Overline(text: L("intro.important"))
                Text(L("notice.research")).font(Theme.body)
                Text(L("notice.ethics")).font(Theme.body)
                Text(L("notice.physician")).font(Theme.body)
                Text(L("notice.backup")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
            .foregroundStyle(Theme.textPrimary)
            .card()

            Toggle(isOn: Binding(get: { model.introAcknowledged }, set: { model.introAcknowledged = $0 })) {
                Text(L("intro.acknowledge")).font(Theme.body)
            }
            .tint(Theme.accent)
            .accessibilityIdentifier("intro.ack")

            Text(L("welcome.choose")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            // Side by side when both labels fit, else stacked (accessibility text sizes, German).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { startButtons }
                VStack(alignment: .leading, spacing: 10) { startButtons }
            }
            .disabled(!model.introAcknowledged)

            // b13 (P0-1): a new phone starts from the backup of the old one (换机迁移).
            Button(L("welcome.restore")) {
                finish()
                Task { @MainActor in try? await Task.sleep(for: .milliseconds(700)); model.showRestore = true }
            }
            .buttonStyle(.quiet)
            .accessibilityIdentifier("welcome.restore")

            LanguageMenu()
        }
    }

    @ViewBuilder private var startButtons: some View {
        Button(L("intro.startDemo")) {
            model.perform({ try $0.installDemo(actor: model.reviewer) }, toast: L("demo.installed"))
            if let demo = model.projects.first(where: \.isDemo) { model.select(demo.id) }
            // b20 (A15): the demo opens on 今天 (the 今天 tab was lit while 概览 showed).
            model.section = .today
            finish()
        }
        .buttonStyle(.secondary)
        .accessibilityIdentifier("intro.startDemo")
        Button(L("intro.startEmpty")) {
            finish()
            // b10: straight into the guided new-project form. b20 (A14): in UI tests too, so the tests see what a person
            // sees (the audit tour showed the bare empty page because the form was held back there).
            Task { @MainActor in try? await Task.sleep(for: .milliseconds(700)); model.showNewProject = true }
        }
            .accessibilityIdentifier("intro.startEmpty")
            .buttonStyle(.primary)
    }

    private func finish() {
        model.hasSeenIntro = true
        model.introStartPage = 0
        onDone()
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 22)
            Text(text).font(Theme.body).foregroundStyle(Theme.textPrimary)
        }
    }
}

/// Compact language picker (Follow system / 5 languages), used on the first screen and in Settings.
struct LanguageMenu: View {
    @Environment(AppLanguage.self) private var language
    var body: some View {
        Menu {
            Button(L("settings.language.system")) { language.select(nil) }
            ForEach(AppLanguagesList.codes, id: \.self) { code in
                Button(AppLanguagesList.name(code)) { language.select(code) }
            }
        } label: {
            Label(language.selection.map(AppLanguagesList.name) ?? L("settings.language.system"), systemImage: "globe")
                .font(Theme.body)
        }
    }
}

enum AppLanguagesList {
    static var codes: [String] { AppLanguages.all }
    static func name(_ code: String) -> String { AppLanguages.nativeNames[code] ?? code }
}
