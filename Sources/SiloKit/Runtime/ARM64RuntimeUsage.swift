import Foundation

/// Who still runs on an imported ARM64 Wine — what removing it would break. Pure, so the refusal is testable.
public enum ARM64RuntimeUsage {
    /// The names of what is set to `runtime`: the Windows Steam client (Settings → General), Steam games and manual
    /// games. A Steam game whose name isn't in `steamNames` (not in the library right now) shows as its app ID.
    public static func users(of runtime: String, in state: AppState, steamNames: [Int: String]) -> [String] {
        var users: [String] = []
        if state.backend.steamARM64Runtime == runtime {
            users.append(String(localized: "Steam (Windows)"))
        }
        users += state.games
            .filter { $0.wineRuntimeName == runtime }
            .map { steamNames[$0.appID] ?? "App \($0.appID)" }
            .sorted()
        users += state.manualGames
            .filter { $0.wineRuntimeName == runtime }
            .map(\.name)
            .sorted()
        return users
    }
}
