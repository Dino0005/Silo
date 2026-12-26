import AppKit
import CoreGraphics
import Foundation

/// Waits for a just-launched game's first window, so its Play button keeps saying "Launching…" until the game
/// is actually on screen instead of only until its process was spawned.
///
/// A game's window is owned by its per-game bundle: the alt-loader host on the Intel Wine
/// (`GameHostBundle.bundleIDPrefix`), the game's own copy of `wine.app` on an ARM64 Wine
/// (`GameHostBundle.gameAppIDPrefix`) — both end in the same game id (a Steam app id, or a manual game's UUID).
/// Silo still never owns the game's lifecycle: this only reads what is on screen, and always gives up.
public struct GameWindowWatcher: Sendable {
    public enum Outcome: Sendable, Equatable {
        /// One of the game's bundles has an on-screen window.
        case window
        /// None of the game's bundles was running by `appearDeadline` (the launch died, or something else —
        /// e.g. Steam for macOS — is still on its way): stop waiting, as before.
        case noProcess
        /// Running, but no window by `timeout` (a long loading screen without one, a launcher in the tray).
        case timedOut
    }

    /// What the watcher asks the system, once per poll.
    public struct Snapshot: Sendable, Equatable {
        public var running: Bool
        public var hasWindow: Bool
        public init(running: Bool, hasWindow: Bool) {
            self.running = running
            self.hasWindow = hasWindow
        }
    }

    public typealias Probe = @Sendable ([String]) -> Snapshot

    public let timeout: Duration
    public let appearDeadline: Duration
    public let pollInterval: Duration
    private let probe: Probe

    public init(timeout: Duration = .seconds(60), appearDeadline: Duration = .seconds(20),
                pollInterval: Duration = .milliseconds(500), probe: @escaping Probe = GameWindowWatcher.liveProbe) {
        self.timeout = timeout
        self.appearDeadline = appearDeadline
        self.pollInterval = pollInterval
        self.probe = probe
    }

    /// The bundle identifiers that may own game `id`'s window (Intel host, ARM64 `wine.app` copy).
    public static func bundleIdentifiers(forGameID id: String) -> [String] {
        let safe = GameHostBundle.bundleSafe(id)
        return [GameHostBundle.bundleIDPrefix + safe, GameHostBundle.gameAppIDPrefix + safe]
    }

    /// Polls until game `id` shows a window, gives up as `Outcome` says, or the task is cancelled.
    public func waitForWindow(gameID id: String) async -> Outcome {
        let ids = Self.bundleIdentifiers(forGameID: id)
        let clock = ContinuousClock()
        let start = clock.now
        while true {
            let snapshot = probe(ids)
            if snapshot.hasWindow { return .window }
            let elapsed = clock.now - start
            if !snapshot.running, elapsed >= appearDeadline { return .noProcess }
            if elapsed >= timeout { return .timedOut }
            do { try await Task.sleep(for: pollInterval) } catch { return .timedOut }
        }
    }

    /// The real system: running applications with those bundle ids, and whether any of them owns a normal-level
    /// on-screen window of a real size (owner pid, layer and bounds need no Screen Recording permission).
    public static let liveProbe: Probe = { ids in
        let pids = Set(ids.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .map(\.processIdentifier))
        guard !pids.isEmpty else { return Snapshot(running: false, hasWindow: false) }
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let hasWindow = info.contains { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return isGameSized(rect)
        }
        return Snapshot(running: true, hasWindow: hasWindow)
    }

    /// Wine's helper windows are tiny; a game's window (or its launcher's) is not.
    static func isGameSized(_ rect: CGRect) -> Bool {
        rect.width >= 200 && rect.height >= 150
    }
}
