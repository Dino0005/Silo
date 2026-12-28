import SwiftUI

/// An import from CrossOver waiting for the user's OK to the licence notice (`crossOverLicenceConfirmation`).
///
/// Every import from a CrossOver installation (its Wine, its Preview's Intel or ARM64 Wine, its DXMT) first says that
/// the files are CrossOver's and need a valid CrossOver licence. A notice only, never a check: a check in open-source
/// code is trivially removed, and CrossOver's Wine itself carries no trial check — the responsibility stays with the user.
struct CrossOverImport: Identifiable {
    let id = UUID()
    let perform: @MainActor () async -> Void
}

enum CrossOverLicenceNotice {
    /// The notice, also appended to onboarding's "Use CrossOver's Wine?" question.
    static var text: String {
        String(localized: "The import uses the files of your CrossOver installation and requires a valid CrossOver licence.")
    }
}

extension View {
    /// The licence notice before a `CrossOverImport`; Import runs it, Cancel drops it.
    func crossOverLicenceConfirmation(_ pending: Binding<CrossOverImport?>) -> some View {
        // `presenting:` so the button gets the import: SwiftUI clears the binding before a button's action runs.
        confirmationDialog(Text("Import from CrossOver?"),
                           isPresented: Binding(get: { pending.wrappedValue != nil },
                                                set: { if !$0 { pending.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: pending.wrappedValue) { request in
            Button("Import") { Task { await request.perform() } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(CrossOverLicenceNotice.text)
        }
    }
}
