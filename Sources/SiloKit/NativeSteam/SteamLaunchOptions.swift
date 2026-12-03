import Foundation

/// A game's Steam launch options, for the games on Silo's compatibility tool.
///
/// NotProton writes its settings into a game's launch options, in Linux Steam's form: `NAME=value %command%` (since
/// NotProton deeb8f9, `/usr/bin/env NAME=value %command%`), or `sh -c '…' sh '<program>' '<dir>' %command%` for "start
/// another program". Its own library inside Steam (`hook_launch.c`) hands that text to a shell; macOS Steam doesn't, so
/// for a game moved to Silo the first word is taken as the program to start: "Avvio del processo non riuscito per
/// questo gioco: OS Error 260" (found 2026-12-03, F1 Manager 2024 on a Mac that had used NotProton). Silo starts the
/// game with its own environment, so nothing before `%command%` could reach the game anyway: it goes, and what follows
/// `%command%` — the game's own arguments — stays (user, 2026-12-03). The guard applies it through Steam's own
/// `SteamClient.Apps.SetAppLaunchOptions` (Steam writes `localconfig.vdf` itself) and logs the text before and after.
public enum SteamLaunchOptions {
    /// Pure: `options` without everything up to and including `%command%`; nil when there's nothing before it (or no
    /// `%command%` at all: then the whole text is the game's arguments, which Steam appends as they are).
    public static func cleaned(_ options: String) -> String? {
        guard let command = options.range(of: "%command%", options: .caseInsensitive),
              !options[..<command.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return options[command.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Pure: each app's `LaunchOptions` in a `localconfig.vdf` text (`UserLocalConfigStore/Software/Valve/Steam/apps`).
    public static func launchOptions(localConfigVDF text: String) -> [UInt32: String] {
        guard let root = try? KeyValuesParser().parse(text: text),
              let apps = root["UserLocalConfigStore"]?["Software"]?["Valve"]?["Steam"]?["apps"] else { return [:] }
        var result: [UInt32: String] = [:]
        for pair in apps.pairs {
            if let id = UInt32(pair.key), let options = pair.value["LaunchOptions"]?.stringValue { result[id] = options }
        }
        return result
    }

    /// Every account's `localconfig.vdf` under Steam's `userdata`.
    public static func localConfigs(steamRoot: URL, fileManager: FileManager = .default) -> [URL] {
        let userdata = steamRoot.appendingPathComponent("userdata", isDirectory: true)
        return ((try? fileManager.contentsOfDirectory(atPath: userdata.path)) ?? []).sorted().compactMap { account in
            let file = userdata.appendingPathComponent("\(account)/config/localconfig.vdf")
            return fileManager.fileExists(atPath: file.path) ? file : nil
        }
    }

    /// Pure: the launch options to rewrite, app id → (before, after), for the games in `games`.
    public static func changes(options: [UInt32: String], games: Set<UInt32>) -> [(appID: UInt32, from: String, to: String)] {
        options.compactMap { id, text in
            guard games.contains(id), let new = cleaned(text) else { return nil }
            return (appID: id, from: text, to: new)
        }.sorted { $0.appID < $1.appID }
    }

    /// JavaScript that sets each app's launch options and answers how many it set.
    public static func script(_ changes: [(appID: UInt32, to: String)]) -> String {
        let pairs = changes.map { "[\($0.appID),\(jsString($0.to))]" }.joined(separator: ",")
        return "(() => { const set = [\(pairs)]; "
            + "set.forEach(([id, o]) => SteamClient.Apps.SetAppLaunchOptions(id, o)); "
            + "return 'set ' + set.length; })()"
    }

    /// A JavaScript string literal (JSON's escaping is valid JavaScript).
    static func jsString(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value], options: [.fragmentsAllowed])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }
}
