import SwiftUI

/// The guide for "Steam (Silo)"'s privacy grant (`AppEnvironment.steamLauncherNeedsAccess`). Steam inherits the grant
/// from the app it was started by; without it Steam Input creates no virtual controller. macOS 27.3 no longer prompts
/// for it nor lists the app (measured 2026-12-17), so this window takes the user there: System Settings at the right
/// list, where "+" offers "Steam (Silo)" under Recently Requested (the check that opened this window registers it; the
/// list takes no drag). Only the full grant works: "Choose App…" (scoped to chosen apps) makes the app report itself
/// trusted, yet Steam Input still creates no controller (measured on Soul Calibur 6, 2026-12-17). It closes by itself
/// once macOS counts the app as allowed.
struct SteamLauncherAccessSheet: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("“Steam (Silo)” needs a permission", systemImage: "gamecontroller")
                .font(.title3.bold())
            Text("Without it, Steam Input doesn’t create the controller your games use. macOS doesn’t ask for it by itself, so add it once:")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Click Open System Settings: it opens “System & App Protection Override”.")
                Text("2. Click + under the list and choose “Steam (Silo)” under “Recently Requested”.")
                Text("3. Choose “Override System Protections” (“Choose App” isn’t enough for the controller), confirm the 5 requests, then, to continue, “Allow System & App Protection Override”.")
            }
            .fixedSize(horizontal: false, vertical: true)
            Text("When Silo detects the permission, it closes this window.")
                .fixedSize(horizontal: false, vertical: true)
            if env.steamLauncherAccessWaiting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for the permission…").foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Later") { env.steamLauncherNeedsAccess = false }
                Button("Open System Settings") { env.openSteamLauncherAccessSettings() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
