import Foundation

/// A fully-resolved, side-effect-free description of how to launch a game. Produced by the pure
/// `LaunchOrchestrator.makePlan` and consumed by `spawnDetached`.
public struct LaunchPlan: Sendable, Equatable {
    public let executable: URL          // the wine binary
    public let arguments: [String]      // [gameExe.path] + customArgs
    public let environment: [String: String]
    public let currentDirectory: URL    // the game's install directory
    public let logURL: URL

    public init(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL,
        logURL: URL
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
        self.logURL = logURL
    }

    /// This plan exec'ing `executable` instead (nil: unchanged) — everything derived from the Wine (its root, its
    /// modules, the environment) stays what `makePlan` worked out from `wineBinary`.
    ///
    /// For an ARM64 game (`ARM64GameApp`): macOS gives a process the identity of the path it was exec'd by, and
    /// `bin/wine64` is a symlink outside any bundle — exec'd through it the game registered as "wine64" with no
    /// bundle (measured 2026-12-20: a square "wine" Dock tile, Silo's icon in Stage Manager), while children Wine
    /// exec'd by the real path got the game's name. The loader resolves its own path, so the root is the same.
    public func spawning(_ executable: URL?) -> LaunchPlan {
        guard let executable else { return self }
        return LaunchPlan(executable: executable, arguments: arguments, environment: environment,
                          currentDirectory: currentDirectory, logURL: logURL)
    }

    /// A human-readable context block written at the very top of each launch log: the resolved wine
    /// binary, arguments, working directory, and the full Silo-set environment (sorted). Makes a
    /// black-window / "failed to initialize graphics" report self-explanatory — you see exactly what was
    /// launched and with which GPTK/wine env, without re-deriving it. Pure (timestamp injected).
    /// `notes`: one line each about what Silo did before the launch (e.g. `SpiderMan2Fix.Outcome.logLine`).
    public func logHeader(at date: Date, notes: [String] = []) -> String {
        var lines = ["===== Silo launch @ \(Self.timestampFormatter.string(from: date)) ====="]
        lines.append("exe   : \(executable.path)")
        lines.append("args  : \(arguments.joined(separator: " "))")
        lines.append("cwd   : \(currentDirectory.path)")
        for note in notes { lines.append("note  : \(note)") }
        lines.append("env   :")
        for key in environment.keys.sorted() {
            lines.append("    \(key)=\(environment[key] ?? "")")
        }
        lines.append("===== begin process output =====\n")
        return lines.joined(separator: "\n")
    }

    /// Stable, locale-independent timestamp for the log header.
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}
