import Foundation

/// The Mac a launch runs on, as far as a per-game rule needs it: whether an x86_64 Wine runs translated by
/// Rosetta (an Apple-Silicon Mac) and how many cores macOS reports. A value, so `LaunchOrchestrator.makePlan`
/// stays testable: tests pass their own, launches take `current`.
public struct HostCPU: Sendable, Equatable {
    /// An x86_64 Wine runs under Rosetta here (an Apple-Silicon Mac).
    public var rosetta: Bool
    /// Cores macOS makes available (`ProcessInfo.activeProcessorCount`).
    public var cores: Int

    public init(rosetta: Bool, cores: Int) {
        self.rosetta = rosetta
        self.cores = cores
    }

    /// The host for a launch: an ARM64 Wine (`spawnExecutable` set — the game's copy of `wine.app`) is not translated
    /// by Rosetta even on an Apple-Silicon Mac.
    public static func forLaunch(arm64Wine: Bool) -> HostCPU {
        var host = current
        if arm64Wine { host.rosetta = false }
        return host
    }

    public static var current: HostCPU {
        HostCPU(rosetta: RosettaCheck.isAppleSilicon, cores: ProcessInfo.processInfo.activeProcessorCount)
    }
}
