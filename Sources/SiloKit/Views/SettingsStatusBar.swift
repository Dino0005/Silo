import SwiftUI

/// The outcome of a settings tab's last action ("Removed …", "Imported …"), pinned to the bottom of the tab.
/// As the form's last section it scrolled away with the content, so after scrolling up to the button you had
/// pressed, its result was out of sight.
struct SettingsStatusBar: ViewModifier {
    let message: String?

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let message {
                Text(LocalizedStringKey(message))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(.bar)
                    .overlay(alignment: .top) { Divider() }
            }
        }
    }
}

extension View {
    /// Pin `message` (a settings tab's status line) to the bottom of the view, outside its scrolling content.
    func settingsStatusBar(_ message: String?) -> some View {
        modifier(SettingsStatusBar(message: message))
    }
}
