// OiOi Cohort Atlas · 队列图谱 — research data curation on iPhone / iPad / Mac (Designed for iPad).
// Copyright (c) 2026 Lixin Yin.

import SwiftUI

@main
struct CohortAtlasApp: App {
    @State private var model = AppModel()
    @State private var language = AppLanguage.shared
    @State private var lock = AppLock.shared
    @State private var licence = LicenceManager.shared
    @Environment(\.scenePhase) private var scenePhase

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
                // b13 (P0-1): backup / restore opened from the 下一步 board or the welcome.
                .sheet(isPresented: $model.showBackup) {
                    BackupSheet().environment(model).environment(language).appLanguage().tint(Theme.accent)
                }
                .sheet(isPresented: $model.showRestore) {
                    RestoreSheet().environment(model).environment(language).appLanguage().tint(Theme.accent)
                }
                // b31: unlock screen (paid model) — after the welcome on a new install, or when a locked install adds
                // records / extracts / starts a project (those sheets show it in place), or from the 今天 banner.
                .sheet(isPresented: $licence.showPaywall) {
                    PaywallView { licence.showPaywall = false }
                        .environment(model).environment(language).appLanguage().tint(Theme.accent)
                        .dynamicTypeSize(.xSmall ... .xxLarge)
                }
                .onChange(of: model.showIntro) { _, shown in
                    guard !shown else { return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1200))
                        if !model.showIntro && !model.showNewProject && !model.showAddRecords && !model.showRestore && !model.showBackup {
                            licence.welcomeIfNeeded()
                        }
                    }
                }
                // b13 (P0-3): app lock (Face ID / passcode) and the privacy cover while the app is inactive — drawn in
                // their own window above everything, sheets included (PrivacyWindow).
                .onAppear { lock.launch(); if lock.locked { Task { await lock.unlock() } } }
                .onChange(of: scenePhase) { _, phase in lock.phaseChanged(phase) }
                .tint(Theme.accent)
                .dynamicTypeSize(.xSmall ... .xxLarge)  // restrained type, still accessible
                // b15: UI tests only (-CA_UITEST -CA_SCHEME dark|light) — screenshots of both appearances.
                .preferredColorScheme(AppModel.uiTestScheme)
        }
        // The model download runs in a background URLSession: iOS relaunches the app to hand over the file.
        .backgroundTask(.urlSession(BackgroundModelDownload.identifier)) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                BackgroundModelDownload.shared.backgroundCompletion = { c.resume() }
            }
        }
    }
}
