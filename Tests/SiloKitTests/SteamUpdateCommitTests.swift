import Foundation
import Testing
@testable import SiloKit

/// The warm-up's "Steam committed its update" signal, in any Steam language.
@Suite("Steam update commit")
struct SteamUpdateCommitTests {
    private func date(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: text)!
    }

    /// An Italian client's bootstrap log around a commit (as measured 2026-12-24).
    private let italian = """
        [2026-12-24 18:58:40] Download completato.
        [2026-12-24 18:58:45] Installazione dell'aggiornamento...
        [2026-12-24 18:58:47] Committing NTFS transaction (0 non-transactional backup files)
        [2026-12-24 18:58:47] Aggiornamento completato, avvio di Steam...
        """

    @Test("The last commit is read from the bootstrap log; none → nil")
    func lastCommit() {
        #expect(SteamBottle.lastCommit(bootstrapLog: italian) == date("2026-12-24 18:58:47"))
        #expect(SteamBottle.lastCommit(bootstrapLog: "[2026-12-24 18:58:40] Download completato.") == nil)
    }

    @Test("An Italian client's commit counts from the warm-up's start on, an older one doesn't")
    func committedInItalian() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let bottle = SteamBottle(runner: FakeProcessRunner(), paths: paths)
        try FileManager.default.createDirectory(at: bottle.bootstrapLog.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try italian.write(to: bottle.bootstrapLog, atomically: true, encoding: .utf8)

        #expect(bottle.isUpdateCommitted(since: date("2026-12-24 18:58:20")))
        #expect(!bottle.isUpdateCommitted(since: date("2026-12-24 19:10:00")))   // a previous run's commit
        #expect(!bottle.isUpdateCommitted())                                      // no start: Silo's log only
    }
}
