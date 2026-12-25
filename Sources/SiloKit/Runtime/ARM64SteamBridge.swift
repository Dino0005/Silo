import Foundation

/// The Steam bridge for ARM64 Wines (`NativeSteamARM64.stageBridge`): Silo's stand-in `steam.exe`, lsteamclient's
/// Windows halves (with patch 0006, `SILO_SC64_HOOK`) and its arm64 unix half. An imported ARM64 Wine carries none of
/// it, so Silo's Wine build publishes it as an asset of the Wine release (`steam-bridge-arm64.tar.xz` + `.sha256`,
/// `Scripts/add-lsteamclient.sh bridge`) and Silo installs it into `RuntimesARM64/.bridge` — one for every ARM64 Wine,
/// the layout `stageBridge` reads. Replaces the hand-made folder of 2026-12-21/22.
enum ARM64SteamBridge {
    static let assetName = "steam-bridge-arm64.tar.xz"
    /// What a usable package holds, relative to its root (= `.bridge`).
    static let requiredFiles = ["steam.exe", "x86_64-windows/lsteamclient.dll", "aarch64-unix/lsteamclient.so"]
    /// In `.bridge`: the SHA-256 of the package it came from — the same tag is rebuilt in place, so the digest, not
    /// the tag, tells whether the published one is newer. Absent in a hand-made folder (replaced at the first check).
    static let digestFile = ".package-sha256"

    enum Failure: Error, Equatable {
        /// No release of the repo carries the asset yet.
        case notPublished
        /// The package lacks one of `requiredFiles`.
        case incomplete([String])
    }

    /// Pure: the release to take the bridge from — the one tagged `preferredTag` (the Intel Wine in use, built in the
    /// same run) when it carries the asset, else the newest that does.
    static func release(in releases: [GitHubRelease], preferring preferredTag: String?)
        -> (release: GitHubRelease, asset: GitHubRelease.Asset)? {
        let carrying = releases.compactMap { release in
            release.assets.first { $0.name == assetName }.map { (release, $0) }
        }
        return carrying.first { $0.0.tagName == preferredTag } ?? carrying.first
    }

    /// Pure: what `requiredFiles` misses under `root`.
    static func missingFiles(in root: URL, fileManager: FileManager = .default) -> [String] {
        requiredFiles.filter { !fileManager.fileExists(atPath: root.appendingPathComponent($0).path) }
    }
}
