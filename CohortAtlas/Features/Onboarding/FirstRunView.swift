// OiOi Cohort Atlas · first run: what the app is (and is not), the ethics-approval note, and a way in
// (synthetic demo project or an empty project). Must be acknowledged once.

import SwiftUI
import CohortCore

struct FirstRunView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppLanguage.self) private var language
    var onDone: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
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

                    // Side by side when both labels fit, else stacked (accessibility text sizes, German).
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { startButtons }
                        VStack(alignment: .leading, spacing: 10) { startButtons }
                    }
                    .disabled(!model.introAcknowledged)

                    LanguageMenu()
                }
                .padding(Theme.gutter)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .canvas()
        }
    }

    @ViewBuilder private var startButtons: some View {
        Button(L("intro.startDemo")) {
            model.perform({ try $0.installDemo(actor: model.reviewer) }, toast: L("demo.installed"))
            if let demo = model.projects.first(where: \.isDemo) { model.select(demo.id) }
            finish()
        }
        .buttonStyle(.secondary)
        .accessibilityIdentifier("intro.startDemo")
        Button(L("intro.startEmpty")) { finish() }
            .accessibilityIdentifier("intro.startEmpty")
            .buttonStyle(.primary)
    }

    private func finish() {
        model.hasSeenIntro = true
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
