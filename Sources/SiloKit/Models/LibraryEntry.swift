import Foundation

/// Which kind of game the Library shows — the toolbar's filter menu. Persisted by its raw value
/// (`@AppStorage`), so never rename a case's raw string.
public enum LibraryKindFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case steam
    case nonSteam
    /// Both kinds, the most recently played first (as on a console home); never-played games at the end.
    case recent

    public var id: String { rawValue }
}

/// One tile in the Library grid: a Steam game or a manual (non-Steam) one. Lets the two kinds share a
/// single alphabetical order instead of all Steam games first and the manual ones after.
public enum LibraryEntry: Sendable, Hashable, Identifiable {
    case steam(SteamApp)
    case manual(ManualGame)

    public var id: String {
        switch self {
        case .steam(let game): "steam-\(game.appID)"
        case .manual(let game): "manual-\(game.id.uuidString)"
        }
    }

    public var name: String {
        switch self {
        case .steam(let game): game.name
        case .manual(let game): game.name
        }
    }

    /// The entries the filter lets through, both kinds merged and sorted by name (case- and
    /// locale-aware, the same comparison the Steam and manual lists already use on their own).
    /// Ties fall back to `id` so equal names keep a stable order between redraws.
    ///
    /// `.recent` instead puts the entries `lastPlayed` has a date for first, newest first (name on a tie),
    /// then the never-played ones (e.g. a game just added) by name.
    public static func merged(steam: [SteamApp], manual: [ManualGame], filter: LibraryKindFilter,
                              lastPlayed: (LibraryEntry) -> Date? = { _ in nil }) -> [LibraryEntry] {
        var entries: [LibraryEntry] = []
        if filter != .nonSteam { entries += steam.map(LibraryEntry.steam) }
        if filter != .steam { entries += manual.map(LibraryEntry.manual) }
        if filter == .recent {
            let keyed = entries.map { ($0, lastPlayed($0)) }
            return keyed.sorted { lhs, rhs in
                switch (lhs.1, rhs.1) {
                case let (l?, r?) where l != r: l > r
                case (_?, nil): true
                case (nil, _?): false
                default: byName(lhs.0, rhs.0)
                }
            }.map(\.0)
        }
        return entries.sorted(by: byName)
    }

    private static func byName(_ lhs: LibraryEntry, _ rhs: LibraryEntry) -> Bool {
        switch lhs.name.localizedCaseInsensitiveCompare(rhs.name) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: lhs.id < rhs.id
        }
    }
}
