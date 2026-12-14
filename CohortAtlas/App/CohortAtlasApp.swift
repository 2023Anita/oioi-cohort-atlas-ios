// OiOi Cohort Atlas · 队列图谱 — research data curation on iPhone / iPad / Mac (Designed for iPad).
// Copyright (c) 2026 Lixin Yin.

import SwiftUI

@main
struct CohortAtlasApp: App {
    @State private var model = AppModel()
    @State private var language = AppLanguage.shared

    var body: some Scene {
        WindowGroup {
            AppRootSwitch()
                .environment(model)
                .environment(language)
                .appLanguage()
                .id(language.code)                       // rebuild navigation titles on a language switch
                // Settings is presented outside the rebuilt subtree, so switching language keeps it open.
                .sheet(isPresented: $model.showSettings) {
                    SettingsView()
                        .environment(model)
                        .environment(language)
                        .appLanguage()
                        .tint(Theme.accent)
                        .dynamicTypeSize(.xSmall ... .xxLarge)
                }
                .sheet(isPresented: $model.showIntro) {
                    FirstRunView { model.showIntro = false }
                        .environment(model)
                        .environment(language)
                        .appLanguage()
                        .tint(Theme.accent)
                        .dynamicTypeSize(.xSmall ... .xxLarge)
                        .interactiveDismissDisabled()
                }
                .tint(Theme.accent)
                .dynamicTypeSize(.xSmall ... .xxLarge)  // restrained type, still accessible
        }
        // The model download runs in a background URLSession: iOS relaunches the app to hand over the file.
        .backgroundTask(.urlSession(BackgroundModelDownload.identifier)) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                BackgroundModelDownload.shared.backgroundCompletion = { c.resume() }
            }
        }
    }
}
