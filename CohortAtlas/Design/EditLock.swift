// OiOi Cohort Atlas · b7 read-only lock. A viewer of a department space (or a device removed from it) can read
// everything but change nothing: every editing control is disabled with `.editAction()`, pages show the lock
// banner, and the store refuses any write that slips through (RepositoryError.readOnly).

import SwiftUI
import CohortCore

struct EditLock: ViewModifier {
    @Environment(AppModel.self) private var model
    func body(content: Content) -> some View {
        content.disabled(model.readOnly)
    }
}

extension View {
    /// Disable this control when the selected project is read-only on this device.
    func editAction() -> some View { modifier(EditLock()) }
}

/// Shown at the top of editable pages of a read-only project.
struct ReadOnlyBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if model.readOnly {
            Label(model.access.role == nil ? L("access.removed.banner") : L("access.readOnly.banner"), systemImage: "lock.fill")
                .font(Theme.caption)
                .foregroundStyle(Theme.caution)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("readonly.banner")
        }
    }
}
